# 自建节点：把自己的服务器 / 家宽 IP / 落地 IP 加进来，可以选「前置」先连某个分组或节点再从它出去（链式落地）。
# 和面板（node-console）里「新增线路」「中转落地」是一回事，只是在本机。
# 用法：
#   双击 custom-node.cmd（或托盘「自建节点」）  → 打开管理窗口：列表 + 表单，保存后马上生效
#   custom-node.cmd -List                       → 列出现有的自建节点（不显示密码）
#   custom-node.cmd -Stdin < nodes.json          → 用 {"nodes":[...]} 整体替换（脚本 / 测试用，字段见 scripts\custom-nodes.ps1）
#   custom-node.cmd -Remove "<名称>"             → 删掉一台
# 生效方式：运行中的内核热加载（PUT /configs），不重启、不弹管理员窗口；内核没在运行时下次启动自动用上。
# 改动前整套备份到 backup\history\custom\，校验不过自动退回。
param(
    [switch]$Stdin,
    [switch]$List,
    [string]$Remove = '',
    [switch]$NoReload,
    [switch]$NoPause
)

. "$PSScriptRoot\common.ps1"

# 改动会碰到的文件（相对 config 目录）
function Get-CustomTrackedFiles {
    return @('config.yaml', 'private\custom-nodes.json', 'private\custom.yaml', 'private\nodes.yaml', 'private\infra-direct.yaml')
}

function Backup-CustomState([string]$Dir) {
    $state = @{}
    foreach ($rel in (Get-CustomTrackedFiles)) {
        $src = Join-Path $ConfDir $rel
        if (Test-Path -LiteralPath $src -PathType Leaf) {
            $dst = Join-Path $Dir $rel
            New-Item -ItemType Directory -Path (Split-Path -Parent $dst) -Force | Out-Null
            Copy-Item -LiteralPath $src -Destination $dst -Force
            $state[$rel] = $true
        } else { $state[$rel] = $false }
    }
    return $state
}

function Restore-CustomState([string]$Dir, [hashtable]$State) {
    foreach ($rel in $State.Keys) {
        $dst = Join-Path $ConfDir $rel
        if ($State[$rel]) { Copy-Item -LiteralPath (Join-Path $Dir $rel) -Destination $dst -Force }
        elseif (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Force -ErrorAction SilentlyContinue }
    }
}

# 一台节点的延迟（毫秒）；测不通返回 0，内核没在运行返回 -1
function Get-CustomNodeDelay([string]$Name) {
    try {
        $r = Invoke-Api ('/proxies/' + [Uri]::EscapeDataString($Name) + '/delay?timeout=5000&url=' + [Uri]::EscapeDataString($Probe204)) -TimeoutSec 8
        if ($r -and $r.delay) { return [int]$r.delay }
        return 0
    } catch {
        # 内核回了话（408 超时 / 503 测速失败 / 404 没这个节点）= 内核在跑、节点不通；连内核都连不上 = 没在运行
        $ex = $_.Exception
        while ($ex -and -not ($ex -is [System.Net.WebException]) -and $ex.InnerException) { $ex = $ex.InnerException }
        if ($ex -is [System.Net.WebException] -and $ex.Response) { return 0 }
        return -1
    }
}

