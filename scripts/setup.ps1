# 图形安装包（mihomo-kit-setup.exe）在后台调用：放好文件之后收尾、给当前用户装托盘和助手、卸载。全程没有窗口。
#   -Action finish    [-NodesFile <文件>] -Result <文件>   管理员：补齐文件 → 写进节点 → 注册并启动服务
#   -Action user                                          登录的那个用户：托盘开机自启、启动托盘和助手
#   -Action uninstall [-Purge]                            管理员：停服务、注销自启、还原系统设置
# 进度写成 @@1、@@2……，向导照着换成人看的话；结果写进 -Result，一行一个「键=值」。
param(
    [Parameter(Mandatory = $true)][ValidateSet('finish', 'user', 'uninstall')][string]$Action,
    [string]$NodesFile = '',
    [string]$Result = '',
    [switch]$Purge
)
. "$PSScriptRoot\common.ps1"

$TrayExe = Join-Path $Root 'tray\MihomoTray.exe'
$TrayLnk = 'mihomo 托盘管家.lnk'   # 和 tray\build.ps1 用同一个名字，老用户不会多出一个图标
$RunKey  = 'Software\Microsoft\Windows\CurrentVersion\Run'
$notes = New-Object System.Collections.Generic.List[string]

function Step([int]$n) { Write-Host "@@$n" }

# 跑套件自己的脚本（子进程，免得它的 exit 把我们带走）。返回退出码和最后一条失败原因
function Invoke-KitScript([string]$Name, [string[]]$More = @()) {
    $r = Invoke-Native 'powershell.exe' (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $PSScriptRoot $Name), '-NoPause') + $More)
    $r.Output | ForEach-Object { Write-Host (Protect-LogLine ([string]$_)) }
    $why = @($r.Output | Where-Object { [string]$_ -match '\[失败\]\s*(.+)$' } | ForEach-Object { ([string]$_ -replace '^.*\[失败\]\s*', '') }) | Select-Object -Last 1
    return [pscustomobject]@{ Ok = ($r.ExitCode -eq 0); Why = $(if ($why) { Protect-LogLine $why } else { "$Name 退出码 $($r.ExitCode)" }) }
}

# 坐在电脑前的那个用户。普通账户装软件时，确认框里输的可能是另一个管理员的密码，两者不是同一个人
function Get-DesktopUserSid {
    try {
        $id = (Get-Process -Id $PID).SessionId
        $e = Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" | Where-Object { $_.SessionId -eq $id } | Select-Object -First 1
        if ($e) { return [string](Invoke-CimMethod -InputObject $e -MethodName GetOwnerSid).Sid }
    } catch { }
    return ''
}

# 助手和托盘以普通用户身份跑，要能读写这个目录
function Grant-DesktopUser {
    $sid = Get-DesktopUserSid
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    if (-not $sid) { $sid = $me }
    [void](Invoke-Native 'icacls.exe' @($Root, '/grant', "*${sid}:(OI)(CI)M", '/Q'))
    if ($sid -ne $me) {
        # 这三处只给了管理员和装它的人，补上真正用它的人
        foreach ($p in $ConfigFile, $PrivDir, $BackupDir) {
            if (Test-Path -LiteralPath $p -PathType Leaf) { [void](Invoke-Native 'icacls.exe' @($p, '/grant', "*${sid}:M", '/Q')) }
            elseif (Test-Path -LiteralPath $p) { [void](Invoke-Native 'icacls.exe' @($p, '/grant', "*${sid}:(OI)(CI)M", '/T', '/Q')) }
        }
    }
}

function Stop-Tray {
    Get-Process -Name MihomoTray -ErrorAction SilentlyContinue |
        Where-Object { try { $_.Path -ieq $TrayExe } catch { $false } } | Stop-Process -Force -ErrorAction SilentlyContinue
}

