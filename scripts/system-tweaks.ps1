# 系统层调整：关闭物理网卡的 IPv6 和 Teredo，防止 IPv6 流量绕过 TUN。
#   -Apply   关闭（会记录原状态到 backup\system-state.json）
#   -Revert  按记录恢复
# 执行时 Wi-Fi 可能短暂断开几秒。
param([switch]$Apply, [switch]$Revert, [switch]$NoPause)
. "$PSScriptRoot\common.ps1"
Invoke-SelfElevate -ScriptPath $PSCommandPath -BoundParams $PSBoundParameters
Start-RunLog 'system-tweaks'

$StateFile = Join-Path $BackupDir 'system-state.json'

function Get-TeredoType {
    $r = Invoke-Native 'netsh.exe' @('interface', 'teredo', 'show', 'state')
    $line = $r.Output | Where-Object { $_ -match '^\s*(Type|类型)\s*:' } | Select-Object -First 1
    if ($line) { return ($line -split ':', 2)[1].Trim() }
    return 'unknown'
}

function Show-State {
    Write-Title '当前状态'
    Get-NetAdapter -Physical -ErrorAction SilentlyContinue | ForEach-Object {
        $b = Get-NetAdapterBinding -Name $_.Name -ComponentID ms_tcpip6 -ErrorAction SilentlyContinue
        $state = '未知'
        if ($b) { if ($b.Enabled) { $state = '开启' } else { $state = '关闭' } }
        Write-Info ("{0,-16} IPv6: {1}" -f $_.Name, $state)
    }
    Write-Info ("Teredo: {0}" -f (Get-TeredoType))
}

$exitCode = 1
try {
    if (-not $Apply -and -not $Revert) {
        Show-State
        Write-Info ''
        Write-Info '用法：system-tweaks-apply.cmd   关闭 IPv6 与 Teredo'
        Write-Info '      system-tweaks-revert.cmd  恢复到调整前'
        $exitCode = 0
    }
    elseif ($Apply) {
        New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
        $adapters = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue)
        if (-not (Test-Path $StateFile)) {
            $state = [ordered]@{
                saved    = (Get-Date).ToString('s')
                teredo   = (Get-TeredoType)
                adapters = @($adapters | ForEach-Object {
                    $b = Get-NetAdapterBinding -Name $_.Name -ComponentID ms_tcpip6 -ErrorAction SilentlyContinue
                    [ordered]@{ name = $_.Name; ipv6 = [bool]($b -and $b.Enabled) }
                })
            }
            $state | ConvertTo-Json -Depth 4 | Set-Content -Path $StateFile -Encoding UTF8
            Write-Ok "原状态已记录到 $StateFile"
        } else {
            # 保留已有网卡的原始记录，同时补录新增物理网卡的当前 IPv6 状态
            $existing = Get-Content -Path $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
            $mergedAdapters = New-Object System.Collections.Generic.List[object]
            $seenNames = @{}
            foreach ($ea in @($existing.adapters)) {
                if ($null -ne $ea -and $ea.name) {
                    $mergedAdapters.Add([ordered]@{ name = [string]$ea.name; ipv6 = [bool]$ea.ipv6 })
                    $seenNames[[string]$ea.name] = $true
                }
            }
            $added = 0
            foreach ($a in $adapters) {
                if (-not $seenNames.ContainsKey($a.Name)) {
                    $b = Get-NetAdapterBinding -Name $a.Name -ComponentID ms_tcpip6 -ErrorAction SilentlyContinue
                    $mergedAdapters.Add([ordered]@{ name = $a.Name; ipv6 = [bool]($b -and $b.Enabled) })
                    $seenNames[$a.Name] = $true
                    $added++
                }
            }
            if ($added -gt 0) {
                $updatedState = [ordered]@{
                    saved    = $existing.saved
                    teredo   = $existing.teredo
                    adapters = @($mergedAdapters)
                }
                $updatedState | ConvertTo-Json -Depth 4 | Set-Content -Path $StateFile -Encoding UTF8
                Write-Ok "已有原状态记录，已追加记录 $added 块新物理网卡"
            } else {
                Write-Ok '已有原状态记录，保留不覆盖'
            }
        }
        $hadErr = $false
        Write-Title '关闭物理网卡 IPv6'
        foreach ($a in $adapters) {
            try {
                Disable-NetAdapterBinding -Name $a.Name -ComponentID ms_tcpip6 -ErrorAction Stop
                Write-Ok $a.Name
            } catch {
                Write-Warn2 ("{0} 关闭 IPv6 失败：{1}" -f $a.Name, $_.Exception.Message)
                $hadErr = $true
            }
        }
        Write-Title '关闭 Teredo'
        $tr = Invoke-Native 'netsh.exe' @('interface', 'teredo', 'set', 'state', 'disabled')
        if ($tr.ExitCode -eq 0) { Write-Ok 'Teredo 已关闭' }
        else { Write-Warn2 ("关闭 Teredo 失败（退出码 {0}）：{1}" -f $tr.ExitCode, ($tr.Output -join ' ')); $hadErr = $true }
        Show-State
        Write-Warn2 '另请手动关闭浏览器的“使用安全 DNS”（Chrome/Edge：设置 → 隐私和安全 → 安全）'
        if (-not $hadErr) { $exitCode = 0 }
    }
    elseif ($Revert) {
        if (-not (Test-Path $StateFile)) { throw "没有找到原状态记录 $StateFile，无法自动恢复" }
        $state = Get-Content -Path $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $hadErr = $false
        Write-Title '恢复网卡 IPv6'
        foreach ($a in @($state.adapters)) {
            if ($a -and $a.ipv6) {
                try {
                    Enable-NetAdapterBinding -Name $a.name -ComponentID ms_tcpip6 -ErrorAction Stop
                    Write-Ok "$($a.name) 已恢复开启"
                } catch {
                    Write-Warn2 ("{0} 恢复 IPv6 失败：{1}" -f $a.name, $_.Exception.Message)
                    $hadErr = $true
                }
            }
        }
        Write-Title '恢复 Teredo'
        $teredoTarget = Resolve-TeredoRevertState ([string]$state.teredo)
        $tr = Invoke-Native 'netsh.exe' @('interface', 'teredo', 'set', 'state', $teredoTarget)
        if ($tr.ExitCode -eq 0) { Write-Ok "Teredo 已恢复为 $teredoTarget" }
        else { Write-Warn2 ("恢复 Teredo 失败（退出码 {0}）：{1}" -f $tr.ExitCode, ($tr.Output -join ' ')); $hadErr = $true }
        if (-not $hadErr) {
            Remove-Item $StateFile -Force
            $exitCode = 0
        } else {
            Write-Warn2 "部分恢复项存在异常，保留原状态文件 $StateFile 以便重试"
        }
        Show-State
    }
}
catch { Write-Fail $_.Exception.Message }
finally { Wait-Close -NoPause:$NoPause }
exit $exitCode
