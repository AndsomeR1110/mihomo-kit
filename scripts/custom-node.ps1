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
# 整个窗口放在函数里：WinForms 的类型到调用时才解析（命令行用法不加载它们）
function Show-CustomNodeWindow {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    # 和托盘一致的配色
    $Ui = @{
        Accent  = [System.Drawing.Color]::FromArgb(255, 0x14, 0xB8, 0xA6)
        Ink     = [System.Drawing.Color]::FromArgb(255, 0x1B, 0x1E, 0x2B)
        Dim     = [System.Drawing.Color]::FromArgb(255, 0x6B, 0x70, 0x80)
        Back    = [System.Drawing.Color]::FromArgb(255, 0xF7, 0xF8, 0xFB)
        Good    = [System.Drawing.Color]::FromArgb(255, 0x16, 0x9B, 0x62)
        Bad     = [System.Drawing.Color]::FromArgb(255, 0xD0, 0x45, 0x3B)
        Font    = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
        Bold    = New-Object System.Drawing.Font('Microsoft YaHei UI', 10, [System.Drawing.FontStyle]::Bold)
        Mono    = New-Object System.Drawing.Font('Consolas', 9.5)
    }

    # 窗口状态放进一个哈希表里，事件处理里改它不用管作用域
    $S = @{
        Nodes   = New-Object System.Collections.Generic.List[object]
        Editing = -1          # 正在编辑第几台；-1 = 新建
        Delays  = @{}
        Fields  = @{}         # 字段名 → 控件
        Rows    = @{}         # 字段名 → 标签和控件（换类型时显示 / 隐藏）
        Busy    = $false
    }
    foreach ($n in (Read-CustomNodes)) { $S.Nodes.Add((ConvertTo-CleanCustomNode $n)) }

    $FieldDefs = @(
        @{ Key = 'uuid';           Label = 'UUID';                Kind = 'text';   Secret = $true }
        @{ Key = 'username';       Label = '用户名';              Kind = 'text' }
        @{ Key = 'password';       Label = '密码';                Kind = 'text';   Secret = $true }
        @{ Key = 'cipher';         Label = '加密方式';            Kind = 'list';   Items = $CustomSsCiphers }
        @{ Key = 'tls';            Label = 'TLS';                 Kind = 'check';  Text = '启用 TLS' }
        @{ Key = 'sni';            Label = 'SNI（伪装域名）';     Kind = 'text' }
        @{ Key = 'insecure';       Label = '证书';                Kind = 'check';  Text = '跳过证书校验（自签证书才勾）' }
        @{ Key = 'flow';           Label = '流控 flow';           Kind = 'combo';  Items = @('', 'xtls-rprx-vision') }
        @{ Key = 'realityKey';     Label = 'Reality 公钥';        Kind = 'text' }
        @{ Key = 'realityShortId'; Label = 'Reality Short ID';    Kind = 'text' }
        @{ Key = 'fingerprint';    Label = 'TLS 指纹';            Kind = 'combo';  Items = @('', 'chrome', 'firefox', 'safari', 'edge', 'ios', 'random') }
        @{ Key = 'network';        Label = '传输方式';            Kind = 'list';   Items = @('tcp', 'ws', 'grpc') }
        @{ Key = 'path';           Label = '路径 / gRPC 服务名';  Kind = 'text' }
        @{ Key = 'hostHeader';     Label = 'WS Host';             Kind = 'text' }
        @{ Key = 'obfsPassword';   Label = '混淆密码（可空）';    Kind = 'text';   Secret = $true }
        @{ Key = 'wgPrivateKey';   Label = '本机私钥';            Kind = 'text';   Secret = $true }
        @{ Key = 'wgPublicKey';    Label = '对端公钥';            Kind = 'text' }
        @{ Key = 'wgPresharedKey'; Label = '预共享密钥（可空）';  Kind = 'text';   Secret = $true }
        @{ Key = 'wgIp';           Label = '本机地址';            Kind = 'text' }
        @{ Key = 'wgIpv6';         Label = '本机 IPv6（可空）';   Kind = 'text' }
        @{ Key = 'mtu';            Label = 'MTU（可空）';         Kind = 'text' }
    )

    function New-UiLabel([string]$Text, [System.Drawing.Color]$Color) {
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $Text
        $l.AutoSize = $true
        $l.ForeColor = $Color
        $l.Margin = New-Object System.Windows.Forms.Padding(0, 7, 10, 0)
        return $l
    }

    function New-UiButton([string]$Text, [int]$Width, [bool]$Primary) {
        $b = New-Object System.Windows.Forms.Button
        $b.Text = $Text
        $b.Width = $Width
        $b.Height = 30
        $b.FlatStyle = 'Flat'
        $b.Margin = New-Object System.Windows.Forms.Padding(0, 0, 8, 0)
        if ($Primary) {
            $b.BackColor = $Ui.Accent; $b.ForeColor = [System.Drawing.Color]::White
            $b.FlatAppearance.BorderSize = 0
        } else {
            $b.BackColor = [System.Drawing.Color]::White; $b.ForeColor = $Ui.Ink
            $b.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(255, 0xD5, 0xD8, 0xE0)
        }
        return $b
    }

    $form = New-Object System.Windows.Forms.Form
    $form.Text = '自建节点 · 自己的 IP / 服务器'
    $form.StartPosition = 'CenterScreen'
    $form.Size = New-Object System.Drawing.Size(940, 660)
    $form.MinimumSize = New-Object System.Drawing.Size(820, 560)
    $form.Font = $Ui.Font
    $form.BackColor = $Ui.Back
    $iconPath = Join-Path $Root 'panel-icon.ico'
    if (Test-Path -LiteralPath $iconPath) { try { $form.Icon = New-Object System.Drawing.Icon($iconPath) } catch { } }

    $intro = New-Object System.Windows.Forms.Label
    $intro.Dock = 'Top'
    $intro.Height = 52
    $intro.Padding = New-Object System.Windows.Forms.Padding(14, 10, 14, 0)
    $intro.ForeColor = $Ui.Dim
    $intro.Text = "把你自己的服务器、家宽 IP、落地 IP 填在这里。保存后马上生效，不用重启，也不用管理员。`n" +
                  "想让流量先经过某个节点再从这台出去（家宽落地常这样），在「前置」里选那个分组或节点。已有分享链接或订阅？点左下「导入链接」。"

    # ── 左侧：列表 ──
    $left = New-Object System.Windows.Forms.Panel
    $left.Dock = 'Left'
    $left.Width = 380
    $left.Padding = New-Object System.Windows.Forms.Padding(14, 4, 8, 8)

    $listView = New-Object System.Windows.Forms.ListView
    $listView.Dock = 'Fill'
    $listView.View = 'Details'
    $listView.FullRowSelect = $true
    $listView.HideSelection = $false
    $listView.MultiSelect = $false
    $listView.BorderStyle = 'FixedSingle'
    $listView.HeaderStyle = 'Nonclickable'
    [void]$listView.Columns.Add('名称', 120)
    [void]$listView.Columns.Add('类型', 72)
    [void]$listView.Columns.Add('地址', 110)
    [void]$listView.Columns.Add('延迟', 60)

    $listButtons = New-Object System.Windows.Forms.FlowLayoutPanel
    $listButtons.Dock = 'Bottom'
    $listButtons.Height = 40
    $listButtons.Padding = New-Object System.Windows.Forms.Padding(0, 8, 0, 0)
    $btnNew = New-UiButton '＋ 新建' 76 $false
    $btnDelete = New-UiButton '删除' 60 $false
    $btnTest = New-UiButton '测速' 60 $false
    $btnUse = New-UiButton '设为当前出口' 108 $false
    $listButtons.Controls.AddRange(@($btnNew, $btnDelete, $btnTest, $btnUse))
    $left.Controls.Add($listView)
    $left.Controls.Add($listButtons)

    # ── 右侧：表单 ──
    $right = New-Object System.Windows.Forms.Panel
    $right.Dock = 'Fill'
    $right.Padding = New-Object System.Windows.Forms.Padding(8, 4, 14, 8)

    $formTitle = New-Object System.Windows.Forms.Label
    $formTitle.Dock = 'Top'
    $formTitle.Height = 28
    $formTitle.Font = $Ui.Bold
    $formTitle.ForeColor = $Ui.Ink
    $formTitle.Text = '新建节点'

    $grid = New-Object System.Windows.Forms.TableLayoutPanel
    $grid.Dock = 'Fill'
    $grid.AutoScroll = $true
    $grid.ColumnCount = 2
    [void]$grid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Absolute', 136)))
    [void]$grid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 100)))
    $grid.Padding = New-Object System.Windows.Forms.Padding(0, 0, 18, 0)

    function Add-GridRow([string]$Key, [string]$LabelText, $Control) {
        $lbl = New-UiLabel $LabelText $Ui.Ink
        $Control.Margin = New-Object System.Windows.Forms.Padding(0, 3, 0, 3)
        if ($Control -is [System.Windows.Forms.TextBox] -or $Control -is [System.Windows.Forms.ComboBox]) { $Control.Dock = 'Fill' }
        $grid.RowCount = $grid.RowCount + 1
        [void]$grid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
        $grid.Controls.Add($lbl, 0, $grid.RowCount - 1)
        $grid.Controls.Add($Control, 1, $grid.RowCount - 1)
        $S.Fields[$Key] = $Control
        $S.Rows[$Key] = @($lbl, $Control)
    }

    function New-TextField([bool]$Secret) {
        $t = New-Object System.Windows.Forms.TextBox
        if ($Secret) { $t.UseSystemPasswordChar = $true; $t.Tag = 'secret' }
        return $t
    }

    function New-ComboField($Items, [bool]$Editable) {
        $c = New-Object System.Windows.Forms.ComboBox
        $c.DropDownStyle = $(if ($Editable) { 'DropDown' } else { 'DropDownList' })
        foreach ($i in $Items) { [void]$c.Items.Add($i) }
        return $c
    }

    $typeBox = New-ComboField @($CustomNodeTypes.Values) $false
    Add-GridRow 'name' '名称' (New-TextField $false)
    Add-GridRow 'type' '类型' $typeBox
    Add-GridRow 'server' '地址（IP 或域名）' (New-TextField $false)
    Add-GridRow 'port' '端口' (New-TextField $false)
    foreach ($d in $FieldDefs) {
        switch ($d.Kind) {
            'text'  { $ctl = New-TextField ([bool]$d.Secret) }
            'list'  { $ctl = New-ComboField $d.Items $false }
            'combo' { $ctl = New-ComboField $d.Items $true }
            'check' { $ctl = New-Object System.Windows.Forms.CheckBox; $ctl.Text = $d.Text; $ctl.AutoSize = $true }
        }
        Add-GridRow $d.Key $d.Label $ctl
    }
    $dialerBox = New-ComboField @() $true
    Add-GridRow 'dialer' '前置（链式）' $dialerBox
    $showSecrets = New-Object System.Windows.Forms.CheckBox
    $showSecrets.Text = '显示密码和密钥'
    $showSecrets.AutoSize = $true
    Add-GridRow '_show' '' $showSecrets
    $S.Fields.Remove('_show')
    $S.Fields['server'].Font = $Ui.Mono
    $S.Fields['port'].Font = $Ui.Mono

    $DialerNone = '（不用前置，直接连这台）'

    # ── 底部：状态 + 保存 ──
    $bottom = New-Object System.Windows.Forms.Panel
    $bottom.Dock = 'Bottom'
    $bottom.Height = 92
    $bottom.Padding = New-Object System.Windows.Forms.Padding(14, 6, 14, 10)
    $status = New-Object System.Windows.Forms.Label
    $status.Dock = 'Fill'
    $status.ForeColor = $Ui.Dim
    $status.Text = '填好后点「保存并生效」。'
    $actions = New-Object System.Windows.Forms.FlowLayoutPanel
    $actions.Dock = 'Bottom'
    $actions.Height = 34
    $actions.FlowDirection = 'RightToLeft'
    $btnClose = New-UiButton '关闭' 80 $false
    $btnSave = New-UiButton '保存并生效' 120 $true
    $btnImport = New-UiButton '导入链接…' 96 $false
    $actions.Controls.AddRange(@($btnClose, $btnSave))
    $importWrap = New-Object System.Windows.Forms.FlowLayoutPanel
    $importWrap.Dock = 'Left'
    $importWrap.Width = 120
    $importWrap.Controls.Add($btnImport)
    $actionsRow = New-Object System.Windows.Forms.Panel
    $actionsRow.Dock = 'Bottom'
    $actionsRow.Height = 34
    $actionsRow.Controls.Add($actions)
    $actionsRow.Controls.Add($importWrap)
    $bottom.Controls.Add($status)
    $bottom.Controls.Add($actionsRow)

    $right.Controls.Add($grid)
    $right.Controls.Add($formTitle)
    $form.Controls.Add($right)
    $form.Controls.Add($left)
    $form.Controls.Add($bottom)
    $form.Controls.Add($intro)

    # ── 行为 ──
    function Get-TypeKeyFromBox {
        $i = $typeBox.SelectedIndex
        if ($i -lt 0) { return 'ss' }
        return @($CustomNodeTypes.Keys)[$i]
    }

    function Update-FieldVisibility {
        $type = Get-TypeKeyFromBox
        $want = @($CustomNodeFields[$type])
        $grid.SuspendLayout()
        foreach ($d in $FieldDefs) {
            $vis = $want -contains $d.Key
            foreach ($c in $S.Rows[$d.Key]) { $c.Visible = $vis }
        }
        $grid.ResumeLayout()
    }

    function Set-Status([string]$Text, [string]$Tone = 'dim') {
        $status.Text = $Text
        $status.ForeColor = $(switch ($Tone) { 'good' { $Ui.Good } 'bad' { $Ui.Bad } default { $Ui.Dim } })
    }

    function Update-DialerItems([string]$Current) {
        $dialerBox.Items.Clear()
        [void]$dialerBox.Items.Add($DialerNone)
        $groups = @()
        try { $groups = @(Get-ProxyGroupNamesFromText (Get-ConfigText)) } catch { }
        foreach ($g in $groups) { if ($g -ne '默认出口') { [void]$dialerBox.Items.Add($g) } }
        foreach ($n in $S.Nodes) {
            $nm = Get-CustomNodeString $n 'name'
            $cur = $(if ($S.Editing -ge 0) { Get-CustomNodeString $S.Nodes[$S.Editing] 'name' } else { '' })
            if ($nm -and $nm -cne $cur -and -not (Get-CustomNodeString $n 'dialer')) { [void]$dialerBox.Items.Add($nm) }
        }
        if ($Current) { $dialerBox.Text = $Current } else { $dialerBox.SelectedIndex = 0 }
    }

    function Show-NodeInForm([int]$Index) {
        $S.Editing = $Index
        $n = $(if ($Index -ge 0) { $S.Nodes[$Index] } else { $null })
        foreach ($k in @($S.Fields.Keys)) {
            $c = $S.Fields[$k]
            if ($k -eq 'type' -or $k -eq 'dialer') { continue }
            $v = $(if ($n) { Get-CustomNodeField $n $k } else { $null })
            if ($c -is [System.Windows.Forms.CheckBox]) { $c.Checked = Get-CustomNodeBool $n $k }
            elseif ($c -is [System.Windows.Forms.ComboBox] -and $c.DropDownStyle -eq 'DropDownList') {
                $c.SelectedIndex = -1
                if ($v) { $c.SelectedItem = [string]$v }
                if ($c.SelectedIndex -lt 0 -and $c.Items.Count -gt 0) { $c.SelectedIndex = 0 }
            } else { $c.Text = $(if ($null -ne $v) { [string]$v } else { '' }) }
        }
        $type = $(if ($n) { Get-CustomNodeString $n 'type' } else { 'ss' })
        $typeBox.SelectedIndex = [Math]::Max(0, [Array]::IndexOf(@($CustomNodeTypes.Keys), $type))
        Update-DialerItems $(if ($n) { Get-CustomNodeString $n 'dialer' } else { '' })
        $formTitle.Text = $(if ($n) { '编辑：' + (Get-CustomNodeString $n 'name') } else { '新建节点' })
        $btnDelete.Enabled = $Index -ge 0
        $btnTest.Enabled = $Index -ge 0
        $btnUse.Enabled = $Index -ge 0
        Update-FieldVisibility
    }

    function Read-NodeFromForm {
        $o = [ordered]@{ 'type' = (Get-TypeKeyFromBox) }
        foreach ($k in @($S.Fields.Keys)) {
            if ($k -eq 'type') { continue }
            $c = $S.Fields[$k]
            if ($c -is [System.Windows.Forms.CheckBox]) { $o[$k] = $c.Checked }
            else { $o[$k] = $c.Text.Trim() }
        }
        if ($o['dialer'] -eq $DialerNone) { $o['dialer'] = '' }
        return (ConvertTo-CleanCustomNode ([pscustomobject]$o))
    }

    function Update-NodeList {
        $listView.BeginUpdate()
        $listView.Items.Clear()
        foreach ($n in $S.Nodes) {
            $nm = Get-CustomNodeString $n 'name'
            $srv = Get-CustomNodeString $n 'server'
            if ($srv.Contains(':')) { $srv = "[$srv]" }
            $it = New-Object System.Windows.Forms.ListViewItem($nm)
            [void]$it.SubItems.Add((Get-CustomNodeString $n 'type'))
            [void]$it.SubItems.Add($srv + ':' + (Get-CustomNodeString $n 'port'))
            $d = $(if ($S.Delays.ContainsKey($nm)) { Get-DelayText $S.Delays[$nm] } else { '' })
            [void]$it.SubItems.Add($d)
            if ($S.Delays.ContainsKey($nm) -and $S.Delays[$nm] -eq 0) { $it.ForeColor = $Ui.Bad }
            $dl = Get-CustomNodeString $n 'dialer'
            if ($dl) { $it.ToolTipText = "先经过「$dl」再从这台出去" }
            [void]$listView.Items.Add($it)
        }
        $listView.EndUpdate()
        $listView.ShowItemToolTips = $true
        if ($S.Nodes.Count -eq 0) { Set-Status '还没有自建节点。右边填好后点「保存并生效」。' }
    }

    function Invoke-SaveAll([System.Collections.Generic.List[object]]$Nodes, [string]$Focus) {
        $S.Busy = $true
        $form.UseWaitCursor = $true
        $btnSave.Enabled = $false
        Set-Status '正在保存、校验并让内核加载…'
        [System.Windows.Forms.Application]::DoEvents()
        try { $r = Invoke-CustomNodesApply $Nodes.ToArray() }
        catch { $r = [pscustomobject]@{ Ok = $false; Lines = @(Protect-LogLine $_.Exception.Message); Delays = @{}; Reloaded = $false } }
        finally {
            $S.Busy = $false
            $form.UseWaitCursor = $false
            $btnSave.Enabled = $true
        }
        if (-not $r.Ok) {
            Set-Status ('没有保存：' + (@($r.Lines) -join "`n")) 'bad'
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
            if ($ms -gt 0) { $msg += "`n「$Focus」延迟 $ms ms，可以用了。想让它当出口，点左边「设为当前出口」。" }
            elseif ($ms -eq 0) {
                $msg += "`n不过「$Focus」现在连不上：检查地址、端口、密码，以及服务器防火墙有没有放行。"
                $tone = 'bad'
            }
        }
        Set-Status $msg $tone
        return $true
    }

    $typeBox.Add_SelectedIndexChanged({ Update-FieldVisibility })
    $showSecrets.Add_CheckedChanged({
        foreach ($c in $S.Fields.Values) { if ($c -is [System.Windows.Forms.TextBox] -and $c.Tag -eq 'secret') { $c.UseSystemPasswordChar = -not $showSecrets.Checked } }
    })
    $listView.Add_SelectedIndexChanged({
        if ($listView.SelectedIndices.Count -gt 0) { Show-NodeInForm $listView.SelectedIndices[0] }
    })
    $btnNew.Add_Click({ $listView.SelectedIndices.Clear(); Show-NodeInForm -1; $S.Fields['name'].Focus() })

    $btnSave.Add_Click({
        if ($S.Busy) { return }
        $node = Read-NodeFromForm
        $others = @()
        for ($i = 0; $i -lt $S.Nodes.Count; $i++) { if ($i -ne $S.Editing) { $others += (Get-CustomNodeString $S.Nodes[$i] 'name') } }
        $errs = @(Test-CustomNode $node $others)
        if ($errs.Count -gt 0) { Set-Status ('还差一点：' + ($errs -join '；')) 'bad'; return }
        $next = New-Object System.Collections.Generic.List[object]
        foreach ($n in $S.Nodes) { $next.Add($n) }
        if ($S.Editing -ge 0) { $next[$S.Editing] = $node } else { $next.Add($node) }
        $name = Get-CustomNodeString $node 'name'
        if (Invoke-SaveAll $next $name) {
            for ($i = 0; $i -lt $S.Nodes.Count; $i++) {
                if ((Get-CustomNodeString $S.Nodes[$i] 'name') -ceq $name) { $listView.Items[$i].Selected = $true; Show-NodeInForm $i; break }
            }
        }
    })

    $btnDelete.Add_Click({
        if ($S.Busy -or $S.Editing -lt 0) { return }
        $name = Get-CustomNodeString $S.Nodes[$S.Editing] 'name'
        $ans = [System.Windows.Forms.MessageBox]::Show("删掉「$name」？正在用它的分组会换回别的节点。", '删除自建节点', 'OKCancel', 'Question')
        if ($ans -ne 'OK') { return }
        $next = New-Object System.Collections.Generic.List[object]
        for ($i = 0; $i -lt $S.Nodes.Count; $i++) { if ($i -ne $S.Editing) { $next.Add($S.Nodes[$i]) } }
        if (Invoke-SaveAll $next '') { Show-NodeInForm -1; Set-Status "已删除「$name」。" 'good' }
    })

    $btnTest.Add_Click({
        if ($S.Busy -or $S.Editing -lt 0) { return }
        $name = Get-CustomNodeString $S.Nodes[$S.Editing] 'name'
        Set-Status "正在测「$name」…"
        [System.Windows.Forms.Application]::DoEvents()
        $ms = Get-CustomNodeDelay $name
        if ($ms -lt 0) { Set-Status '代理没在运行，没法测速。先在托盘里「启动代理」。' 'bad'; return }
        $S.Delays[$name] = $ms
        $idx = $S.Editing
        Update-NodeList
        if ($idx -ge 0 -and $idx -lt $listView.Items.Count) { $listView.Items[$idx].Selected = $true }
        if ($ms -gt 0) { Set-Status "「$name」延迟 $ms ms。" 'good' }
        else { Set-Status "「$name」连不上：检查地址、端口、密码，以及服务器防火墙；用了前置的话，先确认前置能用。" 'bad' }
    })

    # 设为当前出口：「全部节点」选中它，「默认出口」选「全部节点」（规则模式下大部分流量就走它了）
    $btnUse.Add_Click({
        if ($S.Busy -or $S.Editing -lt 0) { return }
        $name = Get-CustomNodeString $S.Nodes[$S.Editing] 'name'
        try {
            Invoke-Api ('/proxies/' + [Uri]::EscapeDataString('全部节点')) -Method 'PUT' -Body (ConvertTo-Json -InputObject @{ name = $name } -Compress) -TimeoutSec 5 | Out-Null
            try { Invoke-Api ('/proxies/' + [Uri]::EscapeDataString('默认出口')) -Method 'PUT' -Body '{"name":"全部节点"}' -TimeoutSec 5 | Out-Null } catch { }
            Set-Status "已切到「$name」：默认出口 → 全部节点 → $name。AI 规则仍走美国组。" 'good'
        } catch {
            Set-Status ('没切成：' + (Get-ApiErrorMessage $_) + '（代理在运行吗？）') 'bad'
        }
    })

    $btnImport.Add_Click({
        $cmd = Join-Path $Root 'import-subscription.cmd'
        try { Start-Process -FilePath $cmd -WorkingDirectory $Root | Out-Null } catch { Set-Status ('打不开导入窗口：' + $_.Exception.Message) 'bad' }
    })
    $btnClose.Add_Click({ $form.Close() })
    $form.Add_FormClosing({ param($sender2, $closing) if ($S.Busy) { $closing.Cancel = $true } })

    Update-NodeList
    if ($S.Nodes.Count -gt 0) { $listView.Items[0].Selected = $true } else { Show-NodeInForm -1 }
    $form.Add_Shown({ $form.Activate() })
    [void]$form.ShowDialog()
    $form.Dispose()
}

Start-RunLog 'custom-node'
Show-CustomNodeWindow
exit 0
