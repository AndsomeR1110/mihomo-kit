# 自建节点（自己的 IP / VPS / 家宽落地）：表单里填的每一台存进 config\private\custom-nodes.json，
# 再生成内核读的 config\private\custom.yaml（导入源 custom，和 links / 订阅一样放进 config.yaml 的导入源标记之间）。
# 可以选「前置」：先连某个分组或节点，再从这台出去（内核的 dialer-proxy），用来接家宽 / 落地 IP。
# 与 macOS 版 macos/scripts/custom-nodes.js 同一套字段和规则（tests/custom-nodes-cases.json 两边都跑）。
# 由 common.ps1 在末尾加载；只放纯文本处理和文件读写，不碰服务。

$CustomProviderName = 'custom'

# 类型 → 表单里显示的名字；顺序就是下拉框的顺序
$CustomNodeTypes = [ordered]@{
    'ss'        = 'Shadowsocks（含 SS-2022）'
    'vless'     = 'VLESS（含 Reality）'
    'trojan'    = 'Trojan'
    'hysteria2' = 'Hysteria2'
    'tuic'      = 'TUIC v5'
    'anytls'    = 'AnyTLS'
    'vmess'     = 'VMess'
    'socks5'    = 'SOCKS5（家宽 / 落地常用）'
    'http'      = 'HTTP 代理'
    'wireguard' = 'WireGuard'
}

# 每种类型在表单上用到哪些字段（其余字段隐藏、保存时丢弃）
$CustomNodeFields = @{
    'ss'        = @('password', 'cipher')
    'vless'     = @('uuid', 'tls', 'sni', 'insecure', 'flow', 'realityKey', 'realityShortId', 'fingerprint', 'network', 'path', 'hostHeader')
    'trojan'    = @('password', 'sni', 'insecure', 'fingerprint', 'network', 'path', 'hostHeader')
    'hysteria2' = @('password', 'sni', 'insecure', 'obfsPassword')
    'tuic'      = @('uuid', 'password', 'sni', 'insecure')
    'anytls'    = @('password', 'sni', 'insecure', 'fingerprint')
    'vmess'     = @('uuid', 'tls', 'sni', 'insecure', 'network', 'path', 'hostHeader')
    'socks5'    = @('username', 'password', 'tls', 'insecure')
    'http'      = @('username', 'password', 'tls', 'sni', 'insecure')
    'wireguard' = @('wgPrivateKey', 'wgPublicKey', 'wgPresharedKey', 'wgIp', 'wgIpv6', 'mtu')
}

$CustomSsCiphers = @('2022-blake3-aes-128-gcm', '2022-blake3-aes-256-gcm', '2022-blake3-chacha20-poly1305',
                     'aes-128-gcm', 'aes-256-gcm', 'chacha20-ietf-poly1305')
# 这些名字是内核或套件分组自己用的，自建节点不能叫这个
$CustomReservedNames = @('DIRECT', 'REJECT', 'REJECT-DROP', 'PASS', 'COMPATIBLE', 'GLOBAL',
                         '默认出口', '香港组', '美国组', '全部节点', '自动选择')

function Get-CustomNodesJsonPath { return (Join-Path $PrivDir 'custom-nodes.json') }
function Get-CustomYamlPath { return (Join-Path $PrivDir 'custom.yaml') }

function Get-CustomNodeField($Node, [string]$Key) {
    if ($null -eq $Node) { return $null }
    if ($Node -is [System.Collections.IDictionary]) { if ($Node.Contains($Key)) { return $Node[$Key] } ; return $null }
    $p = $Node.PSObject.Properties[$Key]
    if ($p) { return $p.Value }
    return $null
}

function Get-CustomNodeString($Node, [string]$Key) {
    $v = Get-CustomNodeField $Node $Key
    if ($null -eq $v) { return '' }
    return ([string]$v).Trim()
}

function Get-CustomNodeBool($Node, [string]$Key, [bool]$Default = $false) {
    $v = Get-CustomNodeField $Node $Key
    if ($null -eq $v -or ($v -is [string] -and $v -eq '')) { return $Default }
    if ($v -is [bool]) { return $v }
    return (([string]$v) -match '^(?i:true|1|yes|on)$')
}

