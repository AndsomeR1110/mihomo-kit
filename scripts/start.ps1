# 启动 mihomo 服务（并恢复为开机自启）
param([switch]$NoPause)
. "$PSScriptRoot\common.ps1"
Invoke-SelfElevate -ScriptPath $PSCommandPath -BoundParams $PSBoundParameters
Start-RunLog 'start'

$exitCode = 1
try { $exitCode = Invoke-KitStart }
catch { Write-Fail $_.Exception.Message }
finally { Wait-Close -NoPause:$NoPause }
exit $exitCode
