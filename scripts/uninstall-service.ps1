# 停止并注销 mihomo 服务（文件保留）。彻底不用时再删除整个 D:\mihomo 目录。
param([switch]$NoPause)
. "$PSScriptRoot\common.ps1"
Invoke-SelfElevate -ScriptPath $PSCommandPath -BoundParams $PSBoundParameters
Start-RunLog 'uninstall-service'

$exitCode = 1
try {
    Write-Title '注销服务'
    if (-not (Get-MihomoService)) {
        Write-Ok '服务本来就没有注册'
        $exitCode = 0
    } else {
        Stop-MihomoService
        $uninstalled = $false
        if (Test-Path $WinSWExe) {
            $r = Invoke-Native $WinSWExe @('uninstall')
            $r.Output | ForEach-Object { Write-Info $_ }
            if ($r.ExitCode -eq 0) { $uninstalled = $true }
        } else {
            Write-Warn2 '未找到 bin\mihomo-service.exe，改用 sc.exe delete 注销服务'
        }
        if (-not $uninstalled -and (Get-MihomoService)) {
            $sc = Invoke-Native 'sc.exe' @('delete', $ServiceName)
            $sc.Output | ForEach-Object { Write-Info $_ }
            if ($sc.ExitCode -eq 0) { $uninstalled = $true }
        }
        Start-Sleep -Seconds 2
        if (Get-MihomoService) {
            Write-Warn2 '服务仍显示存在，重启电脑后会消失'
            if ($uninstalled) { $exitCode = 0 }
        } else {
            Write-Ok '服务已注销，现在是直连状态'
            $exitCode = 0
        }
        Write-Info '如需恢复 IPv6：双击 system-tweaks-revert.cmd'
        if (Test-Path -LiteralPath $HelperCli) {
            $h = Invoke-Native $HelperCli @('uninstall')
            if ($h.ExitCode -eq 0) { Write-Ok '本机助手已停止，不再随登录启动' }
        }
    }
}
catch { Write-Fail $_.Exception.Message }
finally { Wait-Close -NoPause:$NoPause }
exit $exitCode
