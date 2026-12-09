# 重启 mihomo 服务（不改配置）。适合网络异常时“重开一下”。
param([switch]$NoPause)
. "$PSScriptRoot\common.ps1"
Invoke-SelfElevate -ScriptPath $PSCommandPath -BoundParams $PSBoundParameters
Start-RunLog 'restart'

$exitCode = 1
try { $exitCode = Invoke-KitStart -Restart }
catch { Write-Fail $_.Exception.Message }
finally { Wait-Close -NoPause:$NoPause }
exit $exitCode
