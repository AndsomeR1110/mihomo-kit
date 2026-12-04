# 在桌面创建「mihomo 面板」快捷方式（.url 免密自动登录 + 套件自带图标）
# 面板密钥从 config.yaml 的 secret 读取；-DestinationDir 供测试用
param([string]$DestinationDir = '', [switch]$NoPause)
. "$PSScriptRoot\common.ps1"
Start-RunLog 'make-panel-shortcut'

$exitCode = 1
try {
    if (-not $DestinationDir) { $DestinationDir = [Environment]::GetFolderPath('Desktop') }
    $secret = Get-ApiSecret
    $base = Get-ApiBase
    $url  = Get-PanelUrl -ApiHost (Get-ApiHost) -ApiPort (Get-ApiPort) -Secret $secret
    $icon = Join-Path $Root 'panel-icon.ico'
    if (-not (Test-Path $icon)) { Write-Warn2 '没找到 panel-icon.ico，快捷方式将没有自定义图标' }
    $lnk   = Join-Path $DestinationDir 'mihomo 面板.url'
    $lines = @(
        '[InternetShortcut]',
        "URL=$url",
        "IconFile=$icon",
        'IconIndex=0'
    )
    # Windows Explorer 按系统 ANSI 代码页解析 .url INI 文件（避免中文路径下 IconFile 乱码）
    [IO.File]::WriteAllLines($lnk, $lines, (Get-AnsiEncoding))
    Write-Ok "已创建 $lnk"
    Write-Info "双击即可免密进入面板（地址 $base/ui ）"
    $exitCode = 0
}
catch { Write-Fail $_.Exception.Message }
finally { Wait-Close -NoPause:$NoPause }
exit $exitCode
