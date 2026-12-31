# CI 专用（Windows）：装上真的系统服务（假节点、关 TUN），再由助手热更新内核。要先设好 MIHOMO_BIN_NEW
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
. (Join-Path $repo 'scripts\common.ps1')
function Run([string]$Script) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo $Script) -NoPause | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "$Script 退出码 $LASTEXITCODE" }
}
Run 'scripts\prepare.ps1'
& (Join-Path $env:ProgramFiles 'Git\bin\bash.exe') (Join-Path $repo '.github/ci/fill-dummy-private.sh')
if ($LASTEXITCODE -ne 0) { throw 'fill-dummy-private' }
$t = [regex]::Replace((Get-ConfigText).Replace("`r`n", "`n"), '(?ms)^(tun:\s*\n(?:.*\n)*?)  enable: true', '${1}  enable: false')
[IO.File]::WriteAllText($ConfigFile, $t, (New-Object Text.UTF8Encoding($false)))
Run 'scripts\install-service.ps1'
try {
    New-Item -ItemType Directory -Force (Join-Path $repo 'data') | Out-Null
    [IO.File]::WriteAllText((Join-Path $repo 'data\settings.json'), '{"autostart_set":true}')
    $env:KIT_TEST_SERVICE = $repo
    Push-Location (Join-Path $repo 'kit')
    & cmd.exe /c 'go test -count=1 -run InstalledKernelUpdate -v . 2>&1'
    $rc = $LASTEXITCODE
    Pop-Location
    if ($rc -ne 0) { throw '内核热更新没通过' }
    # 换过又退回之后，prepare 不该说内核被人换过
    $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\prepare.ps1') -NoPause | Out-String
    if ($out -match 'SHA-256 不一致') { Write-Host $out; throw 'prepare 误报内核被换过' }
} finally { Run 'scripts\uninstall-service.ps1' }
Write-Host '内核热更新冒烟通过'
exit 0
