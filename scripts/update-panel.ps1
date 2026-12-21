# 更新面板（zashboard）到上游最新版：下载 → 解压到临时目录 → 确认有 index.html → 整体替换 config\ui。
# 旧版本留在 backup\ui-previous，出问题用 update-panel.cmd -Rollback 换回。不需要管理员，也不用重启内核。
# 可用 -Proxy 'http://127.0.0.1:7897' 走现有代理下载（内核运行中时默认就这么走）。
# 已经是最新版时不重复下载（-Force 强制重下）；每次都会重新套上套件外观（主题、中文界面、页签图标，见 panel-branding.ps1）。
param([string]$Proxy = '', [switch]$Rollback, [switch]$Force, [switch]$NoPause)
. "$PSScriptRoot\common.ps1"
Start-RunLog 'update-panel'

$uiDir   = Join-Path $ConfDir 'ui'
$prevDir = Join-Path $BackupDir 'ui-previous'

# 目录替换：先把旧的挪开，新的挪进来；中途失败把旧的挪回去
function Switch-PanelDir([string]$NewDir) {
    $old = $null
    if (Test-Path -LiteralPath $uiDir) {
        $old = Join-Path $ConfDir ('ui.old-' + [guid]::NewGuid().ToString('N'))
        Move-Item -LiteralPath $uiDir -Destination $old -ErrorAction Stop
    }
    try {
        Move-Item -LiteralPath $NewDir -Destination $uiDir -ErrorAction Stop
    } catch {
        if ($old) { Move-Item -LiteralPath $old -Destination $uiDir -Force -ErrorAction SilentlyContinue }
        throw
    }
    return $old
}

function Get-PanelVersion([string]$Dir) {
    # zashboard 的发布包里没有版本文件：本脚本下载时把版本号记在 .kit-version；没有就从 index.html 里猜，再不行报构建日期
    $idx = Join-Path $Dir 'index.html'
    if (-not (Test-Path -LiteralPath $idx)) { return $null }
    $stamp = Join-Path $Dir '.kit-version'
    if (Test-Path -LiteralPath $stamp) {
        $v = ([IO.File]::ReadAllText($stamp)).Trim()
        if ($v -match '^v\d+\.\d+\.\d+$') { return $v }
    }
    $t = [IO.File]::ReadAllText($idx, [Text.Encoding]::UTF8)
    $m = [regex]::Match($t, '(?i)zashboard[^0-9<]{0,12}v?(\d+\.\d+\.\d+)')
    if ($m.Success) { return 'v' + $m.Groups[1].Value }
    return ('构建于 {0:yyyy-MM-dd}' -f (Get-Item -LiteralPath $idx).LastWriteTime)
}

$exitCode = 1
$zip = $null; $tmp = $null
try {
    if ($Rollback) {
        Write-Title '面板退回上一版'
        if (-not (Test-Path -LiteralPath (Join-Path $prevDir 'index.html'))) { throw '没有可退回的旧版面板（backup\ui-previous 不存在）' }
        $stage = Join-Path $ConfDir ('ui.rollback-' + [guid]::NewGuid().ToString('N'))
        Copy-Item -LiteralPath $prevDir -Destination $stage -Recurse -Force
        [void](Set-PanelBranding $stage)
        $old = Switch-PanelDir $stage
        if ($old) { Remove-Item -LiteralPath $old -Recurse -Force -ErrorAction SilentlyContinue }
        Write-Ok '已退回上一版面板，刷新浏览器即可'
        $exitCode = 0
        throw 'CANCEL-STOP'
    }

    Write-Title '更新面板（zashboard）'
    $cur = Get-PanelVersion $uiDir
    if ($cur) { Write-Info "当前：$cur" } else { Write-Info '当前：没有面板' }

    if (-not $Proxy) {
        $svc = Get-MihomoService
        if ($svc -and $svc.Status -eq 'Running') { $Proxy = 'http://127.0.0.1:' + (Get-MixedPort) }
    }
    $latest = Get-ZashboardLatestTag $Proxy
    if ($latest) { Write-Info "上游最新：$latest" }
    if ($latest -and $cur -eq $latest -and -not $Force) {
        if (Set-PanelBranding $uiDir) { Write-Ok '已经是最新版；套件外观已重新套上' } else { Write-Ok '已经是最新版' }
        Write-Info '想强制重新下载：update-panel.cmd -Force'
        $exitCode = 0
        throw 'CANCEL-STOP'
    }
    $guid = [guid]::NewGuid().ToString('N')
    $zip = Join-Path $env:TEMP "zashboard-$guid.zip"
    $tmp = Join-Path $env:TEMP "zashboard-$guid"
    Write-Info '下载最新版…'
    $okDl = Get-RemoteFile -Url $ZashboardUrl -OutFile $zip -Proxy $Proxy -MaxTimeSec 180
    if (-not $okDl -and $Proxy) { $okDl = Get-RemoteFile -Url $ZashboardUrl -OutFile $zip -MaxTimeSec 180 }
    if (-not $okDl) { throw '下载失败（GitHub 与镜像都不通），面板没有改动。稍后再试' }
    Expand-Archive -Path $zip -DestinationPath $tmp -Force
    $dist = Find-PanelDistDir $tmp
    if (-not $dist) { throw '下载的压缩包里没有 index.html，已放弃，面板没有改动' }
    $new = Get-PanelVersion $dist

    # 先放到 config 目录旁边（同一个盘，Move 才是原子的），再替换
    $stage = Join-Path $ConfDir ('ui.new-' + $guid)
    Copy-Item -LiteralPath $dist -Destination $stage -Recurse -Force
    if ($latest) { [IO.File]::WriteAllText((Join-Path $stage '.kit-version'), $latest) ; $new = $latest }
    try { if (Set-PanelBranding $stage) { Write-Ok '已套上套件外观（主题、中文界面、页签图标；面板设置里随时可换）' } }
    catch { Write-Warn2 ('套件外观没套上，不影响使用：' + $_.Exception.Message) }
    $old = Switch-PanelDir $stage
    if ($old) {
        if (Test-Path -LiteralPath $prevDir) { Remove-Item -LiteralPath $prevDir -Recurse -Force -ErrorAction SilentlyContinue }
        New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
        Move-Item -LiteralPath $old -Destination $prevDir -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Recurse -Force -ErrorAction SilentlyContinue }
    }
    if ($new) { Write-Ok "面板已更新：$new" } else { Write-Ok '面板已更新' }
    Write-Info '刷新浏览器里的面板即可，不用重启内核；想换回旧版：update-panel.cmd -Rollback'
    $exitCode = 0
}
catch {
    if ($_.Exception.Message -ne 'CANCEL-STOP') { Write-Fail (Protect-LogLine $_.Exception.Message) }
}
finally {
    if ($zip) { Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue }
    if ($tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    Wait-Close -NoPause:$NoPause
}
exit $exitCode
