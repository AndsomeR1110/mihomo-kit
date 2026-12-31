# 编译图形安装包（Windows）：dist\mihomo-kit-<版本>-offline.zip / -lite.zip → dist\mihomo-kit-setup.exe / mihomo-kit-setup-lite.exe
#   build-setup.ps1 [-Dist dist]
# 托盘用系统自带的 csc 编译（和用户电脑上现场编译是同一份源码、同一组参数）；
# Inno Setup 从 NuGet 取固定版本并核对 SHA-256，换电脑、换时间编出来都一样。
param([string]$Dist = '')
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
if (-not $Dist) { $Dist = Join-Path $repo 'dist' }
$Dist = (Resolve-Path $Dist).Path
$work = Join-Path ([IO.Path]::GetTempPath()) ('kit-setup-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null

$InnoVersion = '6.4.3'
$InnoSha = '9d67a2b1155ca5bc825475ceb907aa357c5feb42e474cfd5347eddeef5ad92a5'
$pkg = Join-Path $work 'inno.zip'
& curl.exe -fsSL --retry 3 -o $pkg "https://api.nuget.org/v3-flatcontainer/tools.innosetup/$InnoVersion/tools.innosetup.$InnoVersion.nupkg"
if ($LASTEXITCODE -ne 0) { throw '下载 Inno Setup 失败' }
if ((Get-FileHash $pkg -Algorithm SHA256).Hash -ine $InnoSha) { throw 'Inno Setup 的 SHA-256 不一致' }
Expand-Archive $pkg (Join-Path $work 'inno')
$iscc = Join-Path $work 'inno\tools\ISCC.exe'

$tray = Join-Path $work 'MihomoTray.exe'
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
& $csc /nologo /target:winexe /optimize+ /codepage:65001 "/out:$tray" "/win32manifest:$repo\tray\MihomoTray.manifest" "/win32icon:$repo\panel-icon.ico" `
    /reference:System.dll /reference:System.Drawing.dll /reference:System.Windows.Forms.dll `
    /reference:System.ServiceProcess.dll /reference:System.Web.Extensions.dll "$repo\tray\MihomoTray.cs"
if ($LASTEXITCODE -ne 0) { throw '托盘编译失败' }

$ver = ([IO.File]::ReadAllText((Join-Path $repo 'VERSION'))).Trim()
foreach ($kind in 'offline', 'lite') {
    $zip = Join-Path $Dist "mihomo-kit-$ver-$kind.zip"
    if (-not (Test-Path $zip)) { Write-Host "没有 $zip，跳过"; continue }
    $src = Join-Path $work $kind
    Expand-Archive $zip $src
    $a = @('/Qp', "/DAppVersion=$ver", "/DSource=$src\mihomo-kit", "/DTray=$tray", "/O$Dist")
    if ($kind -eq 'lite') { $a += '/DLite' }
    & $iscc @a (Join-Path $repo 'setup\mihomo-kit.iss')
    if ($LASTEXITCODE -ne 0) { throw "编译安装包失败（$kind）" }
}
Get-ChildItem $Dist -Filter '*setup*.exe' | ForEach-Object { Write-Host ('{0}  {1:N1} MB' -f $_.Name, ($_.Length / 1MB)) }
Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
exit 0
