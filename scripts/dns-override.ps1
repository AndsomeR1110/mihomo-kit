# DNS 覆写开关：在 config\dns\off.yaml（出厂默认）和 on.yaml（防 DNS 泄露）之间切换。
#   off = 全部域名用国内公共 DNS 解析，最快；境外域名的查询会被国内 DNS 看到
#   on  = 所有域名一律用境外 DoH 解析，查询经「美国组」隧道发出；同时把 tun.strict-route 设为 true
# 一次切换同时改 dns: 段和 tun.strict-route，再走和 apply-config 一样的流程：
# 校验 → 留快照 → 重启内核 → 起不来就自动退回上一次成功应用的配置。校验没过就恢复切换前的原文，什么都不动。
# 用法：dns-override.cmd -State on|off|toggle|get    （get 只查看，不需要管理员）
#       加 -NoRestart 只改文件、不重启内核（不需要管理员），之后运行 apply-config.cmd 生效
param(
    [ValidateSet('on', 'off', 'toggle', 'get')]
    [string]$State = 'get',
    [switch]$NoRestart,
    [switch]$NoPause
)
. "$PSScriptRoot\common.ps1"

if ($State -eq 'get') {
    try {
        $info = Get-DnsOverrideInfo
        Write-Output $info.State
        exit 0
    } catch {
        Write-Fail $_.Exception.Message
        exit 1
    }
}

if (-not $NoRestart) { Invoke-SelfElevate -ScriptPath $PSCommandPath -BoundParams $PSBoundParameters }
Start-RunLog "dns-override-$State"

function Invoke-DnsOverride {
    if (-not (Test-Path -LiteralPath $ConfigFile -PathType Leaf)) { throw '还没有 config\config.yaml，请先运行 prepare.cmd 或 import-subscription.cmd' }
    $onBlock = Get-DnsSchemeBlock 'on'
    $offBlock = Get-DnsSchemeBlock 'off'
    $original = [IO.File]::ReadAllText($ConfigFile, [Text.Encoding]::UTF8)
    $info = Get-DnsOverrideInfoFromText $original $onBlock $offBlock

    $target = $State
    if ($State -eq 'toggle') {
        # 自定义内容按 strict-route 猜起点：开着严格路由多半是开过防泄露
        $isOn = ($info.State -eq 'on') -or ($info.State -eq 'custom' -and $info.StrictRoute -eq 'true')
        $target = if ($isOn) { 'off' } else { 'on' }
    }
    Write-Title ("DNS 覆写：{0} → {1}" -f $DnsStateNames[$info.State], $DnsStateNames[$target])
    if ($target -eq 'on') {
        Write-Info '开启后校园网门户等只能用内网 DNS 解析的域名会打不开，需要先登录校园网时请先关掉'
        Write-Info '国内网站可能被解析到较远的服务器而变慢；美国组两个节点都不可用时所有域名都会解析失败'
    }

    $scheme = if ($target -eq 'on') { $onBlock } else { $offBlock }
    $updated = Set-DnsOverrideInText $original $scheme ($target -eq 'on')
    $check = Get-DnsOverrideInfoFromText $updated $onBlock $offBlock
    if ($check.State -ne $target) { throw ("改写后核对不通过（得到 {0}），未做任何改动" -f $check.State) }

    if ($updated -ceq $original) {
        Write-Ok ("config.yaml 已经是「{0}」方案" -f $DnsStateNames[$target])
    } else {
        Write-ConfigTextSafely $updated
        Write-Ok ("已写入 config\dns\{0}.yaml 的 dns: 段，tun.strict-route = {1}" -f $target, $check.StrictRoute)

        Write-Title '检查新配置'
        $t = Test-MihomoConfig
        if (-not $t.Ok) {
            $t.Lines | Select-Object -Last 8 | ForEach-Object { Write-Info (Protect-LogLine $_) }
            Write-ConfigTextSafely $original
            throw '新方案没有通过检查，已恢复切换前的 config.yaml，服务继续使用原配置'
        }
        Write-Ok '检查通过'
    }

    if ($NoRestart) {
        Write-Warn2 '按 -NoRestart 只改了文件，没有重启内核；运行 apply-config.cmd 后才生效'
        return
    }
    $svc = Get-MihomoService
    if (-not $svc) {
        Write-Warn2 '服务还没注册：方案已写进 config.yaml，安装服务（install-service.cmd）后自动生效'
        return
    }
    if ($svc.Status.ToString() -ne 'Running') {
        Write-Warn2 ("服务现在是 {0} 状态：方案已写进 config.yaml，下次启动时生效" -f $svc.Status)
        return
    }

    # dns: 段和 strict-route 都只在内核启动时读取，所以要重启；
    # 已经是目标方案但运行时不一致（比如改完文件没重启）时也重新应用一次
    $rt = Get-RuntimeDnsState
    if ($updated -ceq $original -and $rt -and $rt.StrictRoute -eq ($target -eq 'on')) {
        Write-Ok '内核已按这个方案运行，无需重启'
        return
    }

    & (Join-Path $PSScriptRoot 'apply-config.ps1') -NoPause
    $code = $LASTEXITCODE
    if ($code -ne 0) { throw '应用没有成功（见上面 apply-config 的输出）' }

    Write-Title '核对运行状态'
    $rt = Get-RuntimeDnsState
    if (-not $rt) {
        Write-Warn2 '读不到内核运行状态（内核没在运行？），配置已保存，启动后生效'
    } else {
        if ($rt.TunEnabled) { Write-Ok 'TUN 已开启' } else { Write-Warn2 'TUN 没有开启，DNS 覆写只对走代理端口的程序有效' }
        $wantSr = ($target -eq 'on')
        if ($rt.StrictRoute -eq $wantSr) { Write-Ok ("运行中 tun.strict-route = {0}" -f $rt.StrictRoute.ToString().ToLowerInvariant()) }
        else { Write-Fail ("运行中 tun.strict-route = {0}，应为 {1}；可能有别的代理软件占用了面板端口" -f $rt.StrictRoute, $wantSr) }
        if ($target -eq 'on') {
            try {
                $r = Invoke-Api ('/dns/query?name=' + [uri]::EscapeDataString('www.cloudflare.com') + '&type=A') -TimeoutSec 12
                $ans = @($r.Answer | Where-Object { $_.type -eq 1 } | ForEach-Object { $_.data })
                if ($ans.Count -gt 0) { Write-Ok ("经美国组解析 www.cloudflare.com → {0}" -f ($ans -join ', ')) }
                else { Write-Warn2 '解析测试没有拿到结果：美国组节点可能不可用，此时所有域名都会解析失败' }
            } catch { Write-Warn2 ("解析测试失败：{0}。美国组节点可能不可用" -f $_.Exception.Message) }
            Write-Info '浏览器自带的「安全 DNS」(DoH) 走 443 端口，内核拦不住，想彻底不泄露请在浏览器设置里关掉'
        }
    }
}

$exitCode = 1
try {
    Invoke-DnsOverride
    $exitCode = 0
}
catch { Write-Fail $_.Exception.Message }
finally { Wait-Close -NoPause:$NoPause }
exit $exitCode
