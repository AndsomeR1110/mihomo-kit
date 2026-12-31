# CI 专用（Windows）：真的用图形安装包装一遍。静默安装 → 覆盖升级 → 卸载留配置 → 重装接着用 → 卸载全删。
#   setup-smoke.ps1 -Setup <mihomo-kit-setup.exe> [-Shots <图片目录>] [-Quick]
# 全程不给节点或只给文档保留网段的假节点，网卡接管一直关着，不会动 runner 的网络。
param([string]$Setup, [string]$Shots = '', [switch]$Quick)
$ErrorActionPreference = 'Stop'
$Setup = (Resolve-Path $Setup).Path
$dir = 'C:\mihomo'
$log = Join-Path $env:TEMP 'setup.log'
$entry = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{6E0C6E0B-6C0B-4B53-9C1B-6D69686F6D6F}_is1'
function Assert([bool]$Ok, [string]$What) { if (-not $Ok) { throw "没通过：$What" }; Write-Host "  [PASS] $What" }
function Install([string[]]$More) {
    $p = Start-Process -FilePath $Setup -ArgumentList (@('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/LOG=`"$log`"") + $More) -PassThru
    if (-not $p.WaitForExit(600000)) { throw '安装 10 分钟还没结束' }
    return $p.ExitCode
}
function Uninstall([string[]]$More = @()) {
    $exe = (Get-ItemProperty $entry).UninstallString.Trim('"')
    Start-Process -FilePath $exe -ArgumentList (@('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART') + $More) -Wait
    for ($i = 0; $i -lt 240 -and ((Test-Path $entry) -or (Get-Process -Name '_iu*', 'unins*', '_unins*' -ErrorAction SilentlyContinue)); $i++) { Start-Sleep -Milliseconds 500 }
    Assert (-not (Test-Path $entry)) '「应用和功能」里的登记没了'
}
function Api([string]$Path) {
    $secret = [regex]::Match([IO.File]::ReadAllText("$dir\config\config.yaml"), '(?m)^secret:\s*"?([0-9a-f]+)').Groups[1].Value
    return (& curl.exe -s -m 5 --noproxy '*' -H "Authorization: Bearer $secret" "http://127.0.0.1:9097$Path" | ConvertFrom-Json)
}
function Running { $s = Get-Service mihomo -ErrorAction SilentlyContinue; return [bool]($s -and $s.Status -eq 'Running') }
$startup = Join-Path ([Environment]::GetFolderPath('Startup')) 'mihomo 托盘管家.lnk'
$menu = Join-Path ([Environment]::GetFolderPath('CommonPrograms')) '渡光 mihomo-kit'
$desk = Join-Path ([Environment]::GetFolderPath('CommonDesktopDirectory')) '渡光面板.lnk'

try {
    Write-Host '== 不合适的文件夹'
    Assert ((Install @('/DIR="C:\my kit"')) -ne 0 -and -not (Test-Path 'C:\my kit\scripts')) '路径里有空格：不装'

    Write-Host '== 全新安装，节点稍后再填'
    $rc = Install @()
    Assert ($rc -eq 0) "安装程序退出码 $rc"
    $l = [regex]::Match([IO.File]::ReadAllText($log), '布局1 检查结果 (\d+)\+(\d+)，空间提示 (\d+)\+(\d+)，页面高 (\d+)')
    Write-Host "  $($l.Value)"
    Assert ($l.Success -and [int]$l.Groups[2].Value -ge 70 -and [int]$l.Groups[1].Value + [int]$l.Groups[2].Value -le [int]$l.Groups[3].Value) '第 1 页放得下检查结果'
    Assert (Running) '系统服务在跑'
    Assert ((Api '/version').version -match '\d') '内核答得上来'
    Assert (-not (Api '/configs').tun.enable) '没有节点时没有接管网络'
    foreach ($f in 'bin\mihomo.exe', 'bin\mihomo-service.exe', 'bin\kit.exe', 'bin\mihomo-kit.exe', 'tray\MihomoTray.exe', 'config\ui\index.html', 'config\ruleset\cn-ip.mrs') { Assert (Test-Path "$dir\$f") $f }
    Assert ((Test-Path $startup) -and (Test-Path $desk)) '托盘随登录启动，桌面有渡光面板'
    Assert (@(Get-ChildItem $menu -Filter *.lnk).Count -eq 4) '开始菜单四样'
    $e = Get-ItemProperty $entry
    Assert ($e.DisplayName -match '渡光' -and $e.UninstallString) '登记到「应用和功能」'
    $s = & "$dir\bin\kit.exe" status --json | ConvertFrom-Json
    Assert ($s.kernel.running) '助手能用，看得到内核'
    if ($Quick) { Uninstall @('/PURGE'); Assert (-not (Test-Path $dir)) '全部删掉'; exit 0 }

    Write-Host '== 覆盖升级，顺便贴进一条节点'
    $cfg = "$dir\config\config.yaml"
    [IO.File]::AppendAllText($cfg, "`n# 我自己加的一行`n")
    New-Item -ItemType Directory -Force "$dir\data\usage" | Out-Null
    [IO.File]::WriteAllText("$dir\data\usage\mine.txt", 'keep')
    $core = (Get-FileHash "$dir\bin\mihomo.exe").Hash
    $nodes = Join-Path $env:TEMP 'nodes.txt'
    [IO.File]::WriteAllText($nodes, "trojan://sample@192.0.2.2:443?sni=b.example.com#US-01`r`n")
    $rc = Install @("/NODES=`"$nodes`"")
    Assert ($rc -eq 0) "升级退出码 $rc"
    Assert ([IO.File]::ReadAllText($cfg).Contains('# 我自己加的一行')) '自己的 config.yaml 还在'
    Assert ([IO.File]::ReadAllText("$dir\config\private\links.txt").Contains('192.0.2.2')) '节点写进了私有配置'
    Assert (-not (Select-String -Path $log -Pattern 'trojan://sample' -Quiet)) '安装日志里没有节点'
    Assert ((Get-FileHash "$dir\bin\mihomo.exe").Hash -eq $core) '内核没有被换'
    Assert (Running) '服务还在跑'

    Write-Host '== 卸载，留下配置'
    Uninstall
    Assert (-not (Get-Service mihomo -ErrorAction SilentlyContinue)) '服务注销了'
    Assert (-not (Get-Process MihomoTray, mihomo-kit, mihomo -ErrorAction SilentlyContinue)) '没有残留的程序'
    Assert (-not (Test-Path $startup) -and -not (Test-Path $desk) -and -not (Test-Path $menu)) '快捷方式都没了'
    Assert (-not (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run').'mihomo-kit') '助手不再随登录启动'
    Assert (-not (Test-Path "$dir\bin") -and -not (Test-Path "$dir\scripts")) '程序文件删了'
    Assert ((Test-Path $cfg) -and (Test-Path "$dir\config\private\links.txt") -and (Test-Path "$dir\data\usage\mine.txt")) '节点、配置和用量记录留着'

    Write-Host '== 重装，接着用原来的节点'
    $rc = Install @()
    Assert ($rc -eq 0 -and (Running)) '重装成功'
    Assert ([IO.File]::ReadAllText($cfg).Contains('# 我自己加的一行') -and (Test-Path "$dir\config\private\links.txt")) '接上了原来的配置'

    if ($Shots) {
        Write-Host '== 向导截图'
        New-Item -ItemType Directory -Force $Shots | Out-Null
        Add-Type -AssemblyName System.Windows.Forms, System.Drawing
        $p = Start-Process -FilePath $Setup -PassThru
        function Shot([string]$Name) {
            $b = New-Object Drawing.Bitmap ([Windows.Forms.Screen]::PrimaryScreen.Bounds.Width), ([Windows.Forms.Screen]::PrimaryScreen.Bounds.Height)
            $g = [Drawing.Graphics]::FromImage($b); $g.CopyFromScreen(0, 0, 0, 0, $b.Size)
            $b.Save((Join-Path $Shots "$Name.png")); $g.Dispose(); $b.Dispose()
        }
        Start-Sleep -Seconds 12; Shot 'setup-1'
        [Windows.Forms.SendKeys]::SendWait('{ENTER}'); Start-Sleep -Seconds 8; Shot 'setup-2'
        Get-Process | Where-Object { $_.ProcessName -like 'mihomo-kit-setup*' } | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 1
    }

    Write-Host '== 卸载，全部删掉'
    Uninstall @('/PURGE')
    Assert (-not (Test-Path $dir)) '安装文件夹没了'
}
catch {
    Write-Host "::error::$($_.Exception.Message)"
    if (Test-Path $log) { Get-Content $log -Encoding UTF8 -Tail 150 | Write-Host }
    Get-ChildItem "$dir\logs\scripts\*.log" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 3 | ForEach-Object { Write-Host "=== $($_.Name)"; Get-Content $_.FullName -Encoding UTF8 -Tail 60 | Write-Host }
    if (Test-Path $dir) { Get-ChildItem $dir -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 30 | ForEach-Object { Write-Host $_.FullName } }
    exit 1
}
Write-Host '安装包冒烟通过'
exit 0
