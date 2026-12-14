# 应用修改后的配置：检查 → 留快照 → 重启 → 健康检查；内核起不来就自动退回上一次成功的配置。
param([switch]$NoPause)
. "$PSScriptRoot\common.ps1"
Invoke-SelfElevate -ScriptPath $PSCommandPath -BoundParams $PSBoundParameters
Start-RunLog 'apply-config'

$exitCode = 1
try {
    if (-not (Get-MihomoService)) { throw '服务未注册，请先运行 install-service.cmd' }

    Write-Title '1/4 检查新配置'
    $t = Test-MihomoConfig
    if (-not $t.Ok) {
        $t.Lines | Select-Object -Last 8 | ForEach-Object { Write-Info (Protect-LogLine $_) }
        throw '新配置检查未通过，未做任何改动，服务继续使用原配置'
    }
    Write-Ok '检查通过'

    Write-Title '2/4 留快照'
    $snap = Join-Path $HistoryDir (Get-Date -Format 'yyyyMMdd-HHmmss')
    Save-Snapshot $snap
    Write-Ok "新配置已存档：$snap"

    Write-Title '3/4 重启内核'
    $prior = (Get-MihomoService).Status.ToString()
    $canRestore = Test-Path -LiteralPath (Join-Path $AppliedDir 'config.yaml') -PathType Leaf
    # 停/启/等就绪任何一步出错或超时，都自动退回上一次成功应用的配置并恢复原来的服务状态
    try {
        $ver = Invoke-ApplyTransition $prior $canRestore { Stop-MihomoService } { Start-MihomoService } { Wait-Api 30 } `
            { Write-Warn2 '正在自动退回上一次成功应用的配置……'; Restore-Snapshot $AppliedDir } { (Test-MihomoConfig).Ok }
    } catch {
        Write-Fail '新配置没有生效，最近日志：'
        Show-RecentLog 20
        throw
    }

    Write-Title '4/4 健康检查'
    Write-Ok "内核已就绪：$ver"
    Save-Snapshot $AppliedDir
    [void](Protect-PrivateRuntime)
    if (Test-Egress) { Write-Ok '默认出口连通' }
    else { Write-Warn2 '默认出口不通。若是新配置导致的，运行 rollback.cmd 退回“已知可用”版本' }
    $u = Get-Trace $ProbeAI
    if ($u.Loc -eq 'US') { Write-Ok 'AI 出口为美国' }
    else { Write-Warn2 ("AI 出口检查：ip={0} loc={1}" -f $u.Ip, $u.Loc) }
    Write-Info '新配置稳定用几天后，运行 mark-good.cmd 把它保存为“已知可用”版本'
    $exitCode = 0
}
catch { Write-Fail $_.Exception.Message }
finally { Wait-Close -NoPause:$NoPause }
exit $exitCode