# 地址：域名、IPv4、IPv6（可带方括号）
function Test-CustomServer([string]$Server) {
    $s = $Server.Trim()
    if ($s.StartsWith('[') -and $s.EndsWith(']')) { $s = $s.Substring(1, $s.Length - 2) }
    if ($s.Length -eq 0 -or $s.Length -gt 253) { return $false }
    if ($s -match '^[0-9A-Fa-f:.]+$' -and $s.Contains(':')) { return $true }
    return ($s -match '^[A-Za-z0-9](?:[A-Za-z0-9-]{0,62})(?:\.[A-Za-z0-9-]{1,63})*\.?$')
}

function Get-CustomServerValue([string]$Server) {
    $s = $Server.Trim()
    if ($s.StartsWith('[') -and $s.EndsWith(']')) { $s = $s.Substring(1, $s.Length - 2) }
    return $s
}

# 检查一台节点；返回中文错误列表（空 = 没问题）。$OtherNames = 其余自建节点的名字
function Test-CustomNode($Node, [string[]]$OtherNames = @()) {
    $err = New-Object System.Collections.Generic.List[string]
    $name = Get-CustomNodeString $Node 'name'
    $type = (Get-CustomNodeString $Node 'type').ToLowerInvariant()
    if (-not $name) { $err.Add('名称不能为空') }
    elseif ($name.Length -gt 60) { $err.Add('名称太长（最多 60 个字）') }
    elseif ($name -match '[\x00-\x1F\x7F]') { $err.Add('名称里不能有换行等控制字符') }
    elseif ($CustomReservedNames -contains $name) { $err.Add("「$name」是内置分组 / 策略的名字，换一个") }
    elseif (@($OtherNames) -ccontains $name) { $err.Add("已经有一台叫「$name」了") }
    if (-not $CustomNodeTypes.Contains($type)) { $err.Add('请选择类型'); return @($err) }

    $server = Get-CustomNodeString $Node 'server'
    if (-not $server) { $err.Add('地址不能为空（IP 或域名）') }
    elseif (-not (Test-CustomServer $server)) { $err.Add("地址「$server」不像 IP 或域名") }
    $portText = Get-CustomNodeString $Node 'port'
    $port = 0
    if (-not [int]::TryParse($portText, [ref]$port) -or $port -lt 1 -or $port -gt 65535) { $err.Add('端口要在 1 到 65535 之间') }

    $need = { param($k, $label) if (-not (Get-CustomNodeString $Node $k)) { $err.Add("$label 不能为空") } }
    switch ($type) {
        'ss' {
            & $need 'password' '密码'
            $c = Get-CustomNodeString $Node 'cipher'
            if ($c -and $CustomSsCiphers -notcontains $c) { $err.Add("不认识的加密方式「$c」") }
        }
        'vless' {
            & $need 'uuid' 'UUID'
            if (Get-CustomNodeString $Node 'realityKey') {
                if (-not (Get-CustomNodeString $Node 'sni')) { $err.Add('Reality 需要填 SNI（伪装域名）') }
                if ((Get-CustomNodeString $Node 'realityKey') -notmatch '^[A-Za-z0-9_-]{42,44}=?$') { $err.Add('Reality 公钥格式不对（43 位左右的 base64）') }
                $sid = Get-CustomNodeString $Node 'realityShortId'
                if ($sid -and $sid -notmatch '^[0-9a-fA-F]{1,16}$') { $err.Add('Short ID 只能是 0-9、a-f，最多 16 位') }
            }
        }
        'vmess'     { & $need 'uuid' 'UUID' }
        'trojan'    { & $need 'password' '密码' }
        'hysteria2' { & $need 'password' '密码' }
        'tuic'      { & $need 'uuid' 'UUID'; & $need 'password' '密码' }
        'anytls'    { & $need 'password' '密码' }
        'socks5'    { if ((Get-CustomNodeString $Node 'username') -and -not (Get-CustomNodeString $Node 'password')) { $err.Add('填了用户名就要填密码') } }
        'http'      { if ((Get-CustomNodeString $Node 'username') -and -not (Get-CustomNodeString $Node 'password')) { $err.Add('填了用户名就要填密码') } }
        'wireguard' {
            & $need 'wgPrivateKey' '本机私钥'
            & $need 'wgPublicKey' '对端公钥'
            $ip = Get-CustomNodeString $Node 'wgIp'
            if (-not $ip) { $err.Add('本机地址（如 10.0.0.2）不能为空') }
            elseif ($ip -notmatch '^\d{1,3}(\.\d{1,3}){3}(/\d{1,2})?$') { $err.Add("本机地址「$ip」应是 IPv4，如 10.0.0.2") }
            $mtu = Get-CustomNodeString $Node 'mtu'
            $m = 0
            if ($mtu -and (-not [int]::TryParse($mtu, [ref]$m) -or $m -lt 576 -or $m -gt 9000)) { $err.Add('MTU 要在 576 到 9000 之间') }
        }
    }
    $net = Get-CustomNodeString $Node 'network'
    if ($net -and @('tcp', 'ws', 'grpc') -notcontains $net) { $err.Add("传输方式只支持 tcp / ws / grpc") }
    $dialer = Get-CustomNodeString $Node 'dialer'
    if ($dialer -and $dialer -ceq $name) { $err.Add('前置不能是它自己') }
    return @($err)
}

