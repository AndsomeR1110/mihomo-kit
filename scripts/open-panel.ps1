# 用默认浏览器打开 mihomo 面板（自动带上密钥，免手动登录）
param([switch]$NoPause)
. "$PSScriptRoot\common.ps1"
Start-RunLog 'open-panel'

$exitCode = 1
try {
    $secret = Get-ApiSecret
    $url = Get-PanelUrl -ApiHost (Get-ApiHost) -ApiPort (Get-ApiPort) -Secret $secret
    Start-Process $url
    Write-Ok '已在默认浏览器打开面板'
    $exitCode = 0
}
catch { Write-Fail $_.Exception.Message }
finally { Wait-Close -NoPause:$NoPause }
exit $exitCode
