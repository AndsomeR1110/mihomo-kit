# 导入节点：订阅链接、客户端一键导入链接（clash://install-config?url=…）、各种分享链接
# （vless:// vmess:// trojan:// ss:// ssr:// hysteria2:// tuic:// anytls:// socks5:// …）、base64 订阅内容、
# Clash 格式的节点配置，粘贴进来都能导入，可以多条混在一起。
# 用法：
#   双击 import-subscription.cmd             → 弹出窗口粘贴（剪贴板里有链接会自动带上）
#   import-subscription.cmd -Url <链接>       → 直接导入一条订阅（面板下载的「一键导入订阅.cmd」即此形态）
#   import-subscription.cmd -Text "<内容>"    → 直接导入任意内容；-File <文本文件> 从文件读
#   import-subscription.cmd -List             → 看看现在导入了哪些
#   import-subscription.cmd -Refresh          → 手动改过 config\private\links.txt / subscriptions.txt 后重新生成
#   import-subscription.cmd -Clear            → 删掉所有导入的链接、额外订阅和 Clash 节点配置（主订阅和 nodes.yaml 不动）
# 只有一条订阅链接时和以前一样：切换为在线订阅（已有订阅时会问替换还是追加；-Append 直接追加，-Replace 直接替换）。
# 改动前整套备份到 backup\history\import\，校验不过自动退回。
param(
    [string]$Url = '',
    [string]$Text = '',
    [string]$File = '',
    [switch]$FromPanel,
    [switch]$Append,
    [switch]$Replace,
    [switch]$List,
    [switch]$Refresh,
    [switch]$Clear,
    [switch]$Yes,
    [switch]$NoRestart,
    [switch]$NoPause
)

# 定位校验：本脚本必须经由套件的 scripts\ 目录运行（面板下载的导入文件会转到这里）
$kitRoot = Split-Path -Parent $PSScriptRoot
if (-not (Test-Path (Join-Path $kitRoot 'panel.cmd'))) {
    Write-Host ''
    Write-Host '[!] 目录结构不对：这不是 mihomo 套件的 scripts 目录。' -ForegroundColor Red
    Write-Host '    正确做法：如果你拿到的是「一键导入订阅.cmd」文件，把它移到套件目录' -ForegroundColor Yellow
    Write-Host '    （能看到 panel.cmd、config 文件夹的那一层），再双击它。' -ForegroundColor Yellow
    exit 1
}

. "$PSScriptRoot\common.ps1"
Start-RunLog 'import-subscription'

# 粘贴窗口：新外观的窗口编译不出来（系统策略拦了、文件缺了…）就用系统默认样式的，不挡导入。取消返回 $null。
function Show-ImportDialog {
    try { . "$PSScriptRoot\kit-ui.ps1"; Initialize-KitUi } catch {
        Write-Info ('新外观的窗口打不开，改用简单窗口（' + (Protect-LogLine $_.Exception.Message) + '）')
        return (Show-PlainImportDialog)
    }
    $win = New-ImportWindow
    try {
        if ($win.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return $null }
        return $win.Content
    } finally { $win.Dispose() }
}

function New-ImportWindow {
    $win = New-Object MihomoKit.ImportWindow((Join-Path $kitRoot 'panel-icon.ico'))
    $win.OnInspect = { param($t) return [string[]](Get-ImportInspection $t) }
    try {
        $clip = [System.Windows.Forms.Clipboard]::GetText()
        if ($clip -and $clip.Length -lt 200000 -and $clip -match '://|^proxies\s*:') { $win.Content = $clip }
    } catch { }
    return $win
}

# 粘贴时当场告诉人认出了什么：返回 数量, 说明。只看内容，不联网、不写文件
function Get-ImportInspection([string]$Text) {
    if ($Text.Length -gt 200000) { return @('', '内容很长，点「导入」后再识别') }
    $p = ConvertFrom-ImportText $Text
    $nodes = 0
    if ($p.Yaml.Count -gt 0) { $nodes = @(Get-ImportNodeNames ([pscustomobject]@{ Links = @(); Yaml = $p.Yaml })).Count }
    $total = $p.Subscriptions.Count + $p.Links.Count + $nodes
    $parts = @()
    if ($p.Subscriptions.Count -gt 0) { $parts += ('{0} 个订阅' -f $p.Subscriptions.Count) }
    if ($p.Links.Count -gt 0) {
        $byType = $p.Links | Group-Object { Get-UrlScheme $_ } | ForEach-Object { '{0} × {1}' -f $_.Name, $_.Count }
        $parts += ('{0} 条分享链接（{1}）' -f $p.Links.Count, ($byType -join '，'))
    }
    if ($nodes -gt 0) { $parts += ('Clash 配置里的 {0} 个节点' -f $nodes) }
    $msg = $(if ($parts.Count -gt 0) { '认出 ' + ($parts -join '、') } else { '还没认出可以导入的内容' })
    $skip = $p.Unsupported.Count + $p.Unknown.Count
    if ($skip -gt 0) { $msg += ('。另有 {0} 行认不出或不支持，会跳过' -f $skip) }
    return @([string]$total, $msg)
}