# 有没有能用的节点：导入过的，或 nodes.yaml 里真的填了
function Test-AnyNodes {
    if (Test-SubscriptionMode) { return $true }
    if (@(Get-ImportedProviderEntries).Count -gt 0) { return $true }
    $p = Join-Path $PrivDir 'nodes.yaml'
    if (-not (Test-Path -LiteralPath $p)) { return $false }
    $t = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8)
    return (@(Find-PlaceholdersInText $t).Count -eq 0 -and @(Get-SubscriptionNodeNamesFromText $t).Count -gt 0)
}

function Set-TunOff {
    $t = [regex]::Replace((Get-ConfigText), '(?m)^(tun:[^\n]*\n(?:[ \t]+[^\n]*\n|[ \t]*\r?\n)*?[ \t]+enable:[ \t]*)true', '${1}false')
    Write-ConfigTextSafely $t
}

function Install-Finish {
    $fresh = -not (Test-Path -LiteralPath $ConfigFile)

    Step 1
    $r = Invoke-KitScript 'prepare.ps1'
    if (-not $r.Ok) { throw "文件没有补齐：$($r.Why)" }
    foreach ($f in $MihomoExe, $WinSWExe, (Join-Path $ConfDir 'ui\index.html')) {
        if (-not (Test-Path -LiteralPath $f)) { throw "缺少 $f" }
    }

    Step 2
    if ($NodesFile -and (Test-Path -LiteralPath $NodesFile) -and -not [string]::IsNullOrWhiteSpace([IO.File]::ReadAllText($NodesFile, [Text.Encoding]::UTF8))) {
        $r = Invoke-KitScript 'import-subscription.ps1' @('-File', $NodesFile, '-Append', '-Yes', '-NoRestart')
        if (-not $r.Ok) { $notes.Add("粘贴的内容没有导入：$($r.Why)。装好后在渡光面板里再粘贴一次就行") }
    }
    if ($fresh) {
        # 没填的示例换成空文件，内核才起得来；没有节点时先不接管网络，等用户在面板里填好再开
        [void](Reset-UnfilledPrivateFiles (Join-Path $HistoryDir 'install-unfilled'))
        if (-not (Test-AnyNodes)) { [void](Set-TunOff) }
    }
    $any = Test-AnyNodes
    # 第一次打开渡光面板时出现新手引导（助手看完就删）
    if ($fresh) { [IO.File]::WriteAllText((Join-Path $Root '.welcome'), '') }

    Step 3
    [void](Protect-PrivateRuntime)
    Grant-DesktopUser

    Step 4
    $more = @('-SkipProbe')
    if (-not $any) { $more += '-KeepSystemProxy' }
    $r = Invoke-KitScript 'install-service.ps1' $more
    if (-not $r.Ok) { throw "系统服务没有装好：$($r.Why)" }
    return $any
}

# WScript.Shell 只认系统代码页里有的字：英文 Windows 上中文文件名存不了也读不出，所以一律经临时的英文名转一道
function Get-LnkTarget([string]$Path) {
    $tmp = Join-Path $env:TEMP ('kit-' + [guid]::NewGuid().ToString('N') + '.lnk')
    try {
        Copy-Item -LiteralPath $Path -Destination $tmp -Force
        return [string](New-Object -ComObject WScript.Shell).CreateShortcut($tmp).TargetPath
    } catch { return '' } finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
}

function Install-User {
    Start-KitHelper
    $tmp = Join-Path $env:TEMP ('kit-' + [guid]::NewGuid().ToString('N') + '.lnk')
    $s = (New-Object -ComObject WScript.Shell).CreateShortcut($tmp)
    $s.TargetPath = $TrayExe
    $s.WorkingDirectory = Split-Path -Parent $TrayExe
    $s.IconLocation = (Join-Path $Root 'panel-icon.ico') + ',0'
    $s.Description = 'mihomo-kit'
    $s.Save()
    Move-Item -LiteralPath $tmp -Destination (Join-Path ([Environment]::GetFolderPath('Startup')) $TrayLnk) -Force
    if (Test-IsAdmin) { Start-Process -FilePath 'explorer.exe' -ArgumentList (Format-WindowsArgument $TrayExe) }
    else { Start-Process -FilePath $TrayExe -WorkingDirectory (Split-Path -Parent $TrayExe) }
}

