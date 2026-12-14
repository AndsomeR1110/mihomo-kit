# 导出配置摘要：只含端口、开关这类白名单项，不含订阅、节点和密钥，可以放心发给别人排查问题。不需要管理员权限。
param([switch]$NoPause)
. "$PSScriptRoot\common.ps1"

$exitCode = 1
try {
    Write-Title '配置摘要（可以整段复制发给别人）'
    Write-Host ''
    foreach ($line in (Get-ShareableConfig (Get-ConfigText))) { Write-Host $line }
    $exitCode = 0
}
catch { Write-Fail $_.Exception.Message }
finally { Wait-Close -NoPause:$NoPause }
exit $exitCode