function Show-PlainImportDialog {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()
    $form = New-Object System.Windows.Forms.Form
    $form.Text = '导入订阅 / 节点'
    $form.StartPosition = 'CenterScreen'
    $form.Size = New-Object System.Drawing.Size(640, 440)
    $form.MinimumSize = New-Object System.Drawing.Size(480, 320)
    $form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
    $form.TopMost = $true

    $label = New-Object System.Windows.Forms.Label
    $label.Dock = 'Top'
    $label.Height = 58
    $label.Padding = New-Object System.Windows.Forms.Padding(10, 10, 10, 0)
    $label.Text = "粘贴订阅链接或节点，可以多条混在一起，一行一条：`n" +
                  "https:// 订阅、clash://install-config?url=…、vless:// vmess:// trojan:// ss:// hysteria2:// tuic:// 等分享链接、base64 订阅内容、Clash 节点配置"

    $box = New-Object System.Windows.Forms.TextBox
    $box.Multiline = $true
    $box.ScrollBars = 'Both'
    $box.WordWrap = $false
    $box.AcceptsReturn = $true
    $box.Dock = 'Fill'
    $box.Font = New-Object System.Drawing.Font('Consolas', 9)

    $panel = New-Object System.Windows.Forms.FlowLayoutPanel
    $panel.Dock = 'Bottom'
    $panel.Height = 44
    $panel.FlowDirection = 'RightToLeft'
    $panel.Padding = New-Object System.Windows.Forms.Padding(8, 6, 8, 6)
    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = '导入'; $ok.Width = 96; $ok.DialogResult = 'OK'
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = '取消'; $cancel.Width = 96; $cancel.DialogResult = 'Cancel'
    $paste = New-Object System.Windows.Forms.Button
    $paste.Text = '从剪贴板粘贴'; $paste.Width = 120
    $paste.Add_Click({ try { $t = [System.Windows.Forms.Clipboard]::GetText(); if ($t) { $box.Text = $t } } catch { } })
    $panel.Controls.AddRange(@($ok, $cancel, $paste))

    $wrap = New-Object System.Windows.Forms.Panel
    $wrap.Dock = 'Fill'
    $wrap.Padding = New-Object System.Windows.Forms.Padding(10, 4, 10, 0)
    $wrap.Controls.Add($box)

    $form.Controls.Add($wrap)
    $form.Controls.Add($panel)
    $form.Controls.Add($label)
    $form.AcceptButton = $null      # 回车用来换行
    $form.CancelButton = $cancel

    try {
        $clip = [System.Windows.Forms.Clipboard]::GetText()
        if ($clip -and $clip.Length -lt 200000 -and $clip -match '://|^proxies\s*:') { $box.Text = $clip }
    } catch { }
    $form.Add_Shown({ $box.Focus(); $box.SelectAll() })
    $result = $form.ShowDialog()
    $value = $box.Text
    $form.Dispose()
    if ($result -ne [System.Windows.Forms.DialogResult]::OK) { return $null }
    return $value
}