function Uninstall-Kit {
    Step 1
    Stop-Tray
    # 系统代理指着本套件的才关，别人的不动。当前登录的每个用户都看一遍
    $ours = '127.0.0.1:' + (Get-MixedPort)
    foreach ($h in @(Get-ChildItem Registry::HKEY_USERS -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^S-1-5-21-[\d-]+$' })) {
        $hive = 'Registry::HKEY_USERS\' + $h.PSChildName
        $inet = "$hive\Software\Microsoft\Windows\CurrentVersion\Internet Settings"
        $cur = Get-ItemProperty -Path $inet -ErrorAction SilentlyContinue
        if ($cur -and $cur.ProxyEnable -eq 1 -and [string]$cur.ProxyServer -eq $ours) { Set-ItemProperty -Path $inet -Name ProxyEnable -Value 0 }
        $run = Get-ItemProperty -Path "$hive\$RunKey" -ErrorAction SilentlyContinue
        if ($run -and [string]$run.'mihomo-kit' -like "*$Root\*") { Remove-ItemProperty -Path "$hive\$RunKey" -Name 'mihomo-kit' -ErrorAction SilentlyContinue }
    }
    try { Update-WinInetProxySettings } catch { }

    Step 2
    $r = Invoke-KitScript 'uninstall-service.ps1'
    if (-not $r.Ok) { $notes.Add("服务没有注销干净：$($r.Why)，重启电脑后会消失") }

    Step 3
    # 关过 IPv6 / Teredo 的，按当时的记录还原
    if (Test-Path -LiteralPath (Join-Path $BackupDir 'system-state.json')) {
        $r = Invoke-KitScript 'system-tweaks.ps1' @('-Revert')
        if (-not $r.Ok) { $notes.Add("IPv6 设置没能还原：$($r.Why)") }
    }
    # 快捷方式：只删指向本目录的
    $dirs = @([Environment]::GetFolderPath('CommonDesktopDirectory'))
    foreach ($u in @(Get-ChildItem (Split-Path -Parent $env:PUBLIC) -Directory -Force -ErrorAction SilentlyContinue)) {
        $dirs += Join-Path $u.FullName 'Desktop'
        $dirs += Join-Path $u.FullName 'AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup'
    }
    $dirs += [Environment]::GetFolderPath('Desktop')
    foreach ($d in ($dirs | Where-Object { $_ } | Select-Object -Unique)) {
        foreach ($f in @(Get-ChildItem -LiteralPath $d -Filter '*.lnk' -ErrorAction SilentlyContinue)) {
            if ((Get-LnkTarget $f.FullName) -like "$Root\*") { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
        }
    }
    # 还占着文件的都请走
    foreach ($n in 'kit', 'mihomo-kit', 'mihomo', 'mihomo-service') {
        Get-Process -Name $n -ErrorAction SilentlyContinue | Where-Object { try { $_.Path -like "$Root\*" } catch { $false } } |
            Stop-Process -Force -ErrorAction SilentlyContinue
    }
    if ($Purge) { Start-Sleep -Milliseconds 500 }
}

$out = New-Object System.Collections.Generic.List[string]
$exitCode = 1
Start-RunLog "setup-$Action"
try {
    switch ($Action) {
        'finish'    { $out.Add('nodes=' + $(if (Install-Finish) { '1' } else { '0' })) }
        'user'      { Install-User }
        'uninstall' { Uninstall-Kit }
    }
    $out.Add('ok=1')
    $exitCode = 0
}
catch {
    $why = (Protect-LogLine $_.Exception.Message) -replace '\s+', ' '
    Write-Fail $why
    $out.Add("error=$why")
}
finally {
    Stop-RunLog
    foreach ($n in $notes) { $out.Add('note=' + ($n -replace '\s+', ' ')) }
    if ($Result) { [IO.File]::WriteAllLines($Result, $out, (New-Object Text.UTF8Encoding($true))) }
}
exit $exitCode
