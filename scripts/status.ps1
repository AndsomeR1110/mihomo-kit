# 查看状态：服务、内存、当前选择、节点延迟、三条出口实测、最近日志。不需要管理员权限。
param([int]$LogLines = 20, [switch]$NoPause)
. "$PSScriptRoot\common.ps1"
Start-RunLog 'status'

$exitCode = 1
try {
    Write-Title '版本'
    Write-Info ("套件 {0}　（update.cmd 检查升级，doctor.cmd 一键诊断）" -f (Get-KitVersion))

    if (Test-Path -LiteralPath $HelperCli) {
        $h = Invoke-Native $HelperCli @('ping')
        if ($h.ExitCode -eq 0) { Write-Info '助手：在后台运行（双击 kit.cmd 打开首页）' } else { Write-Info '助手：没在运行，不影响上网（双击 kit.cmd 会启动它）' }
    } else { Write-Info '助手：没装（双击 install-helper.cmd 补装，热更新和流量统计靠它）' }

    Write-Title '服务'
    $svc = Get-MihomoService
    if (-not $svc) {
        Write-Warn2 '服务未注册'
    } else {
        $mem = Get-MihomoMemoryMB
        $memText = '-'
        if ($mem) { $memText = "$mem MB" }
        Write-Info ("状态：{0}　启动类型：{1}　内核内存：{2}" -f $svc.Status, $svc.StartType, $memText)
    }

    Write-Title '内核'
    $ver = $null
    try { $ver = (Invoke-Api '/version').version } catch { }
    if ($ver) {
        Write-Ok "运行中 $ver　面板：$(Get-ApiBase)/ui"
        Write-Title '当前选择'
        $def = Get-GroupNow '默认出口'
        $defNode = ''
        if ($def -eq '香港组' -or $def -eq '美国组') { $defNode = ' → ' + (Get-GroupNow $def) }
        Write-Info "默认出口 → $def$defNode"
        Write-Info ("美国组（AI 专用） → {0}" -f (Get-GroupNow '美国组'))

        Write-Title '节点延迟（最近一次自动检测，0 表示不通）'
        try {
            $p = Invoke-Api '/providers/proxies/nodes'
            $proxyList = @()
            if ($null -ne $p -and $null -ne $p.proxies) { $proxyList = @($p.proxies) }
            foreach ($n in $proxyList) {
                $last = $n.history | Select-Object -Last 1
                $delay = 0
                if ($last) { $delay = $last.delay }
                $line = "{0,-12} {1,5} ms" -f $n.name, $delay
                if ($delay -gt 0) { Write-Ok $line } else { Write-Warn2 $line }
            }
        } catch { Write-Warn2 '读取节点状态失败' }

        if (Test-SubscriptionMode) {
            Write-Title '订阅'
            $meta = Read-SubscriptionMeta
            if ($meta -and $meta.Title) { Write-Info ('名称：' + $meta.Title) }
            $prov = $null
            try { $prov = Invoke-Api '/providers/proxies/nodes' } catch { }
            $usage = Get-ProviderUsage 'nodes'
            if ($usage) { Write-Info ('流量：' + (Format-SubscriptionUsage $usage)) }
            else { Write-Info '流量：订阅没有提供用量信息（或内核还没拉到订阅）' }
            if ($prov -and $prov.updatedAt) {
                try { Write-Info ('上次更新：' + ([datetime]$prov.updatedAt).ToString('yyyy-MM-dd HH:mm')) } catch { }
            }
            $iv = if ($meta -and $meta.IntervalSec -gt 0) { $meta.IntervalSec } else { 0 }
            if ($iv -gt 0) { Write-Info ('自动更新：每 {0}（订阅服务端设置）' -f (Format-IntervalText $iv)) }
            if ($meta -and $meta.WebPage) { Write-Info ('成员页：' + (Protect-SecretUrl $meta.WebPage -Strict) + '（托盘「订阅」菜单可直接打开）') }
        }
    } else {
        Write-Warn2 '内核未运行或 API 无响应（现在可能是直连状态）'
    }

    Write-Title 'DNS 覆写 / 代理模式'
    $di = $null
    try {
        $di = Get-DnsOverrideInfo
        $line = 'DNS 覆写（config.yaml）：' + $DnsStateNames[$di.State]
        if ($di.State -in @('custom', 'missing')) { Write-Warn2 ($line + '。运行 dns-override.cmd -State on 或 off 重新对齐') }
        else { Write-Info $line }
    } catch { Write-Warn2 $_.Exception.Message }
    $rt = Get-RuntimeDnsState
    if ($rt) {
        $modeName = $ProxyModeNames[$rt.Mode]
        if (-not $modeName) { $modeName = $rt.Mode }
        Write-Info ("运行中：{0}　tun.strict-route = {1}" -f $modeName, $rt.StrictRoute.ToString().ToLowerInvariant())
        if ($di -and $di.State -in @('on', 'off') -and $rt.StrictRoute -ne ($di.State -eq 'on')) {
            Write-Warn2 '运行中的严格路由和 config.yaml 不一致：改完还没应用？运行 apply-config.cmd'
        }
    } else {
        Write-Info ('代理模式（config.yaml）：' + $ProxyModeNames[(Get-ProxyModeFromText (Get-ConfigText))])
    }

    Write-Title '出口实测（经系统路由，与真实应用一致）'
    $d = Invoke-Probe $ProbeDirect
    if ($d.Code -eq '200') { Write-Info ("国内直连：{0}" -f ($d.Body -replace '\s+', ' ')) }
    else { Write-Warn2 "国内直连：失败（HTTP $($d.Code)）" }
    $h = Get-Trace $ProbeDefault
    if ($h.Ip) { Write-Info ("默认出口：ip={0} loc={1}" -f $h.Ip, $h.Loc) }
    else { Write-Warn2 "默认出口：失败（HTTP $($h.Code)）" }
    $u = Get-Trace $ProbeAI
    if ($u.Loc -eq 'US') { Write-Ok ("AI 出口（claude.ai）：ip={0} loc=US" -f $u.Ip) }
    elseif ($u.Ip) { Write-Fail ("AI 出口（claude.ai）：ip={0} loc={1}，不是美国！" -f $u.Ip, $u.Loc) }
    else { Write-Warn2 "AI 出口（claude.ai）：不通（HTTP $($u.Code)）。美国两个节点可能都不可用——按设计不会回落到香港" }

    Write-Title "最近日志（$LogLines 行）"
    Show-RecentLog $LogLines
    $exitCode = 0
}
catch { Write-Fail $_.Exception.Message }
finally { Wait-Close -NoPause:$NoPause }
exit $exitCode