# 表单字段 → 内核的节点字段（有序，输出稳定）
function ConvertTo-CustomProxy($Node) {
    $type = (Get-CustomNodeString $Node 'type').ToLowerInvariant()
    $o = [ordered]@{}
    $o['name'] = Get-CustomNodeString $Node 'name'
    $o['type'] = $type
    $o['server'] = Get-CustomServerValue (Get-CustomNodeString $Node 'server')
    $o['port'] = [int](Get-CustomNodeString $Node 'port')
    $s = { param($k) Get-CustomNodeString $Node $k }
    $sni = & $s 'sni'
    $insecure = Get-CustomNodeBool $Node 'insecure'
    $fp = & $s 'fingerprint'
    $net = & $s 'network'

    $addTransport = {
        if ($net -and $net -ne 'tcp') {
            $o['network'] = $net
            if ($net -eq 'ws') {
                $ws = [ordered]@{ 'path' = $(if (& $s 'path') { & $s 'path' } else { '/' }) }
                if (& $s 'hostHeader') { $ws['headers'] = [ordered]@{ 'Host' = (& $s 'hostHeader') } }
                $o['ws-opts'] = $ws
            } elseif ($net -eq 'grpc') {
                $o['grpc-opts'] = [ordered]@{ 'grpc-service-name' = (& $s 'path') }
            }
        }
    }

    switch ($type) {
        'ss' {
            $o['cipher'] = $(if (& $s 'cipher') { & $s 'cipher' } else { '2022-blake3-aes-128-gcm' })
            $o['password'] = & $s 'password'
            $o['udp'] = $true
        }
        'vless' {
            $o['uuid'] = & $s 'uuid'
            $reality = [bool](& $s 'realityKey')
            $tls = $reality -or (Get-CustomNodeBool $Node 'tls')
            $o['tls'] = $tls
            if ($tls) {
                if ($sni) { $o['servername'] = $sni }
                if (& $s 'flow') { $o['flow'] = & $s 'flow' }
                $o['client-fingerprint'] = $(if ($fp) { $fp } else { 'chrome' })
                if ($reality) {
                    $ro = [ordered]@{ 'public-key' = (& $s 'realityKey') }
                    if (& $s 'realityShortId') { $ro['short-id'] = & $s 'realityShortId' }
                    $o['reality-opts'] = $ro
                }
                if ($insecure) { $o['skip-cert-verify'] = $true }
            }
            & $addTransport
            $o['udp'] = $true
        }
        'vmess' {
            $o['uuid'] = & $s 'uuid'
            $o['alterId'] = 0
            $o['cipher'] = 'auto'
            $tls = Get-CustomNodeBool $Node 'tls'
            $o['tls'] = $tls
            if ($tls) {
                if ($sni) { $o['servername'] = $sni }
                if ($insecure) { $o['skip-cert-verify'] = $true }
            }
            & $addTransport
            $o['udp'] = $true
        }
        'trojan' {
            $o['password'] = & $s 'password'
            if ($sni) { $o['sni'] = $sni }
            if ($fp) { $o['client-fingerprint'] = $fp }
            if ($insecure) { $o['skip-cert-verify'] = $true }
            & $addTransport
            $o['udp'] = $true
        }
        'hysteria2' {
            $o['password'] = & $s 'password'
            if ($sni) { $o['sni'] = $sni }
            if (& $s 'obfsPassword') { $o['obfs'] = 'salamander'; $o['obfs-password'] = & $s 'obfsPassword' }
            if ($insecure) { $o['skip-cert-verify'] = $true }
        }
        'tuic' {
            $o['uuid'] = & $s 'uuid'
            $o['password'] = & $s 'password'
            if ($sni) { $o['sni'] = $sni }
            $o['alpn'] = @('h3')
            $o['congestion-controller'] = 'bbr'
            if ($insecure) { $o['skip-cert-verify'] = $true }
        }
        'anytls' {
            $o['password'] = & $s 'password'
            if ($sni) { $o['sni'] = $sni }
            $o['client-fingerprint'] = $(if ($fp) { $fp } else { 'chrome' })
            if ($insecure) { $o['skip-cert-verify'] = $true }
            $o['udp'] = $true
        }
        { $_ -eq 'socks5' -or $_ -eq 'http' } {
            if (& $s 'username') { $o['username'] = & $s 'username'; $o['password'] = & $s 'password' }
            elseif (& $s 'password') { $o['password'] = & $s 'password' }
            if (Get-CustomNodeBool $Node 'tls') {
                $o['tls'] = $true
                if ($type -eq 'http' -and $sni) { $o['sni'] = $sni }
                if ($insecure) { $o['skip-cert-verify'] = $true }
            }
            if ($type -eq 'socks5') { $o['udp'] = $true }
        }
        'wireguard' {
            $ip = & $s 'wgIp'
            if ($ip.Contains('/')) { $ip = $ip.Substring(0, $ip.IndexOf('/')) }
            $o['ip'] = $ip
            if (& $s 'wgIpv6') { $o['ipv6'] = & $s 'wgIpv6' }
            $o['private-key'] = & $s 'wgPrivateKey'
            $o['public-key'] = & $s 'wgPublicKey'
            if (& $s 'wgPresharedKey') { $o['pre-shared-key'] = & $s 'wgPresharedKey' }
            if (& $s 'mtu') { $o['mtu'] = [int](& $s 'mtu') }
            $o['udp'] = $true
        }
    }
    $dialer = & $s 'dialer'
    if ($dialer) { $o['dialer-proxy'] = $dialer }
    return $o
}