# 导入会动到的所有私有文件（相对 config 目录），包括可能新建的
function Get-ImportTrackedFiles {
    $rel = @('config.yaml', 'private\subscription.txt', 'private\nodes.yaml', 'private\infra-direct.yaml',
             'private\links.txt', 'private\subscriptions.txt', 'private\subscription-meta.json')
    foreach ($f in (Get-ImportedYamlFiles)) { $rel += ('private\' + $f.Name) }
    return $rel
}

function Backup-ImportState([string]$Dir) {
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
    $state = @{}
    foreach ($rel in (Get-ImportTrackedFiles)) {
        $src = Join-Path $ConfDir $rel
        if (Test-Path -LiteralPath $src -PathType Leaf) {
            $dst = Join-Path $Dir $rel
            New-Item -ItemType Directory -Path (Split-Path -Parent $dst) -Force | Out-Null
            Copy-Item -LiteralPath $src -Destination $dst -Force
            $state[$rel] = $true
        } else {
            $state[$rel] = $false
        }
    }
    return $state
}

function Restore-ImportState([string]$Dir, [hashtable]$State) {
    foreach ($f in (Get-ImportedYamlFiles)) {
        $rel = 'private\' + $f.Name
        if (-not $State.ContainsKey($rel)) { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
    }
    foreach ($rel in $State.Keys) {
        $dst = Join-Path $ConfDir $rel
        if ($State[$rel]) { Copy-Item -LiteralPath (Join-Path $Dir $rel) -Destination $dst -Force }
        elseif (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Force -ErrorAction SilentlyContinue }
    }
}

function Test-NodesFileFilled {
    $p = Join-Path $PrivDir 'nodes.yaml'
    if (-not (Test-Path -LiteralPath $p)) { return $false }
    $t = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8)
    return (@(Find-PlaceholdersInText $t).Count -eq 0 -and @(Get-SubscriptionNodeNamesFromText $t).Count -gt 0)
}

$exitCode = 1
try {
    Write-Title '导入订阅 / 节点'

    if ($List) {
        $sum = @(Get-ImportedSummary)
        if (-not (Test-SubscriptionMode) -and (Test-NodesFileFilled)) { $sum = @('自建节点：config\private\nodes.yaml') + $sum }
        if ($sum.Count -eq 0) { Write-Info '还没有导入任何节点' } else { $sum | ForEach-Object { Write-Info $_ } }
        $exitCode = 0
        throw 'CANCEL-STOP'
    }

    if (-not (Test-Path $MihomoExe)) {
        throw '找不到 bin\mihomo.exe，无法校验配置。请先运行 install.cmd 或 prepare.cmd 完成初始化后再导入'
    }
    if (Initialize-RuntimeConfig) { Write-Ok '已从 config\config.template.yaml 生成 config\config.yaml' }

    # ---------- 1. 拿到要导入的内容并识别 ----------
    $action = 'import'
    if ($Clear) { $action = 'clear' } elseif ($Refresh) { $action = 'refresh' }
    $parsed = $null
    $fromUrlArg = $false
    if ($action -eq 'import') {
        $inputText = $null
        if ($Url) { $inputText = $Url; $fromUrlArg = $true }
        elseif ($Text) { $inputText = $Text }
        elseif ($File) {
            if (-not (Test-Path -LiteralPath $File -PathType Leaf)) { throw "找不到文件：$File" }
            $inputText = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $File).Path, [Text.Encoding]::UTF8)
        } else {
            $inputText = Show-ImportDialog
            if ([string]::IsNullOrWhiteSpace($inputText)) { Write-Info '已取消，套件未做任何改动'; $exitCode = 0; throw 'CANCEL-STOP' }
        }
        $parsed = ConvertFrom-ImportText $inputText
        if ($FromPanel) { Write-Ok '已从面板导入文件接收订阅链接' }

        $n = $parsed.Subscriptions.Count + $parsed.Links.Count + $parsed.Yaml.Count
        if ($parsed.Unsupported.Count -gt 0) {
            Write-Warn2 ("{0} 条链接内核不支持直接导入（如 wireguard://），请改为粘贴 Clash 格式的节点配置" -f $parsed.Unsupported.Count)
        }
        if ($parsed.Unknown.Count -gt 0) { Write-Warn2 ("{0} 行认不出来，已跳过" -f $parsed.Unknown.Count) }
        if ($n -eq 0) {
            throw '没有认出可以导入的内容。支持：http(s) 订阅链接、clash://install-config?url=…、vless/vmess/trojan/ss/ssr/hysteria/hysteria2/tuic/anytls/socks5 分享链接、base64 订阅内容、Clash 节点配置'
        }
        foreach ($u in $parsed.Subscriptions) { Write-Info ('订阅：' + (Protect-SecretUrl $u -Strict)) }
        if ($parsed.Links.Count -gt 0) {
            $byType = $parsed.Links | Group-Object { Get-UrlScheme $_ } | ForEach-Object { '{0} × {1}' -f $_.Name, $_.Count }
            Write-Info ('分享链接：{0} 条（{1}）' -f $parsed.Links.Count, ($byType -join '，'))
        }
        if ($parsed.Yaml.Count -gt 0) { Write-Info ('Clash 节点配置：{0} 个节点' -f @(Get-ImportNodeNames ([pscustomobject]@{ Links = @(); Yaml = $parsed.Yaml })).Count) }
    }

    # ---------- 2. 只有一条订阅：主订阅（以前的行为）还是追加 ----------
    $useMain = $false
    if ($action -eq 'import' -and $parsed.Subscriptions.Count -eq 1 -and $parsed.Links.Count -eq 0 -and $parsed.Yaml.Count -eq 0 -and -not $Append) {
        $hasMain = Test-SubscriptionMode
        $hasOwnNodes = (-not $hasMain) -and (Test-NodesFileFilled)
        if ($FromPanel -or $fromUrlArg -or $Replace -or -not ($hasMain -or $hasOwnNodes)) { $useMain = $true }
        elseif ($Yes) { $useMain = $false }
        else {
            $what = if ($hasMain) { '当前订阅' } else { 'nodes.yaml 里的自建节点' }
            $ans = Read-Host "已经有$what。[A] 追加为额外订阅（都保留）  [R] 替换$what  [默认 A]"
            $useMain = ($ans -match '^[rR]')
        }
    }

    # ---------- 3. 备份 → 改写 → 校验，失败整套退回 ----------
    $histDir = Join-Path $HistoryDir ('import\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $state = Backup-ImportState $histDir
    Write-Ok ('已备份当前配置 → backup\history\import\' + (Split-Path -Leaf $histDir))

    try {
        if ($useMain) {
            New-Item -ItemType Directory -Path $PrivDir -Force | Out-Null
            [IO.File]::WriteAllText($SubscriptionFile, $parsed.Subscriptions[0], (New-Object Text.UTF8Encoding($false)))
            Write-Ok '已写入 config\private\subscription.txt'
            $r = Enable-SubscriptionProvider -ForceCheckFilters
            if ($r -eq 'already') { Write-Ok 'config.yaml 已指向此订阅' } else { Write-Ok 'config.yaml 已切换为在线订阅' }
        } elseif ($action -eq 'import') {
            $mainUrl = if (Test-SubscriptionMode) { Get-SubscriptionUrl } else { '' }
            $added = Add-ImportedSources $parsed $mainUrl
            Write-Ok ('新增：分享链接 {0} 条，订阅 {1} 个，Clash 节点配置 {2} 份（重复的自动跳过）' -f $added.Links, $added.Subscriptions, $added.Yaml)
        } elseif ($action -eq 'clear') {
            Clear-ImportedSources
            Write-Ok '已删除导入的链接、额外订阅和 Clash 节点配置'
        }

        if (-not $FromPanel) {
            foreach ($rel in (Reset-UnfilledPrivateFiles $histDir)) { Write-Ok "config\$rel 还是未填写的示例，已换成空文件（原文件在备份里）" }
        }

        Write-Info '读取各来源的节点名，用于自动归类香港 / 美国节点…'
        $names = @(Get-AllNodeNames)
        $sync = Sync-ImportedConfigText (Get-ConfigText) $names
        Write-ConfigTextSafely $sync.Text
        foreach ($c in $sync.LayoutChanges) { Write-Ok "分组升级：$c" }
        foreach ($c in $sync.LayoutSkipped) { Write-Warn2 "分组升级跳过：$c" }
        if ($sync.FilterRemoved.Count -gt 0) { Write-Warn2 ('没有这些地区的节点，已取消分组过滤（组里是全部节点）：' + ($sync.FilterRemoved -join '、')) }
        if ($sync.FilterRestored.Count -gt 0) { Write-Ok ('已按节点名自动归类：' + ($sync.FilterRestored -join '、')) }
        $entries = @(Get-ImportedProviderEntries)
        Write-Ok ("导入源：{0} 个" -f $entries.Count)

        $t = Test-MihomoConfig
        if (-not $t.Ok) {
            $t.Lines | Select-Object -Last 8 | ForEach-Object { Write-Info (Protect-LogLine $_) }
            throw '配置校验未通过：链接可能拉不到节点或内容有误'
        }
        Write-Ok '配置校验通过'
        [void](Protect-PrivateRuntime)
    }
    catch {
        try {
            Restore-ImportState $histDir $state
            Write-Warn2 '已自动退回到导入前的状态，原配置未受影响'
        } catch {
            Write-Warn2 ('自动退回失败，请手动从 backup\history\import\{0} 还原：{1}' -f (Split-Path -Leaf $histDir), (Protect-LogLine $_.Exception.Message))
        }
        throw
    }

    # ---------- 4. 生效 ----------
    # 内核在跑（服务或手动启动的都算）就先热加载：不重启、不弹管理员窗口，已选的节点也保留；内核不收再走重启
    $restartFailed = $false
    $reloaded = $false
    if (-not $NoRestart) {
        try {
            if ((Invoke-ConfigReload) -eq 'reloaded') {
                $reloaded = $true
                Save-Snapshot $AppliedDir
                Write-Ok '内核已热加载新配置（没有重启，不需要管理员），已更新最近应用快照'
                Show-ImportedLoadResult
            }
        } catch {
            Write-Warn2 ((Protect-LogLine $_.Exception.Message) + '，改为重启内核')
        }
    }
    $svc = $null
    if (-not $reloaded) { $svc = Get-MihomoService }
    if ($reloaded) { }
    elseif ($svc -and $svc.Status -eq 'Running') {
        if ($NoRestart) {
            Write-Warn2 '-NoRestart：本次不重启，稍后双击 restart.cmd 生效'
        }
        else {
            $go = $true
            if (-not $Yes) { $go = -not ((Read-Host '现在重启内核加载新节点？[Y/n]') -match '^[nN]') }
            if ($go) {
                $restartScript = Join-Path $PSScriptRoot 'restart.ps1'
                if (Test-IsAdmin) {
                    $global:LASTEXITCODE = 0
                    & $restartScript -NoPause
                    $restartExit = $LASTEXITCODE
                } else {
                    Write-Info '正在请求管理员权限重启服务（弹窗请点「是」）…'
                    $restartArgStr = (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Format-WindowsArgument $restartScript), '-NoPause') -join ' ')
                    $restartExit = 1
                    try {
                        $proc = Start-Process -FilePath 'powershell.exe' -Verb RunAs -WindowStyle Hidden `
                            -ArgumentList $restartArgStr -Wait -PassThru
                        if ($proc) { $restartExit = $proc.ExitCode }
                    } catch {
                        Write-Warn2 '已取消管理员授权，服务暂未重启；稍后双击 restart.cmd 即可生效'
                        $restartExit = -1
                    }
                }
                if ($restartExit -eq 0) {
                    $ver = Wait-Api 25
                    if ($ver) {
                        Save-Snapshot $AppliedDir
                        Write-Ok "服务已重启（内核 $ver），已更新最近应用快照"
                        Show-ImportedLoadResult
                    } else {
                        Write-Warn2 '重启完成但内核 API 暂未响应，几秒后请双击 status.cmd 确认'
                        $restartFailed = $true
                    }
                } elseif ($restartExit -gt 0) {
                    Write-Warn2 "服务重启返回异常（退出码 $restartExit），请双击 status.cmd 或 logs.cmd 排查"
                    $restartFailed = $true
                }
            }
            else {
                Write-Info '好的，稍后双击 restart.cmd（会弹管理员窗口）即可生效'
            }
        }
    }
    else {
        Write-Info '服务当前未运行：下次启动（start.cmd 或开机自启）时自动使用新节点'
    }

    Write-Host ''
    if (-not $restartFailed) {
        Write-Ok '导入完成。托盘右键「节点」或面板里就能切换：香港组 / 美国组 / 全部节点 / 自动选择'
        $exitCode = 0
    } else {
        Write-Warn2 '节点已写入并校验通过，但重启阶段出现异常；请运行 status.cmd / restart.cmd 确认'
    }
    Write-Info ('想撤销：rollback.cmd，或从 backup\history\import\{0} 手动还原' -f (Split-Path -Leaf $histDir))
}
catch {
    if ($_.Exception.Message -ne 'CANCEL-STOP') {
        Write-Fail (Protect-LogLine $_.Exception.Message)
        $where = @(($_.ScriptStackTrace -split "`r?`n") | Select-Object -First 3)
        if ($where.Count -gt 0) { Write-Info ('位置：' + ($where -join ' <- ')) }
    }
}
finally { Wait-Close -NoPause:$NoPause }
exit $exitCode
