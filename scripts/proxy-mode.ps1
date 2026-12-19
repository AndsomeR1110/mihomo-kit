# 代理模式：rule（规则分流，日常用这个）/ global（全部走「默认出口」）/ direct（全部直连，内核仍在运行）
# 热切换：内核在运行就调 API 立即生效，不用重启、不需要管理员；同时写回 config.yaml 的 mode:，重启后保持。
# 用法：proxy-mode.cmd -Mode rule|global|direct|get
param(
    [ValidateSet('rule', 'global', 'direct', 'get')]
    [string]$Mode = 'get',
    [switch]$NoPause
)
. "$PSScriptRoot\common.ps1"

if ($Mode -eq 'get') {
    $rt = Get-RuntimeDnsState
    if ($rt -and $rt.Mode) { Write-Output $rt.Mode } else { Write-Output (Get-ProxyModeFromText (Get-ConfigText)) }
    exit 0
}

Start-RunLog "proxy-mode-$Mode"
$exitCode = 1
try {
    if (-not (Test-Path -LiteralPath $ConfigFile -PathType Leaf)) { throw '还没有 config\config.yaml，请先运行 prepare.cmd 或 import-subscription.cmd' }
    $text = [IO.File]::ReadAllText($ConfigFile, [Text.Encoding]::UTF8)
    $before = Get-ProxyModeFromText $text

    $live = $false
    $rt = Get-RuntimeDnsState
    if ($rt) {
        try {
            Invoke-Api '/configs' -Method 'PATCH' -Body ('{"mode":"' + $Mode + '"}') -TimeoutSec 5 | Out-Null
        } catch { Write-Warn2 ("调用内核接口失败：{0}" -f $_.Exception.Message) }
        $after = Get-RuntimeDnsState
        $live = ($after -and $after.Mode -eq $Mode)
        if (-not $live) { throw ("内核没有接受切换，配置文件未改动") }
    }

    # 写回 config.yaml，重启内核或电脑后保持这个模式
    $updated = Set-ProxyModeInText $text $Mode
    if ($updated -cne $text) {
        try { Write-ConfigTextSafely $updated }
        catch { Write-Warn2 ("没能写回 config.yaml（{0}），重启内核后会回到原来的模式" -f $_.Exception.Message) }
    }

    if ($live) { Write-Ok ("已切换为{0}，立即生效" -f $ProxyModeNames[$Mode]) }
    else { Write-Warn2 ("内核没在运行：已写入{0}，下次启动生效" -f $ProxyModeNames[$Mode]) }
    if ($before -ne $Mode) { Write-Info ("原来是{0}" -f $ProxyModeNames[$before]) }
    if ($Mode -eq 'global') { Write-Info '全局模式下所有流量走「默认出口」，AI 域名不再单独走美国组' }
    if ($Mode -eq 'direct') { Write-Info '直连模式下所有流量不走代理；切回规则模式即可恢复分流' }
    $exitCode = 0
}
catch { Write-Fail $_.Exception.Message }
finally { Wait-Close -NoPause:$NoPause }
exit $exitCode
