# 安装向导第 1 步用：看看这台电脑能不能装。只看不改（-Stop 除外）。向导先把它解到临时目录里跑，所以不引用 common.ps1。
#   inspect.ps1 -Out <文件> [-Root <已有安装>]   写出「键=值」，一行一个
#   inspect.ps1 -Stop -Root <已有安装>           覆盖安装前，让旧的助手和托盘退出（内核不停，上网不断）
param([string]$Out, [string]$Root = '', [switch]$Stop)
$ErrorActionPreference = 'Stop'

if ($Stop) {
    $cli = Join-Path $Root 'bin\kit.exe'
    if (Test-Path -LiteralPath $cli) { try { & $cli stop 2>&1 | Out-Null } catch { } }
    foreach ($exe in 'bin\kit.exe', 'bin\mihomo-kit.exe', 'tray\MihomoTray.exe') {
        $full = Join-Path $Root $exe
        Get-Process -Name ([IO.Path]::GetFileNameWithoutExtension($exe)) -ErrorAction SilentlyContinue |
            Where-Object { try { $_.Path -ieq $full } catch { $false } } | Stop-Process -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Milliseconds 500
    exit 0
}

$r = New-Object System.Collections.Generic.List[string]
# 已经装过：看系统服务指向哪里。目录里有套件自己的脚本才算数，别的 mihomo 只提示
$kit = ''; $foreign = ''
try {
    $svc = Get-CimInstance -ClassName Win32_Service -Filter "Name='mihomo'" -ErrorAction Stop
    if ($svc -and $svc.PathName) {
        $exe = if ($svc.PathName -match '^"([^"]+)"') { $Matches[1] } else { ($svc.PathName -split '\s+', 2)[0] }
        $dir = Split-Path -Parent (Split-Path -Parent $exe)
        if ($dir -and (Test-Path -LiteralPath (Join-Path $dir 'scripts\common.ps1'))) { $kit = $dir } else { $foreign = $exe }
    }
} catch { }
if (-not $kit -and $Root -and (Test-Path -LiteralPath (Join-Path $Root 'scripts\common.ps1'))) { $kit = $Root }
$r.Add("kit=$kit")
$r.Add("foreign=$foreign")
$ver = ''
if ($kit) { try { $ver = ([IO.File]::ReadAllText((Join-Path $kit 'VERSION'))).Trim() } catch { } }
$r.Add("version=$ver")

# Clash Verge 和本套件抢端口、抢网卡，两个不能一起开
$verge = @(Get-Process -Name 'clash-verge', 'verge-mihomo', 'verge-mihomo-alpha' -ErrorAction SilentlyContinue)
$r.Add('verge=' + $(if ($verge.Count) { '1' } else { '0' }))

# 端口：装过的按它自己的配置，没装过的按出厂配置
$ports = @(7897, 9097)
if ($kit) {
    try {
        $t = [IO.File]::ReadAllText((Join-Path $kit 'config\config.yaml'))
        if ($t -match '(?m)^mixed-port:\s*(\d+)') { $ports[0] = [int]$Matches[1] }
        if ($t -match '(?m)^external-controller:\s*\S*:(\d+)') { $ports[1] = [int]$Matches[1] }
    } catch { }
}
$mine = if ($kit) { Join-Path $kit 'bin\mihomo.exe' } else { '' }
$busy = @()
foreach ($p in $ports) {
    $c = Get-NetTCPConnection -LocalPort $p -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $c) { continue }
    $who = Get-Process -Id $c.OwningProcess -ErrorAction SilentlyContinue
    $path = try { $who.Path } catch { '' }
    if ($mine -and $path -ieq $mine) { continue }
    # 服务以系统身份跑，普通权限看不到路径：装着套件、名字又对得上，就当是它
    if ($mine -and -not $path -and $who.ProcessName -eq 'mihomo') { continue }
    $busy += ('{0} {1}' -f $p, $(if ($who) { $who.ProcessName } else { '?' }))
}
$r.Add('ports=' + ($busy -join ','))
[IO.File]::WriteAllLines($Out, $r, (New-Object Text.UTF8Encoding($true)))
exit 0
