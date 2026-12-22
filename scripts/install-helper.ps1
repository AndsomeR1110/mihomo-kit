# 安装本机助手（bin\kit.exe 命令行、bin\mihomo-kit.exe 后台）：缺了就从本版本的发布包里取，然后让它在后台跑起来。
# 助手负责热更新、流量统计、首页和给 Agent 用的接口；不需要管理员，停掉它也不影响上网。
# 离线包、精简包里已经带着这两个文件；从 1.1.1 及更早版本升级上来、或用 git clone 安装的才需要下载。
#   -Package <zip> 用手上的发布包，不下载（GitHub 完全连不上时用）
param([switch]$Force, [string]$Package = '', [switch]$NoStart, [switch]$NoPause)
. "$PSScriptRoot\common.ps1"
Start-RunLog 'install-helper'

$exitCode = 1
$zip = $null; $tmp = $null
try {
    Write-Title '本机助手'
    if ($Force -or $Package -or -not (Test-Path -LiteralPath $HelperCli) -or -not (Test-Path -LiteralPath $HelperExe)) {
        $ver = Get-KitVersion
        $name = "mihomo-kit-$ver-lite.zip"
        $rel = "https://github.com/AndsomeR1110/mihomo-kit/releases/download/v$ver"
        $guid = [guid]::NewGuid().ToString('N')
        $tmp = Join-Path $env:TEMP "mihomo-kit-helper-$guid"
        if ($Package) {
            Expand-Archive -LiteralPath $Package -DestinationPath $tmp -Force
        } else {
            $zip = Join-Path $env:TEMP "mihomo-kit-helper-$guid.zip"
            $proxy = ''
            $svc = Get-MihomoService
            if ($svc -and $svc.Status -eq 'Running') { $proxy = 'http://127.0.0.1:' + (Get-MixedPort) }

            # 摘要只从 GitHub 本站拿（镜像给的摘要不能证明镜像给的文件没被换过）；大文件可以走镜像，对得上摘要才用
            Write-Info "从 $ver 的发布包里取…"
            $sum = Get-ReleaseSha256 "$rel/SHA256SUMS.txt" $name $proxy
            if (-not $sum) { throw "连不上 GitHub，或 $ver 还没有正式发布。先启动代理再重试；也可以到 Releases 页面下载离线包，里面已经带着助手" }
            if (-not (Get-RemoteFile -Url "$rel/$name" -OutFile $zip -Proxy $proxy)) { throw '下载失败（GitHub 与镜像都不通），稍后再试' }
            if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ine $sum) { throw '下载到的文件和发布页的 SHA-256 不一致，已丢弃' }
            Expand-Archive -Path $zip -DestinationPath $tmp -Force
        }
        New-Item -ItemType Directory -Path $BinDir -Force | Out-Null
        Stop-KitHelper
        foreach ($f in @($HelperCli, $HelperExe)) {
            $src = Join-Path $tmp ('mihomo-kit\bin\' + (Split-Path -Leaf $f))
            if (-not (Test-Path -LiteralPath $src)) { throw "$ver 的发布包里没有助手，它从下一个版本开始提供" }
            Copy-Item -LiteralPath $src -Destination $f -Force
        }
        Write-Ok $(if ($Package) { '已从发布包里取出' } else { '已下载（SHA-256 校验通过）' })

        # 1.1.1 及更早版本的 update.cmd 只换脚本，不换托盘源码、出厂配置和 DNS 方案，这里一起补齐。
        # 你自己的 config.yaml、节点、编译好的托盘都不碰；DNS 方案可能改过，只补缺的
        $from = Join-Path $tmp 'mihomo-kit'
        foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path $from 'tray') -File -ErrorAction SilentlyContinue)) {
            New-Item -ItemType Directory -Path (Join-Path $Root 'tray') -Force | Out-Null
            Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $Root ('tray\' + $f.Name)) -Force
        }
        Copy-Item -LiteralPath (Join-Path $from 'config\config.template.yaml') -Destination (Join-Path $ConfDir 'config.template.yaml') -Force
        New-Item -ItemType Directory -Path (Join-Path $ConfDir 'dns') -Force | Out-Null
        foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path $from 'config\dns') -File -ErrorAction SilentlyContinue)) {
            $to = Join-Path $ConfDir ('dns\' + $f.Name)
            if (-not (Test-Path -LiteralPath $to)) { Copy-Item -LiteralPath $f.FullName -Destination $to }
        }
        if (Test-Path -LiteralPath (Join-Path $Root 'tray\MihomoTray.exe')) {
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root 'tray\build.ps1') -Update | Out-Null
            if ($LASTEXITCODE -eq 0) { Write-Ok '托盘已换成新版' } else { Write-Warn2 '托盘没能一起换新，旧的还能用；想换新的请双击 tray\install.cmd' }
        }
    } else { Write-Ok '程序已就位' }

    if (-not $NoStart) {
        Start-KitHelper
        Write-Ok '助手已在后台运行，以后随登录启动（kit.cmd autostart off 可以关掉）'
        Write-Info '双击 kit.cmd 打开首页'
    }
    $exitCode = 0
}
catch { Write-Fail (Protect-LogLine $_.Exception.Message) }
finally {
    if ($zip) { Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue }
    if ($tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    Wait-Close -NoPause:$NoPause
}
exit $exitCode
