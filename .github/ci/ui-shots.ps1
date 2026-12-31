# CI 专用（Windows）：把托盘菜单、自建节点窗口、导入窗口在真实的 Windows 上画出来存成 PNG，改外观时对着看。
# 用法：ui-shots.ps1 -Kit <套件目录> -Out <图片目录> [-SkipTray]
# 假节点（RFC 5737 文档网段）、不装服务、不连内核；窗口是真的双击 .cmd 打开后截的屏。
param([string]$Kit, [string]$Out, [switch]$SkipTray)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$Kit = (Resolve-Path $Kit).Path
New-Item -ItemType Directory -Path $Out -Force | Out-Null
$Out = (Resolve-Path $Out).Path

if (-not $SkipTray) {
    $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    $exe = Join-Path $env:TEMP 'MihomoTray-preview.exe'
    & $csc /nologo /target:winexe /codepage:65001 "/out:$exe" "/win32manifest:$Kit\tray\MihomoTray.manifest" `
        /reference:System.dll /reference:System.Drawing.dll /reference:System.Windows.Forms.dll `
        /reference:System.ServiceProcess.dll /reference:System.Web.Extensions.dll "$Kit\tray\MihomoTray.cs"
    if ($LASTEXITCODE -ne 0) { throw '托盘编译失败' }
    # 托盘自带的离线画图：假的节点和流量，不连内核、不碰服务
    $r = Start-Process -FilePath $exe -ArgumentList ('--render-preview="' + $Out + '"') -PassThru -Wait
    if ($r.ExitCode -ne 0 -or @(Get-ChildItem $Out -Filter '0*.png').Count -lt 8) { throw '托盘画图失败' }
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$Colors = Get-Content (Join-Path $here '..\..\assets\palette.json') -Raw -Encoding UTF8 | ConvertFrom-Json
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices; using System.Text;
public static class Win {
    public struct RECT { public int L, T, R, B; }
    public delegate bool Cb(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(Cb cb, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int t, uint f);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr h, int a, out RECT r, int n);
    public static IntPtr Find(string title) {
        IntPtr hit = IntPtr.Zero;
        EnumWindows(delegate(IntPtr h, IntPtr l) {
            StringBuilder s = new StringBuilder(256); GetWindowText(h, s, 256);
            if (IsWindowVisible(h) && s.ToString() == title) { hit = h; return false; }
            return true; }, IntPtr.Zero);
        return hit;
    }
}
'@

function Save-Window([string]$Cmd, [string]$Title, [string]$File) {
    $p = Start-Process -FilePath (Join-Path $Kit $Cmd) -WorkingDirectory $Kit -PassThru -WindowStyle Minimized
    $h = [IntPtr]::Zero
    for ($i = 0; $i -lt 60 -and $h -eq [IntPtr]::Zero; $i++) { Start-Sleep -Milliseconds 500; $h = [Win]::Find($Title) }
    if ($h -eq [IntPtr]::Zero) {
        Get-ChildItem (Join-Path $Kit 'logs\scripts') -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1 | Get-Content | Write-Host
        throw "等不到窗口「$Title」"
    }
    [void][Win]::SetWindowPos($h, [IntPtr](-1), 20, 10, 0, 0, 0x0041)
    [void][Win]::SetForegroundWindow($h)
    Start-Sleep -Milliseconds 1500
    $r = New-Object Win+RECT
    [void][Win]::DwmGetWindowAttribute($h, 9, [ref]$r, 16)
    $b = New-Object System.Drawing.Bitmap(($r.R - $r.L), ($r.B - $r.T))
    $g = [System.Drawing.Graphics]::FromImage($b)
    $g.CopyFromScreen($r.L, $r.T, 0, 0, $b.Size)
    $b.Save((Join-Path $Out $File), [System.Drawing.Imaging.ImageFormat]::Png)
    # 出错提示框、简单窗口的标题也一样：看顶部色块在不在，才算真的打开了新窗口
    if (-not $SkipTray) {
        $c = $b.GetPixel([int]($b.Width / 2), 45)
        if ([Math]::Abs($c.R - $Head.R) -gt 12 -or [Math]::Abs($c.G - $Head.G) -gt 12 -or [Math]::Abs($c.B - $Head.B) -gt 12) { throw "$File 顶部颜色不对（$c）：打开的不是新窗口" }
        Write-Host "::notice::$File $($b.Width)x$($b.Height)"
    }
    $g.Dispose(); $b.Dispose()
    [void][Win]::PostMessage($h, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) # WM_CLOSE
    Start-Sleep -Milliseconds 800
    if (-not $p.HasExited) { & taskkill.exe /T /F /PID $p.Id 2>&1 | Out-Null }
    Write-Host "ok $File"
}

$conf = Join-Path $Kit 'config'
$utf8 = New-Object Text.UTF8Encoding($false)
if (-not (Test-Path (Join-Path $conf 'config.yaml'))) { Copy-Item (Join-Path $conf 'config.template.yaml') (Join-Path $conf 'config.yaml') }
$nodes = '{"nodes":[' +
    '{"name":"香港家宽","type":"socks5","server":"198.51.100.9","port":1080,"username":"home","password":"sample-pass","dialer":"香港组"},' +
    '{"name":"自己的 VPS","type":"vless","server":"203.0.113.20","port":443,"uuid":"00000000-0000-4000-8000-000000000009","sni":"www.example.com","realityKey":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","realityShortId":"0123abcd","flow":"xtls-rprx-vision"},' +
    '{"name":"东京 AnyTLS","type":"anytls","server":"jp.example.com","port":8443,"password":"sample-pass","sni":"jp.example.com"}]}'
[IO.File]::WriteAllText((Join-Path $conf 'private\custom-nodes.json'), $nodes, $utf8)
$core = Join-Path $Kit 'bin\mihomo.exe'
if (-not (Test-Path $core)) { [IO.File]::WriteAllText($core, 'stub') } # 导入窗口只看有没有这个文件

$theme = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
New-Item -Path $theme -Force -ErrorAction SilentlyContinue | Out-Null
foreach ($t in 'light', 'dark') {
    $Head = [System.Drawing.ColorTranslator]::FromHtml($Colors.$t.head)
    Set-ItemProperty -Path $theme -Name AppsUseLightTheme -Type DWord -Value $(if ($t -eq 'light') { 1 } else { 0 })
    Save-Window 'custom-node.cmd' $(if ($SkipTray) { '自建节点 · 自己的 IP / 服务器' } else { '自建节点' }) "node-$t.png"
    [System.Windows.Forms.Clipboard]::SetText("https://sub.example.com/api/v1/client/subscribe?token=0123456789abcdef`r`nvless://00000000-0000-4000-8000-000000000001@192.0.2.1:443?security=tls&sni=a.example.com#香港 01`r`ntrojan://sample@192.0.2.2:443?sni=b.example.com#US-01")
    Save-Window 'import-subscription.cmd' '导入订阅 / 节点' "import-$t.png"
}
