# CI 专用（Windows）：解开发布包，像用户那样装助手、看状态、停掉、取消登录自启
param([string]$Package)
$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:TEMP 'kit-smoke'
Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
Expand-Archive -Path $Package -DestinationPath $dir
$kit = Join-Path $dir 'mihomo-kit'
$cli = Join-Path $kit 'bin\kit.exe'
$key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
function Assert([bool]$Ok, [string]$What) { if (-not $Ok) { throw "没通过：$What" }; Write-Host "  [PASS] $What" }
function Kit { $out = & cmd.exe /c (Join-Path $kit 'kit.cmd') @args; $script:rc = $LASTEXITCODE; return ($out -join "`n") }
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
try {
    & cmd.exe /c (Join-Path $kit 'install-helper.cmd') -NoPause
    Assert ($LASTEXITCODE -eq 0) 'install-helper.cmd'
    $up = $false
    for ($i = 0; $i -lt 20 -and -not $up; $i++) { Start-Sleep -Milliseconds 500; [void](Kit ping); $up = $rc -eq 0 }
    if ($up) { Write-Host '  [PASS] 经 explorer 启动成功' } else { Write-Host '::notice::runner 上没有桌面外壳，改由命令行启动' }
    $s = Kit status --json | ConvertFrom-Json
    Assert ($rc -eq 0 -and $s.version -and -not $s.kernel.running) 'kit.cmd status --json'
    [void](Kit ping); Assert ($rc -eq 0) '助手在运行'
    Assert ((Get-ItemProperty $key).'mihomo-kit' -like '*mihomo-kit.exe*serve*') '登录启动项'
    # 没有黑窗口
    $e = Get-Content (Join-Path $kit 'data\endpoint.json') -Raw | ConvertFrom-Json
    Assert ((Get-Process -Id $e.pid).MainWindowHandle -eq 0) '后台程序没有窗口'
    # data\ 只给本人、管理员、系统
    $acl = Get-Acl (Join-Path $kit 'data')
    Assert ($acl.AreAccessRulesProtected -and @($acl.Access).Count -le 3) 'data\ 的权限已收紧'
    # 浏览器里别的网页打不进来
    $code = & curl.exe -s -o NUL -w '%{http_code}' -H 'Origin: https://evil.example' "http://127.0.0.1:$($e.port)/api/status"
    Assert ($code -eq '403') '拒绝其他网页'
    & cmd.exe /c (Join-Path $kit 'update.cmd') -CheckOnly -NoPause
    [void](Kit uninstall)
    Assert ($rc -eq 0 -and -not (Get-ItemProperty $key).'mihomo-kit') '取消登录自启'
    [void](Kit ping); Assert ($rc -ne 0) '助手已停'
} finally { Get-Content (Join-Path $kit 'logs\helper.log') -Encoding UTF8 -ErrorAction SilentlyContinue | Select-Object -Last 40 }
Write-Host '助手安装冒烟通过'

# 从 1.1.1 升上来：先照老版 update.cmd 的做法换脚本，再装助手；自己的配置一个字都不能动
$old = Join-Path $env:TEMP 'kit-old'
Remove-Item $old -Recurse -Force -ErrorAction SilentlyContinue
& curl.exe -fsSL --retry 3 -o "$env:TEMP\old.zip" https://github.com/AndsomeR1110/mihomo-kit/releases/download/v1.1.1/mihomo-kit-1.1.1-lite.zip
Assert ($LASTEXITCODE -eq 0) '下载 1.1.1'
Expand-Archive -Path "$env:TEMP\old.zip" -DestinationPath $old
$oldKit = (Get-ChildItem $old -Directory | Select-Object -First 1).FullName
$mine = (Get-FileHash (Join-Path $oldKit 'config\config.yaml')).Hash
Copy-Item (Join-Path $dir 'mihomo-kit\*') $oldKit -Force -ErrorAction SilentlyContinue
Copy-Item (Join-Path $dir 'mihomo-kit\scripts\*') (Join-Path $oldKit 'scripts') -Recurse -Force
$kit = $oldKit
try {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $kit 'scripts\install-helper.ps1') -Package $Package -NoPause
    Assert ($LASTEXITCODE -eq 0) '老版本上装助手'
    $s = Kit status --json | ConvertFrom-Json
    Assert ($rc -eq 0 -and $s.version) '老版本升上来后助手能用'
    Assert ((Get-FileHash (Join-Path $kit 'config\config.yaml')).Hash -eq $mine) '自己的 config.yaml 没动'
    Assert ((Test-Path (Join-Path $kit 'config\config.template.yaml')) -and (Test-Path (Join-Path $kit 'config\dns\on.yaml'))) '出厂配置和 DNS 方案补齐'
    Assert ((Get-FileHash (Join-Path $kit 'tray\MihomoTray.cs')).Hash -eq (Get-FileHash (Join-Path $dir 'mihomo-kit\tray\MihomoTray.cs')).Hash) '托盘源码换新'
    [void](Kit uninstall)
} finally { Get-Content (Join-Path $kit 'logs\helper.log') -Encoding UTF8 -ErrorAction SilentlyContinue | Select-Object -Last 20 }
exit 0