# 把整张列表写进去并生效。返回 @{ Ok; Lines = 给人看的过程; Delays = @{名称 = 毫秒} }
function Invoke-CustomNodesApply($Nodes, [switch]$SkipReload) {
    $lines = New-Object System.Collections.Generic.List[string]
    $result = [pscustomobject]@{ Ok = $false; Lines = $lines; Delays = @{}; Reloaded = $false }
    $list = @($Nodes)
    for ($i = 0; $i -lt $list.Count; $i++) {
        $others = @()
        for ($j = 0; $j -lt $list.Count; $j++) { if ($j -ne $i) { $others += (Get-CustomNodeString $list[$j] 'name') } }
        $errs = @(Test-CustomNode $list[$i] $others)
        if ($errs.Count -gt 0) {
            $nm = Get-CustomNodeString $list[$i] 'name'
            if (-not $nm) { $nm = '第 ' + ($i + 1) + ' 台' }
            $lines.Add("「$nm」：" + ($errs -join '；'))
            return $result
        }
    }
    if (-not (Test-Path $MihomoExe)) { $lines.Add('找不到 bin\mihomo.exe，无法校验配置。请先运行 install.cmd 或 prepare.cmd'); return $result }
    if (Initialize-RuntimeConfig) { $lines.Add('已从 config.template.yaml 生成 config.yaml') }

    # 前置会绕圈的（比如前置选了默认出口）先拦下，什么都不改
    $guard = Set-RelayGuardInText (Update-ConfigLayoutInText (Get-ConfigText)).Text $list
    if ($guard.Errors.Count -gt 0) { foreach ($e in $guard.Errors) { $lines.Add($e) }; return $result }

    $histDir = Join-Path $HistoryDir ('custom\' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
    $state = Backup-CustomState $histDir
    try {
        Save-CustomNodes $list
        foreach ($rel in (Reset-UnfilledPrivateFiles $histDir)) { $lines.Add("config\$rel 还是没填的示例，已换成空文件（原文件在备份里）") }
        # 只重算导入源和分组升级；不动地区 filter（那要拉一遍订阅，加一台自建节点用不着）
        $layout = Update-ConfigLayoutInText (Get-ConfigText)
        Write-ConfigTextSafely (Set-ImportedProvidersInText $layout.Text (Get-ImportedProviderEntries))
        foreach ($c in $layout.Changes) { $lines.Add("分组升级：$c") }
        $t = Test-MihomoConfig
        if (-not $t.Ok) {
            foreach ($l in @($t.Lines | Select-Object -Last 4)) { $lines.Add('  ' + (Protect-LogLine $l)) }
            throw '配置校验没通过（上面是内核的原话），已退回'
        }
        [void](Protect-PrivateRuntime)
    } catch {
        try { Restore-CustomState $histDir $state } catch { $lines.Add('自动退回失败，请从 backup\history\custom\' + (Split-Path -Leaf $histDir) + ' 手动还原') }
        $lines.Add((Protect-LogLine $_.Exception.Message))
        return $result
    }

    if ($SkipReload) {
        $lines.Add('已保存。稍后运行 restart.cmd 或托盘「重启代理」生效')
        $result.Ok = $true
        return $result
    }
    try { $how = Invoke-ConfigReload } catch {
        # 校验过了内核还不收：退回文件，再让内核读回原来的
        Restore-CustomState $histDir $state
        try { [void](Invoke-ConfigReload) } catch { }
        $lines.Add((Protect-LogLine $_.Exception.Message) + '。已退回原来的配置')
        return $result
    }
    if ($how -eq 'not-running') {
        $lines.Add('已保存。代理现在没在运行，下次启动自动用上')
        $result.Ok = $true
        return $result
    }
    $result.Reloaded = $true
    try { Save-Snapshot $AppliedDir } catch { }
    foreach ($n in $list) {
        $nm = Get-CustomNodeString $n 'name'
        $result.Delays[$nm] = Get-CustomNodeDelay $nm
    }
    $lines.Add('已生效（内核热加载，没有重启）')
    $result.Ok = $true
    return $result
}

function Get-DelayText([int]$Ms) {
    if ($Ms -gt 0) { return "$Ms ms" }
    if ($Ms -eq 0) { return '连不上' }
    return ''
}

# ═══════════════════════ 命令行用法 ═══════════════════════
if ($List -or $Stdin -or $Remove) {
    Start-RunLog 'custom-node'
    $code = 1
    try {
        Write-Title '自建节点'
        $nodes = @(Read-CustomNodes)
        if ($List) {
            if ($nodes.Count -eq 0) { Write-Info '还没有自建节点。双击 custom-node.cmd 或托盘「自建节点」添加' }
            foreach ($n in $nodes) { Write-Info (Format-CustomNodeLine $n) }
            $code = 0
        } else {
            if ($Stdin) {
                $raw = [Console]::In.ReadToEnd()
                try { $doc = $raw | ConvertFrom-Json } catch { throw '输入不是有效的 JSON：应为 {"nodes":[...]}' }
                $nodes = @(Get-CustomNodeField $doc 'nodes')
            } else {
                $before = $nodes.Count
                $nodes = @($nodes | Where-Object { (Get-CustomNodeString $_ 'name') -cne $Remove })
                if ($nodes.Count -eq $before) { throw "没有叫「$Remove」的自建节点" }
            }
            $r = Invoke-CustomNodesApply $nodes -SkipReload:$NoReload
            foreach ($l in $r.Lines) { if ($r.Ok) { Write-Ok $l } else { Write-Fail $l } }
            foreach ($k in $r.Delays.Keys) { Write-Info ('{0}：{1}' -f $k, (Get-DelayText $r.Delays[$k])) }
            if ($r.Ok) { $code = 0 }
        }
    } catch { Write-Fail (Protect-LogLine $_.Exception.Message) }
    finally { Wait-Close -NoPause:$NoPause }
    exit $code
}

# ═══════════════════════ 管理窗口 ═══════════════════════
# 界面在 kit-ui.ps1 的 NodeWindow（C#）里，这里只管字段定义、校验、保存和测速，用回调连起来
function Show-CustomNodeWindow {
    . "$PSScriptRoot\kit-ui.ps1"
    Initialize-KitUi

    # 窗口状态放进一个哈希表里，事件处理里改它不用管作用域
    $S = @{
        Nodes   = New-Object System.Collections.Generic.List[object]
        Editing = -1          # 正在编辑第几台；-1 = 新建
        Delays  = @{}
    }
    foreach ($n in (Read-CustomNodes)) { $S.Nodes.Add((ConvertTo-CleanCustomNode $n)) }

    $win = New-Object MihomoKit.NodeWindow('自建节点', (Join-Path $Root 'panel-icon.ico'))
    foreach ($k in $CustomNodeTypes.Keys) { $win.AddType($k, $CustomNodeTypes[$k], [string[]]@($CustomNodeFields[$k])) }

    # 键、标签、种类（text / list / combo / check）、是否密码、可选值、灰字提示
    $none = [string[]]@()
    $win.AddField('name', '名称', 'text', $false, $none, '比如：香港家宽')
    $win.AddField('type', '类型', 'list', $false, $none, '')
    $win.AddField('server', '地址（IP 或域名）', 'text', $false, $none, '198.51.100.9')
    $win.AddField('port', '端口', 'text', $false, $none, '443')
    $win.AddField('uuid', 'UUID', 'text', $true, $none, '')
    $win.AddField('username', '用户名', 'text', $false, $none, '')
    $win.AddField('password', '密码', 'text', $true, $none, '')
    $win.AddField('cipher', '加密方式', 'list', $false, [string[]]@($CustomSsCiphers), '')
    $win.AddField('sni', 'SNI（伪装域名）', 'text', $false, $none, '')
    $win.AddField('flow', '流控 flow', 'combo', $false, [string[]]@('', 'xtls-rprx-vision'), '')
    $win.AddField('realityKey', 'Reality 公钥', 'text', $false, $none, '')
    $win.AddField('realityShortId', 'Reality Short ID', 'text', $false, $none, '')
    $win.AddField('fingerprint', 'TLS 指纹', 'combo', $false, [string[]]@('', 'chrome', 'firefox', 'safari', 'edge', 'ios', 'random'), '')
    $win.AddField('network', '传输方式', 'list', $false, [string[]]@('tcp', 'ws', 'grpc'), '')
    $win.AddField('path', '路径 / gRPC 服务名', 'text', $false, $none, '')
    $win.AddField('hostHeader', 'WS Host', 'text', $false, $none, '')
    $win.AddField('obfsPassword', '混淆密码（可空）', 'text', $true, $none, '')
    $win.AddField('wgPrivateKey', '本机私钥', 'text', $true, $none, '')
    $win.AddField('wgPublicKey', '对端公钥', 'text', $false, $none, '')
    $win.AddField('wgPresharedKey', '预共享密钥（可空）', 'text', $true, $none, '')
    $win.AddField('wgIp', '本机地址', 'text', $false, $none, '10.0.0.2')
    $win.AddField('wgIpv6', '本机 IPv6（可空）', 'text', $false, $none, '')
    $win.AddField('mtu', 'MTU（可空）', 'text', $false, $none, '')
    $win.AddField('tls', '启用 TLS', 'check', $false, $none, '')
    $win.AddField('insecure', '跳过证书校验（自签证书才开）', 'check', $false, $none, '')
    $win.AddField('dialer', '前置（先经过谁）', 'combo', $false, $none, '')
    $win.SetWide('dialer', '想让流量先走某个节点、再从这台出去时选。家宽落地一般选同地区的分组；普通服务器不用选。')
    $win.Build('不用前置，直接连这台', "还没有自建节点。`n`n把自己的服务器、家宽 IP 或落地 IP 填在右边，保存后马上生效，不用重启，也不用管理员。")

    # ── 行为 ──
    function Get-DelayTone([int]$Ms) {
        if ($Ms -eq 0) { return 'bad' }
        if ($Ms -lt 0) { return 'dim' }
        if ($Ms -lt 300) { return 'good' }
        if ($Ms -lt 800) { return 'warn' }
        return 'bad'
    }

    function Update-DialerItems {
        $names = @()
        try { $names = @(Get-ProxyGroupNamesFromText (Get-ConfigText) | Where-Object { $_ -ne '默认出口' }) } catch { }
        $cur = $(if ($S.Editing -ge 0) { Get-CustomNodeString $S.Nodes[$S.Editing] 'name' } else { '' })
        foreach ($n in $S.Nodes) {
            $nm = Get-CustomNodeString $n 'name'
            if ($nm -and $nm -cne $cur -and -not (Get-CustomNodeString $n 'dialer')) { $names += $nm }
        }
        $win.SetDialers([string[]]@($names))
    }

    function Show-NodeInForm([int]$Index) {
        $S.Editing = $Index
        $n = $(if ($Index -ge 0) { $S.Nodes[$Index] } else { $null })
        Update-DialerItems
        foreach ($k in $win.FieldKeys) {
            if ($k -eq 'type') { continue }
            if ($win.IsCheck($k)) { $win.SetChecked($k, [bool]$(if ($n) { Get-CustomNodeBool $n $k } else { $false })) }
            else { $win.SetText($k, [string]$(if ($n) { Get-CustomNodeString $n $k } else { '' })) }
        }
        $win.TypeKey = $(if ($n) { Get-CustomNodeString $n 'type' } else { 'ss' })
        $nm = $(if ($n) { Get-CustomNodeString $n 'name' } else { '' })
        $win.SelectedNode = $Index
        $win.SetEditing($Index -ge 0, $(if ($nm -and $S.Delays.ContainsKey($nm)) { Get-DelayText $S.Delays[$nm] } else { '' }))
    }

    function Read-NodeFromForm {
        $o = [ordered]@{ 'type' = $win.TypeKey }
        foreach ($k in $win.FieldKeys) {
            if ($k -eq 'type') { continue }
            if ($win.IsCheck($k)) { $o[$k] = $win.GetChecked($k) } else { $o[$k] = $win.GetText($k) }
        }
        return (ConvertTo-CleanCustomNode ([pscustomobject]$o))
    }

    function Update-NodeList {
        $win.ClearNodes()
        foreach ($n in $S.Nodes) {
            $nm = Get-CustomNodeString $n 'name'
            $srv = Get-CustomNodeString $n 'server'
            if ($srv.Contains(':')) { $srv = "[$srv]" }
            $label = [string]$CustomNodeTypes[(Get-CustomNodeString $n 'type')]
            $sub = ($label -replace '（.*$', '') + ' · ' + $srv + ':' + (Get-CustomNodeString $n 'port')
            $dl = Get-CustomNodeString $n 'dialer'
            if ($dl) { $sub += " · 经 $dl" }
            $known = $S.Delays.ContainsKey($nm)
            $win.AddNode($nm, $sub, $(if ($known) { Get-DelayText $S.Delays[$nm] } else { '' }), $(if ($known) { Get-DelayTone $S.Delays[$nm] } else { 'dim' }))
        }
    }

    function Invoke-SaveAll([System.Collections.Generic.List[object]]$Nodes, [string]$Focus) {
        $win.SetStatus('正在保存、校验并让内核加载…', 'dim')
        $win.SetBusy($true)
        try { $r = Invoke-CustomNodesApply $Nodes.ToArray() }
        catch { $r = [pscustomobject]@{ Ok = $false; Lines = @(Protect-LogLine $_.Exception.Message); Delays = @{}; Reloaded = $false } }
        finally { $win.SetBusy($false) }
        if (-not $r.Ok) {
            $win.SetStatus(('没有保存：' + (@($r.Lines) -join "`n")), 'bad')
            return $false
        }
        $S.Nodes.Clear()
        foreach ($n in $Nodes) { $S.Nodes.Add($n) }
        foreach ($k in $r.Delays.Keys) { $S.Delays[$k] = $r.Delays[$k] }
        Update-NodeList
        $msg = (@($r.Lines) -join "`n")
        $tone = 'good'
        if ($Focus -and $r.Delays.ContainsKey($Focus)) {
            $ms = $r.Delays[$Focus]
            if ($ms -gt 0) { $msg += "`n「$Focus」延迟 $ms ms，可以用了。想让它当出口，点上面「设为当前出口」。" }
            elseif ($ms -eq 0) {
                $msg += "`n不过「$Focus」现在连不上：检查地址、端口、密码，以及服务器防火墙有没有放行。"
                $tone = 'bad'
            }
        }
        $win.SetStatus($msg, $tone)
        return $true
    }

    $win.OnPick = { param($i) Show-NodeInForm $i; $win.SetStatus('改好后点「保存并生效」。', 'dim') }
    $win.OnNew = { Show-NodeInForm -1; $win.SetStatus('填好后点「保存并生效」。', 'dim'); $win.FocusField('name') }

    $win.OnSave = {
        $node = Read-NodeFromForm
        $others = @()
        for ($i = 0; $i -lt $S.Nodes.Count; $i++) { if ($i -ne $S.Editing) { $others += (Get-CustomNodeString $S.Nodes[$i] 'name') } }
        $errs = @(Test-CustomNode $node $others)
        if ($errs.Count -gt 0) { $win.SetStatus(('还差一点：' + ($errs -join '；')), 'bad'); return }
        $next = New-Object System.Collections.Generic.List[object]
        foreach ($n in $S.Nodes) { $next.Add($n) }
        if ($S.Editing -ge 0) { $next[$S.Editing] = $node } else { $next.Add($node) }
        $name = Get-CustomNodeString $node 'name'
        if (Invoke-SaveAll $next $name) {
            for ($i = 0; $i -lt $S.Nodes.Count; $i++) {
                if ((Get-CustomNodeString $S.Nodes[$i] 'name') -ceq $name) { Show-NodeInForm $i; break }
            }
        }
    }

    $win.OnDelete = {
        if ($S.Editing -lt 0) { return }
        $name = Get-CustomNodeString $S.Nodes[$S.Editing] 'name'
        $ans = [System.Windows.Forms.MessageBox]::Show($win, "删掉「$name」？正在用它的分组会换回别的节点。", '删除自建节点', 'OKCancel', 'Question')
        if ($ans -ne 'OK') { return }
        $next = New-Object System.Collections.Generic.List[object]
        for ($i = 0; $i -lt $S.Nodes.Count; $i++) { if ($i -ne $S.Editing) { $next.Add($S.Nodes[$i]) } }
        if (Invoke-SaveAll $next '') { Show-NodeInForm -1; $win.SetStatus("已删除「$name」。", 'good') }
    }

    $win.OnTest = {
        if ($S.Editing -lt 0) { return }
        $idx = $S.Editing
        $name = Get-CustomNodeString $S.Nodes[$idx] 'name'
        $win.SetStatus("正在测「$name」…", 'dim')
        $win.SetBusy($true)
        try { $ms = Get-CustomNodeDelay $name } finally { $win.SetBusy($false) }
        if ($ms -lt 0) { $win.SetStatus('代理没在运行，没法测速。先在托盘里打开代理。', 'bad'); return }
        $S.Delays[$name] = $ms
        Update-NodeList
        $win.SelectedNode = $idx
        $win.SetEditing($true, (Get-DelayText $ms))
        if ($ms -gt 0) { $win.SetStatus("「$name」延迟 $ms ms。", 'good') }
        else { $win.SetStatus("「$name」连不上：检查地址、端口、密码，以及服务器防火墙；用了前置的话，先确认前置能用。", 'bad') }
    }

    # 设为当前出口：「全部节点」选中它，「默认出口」选「全部节点」（规则模式下大部分流量就走它了）
    $win.OnUse = {
        if ($S.Editing -lt 0) { return }
        $name = Get-CustomNodeString $S.Nodes[$S.Editing] 'name'
        try {
            Invoke-Api ('/proxies/' + [Uri]::EscapeDataString('全部节点')) -Method 'PUT' -Body (ConvertTo-Json -InputObject @{ name = $name } -Compress) -TimeoutSec 5 | Out-Null
            try { Invoke-Api ('/proxies/' + [Uri]::EscapeDataString('默认出口')) -Method 'PUT' -Body '{"name":"全部节点"}' -TimeoutSec 5 | Out-Null } catch { }
            $win.SetStatus("已切到「$name」：默认出口 → 全部节点 → $name。AI 规则仍走美国组。", 'good')
        } catch {
            $win.SetStatus(('没切成：' + (Get-ApiErrorMessage $_) + '（代理在运行吗？）'), 'bad')
        }
    }

    $win.OnImport = {
        $cmd = Join-Path $Root 'import-subscription.cmd'
        try { Start-Process -FilePath $cmd -WorkingDirectory $Root | Out-Null } catch { $win.SetStatus(('打不开导入窗口：' + $_.Exception.Message), 'bad') }
    }

    Update-NodeList
    if ($S.Nodes.Count -gt 0) { Show-NodeInForm 0; $win.SetStatus('改好后点「保存并生效」。', 'dim') }
    else { Show-NodeInForm -1; $win.SetStatus('填好后点「保存并生效」。', 'dim') }
    $win.Add_Shown({ $win.Activate() })
    [void]$win.ShowDialog()
    $win.Dispose()
}

Start-RunLog 'custom-node'
try { Show-CustomNodeWindow }
catch {
    # 窗口是无控制台打开的：出错也要让人看见
    Add-Type -AssemblyName System.Windows.Forms
    [void][System.Windows.Forms.MessageBox]::Show(('打不开自建节点窗口：' + (Protect-LogLine $_.Exception.Message) + "`n`n可以先用 custom-node.cmd -List / -Stdin。"), '自建节点')
    exit 1
}
exit 0
