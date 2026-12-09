# 把当前配置保存为“已知可用”版本（rollback.cmd 会退回到这里）。不需要管理员权限。
param([switch]$NoPause)
. "$PSScriptRoot\common.ps1"
Invoke-SelfElevate -ScriptPath $PSCommandPath -BoundParams $PSBoundParameters
Start-RunLog 'mark-good'

$exitCode = 1
try {
    Write-Title '保存为已知可用版本'
    $t = Test-MihomoConfig
    if (-not $t.Ok) { throw '当前配置检查未通过，不能标记为可用' }
    $ver = $null
    try { $ver = (Invoke-Api '/version').version } catch { }
    if (-not $ver) { throw '内核没有运行，无法确认当前配置可用' }
    if (-not (Test-SnapshotAvailable $AppliedDir)) { throw '没有可验证的已应用快照；请先成功启动并应用配置' }
    Save-Snapshot $LastGoodDir -MarkGood -Expected $AppliedDir
    Write-Ok "已保存到 $LastGoodDir"
    $exitCode = 0
}
catch { Write-Fail $_.Exception.Message }
finally { Wait-Close -NoPause:$NoPause }
exit $exitCode