# 只留这种类型用得到的字段（换类型后残留的旧字段不存）
function ConvertTo-CleanCustomNode($Node) {
    $type = (Get-CustomNodeString $Node 'type').ToLowerInvariant()
    $o = [ordered]@{
        'name'   = (Get-CustomNodeString $Node 'name')
        'type'   = $type
        'server' = (Get-CustomServerValue (Get-CustomNodeString $Node 'server'))
        'port'   = [int](Get-CustomNodeString $Node 'port')
    }
    $fields = $CustomNodeFields[$type]
    if ($fields) {
        foreach ($k in $fields) {
            if (@('tls', 'insecure') -contains $k) {
                if (Get-CustomNodeBool $Node $k) { $o[$k] = $true }
            } else {
                $v = Get-CustomNodeString $Node $k
                if ($v) { $o[$k] = $v }
            }
        }
    }
    $d = Get-CustomNodeString $Node 'dialer'
    if ($d) { $o['dialer'] = $d }
    return $o
}

function Read-CustomNodes {
    $p = Get-CustomNodesJsonPath
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return @() }
    $text = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8).TrimStart([char]0xFEFF)
    if ([string]::IsNullOrWhiteSpace($text)) { return @() }
    try { $j = $text | ConvertFrom-Json } catch { throw 'config\private\custom-nodes.json 不是有效的 JSON（手动改过？可从 backup\history 还原）' }
    $nodes = Get-CustomNodeField $j 'nodes'
    if ($null -eq $nodes) { return @() }
    return @($nodes)
}

