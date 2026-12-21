# CI 专用（Windows）：真实内核 + 自建节点 / 导入的热加载。不装服务、不开 TUN，只在本机回环。
# 节点地址是文档保留网段（RFC 5737），连不上没关系：只验证内核收下了配置、前置（dialer-proxy）写对了、没有重启。
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
. (Join-Path $repo 'scripts\common.ps1')

function Fail([string]$m) { Write-Host "FAIL: $m" -ForegroundColor Red; exit 1 }

# 1. 内核（与 prepare 同一个固定版本，校验 SHA-256）
$zip = Join-Path $env:RUNNER_TEMP 'mihomo.zip'
Invoke-WebRequest -UseBasicParsing -Uri 'https://github.com/MetaCubeX/mihomo/releases/download/v1.19.32/mihomo-windows-amd64-v1.19.32.zip' -OutFile $zip
Assert-TrustedAsset $zip 'mihomo-windows-amd64-v1.19.32.zip'
$x = Join-Path $env:RUNNER_TEMP 'mihomo-x'
Expand-Archive -Path $zip -DestinationPath $x -Force
Copy-Item (Join-Path $x 'mihomo-windows-amd64.exe') $MihomoExe -Force

# 2. 配置：模板 + 随机密钥，关 TUN（CI 不接管网络）
$secret = [guid]::NewGuid().ToString('N')
$t = [IO.File]::ReadAllText((Join-Path $ConfDir 'config.template.yaml'), [Text.Encoding]::UTF8).Replace('__API_SECRET__', $secret)
$t = [regex]::Replace($t, '(?ms)^(tun:\s*\n(?:.*\n)*?)  enable: true', '${1}  enable: false')
[IO.File]::WriteAllText($ConfigFile, $t, (New-Object Text.UTF8Encoding($false)))
if ((Get-ConfigText) -notmatch '(?m)^tun:\s*\r?\n\s+enable: false') { Fail 'tun not disabled' }

$core = Start-Process -FilePath $MihomoExe -ArgumentList @('-d', ('"' + $ConfDir + '"')) -PassThru -WindowStyle Hidden `
    -RedirectStandardOutput (Join-Path $env:RUNNER_TEMP 'core.out') -RedirectStandardError (Join-Path $env:RUNNER_TEMP 'core.err')
try {
    if (-not (Wait-Api 30)) { Get-Content (Join-Path $env:RUNNER_TEMP 'core.out') -Tail 30; Fail 'kernel API not up' }

    # 3. 自建节点：保存即热加载
    $nodes = '{"nodes":[' +
        '{"name":"家宽落地","type":"socks5","server":"192.0.2.50","port":1080,"username":"u","password":"p","dialer":"香港组"},' +
        '{"name":"自己的 VPS","type":"vless","server":"192.0.2.51","port":443,"uuid":"00000000-0000-4000-8000-000000000009","sni":"www.example.com","realityKey":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","realityShortId":"0123abcd","flow":"xtls-rprx-vision"},' +
        '{"name":"WG","type":"wireguard","server":"192.0.2.52","port":51820,"wgPrivateKey":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=","wgPublicKey":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=","wgIp":"10.0.0.2"}]}'
    $in = Join-Path $env:RUNNER_TEMP 'nodes.json'
    [IO.File]::WriteAllText($in, $nodes, (New-Object Text.UTF8Encoding($false)))
    $out = cmd /c "`"$repo\custom-node.cmd`" -Stdin -NoPause < `"$in`"" 2>&1 | Out-String
    Write-Host $out
    if ($LASTEXITCODE -ne 0) { Fail 'custom-node -Stdin exit code' }
    if ($out -notmatch '已生效（内核热加载') { Fail 'not reloaded' }
    if ($core.HasExited) { Fail 'kernel exited' }
    $p = Invoke-Api '/providers/proxies/custom'
    if ((@($p.proxies | ForEach-Object { $_.name }) -join '|') -ne '家宽落地|自己的 VPS|WG') { Fail ('custom provider: ' + (@($p.proxies | ForEach-Object { $_.name }) -join '|')) }
    $yaml = [IO.File]::ReadAllText((Join-Path $PrivDir 'custom.yaml'), [Text.Encoding]::UTF8)
    if (-not $yaml.Contains('"dialer-proxy":"香港组"')) { Fail 'dialer-proxy missing' }
    if ((Get-ConfigText) -notmatch "(?m)^    exclude-filter: '\^\(\?:家宽落地\)\$'.*防止绕圈") { Fail 'relay guard missing' }
    $all = Invoke-Api ('/proxies/' + [Uri]::EscapeDataString('全部节点'))
    if (@($all.all) -notcontains '家宽落地') { Fail '全部节点 lacks custom node' }

    # 错误输入：一个字节都不改
    $before = Get-ConfigText
    $bad = Join-Path $env:RUNNER_TEMP 'bad.json'
    [IO.File]::WriteAllText($bad, '{"nodes":[{"name":"香港组","type":"ss","server":"bad host","port":0}]}', (New-Object Text.UTF8Encoding($false)))
    cmd /c "`"$repo\custom-node.cmd`" -Stdin -NoPause < `"$bad`"" | Out-Host
    if ($LASTEXITCODE -eq 0) { Fail 'bad input accepted' }
    if ((Get-ConfigText) -cne $before) { Fail 'bad input changed config' }

    # 删一台
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\custom-node.ps1') -Remove 'WG' -NoPause | Out-Host
    if ($LASTEXITCODE -ne 0) { Fail 'remove failed' }
    if (@((Invoke-Api '/providers/proxies/custom').proxies).Count -ne 2) { Fail 'remove not reloaded' }

    # 4. 导入：内核在跑就热加载，不弹管理员
    $imp = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\import-subscription.ps1') `
        -Text 'trojan://pw@192.0.2.60:443?sni=t.example.com#US-hot' -Yes -NoPause 2>&1 | Out-String
    Write-Host $imp
    if ($imp -notmatch '内核已热加载新配置') { Fail 'import did not reload' }
    if (@((Invoke-Api '/providers/proxies/links').proxies | ForEach-Object { $_.name }) -notcontains 'US-hot') { Fail 'import not loaded' }
    if ($core.HasExited) { Fail 'kernel exited during import' }
    Write-Host 'custom-node smoke passed' -ForegroundColor Green
} finally {
    if (-not $core.HasExited) { Stop-Process -Id $core.Id -Force }
}