# Windows PowerShell 5.1 的 ConvertTo-Json 会把 ' < > & 写成 \u0027 这类转义：合法，但人看着别扭，
# 套件自己读节点名的简易解析也不认。这里换回原字符（前面是转义过的反斜杠 \\ 时不动）
function ConvertTo-CompactJson($Value) {
    $json = ConvertTo-Json -InputObject $Value -Compress -Depth 6
    return [regex]::Replace($json, '(\\+)u00(27|3[cCeE]|26)', {
        param($m)
        $bs = $m.Groups[1].Value
        if ($bs.Length % 2 -eq 0) { return $m.Value }
        return $bs.Substring(1) + [string][char][Convert]::ToInt32($m.Groups[2].Value, 16)
    })
}

# JSON 当 YAML 写：每台一行 `  - {...}`，转义交给 JSON，内核照样认
function ConvertTo-CustomYamlText($Nodes) {
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# 自建节点：由托盘「自建节点」/ custom-node.cmd 根据 custom-nodes.json 生成，不要手改（改了会被覆盖）')
    $lines.Add('proxies:')
    foreach ($n in @($Nodes)) {
        $lines.Add('  - ' + (ConvertTo-CompactJson (ConvertTo-CustomProxy $n)))
    }
    return (($lines.ToArray()) -join "`n") + "`n"
}

# 写 custom-nodes.json + custom.yaml；一台都没有时两个文件都删掉（导入源随之消失）
function Save-CustomNodes($Nodes) {
    $list = @($Nodes | ForEach-Object { ConvertTo-CleanCustomNode $_ })
    $jsonPath = Get-CustomNodesJsonPath
    $yamlPath = Get-CustomYamlPath
    if ($list.Count -eq 0) {
        Remove-Item -LiteralPath $jsonPath, $yamlPath -Force -ErrorAction SilentlyContinue
        return
    }
    New-Item -ItemType Directory -Path $PrivDir -Force | Out-Null
    $doc = [ordered]@{ 'version' = 1; 'nodes' = $list }
    $utf8 = New-Object Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($jsonPath, (ConvertTo-Json -InputObject $doc -Depth 6) + "`n", $utf8)
    [IO.File]::WriteAllText($yamlPath, (ConvertTo-CustomYamlText $list), $utf8)
}

# 给人看的一行：名称 · 类型 · 地址:端口 · 经 前置（不含密码）
function Format-CustomNodeLine($Node) {
    $type = Get-CustomNodeString $Node 'type'
    $server = Get-CustomNodeString $Node 'server'
    if ($server.Contains(':')) { $server = "[$server]" }
    $line = '{0} · {1} · {2}:{3}' -f (Get-CustomNodeString $Node 'name'), $type, $server, (Get-CustomNodeString $Node 'port')
    $d = Get-CustomNodeString $Node 'dialer'
    if ($d) { $line += " · 经「$d」" }
    return $line
}

# config.yaml 里顶层 proxy-groups 的分组名（给「前置」下拉框用）
function Get-ProxyGroupNamesFromText([string]$Text) {
    $names = New-Object System.Collections.Generic.List[string]
    $in = $false
    foreach ($l in (Split-ConfigLines $Text)) {
        if ($l -match '^proxy-groups\s*:') { $in = $true; continue }
        if (-not $in) { continue }
        if ($l -match '^\S' -and -not $l.StartsWith('#')) { break }
        if ($l -match '^  -\s+name\s*:\s*(.+?)\s*(?:#.*)?$') { $names.Add((ConvertFrom-YamlScalar $Matches[1])) }
        elseif ($l -match '^  -\s*\{(.*)\}') { $n = Get-FlowMappingNameValue $Matches[1]; if ($n) { $names.Add($n) } }
    }
    return @($names)
}
