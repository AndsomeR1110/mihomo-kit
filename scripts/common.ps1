# 公共定义与函数。所有脚本都先 dot-source 本文件。
# 兼容 Windows PowerShell 5.1；本文件及所有 .ps1 必须保存为 UTF-8 with BOM，否则中文会乱码。

$ErrorActionPreference = 'Stop'

# 控制台统一 UTF-8：新开的窗口代码页是 GBK(936)，curl 等外部程序的 UTF-8 输出会被按 GBK 解成乱码
try {
    [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
    $OutputEncoding = [Console]::OutputEncoding
} catch { }

$Root        = Split-Path -Parent $PSScriptRoot
$BinDir      = Join-Path $Root 'bin'
$ConfDir     = Join-Path $Root 'config'
$PrivDir     = Join-Path $ConfDir 'private'
$LogDir      = Join-Path $Root 'logs'
$ScriptLogDir = Join-Path $LogDir 'scripts'
$BackupDir   = Join-Path $Root 'backup'
$AppliedDir  = Join-Path $BackupDir 'applied'
$LastGoodDir = Join-Path $BackupDir 'last-good'
$HistoryDir  = Join-Path $BackupDir 'history'
$MihomoExe   = Join-Path $BinDir 'mihomo.exe'
$WinSWExe    = Join-Path $BinDir 'mihomo-service.exe'
$ConfigFile  = Join-Path $ConfDir 'config.yaml'
$HelperCli   = Join-Path $BinDir 'kit.exe'          # 本机助手的命令行
$HelperExe   = Join-Path $BinDir 'mihomo-kit.exe'   # 本机助手的后台程序（没有窗口）
$ServiceName = 'mihomo'

# ---------- 下载文件的 SHA-256 ----------
# 与 scripts\trusted-assets.sha256 保持一致（测试会比对）。写在脚本里而不只放清单文件：
# 旧版 update.cmd 只复制 *.ps1，升级上来的用户照样有摘要可用。
$TrustedAssetHashes = @{
    'mihomo-windows-amd64-v1.19.32.zip' = '1ac84e795b5b915446e20139677fb6cc013a0778e876e8d4c96f994750b4c4a3'
    'mihomo-windows-amd64.exe'          = 'beb9878924d7bd38c67176b441ab5e668cc378bfe751c8dc8fef3eb5aaf566d5'
    'WinSW-x64.exe'                     = '05b82d46ad331cc16bdc00de5c6332c1ef818df8ceefcd49c726553209b3a0da'
}

# 文件存在、清单里有这一项且 SHA-256 一致才返回 $true
function Test-TrustedAsset([string]$File, [string]$Name) {
    $pin = $TrustedAssetHashes[$Name]
    if (-not $pin -or -not (Test-Path -LiteralPath $File -PathType Leaf)) { return $false }
    $hash = (Get-FileHash -LiteralPath $File -Algorithm SHA256 -ErrorAction Stop).Hash
    return ($hash -ieq $pin)
}

# 更新中心换过内核时，会把新内核的摘要记在 data\kernel.json。现在的 mihomo.exe 就是它装的那个才返回版本号
function Get-UpdatedKernelVersion {
    try {
        $j = [IO.File]::ReadAllText((Join-Path $Root 'data\kernel.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
        if ([string]$j.sha256 -match '^[0-9a-f]{64}$' -and
            (Get-FileHash -LiteralPath $MihomoExe -Algorithm SHA256 -ErrorAction Stop).Hash -ieq $j.sha256) { return [string]$j.version }
    } catch { }
    return $null
}

function Assert-TrustedAsset([string]$File, [string]$Name) {
    if (-not (Test-TrustedAsset $File $Name)) {
        throw "SHA-256 校验失败：$Name（文件可能被篡改或下载不完整），未使用该文件"
    }
}

# ---------- 版本 ----------
$VersionFile = Join-Path $Root 'VERSION'
function Get-KitVersion {
    try {
        if (Test-Path $VersionFile) { return ([IO.File]::ReadAllText($VersionFile, [Text.Encoding]::UTF8)).Trim() }
    } catch { }
    return 'unknown'
}

function Compare-KitVersion([string]$Current, [string]$Remote) {
    if ([string]::IsNullOrWhiteSpace($Current) -or [string]::IsNullOrWhiteSpace($Remote)) { return $null }
    $mCur = [regex]::Match($Current.Trim(), '^v?(\d+(?:\.\d+){1,3})')
    $mRem = [regex]::Match($Remote.Trim(), '^v?(\d+(?:\.\d+){1,3})')
    if (-not $mCur.Success -or -not $mRem.Success) { return $null }
    try {
        $vCur = [version]$mCur.Groups[1].Value
        $vRem = [version]$mRem.Groups[1].Value
        return $vCur.CompareTo($vRem)
    } catch { return $null }
}

function Test-UpdateRootFileAllowed([string]$FileName) {
    if ([string]::IsNullOrWhiteSpace($FileName)) { return $false }
    if ($FileName -match '(?i)^[^\\/]+\.cmd$') { return $true }
    $allowed = @(
        'VERSION', 'CHANGELOG.md', 'README.md',
        'AGENT-INSTALL.md', 'AGENT-PROMPT.txt',
        'panel-icon.ico', 'panel-icon-off.ico', 'panel-icon.svg'
    )
    return ($allowed -contains $FileName)
}

function Resolve-TeredoRevertState([string]$SavedState) {
    if ([string]::IsNullOrWhiteSpace($SavedState)) { return 'default' }
    $s = $SavedState.Trim().ToLowerInvariant()
    if ($s -match '^(?:disabled|禁用|已禁用)(?:\s*\(.*\))?$') { return 'disabled' }
    if ($s -match '^(?:enterpriseclient|企业客户端)(?:\s*\(.*\))?$') { return 'enterpriseclient' }
    if ($s -match '^(?:natawareclient|client|客户端)(?:\s*\(.*\))?$') { return 'client' }
    if ($s -match '^(?:default|默认)(?:\s*\(.*\))?$') { return 'default' }
    return 'default'
}

# ---------- 编码与参数转义 ----------
function ConvertFrom-Utf8Bytes([byte[]]$Bytes) {
    if ($null -eq $Bytes -or $Bytes.Length -eq 0) { return '' }
    $offset = 0
    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) {
        $offset = 3
    }
    return [Text.Encoding]::UTF8.GetString($Bytes, $offset, $Bytes.Length - $offset)
}

function Get-SystemAnsiCodePage {
    try {
        if (-not ('MihomoKit.CodePageNative' -as [type])) {
            Add-Type -Namespace 'MihomoKit' -Name 'CodePageNative' -MemberDefinition @'
[DllImport("kernel32.dll")]
public static extern uint GetACP();
'@ -ErrorAction Stop
        }
        $acp = [int][MihomoKit.CodePageNative]::GetACP()
        if ($acp -gt 0) { return $acp }
    } catch { }
    try {
        $regAcp = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Nls\CodePage' -Name 'ACP' -ErrorAction Stop).ACP
        $parsed = 0
        if ([int]::TryParse([string]$regAcp, [ref]$parsed) -and $parsed -gt 0) { return $parsed }
    } catch { }
    try {
        $acp = [System.Globalization.CultureInfo]::InstalledUICulture.TextInfo.ANSICodePage
        if ($acp -gt 0) { return $acp }
    } catch { }
    return 0
}

function Get-AnsiEncoding {
    $acp = Get-SystemAnsiCodePage
    if ($acp -eq 65001) {
        return (New-Object Text.UTF8Encoding($false))
    }
    if ($acp -gt 0) {
        try { return [Text.Encoding]::GetEncoding($acp) } catch {
            try {
                $prov = [type]::GetType('System.Text.CodePagesEncodingProvider, System.Text.Encoding.CodePages')
                if ($prov) {
                    [Text.Encoding]::RegisterProvider($prov::Instance)
                    return [Text.Encoding]::GetEncoding($acp)
                }
            } catch { }
        }
    }
    return [Text.Encoding]::Default
}

function Format-WindowsArgument([string]$Value) {
    if ($null -eq $Value -or $Value.Length -eq 0) { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    $slashes = 0
    for ($i = 0; $i -lt $Value.Length; $i++) {
        $ch = $Value[$i]
        if ($ch -eq '\') {
            $slashes++
        } elseif ($ch -eq '"') {
            if ($slashes -gt 0) { [void]$sb.Append('\', $slashes * 2); $slashes = 0 }
            [void]$sb.Append('\"')
        } else {
            if ($slashes -gt 0) { [void]$sb.Append('\', $slashes); $slashes = 0 }
            [void]$sb.Append($ch)
        }
    }
    if ($slashes -gt 0) { [void]$sb.Append('\', $slashes * 2) }
    [void]$sb.Append('"')
    return $sb.ToString()
}

# ---------- 凭据脱敏 ----------
function Protect-SecretUrl {
    param(
        [string]$Url,
        [switch]$Strict
    )
    if ([string]::IsNullOrWhiteSpace($Url)) { return '' }
    $trimmed = $Url.Trim()
    $uri = $null
    if ([Uri]::TryCreate($trimmed, [UriKind]::Absolute, [ref]$uri) -and ($uri.Scheme -eq 'http' -or $uri.Scheme -eq 'https')) {
        $prefix = $uri.Scheme + '://'
        if (-not [string]::IsNullOrEmpty($uri.UserInfo)) { $prefix += '***@' }
        $prefix += $uri.Authority

        $path = $uri.AbsolutePath
        $mShort = [regex]::Match($path, '^(.*/u/)([^/]+)(.*)$', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        if ($mShort.Success) {
            $tok = $mShort.Groups[2].Value
            if ($tok -eq '***' -or ($tok.Length -eq 5 -and $tok[4] -eq [char]0x2026)) {
                $kept = $tok
            } else {
                $kept = if ($tok.Length -gt 6) { $tok.Substring(0, 4) + '…' } else { '***' }
            }
            $path = $mShort.Groups[1].Value + $kept
        } else {
            $segs = $path -split '/'
            $sensitiveParents = @('u', 's', 'sub', 'subscribe', 'token', 'secret', 'key', 'link', 'clash', 'mihomo')
            $staticSafeSegments = @('api', 'v1', 'v2', 'v3', 'client', 'u', 's', 'sub', 'subscribe', 'token', 'secret', 'key', 'link', 'clash', 'mihomo', 'nodes', 'proxy', 'proxies', 'config', 'yaml')
            for ($i = 1; $i -lt $segs.Length; $i++) {
                $seg = $segs[$i]
                if ([string]::IsNullOrEmpty($seg)) { continue }
                if ($seg -eq '***' -or ($seg.Length -eq 5 -and $seg[4] -eq [char]0x2026)) { continue }
                $prev = $segs[$i - 1].ToLowerInvariant()
                $isAfterSensitive = ($sensitiveParents -contains $prev)
                $isLongToken = ($seg.Length -ge 20 -and $seg -notmatch '\.' -and $seg -match '^[A-Za-z0-9_-]+$' -and $seg -match '[0-9]')
                $isStrictSecret = ($Strict -and ($staticSafeSegments -notcontains $seg.ToLowerInvariant()))
                if ($isAfterSensitive -or $isLongToken -or $isStrictSecret) {
                    $segs[$i] = if ($seg.Length -gt 6) { $seg.Substring(0, 4) + '…' } else { '***' }
                }
            }
            $path = ($segs -join '/')
        }

        $query = ''
        if (-not [string]::IsNullOrEmpty($uri.Query) -and $uri.Query.Length -gt 1) {
            $pairs = $uri.Query.Substring(1) -split '&'
            $maskedPairs = @()
            foreach ($pair in $pairs) {
                if ([string]::IsNullOrEmpty($pair)) { continue }
                $eq = $pair.IndexOf('=')
                if ($eq -gt 0) { $maskedPairs += ($pair.Substring(0, $eq) + '=***') }
                else { $maskedPairs += '***' }
            }
            if ($maskedPairs.Count -gt 0) { $query = '?' + ($maskedPairs -join '&') }
        }

        $frag = if (-not [string]::IsNullOrEmpty($uri.Fragment)) { '#***' } else { '' }
        return ($prefix + $path + $query + $frag)
    }

    $fallback = $trimmed -replace '(?i)([a-z][a-z0-9+.-]*://)[^/@\s]+@', '$1***@'
    $fallback = [regex]::Replace($fallback, '(?i)(/u/)([^/\s]+).*', {
        param($m)
        $tok = $m.Groups[2].Value
        if ($tok -eq '***' -or ($tok.Length -eq 5 -and $tok[4] -eq [char]0x2026)) {
            return $m.Groups[1].Value + $tok
        }
        $kept = if ($tok.Length -gt 6) { $tok.Substring(0, 4) + '…' } else { '***' }
        return $m.Groups[1].Value + $kept
    })
    $fallback = $fallback -replace '([?&][^=&\s]+=)[^&\s#]+', '$1***'
    $fallback = $fallback -replace '#.*$', '#***'
    return $fallback
}

function Protect-LogLine([string]$Line) {
    if ([string]::IsNullOrEmpty($Line)) { return $Line }
    # 分享链接整条都是凭据（密码 / UUID / 密钥都在里面）：只留协议名
    $Line = [regex]::Replace($Line, '(?i)\b(vless|vmess|trojan|ssr?|hysteria2?|hy2|tuic|anytls|mierus|wireguard|wg)://[^\s"''<>)\]]+', '$1://***')
    $out = [regex]::Replace($Line, '(?i)(?:https?|socks[45]h?)://[^\s"''<>)\]]+', {
        param($m)
        $raw = $m.Value
        $trail = ''
        if ($raw -match '([.,;\\]+)$') {
            $trail = $Matches[1]
            $raw = $raw.Substring(0, $raw.Length - $trail.Length)
        }
        return (Protect-SecretUrl $raw) + $trail
    })
    $out = [regex]::Replace($out, '(?i)((?<![A-Za-z0-9_])(?:\\["'']|["''])?authorization(?:\\["'']|["''])?\s*[:=]\s*(?:\\["'']|["''])?bearer\s+)((?:[^"''\\\s,;}\]]|\\(?!["'']))+)', '$1***')
    $out = [regex]::Replace($out, '(?i)(\bbearer\s+)([A-Za-z0-9._~+/=-]{8,})', '$1***')
    $secretKey = '(?:token|secret|password|passwd|apikey|api_key|api-key|sub_token|access_token)'
    $keyLead   = '(?<![A-Za-z0-9_])(?:\\["'']|["''])?' + $secretKey + '(?:\\["'']|["''])?\s*[:=]\s*'
    # 1) Go-escaped quoted values inside msg="..." (e.g. secret=\"val\" or \"secret\":\"val\")
    $out = [regex]::Replace($out, '(?i)(' + $keyLead + '\\")(?:\\\\\\"|\\\\\\\\|\\\\[^"\\]|\\[^"\\]|[^"\\])*(\\")', '$1***$2')
    $out = [regex]::Replace($out, '(?i)(' + $keyLead + '\\'')(?:\\\\\\''|\\\\\\\\|\\\\[^''\\]|\\[^''\\]|[^''\\])*(\\'')', '$1***$2')
    # 2) Standard double- and single-quoted values (including values with spaces)
    $out = [regex]::Replace($out, '(?i)(' + $keyLead + '")(?:[^"\\]|\\.)*(")', '$1***$2')
    $out = [regex]::Replace($out, '(?i)(' + $keyLead + ''')(?:[^''\\]|\\.)*('')', '$1***$2')
    # 3) Unquoted values (stopping before quotes, escaped quotes, whitespace, '&', or delimiters)
    $out = [regex]::Replace($out, '(?i)(' + $keyLead + ')(?!["'']|\\["''])((?:[^"''\\\s,&;}\]]|\\(?!["'']))+)', '$1***')
    return $out
}

function Protect-TranscriptLine([string]$Line) {
    if ([string]::IsNullOrEmpty($Line)) { return $Line }
    $out = [regex]::Replace($Line, '(?i)((?:^|[\s"''&(;])-(?:url|proxy|text)(?:\s+|:\s*))(?:"((?:[^"\\]|\\.)*)"|''([^'']*)''|([^\s"''<>)\];]+))', {
        param($m)
        $prefix = $m.Groups[1].Value
        $quote = ''
        $val = ''
        if ($m.Groups[2].Success) { $quote = '"'; $val = $m.Groups[2].Value }
        elseif ($m.Groups[3].Success) { $quote = "'"; $val = $m.Groups[3].Value }
        else {
            $val = $m.Groups[4].Value
            if ($val -match '^-[A-Za-z]') { return $m.Value }
        }
        if ([string]::IsNullOrWhiteSpace($val)) { return $m.Value }
        $masked = if ($prefix -match '(?i)-text') { '***' } elseif ($val -match '(?i)^[a-z][a-z0-9+.-]*://') { Protect-SecretUrl $val -Strict } else { '***' }
        return ($prefix + $quote + $masked + $quote)
    })
    $out = [regex]::Replace($out, '(?i)(?:https?|socks[45]h?)://[^\s"''<>)\]]+', {
        param($m)
        $raw = $m.Value
        $trail = ''
        if ($raw -match '([.,;\\]+)$') {
            $trail = $Matches[1]
            $raw = $raw.Substring(0, $raw.Length - $trail.Length)
        }
        return (Protect-SecretUrl $raw -Strict) + $trail
    })
    return (Protect-LogLine $out)
}

function Protect-TranscriptText([string]$Text) {
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    $nl = if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $hadTrailingNewline = ($Text -match '\r?\n$')
    $rawLines = ($Text -replace "`r`n", "`n" -replace "`r", "`n") -split "`n"
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($l in $rawLines) { $lines.Add($l) }
    if ($hadTrailingNewline -and $lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq '') {
        $lines.RemoveAt($lines.Count - 1)
    }

    # Unwrap Start-Transcript console-width line wraps on Host Application header & long URLs before redacting
    $unwrapped = New-Object System.Collections.Generic.List[string]
    $i = 0
    while ($i -lt $lines.Count) {
        if ($lines[$i] -match '^\*{10,}$') {
            $end = -1
            for ($j = $i + 1; $j -lt [Math]::Min($lines.Count, $i + 60); $j++) {
                if ($lines[$j] -match '^\*{10,}$') { $end = $j; break }
            }
            if ($end -gt ($i + 5)) {
                $psVerIdx = -1
                for ($j = $i + 1; $j -lt $end; $j++) {
                    if ($lines[$j] -match '^PSVersion\s*:') { $psVerIdx = $j; break }
                }
                if ($psVerIdx -gt ($i + 2)) {
                    $pidIdx = $psVerIdx - 1
                    if ($lines[$pidIdx] -notmatch '^[^:/\\]+:\s*\d+\s*$') { $pidIdx = -1 }

                    $hostStart = -1
                    $searchLimit = if ($pidIdx -gt 0) { $pidIdx } else { $psVerIdx }
                    for ($j = $i + 1; $j -lt $searchLimit; $j++) {
                        if ($lines[$j] -match '^(?:Host Application|主机应用程序)\s*:') { $hostStart = $j; break }
                    }
                    if ($hostStart -lt 0 -and $pidIdx -gt ($i + 2)) {
                        for ($j = $pidIdx - 1; $j -gt ($i + 1); $j--) {
                            if ($lines[$j] -match '\(Microsoft Windows' -or $lines[$j] -match '^Machine\s*:') {
                                if (($j + 1) -lt $pidIdx) { $hostStart = $j + 1 }
                                break
                            }
                        }
                    }

                    $unwrapped.Add($lines[$i])
                    $j = $i + 1
                    while ($j -lt $end) {
                        if ($j -eq $hostStart -and $searchLimit -gt $hostStart) {
                            $joined = ''
                            for ($k = $hostStart; $k -lt $searchLimit; $k++) {
                                $joined += $lines[$k]
                            }
                            $unwrapped.Add($joined)
                            $j = $searchLimit
                        } else {
                            $unwrapped.Add($lines[$j])
                            $j++
                        }
                    }
                    $unwrapped.Add($lines[$end])
                    $i = $end + 1
                    continue
                }
            }
        }

        $cur = $lines[$i]
        while (($i + 1) -lt $lines.Count -and
               $lines[$i].Length -ge 50 -and
               $cur -match '(?i)(?:https?|socks[45]h?)://[^\s"''<>)\]]+$' -and
               $lines[$i + 1] -match '^[^\s*]' -and
               $lines[$i + 1] -notmatch '^(?:PS>|== |\+\s|At\s|所在位置\s)') {
            $cur += $lines[$i + 1]
            $i++
        }
        $unwrapped.Add($cur)
        $i++
    }

    $sanitized = New-Object System.Collections.Generic.List[string]
    foreach ($line in $unwrapped) {
        $sanitized.Add((Protect-TranscriptLine $line))
    }

    $result = ($sanitized -join $nl)
    if ($hadTrailingNewline) { $result += $nl }
    return $result
}

function Protect-TranscriptFile([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path)) { return }
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            $bytes = [IO.File]::ReadAllBytes($Path)
            $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
            $text = ConvertFrom-Utf8Bytes $bytes
            $sanitized = Protect-TranscriptText $text
            [IO.File]::WriteAllText($Path, $sanitized, (New-Object Text.UTF8Encoding($hasBom)))
            return
        } catch {
            if ($attempt -lt 3) { Start-Sleep -Milliseconds 50 }
        }
    }
}

# ---------- 订阅模式 ----------
# config\private\subscription.txt 里放一行订阅链接（https://…）即进入订阅模式：
# 节点改为在线订阅拉取，不再需要 nodes.yaml（面板分发的 token 订阅即用此方式）
$SubscriptionFile = Join-Path $PrivDir 'subscription.txt'

function ConvertFrom-SubscriptionFileText([string]$Text) {
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $clean = $Text.TrimStart([char]0xFEFF)
    $rawLines = ($clean -replace "`r`n", "`n" -replace "`r", "`n") -split "`n"
    $lines = @()
    foreach ($l in $rawLines) {
        $t = $l.Trim()
        if ($t.Length -eq 0 -or $t.StartsWith('#')) { continue }
        $lines += $t
    }
    if ($lines.Count -ne 1) { return $null }
    $u = $lines[0]
    if ($u -notmatch '^https?://[^\s\x00-\x1F\x7F]+$') { return $null }
    $parsed = $null
    if (-not [Uri]::TryCreate($u, [UriKind]::Absolute, [ref]$parsed)) { return $null }
    if ($parsed.Scheme -ne 'http' -and $parsed.Scheme -ne 'https') { return $null }
    if ([string]::IsNullOrWhiteSpace($parsed.Host)) { return $null }
    return $u
}

function Test-SubscriptionMode {
    if (-not (Test-Path $SubscriptionFile)) { return $false }
    try {
        $u = ConvertFrom-SubscriptionFileText ([IO.File]::ReadAllText($SubscriptionFile, [Text.Encoding]::UTF8))
        return (-not [string]::IsNullOrEmpty($u))
    } catch { return $false }
}

function Get-SubscriptionUrl {
    if (-not (Test-Path $SubscriptionFile)) { throw '找不到 config\private\subscription.txt' }
    $u = ConvertFrom-SubscriptionFileText ([IO.File]::ReadAllText($SubscriptionFile, [Text.Encoding]::UTF8))
    if (-not $u) {
        throw 'config\private\subscription.txt 格式无效：应只包含一行以 http:// 或 https:// 开头的订阅链接（不要换行或夹杂其他文字）'
    }
    return $u
}

# 需要一起备份/回滚的文件（相对 config 目录）；订阅模式下 nodes.yaml 换成 subscription.txt
function Get-ManagedFiles {
    $f = @('config.yaml', 'private\infra-direct.yaml')
    if (Test-SubscriptionMode) { $f += 'private\subscription.txt' }
    else { $f += 'private\nodes.yaml' }
    $f += @(Get-ImportedRelPaths)
    return $f
}

# 出口实测地址
$ProbeDirect  = 'https://myip.ipip.net'                    # 国内直连，返回本机直连 IP
$ProbeDefault = 'https://www.cloudflare.com/cdn-cgi/trace'  # 走“默认出口”
$ProbeAI      = 'https://claude.ai/cdn-cgi/trace'           # 走“美国组”
$Probe204     = 'https://www.gstatic.com/generate_204'

# ---------- 输出 ----------
function Write-Title([string]$Text) { Write-Host ''; Write-Host "== $Text" -ForegroundColor Cyan }
function Write-Ok([string]$Text)    { Write-Host "  [OK]   $Text" -ForegroundColor Green }
function Write-Warn2([string]$Text) { Write-Host "  [注意] $Text" -ForegroundColor Yellow }
function Write-Fail([string]$Text)  { Write-Host "  [失败] $Text" -ForegroundColor Red }
function Write-Info([string]$Text)  { Write-Host "  $Text" }

# ---------- 权限与运行记录 ----------
function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p  = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# 非管理员时，以管理员身份在新窗口重新运行当前脚本（会弹出 UAC），然后退出当前进程
function Invoke-SelfElevate {
    param([string]$ScriptPath, [System.Collections.IDictionary]$BoundParams)
    if (Test-IsAdmin) { return }
    $argParts = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Format-WindowsArgument $ScriptPath)
    )
    if ($BoundParams) {
        foreach ($key in $BoundParams.Keys) {
            $val = $BoundParams[$key]
            if ($val -is [System.Management.Automation.SwitchParameter]) {
                if ($val.IsPresent) { $argParts += "-$key" }
            } elseif ($val -is [bool]) {
                if ($val) { $argParts += "-$key" }
            } else {
                $argParts += "-$key"
                $argParts += (Format-WindowsArgument ([string]$val))
            }
        }
    }
    $argString = ($argParts -join ' ')
    Write-Host '需要管理员权限，正在请求提权（请在弹窗中点“是”）……' -ForegroundColor Yellow
    try {
        $proc = Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $argString -Wait -PassThru
        if ($proc) { exit $proc.ExitCode }
        exit 0
    } catch {
        Write-Host '已取消提权，脚本未执行。' -ForegroundColor Red
        exit 1
    }
}

# 每次运行写一份记录到 logs\scripts\，方便 agent 或事后查看（支持子脚本嵌套调用，避免提前结束父脚本记录）
function Start-RunLog([string]$Name) {
    if ($null -eq $global:MihomoKitRunLogDepth) { $global:MihomoKitRunLogDepth = 0 }
    if ($global:MihomoKitRunLogDepth -gt 0) {
        $global:MihomoKitRunLogDepth++
        return
    }
    if (-not (Test-Path $ScriptLogDir)) { New-Item -ItemType Directory -Path $ScriptLogDir -Force | Out-Null }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $path = Join-Path $ScriptLogDir "$Name-$stamp.log"
    try {
        Start-Transcript -Path $path -Force | Out-Null
        $global:MihomoKitRunLogDepth = 1
        $global:MihomoKitRunLogPath = $path
    } catch {
        $global:MihomoKitRunLogPath = $null
    }
}

function Stop-RunLog {
    if ($null -eq $global:MihomoKitRunLogDepth -or $global:MihomoKitRunLogDepth -le 0) { return }
    $global:MihomoKitRunLogDepth--
    if ($global:MihomoKitRunLogDepth -eq 0) {
        $logPath = $global:MihomoKitRunLogPath
        $global:MihomoKitRunLogPath = $null
        try { Stop-Transcript | Out-Null } catch { }
        try {
            if (-not [string]::IsNullOrWhiteSpace($logPath) -and (Test-Path -LiteralPath $logPath)) {
                Protect-TranscriptFile -Path $logPath
            }
        } catch { }
    }
}

function Wait-Close([switch]$NoPause) {
    Stop-RunLog
    if (-not $NoPause) {
        Write-Host ''
        Read-Host '按回车键关闭窗口' | Out-Null
    }
}

# ---------- 运行外部程序（避免 PowerShell 5.1 把 stderr 当成异常） ----------
function Invoke-Native {
    param([string]$FilePath, [string[]]$Arguments)
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & $FilePath @Arguments 2>&1 | ForEach-Object { "$_" }
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $old
    }
    return [pscustomobject]@{ ExitCode = $code; Output = @($out) }
}

# ---------- 下载（GitHub 直连 / gh-proxy 镜像自动切换） ----------
$GhMirror  = 'https://gh-proxy.com/'
$ZashboardUrl = 'https://github.com/Zephyruso/zashboard/releases/latest/download/dist.zip'

# 指定 -Proxy 时优先直连，未指定时国内网络优先走 gh-proxy.com 镜像、失败回退直连；先下到 .part 再原子替换。
# 给了 $Pin（trusted-assets 里的名字）时，SHA-256 不一致的下载直接丢弃，换下一个来源。
function Get-RemoteFile([string]$Url, [string]$OutFile, [string]$Pin = '', [string]$Proxy = '', [int]$MaxTimeSec = 300) {
    $urls = if ($Proxy) { @($Url, ($GhMirror + $Url)) } else { @(($GhMirror + $Url), $Url) }
    $part = "$OutFile.part"
    foreach ($u in $urls) {
        if (Test-Path $part) { Remove-Item $part -Force -ErrorAction SilentlyContinue }
        $a = @('-sSL', '--fail', '--retry', '1', '--connect-timeout', '8', '--max-time', "$MaxTimeSec",
               '--speed-limit', '10240', '--speed-time', '30', '-o', $part)
        if ($Proxy) { $a += @('-x', $Proxy) }
        $a += $u
        $r = Invoke-Native 'curl.exe' $a
        if ($r.ExitCode -eq 0 -and (Test-Path $part) -and (Get-Item $part).Length -gt 0) {
            if ($Pin -and -not (Test-TrustedAsset $part $Pin)) {
                Write-Warn2 ("{0} 的 SHA-256 与固定摘要不一致，已丢弃：{1}" -f $Pin, ([uri]$u).Host)
                Remove-Item $part -Force -ErrorAction SilentlyContinue
                continue
            }
            Move-Item -Path $part -Destination $OutFile -Force
            return $true
        }
        if (Test-Path $part) { Remove-Item $part -Force -ErrorAction SilentlyContinue }
    }
    return $false
}

# 发布页 SHA256SUMS.txt 里某个文件的摘要。只问 GitHub 本站，不走镜像；拿不到返回 $null
function Get-ReleaseSha256([string]$SumsUrl, [string]$Name, [string]$Proxy = '') {
    foreach ($p in @($Proxy, '') | Select-Object -Unique) {
        $a = @('-sSL', '--fail', '--connect-timeout', '8', '--max-time', '20')
        if ($p) { $a += @('-x', $p) }
        $r = Invoke-Native 'curl.exe' ($a + $SumsUrl)
        if ($r.ExitCode -ne 0) { continue }
        foreach ($l in @($r.Output)) {
            if ([string]$l -match '^([0-9A-Fa-f]{64})\s+\*?(\S+)\s*$' -and $Matches[2] -ceq $Name) { return $Matches[1] }
        }
    }
    return $null
}

# zashboard 上游最新版本号（GitHub 的 releases/latest 跳转到 .../tag/vX.Y.Z）；查不到返回 $null，不影响下载
function Get-ZashboardLatestTag([string]$Proxy = '') {
    $a = @('-sI', '--connect-timeout', '6', '--max-time', '12')
    if ($Proxy) { $a += @('-x', $Proxy) }
    $a += 'https://github.com/Zephyruso/zashboard/releases/latest'
    try {
        $r = Invoke-Native 'curl.exe' $a
        foreach ($l in @($r.Output)) {
            if ([string]$l -match '(?i)^location:\s*\S*/releases/tag/(v\d+\.\d+\.\d+)\s*$') { return $Matches[1] }
        }
    } catch { }
    return $null
}

# zashboard 发布包解压后的目录里，真正放 index.html 的那一层（dist\ 或根目录）；找不到返回 $null
function Find-PanelDistDir([string]$ExtractDir) {
    foreach ($c in @((Join-Path $ExtractDir 'dist'), $ExtractDir)) {
        if (Test-Path -LiteralPath (Join-Path $c 'index.html') -PathType Leaf) { return $c }
    }
    return $null
}

# ---------- 读配置 ----------
# 运行中的 config.yaml 不进仓库（含面板密钥与订阅地址），第一次用时从 config.template.yaml 复制一份。
# 已有 config.yaml 一律不动。返回是否新建了。
function Initialize-RuntimeConfig {
    if (Test-Path -LiteralPath $ConfigFile -PathType Leaf) { return $false }
    $tpl = Join-Path $ConfDir 'config.template.yaml'
    if (-not (Test-Path -LiteralPath $tpl -PathType Leaf)) { throw '缺少 config\config.template.yaml，套件文件不完整，请重新下载' }
    New-Item -ItemType Directory -Path $ConfDir -Force | Out-Null
    Copy-Item -LiteralPath $tpl -Destination $ConfigFile -ErrorAction Stop
    return $true
}

# ---------- 私有文件权限 ----------
# config.yaml（面板密钥、订阅地址）、private\（节点与订阅）、backup\（它们的副本）只给
# SYSTEM（服务）、Administrators 和当前用户读写，去掉从上级目录继承来的「所有已登录用户可读」。
# 用另一个管理员账号提权运行时，保留文件原所有者（解压套件的那个账户），不把他锁在外面。
function Set-PrivateAcl([string]$Path, [switch]$Directory) {
    $sidType = [Security.Principal.SecurityIdentifier]
    $sids = New-Object System.Collections.Generic.List[string]
    foreach ($s in @('S-1-5-18', 'S-1-5-32-544', [Security.Principal.WindowsIdentity]::GetCurrent().User.Value)) {
        if (-not $sids.Contains($s)) { $sids.Add($s) }
    }
    $owner = (Get-Acl -LiteralPath $Path -ErrorAction Stop).GetOwner($sidType)
    if ($owner -and ($owner.Value -like 'S-1-5-21-*' -or $owner.Value -like 'S-1-12-1-*') -and -not $sids.Contains($owner.Value)) {
        $sids.Add($owner.Value)
    }
    $acl = if ($Directory) { New-Object Security.AccessControl.DirectorySecurity } else { New-Object Security.AccessControl.FileSecurity }
    $acl.SetAccessRuleProtection($true, $false)
    $inherit = if ($Directory) { [Security.AccessControl.InheritanceFlags]'ContainerInherit,ObjectInherit' } else { [Security.AccessControl.InheritanceFlags]::None }
    foreach ($s in $sids) {
        $sid = New-Object Security.Principal.SecurityIdentifier($s)
        $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($sid, 'FullControl', $inherit, 'None', 'Allow')))
    }
    Set-Acl -LiteralPath $Path -AclObject $acl -ErrorAction Stop
}

# 收紧上面三处；目录里的链接（junction / 符号链接）不跟进去。
# FAT32/exFAT/网络盘不支持权限时只提示，不影响使用。成功返回 $true。
function Protect-PrivateRuntime {
    try {
        if (Test-Path -LiteralPath $ConfigFile -PathType Leaf) { Set-PrivateAcl $ConfigFile }
        foreach ($d in @($PrivDir, $BackupDir)) {
            if (-not (Test-Path -LiteralPath $d -PathType Container)) { continue }
            $pending = New-Object System.Collections.Generic.Stack[string]
            $pending.Push($d)
            while ($pending.Count -gt 0) {
                $dir = $pending.Pop()
                Set-PrivateAcl $dir -Directory
                foreach ($c in (Get-ChildItem -LiteralPath $dir -Force -ErrorAction Stop)) {
                    if ($c.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
                    if ($c.PSIsContainer) { $pending.Push($c.FullName) } else { Set-PrivateAcl $c.FullName }
                }
            }
        }
        return $true
    } catch {
        Write-Warn2 ('没能收紧私有文件的访问权限：{0}（FAT32/exFAT 盘或网络盘不支持，不影响使用）' -f $_.Exception.Message)
        return $false
    }
}

function Get-ShareableConfig([string]$Text) {
    # 给别人排查问题用的摘要：只输出白名单里、并且取值合法的几项，未知的值一律不回显，
    # 所以订阅地址、节点、密钥、服务器地址都不可能出现在结果里。
    $out = New-Object System.Collections.Generic.List[string]
    $out.Add('# mihomo-kit 配置摘要（只用于排查，不是可运行的配置，不含订阅、节点和密钥）')
    $ver = Get-KitVersion
    if ($ver -match '^\d+(\.\d+){1,3}$') { $out.Add("kit-version: $ver") }
    $rules = [ordered]@{
        'mixed-port'     = 'port'
        'allow-lan'      = 'bool'
        'ipv6'           = 'bool'
        'unified-delay'  = 'bool'
        'tcp-concurrent' = 'bool'
        'mode'           = 'rule|global|direct'
        'log-level'      = 'silent|error|warning|info|debug'
    }
    foreach ($key in $rules.Keys) {
        $m = [regex]::Match($Text, ('(?m)^' + [regex]::Escape($key) + ':[ \t]*"?([A-Za-z0-9]+)"?[ \t]*(?:#[^\r\n]*)?\r?$'))
        if (-not $m.Success) { continue }
        $v = $m.Groups[1].Value
        $kind = $rules[$key]
        if ($kind -eq 'port') {
            $port = 0
            if ([int]::TryParse($v, [ref]$port) -and $port -ge 1 -and $port -le 65535) { $out.Add("${key}: $port") }
        } elseif ($kind -eq 'bool') {
            if ($v -cin @('true', 'false')) { $out.Add("${key}: $v") }
        } elseif ($v -cin ($kind -split '\|')) { $out.Add("${key}: $v") }
    }
    return ,$out.ToArray()
}

function Get-ConfigText {
    # 还没生成 config.yaml 时只读模板（不写文件），例如 prepare 之前运行 doctor
    $src = if (Test-Path -LiteralPath $ConfigFile -PathType Leaf) { $ConfigFile } else { Join-Path $ConfDir 'config.template.yaml' }
    return [IO.File]::ReadAllText($src, [Text.Encoding]::UTF8)
}

function ConvertFrom-YamlScalar([string]$Raw) {
    if ($null -eq $Raw) { return '' }
    $s = $Raw.TrimStart()
    if ($s.Length -eq 0) { return '' }
    $first = $s[0]
    if ($first -eq '"') {
        $sb = New-Object System.Text.StringBuilder
        $escaped = $false
        for ($i = 1; $i -lt $s.Length; $i++) {
            $ch = $s[$i]
            if ($escaped) {
                switch -CaseSensitive ($ch) {
                    'n'  { [void]$sb.Append("`n") }
                    'r'  { [void]$sb.Append("`r") }
                    't'  { [void]$sb.Append("`t") }
                    '"'  { [void]$sb.Append('"') }
                    '\'  { [void]$sb.Append('\') }
                    default { [void]$sb.Append($ch) }
                }
                $escaped = $false
            } elseif ($ch -eq '\') {
                $escaped = $true
            } elseif ($ch -eq '"') {
                break
            } else {
                [void]$sb.Append($ch)
            }
        }
        return $sb.ToString()
    }
    if ($first -eq "'") {
        $sb = New-Object System.Text.StringBuilder
        for ($i = 1; $i -lt $s.Length; $i++) {
            $ch = $s[$i]
            if ($ch -eq "'") {
                if (($i + 1) -lt $s.Length -and $s[$i + 1] -eq "'") {
                    [void]$sb.Append("'")
                    $i++
                } else {
                    break
                }
            } else {
                [void]$sb.Append($ch)
            }
        }
        return $sb.ToString()
    }
    if ($s.StartsWith('#')) { return '' }
    $uncommented = [regex]::Replace($s, '\s+#.*$', '')
    return $uncommented.Trim()
}

function Get-ConfigValueFromText([string]$Text, [string]$Key, [string]$Default = '') {
    if ([string]::IsNullOrEmpty($Text)) { return $Default }
    $m = [regex]::Match($Text, "(?m)^$([regex]::Escape($Key))\s*:\s*([^\r\n]*)$")
    if (-not $m.Success) { return $Default }
    $raw = $m.Groups[1].Value.TrimStart()
    $val = ConvertFrom-YamlScalar $raw
    if ($val.Length -gt 0) { return $val }
    if ($raw -match '^(""|'''')') { return '' }
    return $Default
}

function Test-ValidHostToken([string]$HostName) {
    if ([string]::IsNullOrWhiteSpace($HostName)) { return $false }
    if ($HostName -match '[\s"''<>\\/\x00-\x1F\x7F%]') { return $false }
    $ip = $null
    if ([System.Net.IPAddress]::TryParse($HostName, [ref]$ip)) { return $true }
    return ($HostName -match '^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$')
}

function ConvertTo-ApiEndpointInfo([string]$Controller) {
    $c = if ([string]::IsNullOrWhiteSpace($Controller)) { '127.0.0.1:9097' } else { $Controller.Trim() }
    if ($c -match '[\s"''<>\\\x00-\x1F\x7F]') {
        throw "config.yaml 的 external-controller 包含非法字符：$Controller"
    }
    $c = $c -replace '(?i)^https?://', ''
    $c = $c -replace '/+$', ''
    if ($c.Contains('/')) {
        throw "config.yaml 的 external-controller 格式无效：$Controller"
    }

    $rawHost = ''
    $portStr = ''
    if ($c -match '^\[([^\]]+)\]:(\d+)$') {
        $rawHost = $Matches[1].Trim()
        $portStr = $Matches[2]
    } elseif ($c -match '^:(\d+)$') {
        $rawHost = '127.0.0.1'
        $portStr = $Matches[1]
    } elseif ($c -match '^([^:]+):(\d+)$') {
        $rawHost = $Matches[1].Trim()
        $portStr = $Matches[2]
    } else {
        throw "config.yaml 的 external-controller 格式无效：$Controller"
    }

    $apiPort = 0
    if (-not [int]::TryParse($portStr, [ref]$apiPort) -or $apiPort -lt 1 -or $apiPort -gt 65535) {
        throw "config.yaml 的 external-controller 端口无效（需在 1..65535）：$Controller"
    }

    if ($rawHost -eq '0.0.0.0' -or $rawHost -eq '*' -or $rawHost -eq '::' -or $rawHost -eq '0:0:0:0:0:0:0:0') {
        $rawHost = '127.0.0.1'
    }
    if (-not (Test-ValidHostToken $rawHost)) {
        throw "config.yaml 的 external-controller 主机名无效：$Controller"
    }

    $ip = $null
    $apiHost = $rawHost
    if ([System.Net.IPAddress]::TryParse($rawHost, [ref]$ip) -and $ip.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetworkV6) {
        $apiHost = '[{0}]' -f $ip.ToString()
    }

    return [pscustomobject]@{
        Host = $apiHost
        Port = $apiPort
        Base = ('http://{0}:{1}' -f $apiHost, $apiPort)
    }
}

function Get-PanelUrl([string]$ApiHost, [int]$ApiPort, [string]$Secret) {
    if ([string]::IsNullOrWhiteSpace($Secret) -or $Secret -eq '__API_SECRET__') {
        throw 'config.yaml 里没有有效的 secret（仍是空值或 __API_SECRET__ 占位符），请先运行 prepare.cmd'
    }
    if ($ApiPort -lt 1 -or $ApiPort -gt 65535) {
        throw "面板端口无效（需在 1..65535）：$ApiPort"
    }
    $hRaw = if ([string]::IsNullOrWhiteSpace($ApiHost)) { '127.0.0.1' } else { $ApiHost.Trim() }
    $hBare = $hRaw.Trim('[', ']')
    if ($hBare -eq '0.0.0.0' -or $hBare -eq '*' -or $hBare -eq '::' -or $hBare -eq '0:0:0:0:0:0:0:0') {
        $hBare = '127.0.0.1'
    }
    if (-not (Test-ValidHostToken $hBare)) {
        throw "面板主机名无效：$ApiHost"
    }
    $ip = $null
    $authorityHost = $hBare
    if ([System.Net.IPAddress]::TryParse($hBare, [ref]$ip) -and $ip.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetworkV6) {
        $hBare = $ip.ToString()
        $authorityHost = '[{0}]' -f $hBare
    }
    return ('http://{0}:{1}/ui/?hostname={2}&port={1}&secret={3}' -f `
        $authorityHost, $ApiPort, [uri]::EscapeDataString($hBare), [uri]::EscapeDataString($Secret))
}

function Get-ConfigValue([string]$Key, [string]$Default) {
    return (Get-ConfigValueFromText (Get-ConfigText) $Key $Default)
}

function Get-ApiEndpointInfo {
    return (ConvertTo-ApiEndpointInfo (Get-ConfigValue 'external-controller' '127.0.0.1:9097'))
}

function Get-ApiBase   { return (Get-ApiEndpointInfo).Base }
function Get-ApiHost   { return (Get-ApiEndpointInfo).Host }
function Get-ApiPort   { return (Get-ApiEndpointInfo).Port }
function Get-ApiSecret { return (Get-ConfigValue 'secret' '') }
function Get-MixedPort { return [int](Get-ConfigValue 'mixed-port' '7897') }

# ---------- API ----------
function Invoke-Api {
    param([string]$Path, [string]$Method = 'GET', [int]$TimeoutSec = 3, [string]$Body = $null)
    $uri = (Get-ApiBase) + $Path
    $req = [System.Net.HttpWebRequest]::Create($uri)
    $req.Method = $Method
    $req.Proxy = $null
    $req.Timeout = $TimeoutSec * 1000
    $req.ReadWriteTimeout = $TimeoutSec * 1000
    $req.KeepAlive = $false
    $secret = Get-ApiSecret
    if (-not [string]::IsNullOrEmpty($secret)) {
        $req.Headers.Add('Authorization', 'Bearer ' + $secret)
    }
    if (-not [string]::IsNullOrEmpty($Body)) {
        $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes($Body)
        $req.ContentType = 'application/json'
        $req.ContentLength = $bytes.Length
        $rs = $req.GetRequestStream()
        try { $rs.Write($bytes, 0, $bytes.Length) } finally { $rs.Dispose() }
    }
    $text = ''
    $resp = $req.GetResponse()
    try {
        $stream = $resp.GetResponseStream()
        if ($null -ne $stream) {
            try {
                $ms = New-Object System.IO.MemoryStream
                try {
                    $stream.CopyTo($ms)
                    $text = ConvertFrom-Utf8Bytes ($ms.ToArray())
                } finally {
                    $ms.Dispose()
                }
            } finally {
                $stream.Dispose()
            }
        }
    } finally {
        $resp.Close()
    }
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    return $text | ConvertFrom-Json
}

# 内核 API 报错时把它回的那句话取出来（{"message":"..."}），比「(400) 错误的请求」好懂
function Get-ApiErrorMessage($ErrorRecord) {
    $ex = $ErrorRecord.Exception
    while ($ex -and -not ($ex -is [System.Net.WebException]) -and $ex.InnerException) { $ex = $ex.InnerException }
    if ($ex -is [System.Net.WebException] -and $ex.Response) {
        try {
            $sr = New-Object IO.StreamReader($ex.Response.GetResponseStream(), [Text.Encoding]::UTF8)
            try { $body = $sr.ReadToEnd() } finally { $sr.Dispose() }
            $m = ($body | ConvertFrom-Json).message
            if ($m) { return [string]$m }
        } catch { }
    }
    return $ErrorRecord.Exception.Message
}

# 热加载：让运行中的内核重新读 config.yaml（PUT /configs，path 留空 = 它启动时用的那份）。
# 节点、订阅、分组的改动都能这样生效，不用重启服务，也不用管理员；已选的节点内核会记住。
# 返回 'reloaded' 或 'not-running'（API 不通）；内核拒绝时抛出它给的原因。
function Invoke-ConfigReload([int]$TimeoutSec = 30) {
    $alive = $false
    try { $v = Invoke-Api '/version' -TimeoutSec 2; $alive = [bool]($v -and $v.version) } catch { $alive = $false }
    if (-not $alive) { return 'not-running' }
    try { Invoke-Api '/configs' -Method 'PUT' -Body '{"path":"","payload":""}' -TimeoutSec $TimeoutSec | Out-Null }
    catch { throw ('内核没有接受新配置：' + (Get-ApiErrorMessage $_)) }
    return 'reloaded'
}

function Wait-Api([int]$TimeoutSec = 25) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        try {
            $v = Invoke-Api '/version'
            if ($v.version) { return $v.version }
        } catch { }
        Start-Sleep -Milliseconds 800
    }
    return $null
}

function Get-GroupNow([string]$Name) {
    try {
        $g = Invoke-Api ('/proxies/' + [uri]::EscapeDataString($Name))
        return $g.now
    } catch { return '?' }
}

# ---------- 出口实测 ----------
# 不加 -ViaMixedPort 时走系统路由（即 TUN），和真实应用看到的一致
function Invoke-Probe {
    param([string]$Url, [switch]$ViaMixedPort, [int]$TimeoutSec = 10)
    $args2 = @('-s', '--max-time', "$TimeoutSec", '-w', "`n__HTTP__%{http_code}")
    if ($ViaMixedPort) { $args2 += @('-x', ('http://127.0.0.1:{0}' -f (Get-MixedPort))) }
    else { $args2 += @('--noproxy', '*') }
    $args2 += $Url
    $r = Invoke-Native 'curl.exe' $args2
    $text = ($r.Output -join "`n")
    $code = '000'
    $m = [regex]::Match($text, '__HTTP__(\d{3})')
    if ($m.Success) { $code = $m.Groups[1].Value; $text = $text.Substring(0, $m.Index) }
    return [pscustomobject]@{ Code = $code; Body = $text.Trim() }
}

function Get-Trace {
    param([string]$Url, [switch]$ViaMixedPort)
    $r = Invoke-Probe -Url $Url -ViaMixedPort:$ViaMixedPort
    $ip = ''; $loc = ''
    foreach ($line in ($r.Body -split "`n")) {
        if ($line -like 'ip=*')  { $ip  = $line.Substring(3).Trim() }
        if ($line -like 'loc=*') { $loc = $line.Substring(4).Trim() }
    }
    return [pscustomobject]@{ Code = $r.Code; Ip = $ip; Loc = $loc }
}

function Test-Egress {
    $r = Invoke-Probe -Url $Probe204 -ViaMixedPort
    return ($r.Code -eq '204')
}

# ---------- 服务 ----------
function Get-MihomoService { return Get-Service -Name $ServiceName -ErrorAction SilentlyContinue }

function Start-MihomoService {
    Set-Service -Name $ServiceName -StartupType Automatic
    Start-Service -Name $ServiceName
}

function Stop-MihomoService {
    $svc = Get-MihomoService
    if ($svc -and $svc.Status -ne 'Stopped') {
        Stop-Service -Name $ServiceName -Force
        $svc.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(20))
    }
    # 兜底：服务停了但内核进程残留时强制结束（只针对本目录下的 mihomo.exe）
    Get-Process -Name 'mihomo' -ErrorAction SilentlyContinue | Where-Object {
        try { $_.Path -eq $MihomoExe } catch { $false }
    } | Stop-Process -Force -ErrorAction SilentlyContinue
}

function Get-MihomoMemoryMB {
    $p = Get-Process -Name 'mihomo' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($p) { return [math]::Round($p.WorkingSet64 / 1MB, 1) }
    return $null
}

function Test-VergeRunning {
    $names = @('clash-verge', 'verge-mihomo', 'verge-mihomo-alpha')
    return [bool](Get-Process -Name $names -ErrorAction SilentlyContinue)
}

# ---------- 本机助手 ----------
# 助手要以普通用户身份跑。提权的脚本里直接启动会让它带着管理员权限，所以交给桌面的 explorer 去开。
function Start-KitHelper {
    if (-not (Test-Path -LiteralPath $HelperExe)) { return }
    if (Test-IsAdmin) { Start-Process -FilePath 'explorer.exe' -ArgumentList (Format-WindowsArgument $HelperExe) }
    else { Start-Process -FilePath $HelperExe -WorkingDirectory $Root }
}

function Stop-KitHelper {
    if (Test-Path -LiteralPath $HelperCli) { [void](Invoke-Native $HelperCli @('stop')) }
}

# ---------- 系统代理 ----------
function Update-WinInetProxySettings {
    try {
        if (-not ('MihomoKit.WinInetNative' -as [type])) {
            Add-Type -Namespace 'MihomoKit' -Name 'WinInetNative' -MemberDefinition @'
[DllImport("wininet.dll", SetLastError = true)]
public static extern bool InternetSetOption(IntPtr hInternet, int dwOption, IntPtr lpBuffer, int dwBufferLength);
'@ -ErrorAction Stop
        }
        [void][MihomoKit.WinInetNative]::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0)
        [void][MihomoKit.WinInetNative]::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0)
    } catch { }
}

function Disable-SystemProxy {
    $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
    $cur = (Get-ItemProperty -Path $key -Name ProxyEnable -ErrorAction SilentlyContinue).ProxyEnable
    if ($cur -eq 1) {
        Set-ItemProperty -Path $key -Name ProxyEnable -Value 0
        Update-WinInetProxySettings
        return $true
    }
    return $false
}

# ---------- 配置检查 ----------
function Remove-YamlComments([string]$Text) {
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $lines = ($Text -replace "`r`n", "`n" -replace "`r", "`n") -split "`n"
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($line in $lines) {
        if ($line -match '^\s*#') {
            $out.Add('')
            continue
        }
        $inSingle = $false
        $inDouble = $false
        $escaped = $false
        $cut = -1
        for ($i = 0; $i -lt $line.Length; $i++) {
            $ch = $line[$i]
            if ($inDouble) {
                if ($escaped) { $escaped = $false }
                elseif ($ch -eq '\') { $escaped = $true }
                elseif ($ch -eq '"') { $inDouble = $false }
            } elseif ($inSingle) {
                if ($ch -eq "'") {
                    if (($i + 1) -lt $line.Length -and $line[$i + 1] -eq "'") { $i++ }
                    else { $inSingle = $false }
                }
            } else {
                if ($ch -eq '"') { $inDouble = $true }
                elseif ($ch -eq "'") { $inSingle = $true }
                elseif ($ch -eq '#' -and ($i -eq 0 -or [char]::IsWhiteSpace($line[$i - 1]))) {
                    $cut = $i
                    break
                }
            }
        }
        if ($cut -ge 0) { $out.Add($line.Substring(0, $cut)) }
        else { $out.Add($line) }
    }
    return ($out -join "`n")
}

function Find-PlaceholdersInText([string]$Text) {
    if ([string]::IsNullOrEmpty($Text)) { return @() }
    $clean = Remove-YamlComments $Text
    $seen = New-Object System.Collections.Generic.List[string]
    foreach ($m in [regex]::Matches($clean, '__[A-Z0-9_]+__')) {
        if (-not $seen.Contains($m.Value)) { $seen.Add($m.Value) }
    }
    return @($seen)
}

function Get-Placeholders {
    $found = @()
    foreach ($rel in (Get-ManagedFiles)) {
        $path = Join-Path $ConfDir $rel
        if (-not (Test-Path $path)) { $found += "缺少文件 config\$rel"; continue }
        $text = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
        foreach ($ph in (Find-PlaceholdersInText $text)) { $found += "config\$rel 中仍有占位符 $ph" }
    }
    return $found
}

# ---------- 订阅模式：改写 config.yaml ----------
function Get-FlowMappingNameValue([string]$Inner) {
    if ([string]::IsNullOrWhiteSpace($Inner)) { return $null }
    $len = $Inner.Length
    $i = 0
    $braceDepth = 0
    $bracketDepth = 0
    $inSingle = $false
    $inDouble = $false
    $escaped = $false
    $expectKey = $true

    while ($i -lt $len) {
        if ($expectKey -and $braceDepth -eq 0 -and $bracketDepth -eq 0 -and -not $inSingle -and -not $inDouble) {
            while ($i -lt $len -and [char]::IsWhiteSpace($Inner[$i])) { $i++ }
            if ($i -ge $len) { break }

            $key = $null
            $kStart = $i
            $ch = $Inner[$i]
            if ($ch -eq '"') {
                $i++
                $sb = New-Object System.Text.StringBuilder
                $kEsc = $false
                while ($i -lt $len) {
                    $c = $Inner[$i]
                    if ($kEsc) { [void]$sb.Append($c); $kEsc = $false }
                    elseif ($c -eq '\') { $kEsc = $true }
                    elseif ($c -eq '"') { $i++; break }
                    else { [void]$sb.Append($c) }
                    $i++
                }
                $key = $sb.ToString()
            } elseif ($ch -eq "'") {
                $i++
                $sb = New-Object System.Text.StringBuilder
                while ($i -lt $len) {
                    $c = $Inner[$i]
                    if ($c -eq "'") {
                        if (($i + 1) -lt $len -and $Inner[$i + 1] -eq "'") { [void]$sb.Append("'"); $i += 2; continue }
                        $i++; break
                    }
                    [void]$sb.Append($c)
                    $i++
                }
                $key = $sb.ToString()
            } else {
                while ($i -lt $len -and $Inner[$i] -ne ':' -and $Inner[$i] -ne ',' -and $Inner[$i] -ne '{' -and $Inner[$i] -ne '}') { $i++ }
                $key = $Inner.Substring($kStart, $i - $kStart).Trim()
            }

            while ($i -lt $len -and [char]::IsWhiteSpace($Inner[$i])) { $i++ }
            if ($i -lt $len -and $Inner[$i] -eq ':') {
                $i++
                while ($i -lt $len -and [char]::IsWhiteSpace($Inner[$i])) { $i++ }
                if ($key -ceq 'name') {
                    if ($i -ge $len) { return $null }
                    $rem = $Inner.Substring($i)
                    if ($rem.StartsWith('"') -or $rem.StartsWith("'")) {
                        return (ConvertFrom-YamlScalar $rem)
                    }
                    $endIdx = $rem.IndexOfAny([char[]]@(',', '}'))
                    $rawVal = if ($endIdx -ge 0) { $rem.Substring(0, $endIdx) } else { $rem }
                    return $rawVal.Trim()
                }
                $expectKey = $false
                continue
            } else {
                $expectKey = $false
                if ($i -eq $kStart) { $i++ }
                continue
            }
        }

        $ch = $Inner[$i]
        if ($inDouble) {
            if ($escaped) { $escaped = $false }
            elseif ($ch -eq '\') { $escaped = $true }
            elseif ($ch -eq '"') { $inDouble = $false }
            $i++
            continue
        }
        if ($inSingle) {
            if ($ch -eq "'") {
                if (($i + 1) -lt $len -and $Inner[$i + 1] -eq "'") { $i += 2; continue }
                $inSingle = $false
            }
            $i++
            continue
        }

        if ($ch -eq '"') { $inDouble = $true }
        elseif ($ch -eq "'") { $inSingle = $true }
        elseif ($ch -eq '{') { $braceDepth++ }
        elseif ($ch -eq '}') { if ($braceDepth -gt 0) { $braceDepth-- } }
        elseif ($ch -eq '[') { $bracketDepth++ }
        elseif ($ch -eq ']') { if ($bracketDepth -gt 0) { $bracketDepth-- } }
        elseif ($ch -eq ',' -and $braceDepth -eq 0 -and $bracketDepth -eq 0) { $expectKey = $true }
        $i++
    }
    return $null
}

function Get-SubscriptionNodeNamesFromText([string]$Text) {
    if ([string]::IsNullOrWhiteSpace($Text)) { return @() }
    $lines = ($Text -replace "`r`n", "`n" -replace "`r", "`n") -split "`n"
    $hasProxiesHeader = $false
    $startIdx = 0
    for ($i = 0; $i -lt $lines.Length; $i++) {
        if ($lines[$i] -match '^proxies\s*:\s*(?:#.*)?$') {
            $hasProxiesHeader = $true
            $startIdx = $i + 1
            break
        }
    }

    $names = New-Object System.Collections.Generic.List[string]
    $inBlockItem = $false
    $itemFoundName = $false
    $itemDashIndent = -1
    $itemKeyIndent = -1

    for ($i = $startIdx; $i -lt $lines.Length; $i++) {
        $line = $lines[$i]
        if ($line -match '^\s*(?:#.*)?$') { continue }

        if ($hasProxiesHeader) {
            if ($line -match '^[A-Za-z0-9_-]+\s*:') { break }
        } else {
            if ($line -match '^(?:proxy-groups|rules|rule-providers|dns|tun|sniffer)\s*:') { break }
        }

        if ($inBlockItem) {
            $leadLen = ($line -replace '^(\s*).*$', '$1').Length
            if ($leadLen -le $itemDashIndent) {
                $inBlockItem = $false
                $itemFoundName = $false
            } else {
                if ($itemKeyIndent -lt 0) { $itemKeyIndent = $leadLen }
                if (-not $itemFoundName -and $leadLen -eq $itemKeyIndent -and $line -match '^\s+(?:["'']?name["'']?)\s*:\s*(.+)$') {
                    $val = ConvertFrom-YamlScalar $Matches[1]
                    if (-not [string]::IsNullOrWhiteSpace($val)) { $names.Add($val) }
                    $itemFoundName = $true
                }
                continue
            }
        }

        if ($line -match '^\s*-\s*\{(.*)\}\s*(?:#.*)?$') {
            $val = Get-FlowMappingNameValue $Matches[1]
            if (-not [string]::IsNullOrWhiteSpace($val)) { $names.Add($val) }
        } elseif ($line -match '^(\s*)-\s+(?:["'']?name["'']?)\s*:\s*(.+)$') {
            $val = ConvertFrom-YamlScalar $Matches[2]
            if (-not [string]::IsNullOrWhiteSpace($val)) { $names.Add($val) }
            $inBlockItem = $true
            $itemFoundName = $true
            $itemDashIndent = $Matches[1].Length
            $itemKeyIndent = $Matches[1].Length + 2
        } elseif ($line -match '^((\s*)-\s+)(?:["'']?[A-Za-z0-9_-]+["'']?)\s*:') {
            $inBlockItem = $true
            $itemFoundName = $false
            $itemDashIndent = $Matches[2].Length
            $itemKeyIndent = $Matches[1].Length
        } elseif ($line -match '^(\s*)-\s*(?:#.*)?$') {
            $inBlockItem = $true
            $itemFoundName = $false
            $itemDashIndent = $Matches[1].Length
            $itemKeyIndent = -1
        }
    }

    return @($names)
}

# 直连拉一次订阅，提取节点名列表（拉不到返回 $null）
# ---------- 订阅响应头：更新间隔 / 流量 / 到期 / 成员页 ----------
# 面板（node-console 等）在订阅的响应头里带：profile-update-interval（小时）、
# subscription-userinfo（upload=…; download=…; total=…; expire=…）、profile-web-page-url（成员页）、profile-title。
# 导入主订阅时读一次：内核按服务端设的间隔自动更新；成员页地址等存进 private\subscription-meta.json，
# 托盘「订阅」菜单和 status 用。流量 / 到期由内核每次更新订阅时自己读，不靠这个文件。
$SubscriptionMetaFile = Join-Path $PrivDir 'subscription-meta.json'
$SubscriptionIntervalDefault = 86400

# curl -D 写出的响应头 → 小写键的哈希表；跟随跳转时有多段，只取最后一段
function ConvertFrom-HttpHeaderLines([string[]]$Lines) {
    $h = @{}
    foreach ($raw in @($Lines)) {
        $l = ([string]$raw).TrimEnd("`r")
        if ($l -match '^HTTP/\S+\s+\d{3}') { $h = @{}; continue }
        $i = $l.IndexOf(':')
        if ($i -le 0) { continue }
        $k = $l.Substring(0, $i).Trim().ToLowerInvariant()
        if ($k) { $h[$k] = $l.Substring($i + 1).Trim() }
    }
    return $h
}

function ConvertFrom-SubscriptionUserinfo([string]$Value) {
    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    $r = @{}
    foreach ($part in ($Value -split ';')) {
        if ($part -match '^\s*(upload|download|total|expire)\s*=\s*(\d{1,19})\s*$') {
            $n = [int64]0
            if ([int64]::TryParse($Matches[2], [ref]$n)) { $r[$Matches[1].ToLowerInvariant()] = $n }
        }
    }
    if ($r.Count -eq 0) { return $null }
    foreach ($k in @('upload', 'download', 'total', 'expire')) { if (-not $r.ContainsKey($k)) { $r[$k] = [int64]0 } }
    return [pscustomobject]@{ Upload = $r['upload']; Download = $r['download']; Total = $r['total']; Expire = $r['expire'] }
}

# 成员页地址只认 https、没有账号密码、没有空白和引号等字符，最长 512
function ConvertTo-SafeWebPageUrl([string]$Url) {
    if ([string]::IsNullOrWhiteSpace($Url)) { return '' }
    $u = $Url.Trim()
    if ($u.Length -gt 512 -or $u -notmatch '^https://[^\s\x00-\x1F\x7F"''<>`\\]+$') { return '' }
    $parsed = $null
    if (-not [Uri]::TryCreate($u, [UriKind]::Absolute, [ref]$parsed)) { return '' }
    if ($parsed.Scheme -ne 'https' -or [string]::IsNullOrEmpty($parsed.Host) -or -not [string]::IsNullOrEmpty($parsed.UserInfo)) { return '' }
    return $u
}

function ConvertFrom-ProfileTitle([string]$Value) {
    if ([string]::IsNullOrWhiteSpace($Value)) { return '' }
    $t = $Value.Trim()
    if ($t -match '^base64:(.+)$') {
        try { $t = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Matches[1].Trim())) } catch { return '' }
    }
    $t = ($t -replace '[\x00-\x1F\x7F]', '').Trim()
    if ($t.Length -gt 60) { $t = $t.Substring(0, 60) }
    return $t
}

# 响应头 → 更新间隔（秒，0 = 服务端没说）、成员页、标题、流量
function Get-SubscriptionHeaderInfo([hashtable]$Headers) {
    if ($null -eq $Headers) { $Headers = @{} }
    $interval = 0
    $hours = 0
    if ($Headers.ContainsKey('profile-update-interval') -and [int]::TryParse(([string]$Headers['profile-update-interval']).Trim(), [ref]$hours)) {
        if ($hours -ge 1 -and $hours -le 168) { $interval = $hours * 3600 }
    }
    return [pscustomobject]@{
        IntervalSec = $interval
        WebPage     = ConvertTo-SafeWebPageUrl ([string]$Headers['profile-web-page-url'])
        Title       = ConvertFrom-ProfileTitle ([string]$Headers['profile-title'])
        Usage       = ConvertFrom-SubscriptionUserinfo ([string]$Headers['subscription-userinfo'])
    }
}

# 拉一次订阅：节点名（归类地区组用）+ 响应头信息。拉不到返回 $null
function Get-SubscriptionFetch([string]$Url, [int]$TimeoutSec = 25) {
    $hdr = [IO.Path]::GetTempFileName()
    try {
        $r = Invoke-Native 'curl.exe' @('-sSL', '--fail', '-A', 'mihomo/1.19.32', '--max-time', "$TimeoutSec", '-D', $hdr, $Url)
        if ($r.ExitCode -ne 0) { return $null }
        $lines = @()
        if (Test-Path -LiteralPath $hdr) { $lines = [IO.File]::ReadAllLines($hdr) }
        return [pscustomobject]@{
            Names = (Get-NodeNamesFromSubscriptionContent ($r.Output -join "`n"))
            Info  = Get-SubscriptionHeaderInfo (ConvertFrom-HttpHeaderLines $lines)
        }
    } finally {
        Remove-Item -LiteralPath $hdr -Force -ErrorAction SilentlyContinue
    }
}

function Get-SubscriptionNodeNames([string]$Url, [int]$TimeoutSec = 25) {
    $f = Get-SubscriptionFetch $Url $TimeoutSec
    if ($null -eq $f) { return $null }
    return $f.Names
}

function Save-SubscriptionMeta($Info, [string]$Url) {
    $srcHost = ''
    $parsed = $null
    if ([Uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$parsed)) { $srcHost = $parsed.Host }
    $o = [ordered]@{
        host         = $srcHost
        title        = [string]$Info.Title
        web_page_url = [string]$Info.WebPage
        interval_sec = [int]$Info.IntervalSec
        saved_at     = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss')
    }
    New-Item -ItemType Directory -Path $PrivDir -Force | Out-Null
    [IO.File]::WriteAllText($SubscriptionMetaFile, ($o | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
}

function Read-SubscriptionMeta {
    if (-not (Test-Path -LiteralPath $SubscriptionMetaFile)) { return $null }
    try {
        $m = [IO.File]::ReadAllText($SubscriptionMetaFile, [Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($null -eq $m) { return $null }
        return [pscustomobject]@{
            Host    = [string]$m.host
            Title   = ConvertFrom-ProfileTitle ([string]$m.title)
            WebPage = ConvertTo-SafeWebPageUrl ([string]$m.web_page_url)
            IntervalSec = [int]$m.interval_sec
        }
    } catch { return $null }
}

# 流量单位和面板一致：1 GB = 10^9 字节
function Format-TrafficBytes([double]$Bytes) {
    $ci = [Globalization.CultureInfo]::InvariantCulture
    if ($Bytes -lt 0) { $Bytes = 0 }
    if ($Bytes -ge 1e12) { return [string]::Format($ci, '{0:0.00} TB', $Bytes / 1e12) }
    if ($Bytes -ge 1e9)  { return [string]::Format($ci, '{0:0.0} GB', $Bytes / 1e9) }
    if ($Bytes -ge 1e6)  { return [string]::Format($ci, '{0:0.0} MB', $Bytes / 1e6) }
    if ($Bytes -ge 1e3)  { return [string]::Format($ci, '{0:0} KB', $Bytes / 1e3) }
    return [string]::Format($ci, '{0:0} B', $Bytes)
}

function Format-IntervalText([int]$Seconds) {
    if ($Seconds -le 0) { return '' }
    if ($Seconds % 86400 -eq 0) { return ('{0} 天' -f ($Seconds / 86400)) }
    if ($Seconds % 3600 -eq 0) { return ('{0} 小时' -f ($Seconds / 3600)) }
    return ('{0} 分钟' -f [Math]::Max(1, [int]($Seconds / 60)))
}

# 一行流量 / 到期说明。$Usage：Upload / Download / Total / Expire（内核 subscriptionInfo 或响应头）
function Format-SubscriptionUsage($Usage, [datetime]$Now = (Get-Date)) {
    if ($null -eq $Usage) { return '' }
    $used = [double]$Usage.Upload + [double]$Usage.Download
    $total = [double]$Usage.Total
    $parts = @()
    if ($total -gt 0) {
        $head = '已用 {0} / 共 {1}' -f (Format-TrafficBytes $used), (Format-TrafficBytes $total)
        if ($used -ge $total) { $parts += ($head + '，已用完') }
        else { $parts += ('{0}，剩 {1}' -f $head, (Format-TrafficBytes ($total - $used))) }
    } else {
        $parts += ('已用 {0}' -f (Format-TrafficBytes $used))
    }
    $exp = [int64]$Usage.Expire
    if ($exp -gt 0) {
        $at = [DateTimeOffset]::FromUnixTimeSeconds($exp).ToLocalTime().DateTime
        $days = [int][Math]::Floor(($at.Date - $Now.Date).TotalDays)
        $day = $at.ToString('yyyy-MM-dd')
        if ($days -lt 0) { $parts += "已于 $day 到期" }
        elseif ($days -eq 0) { $parts += '今天到期' }
        else { $parts += ('{0} 到期（还有 {1} 天）' -f $day, $days) }
    }
    return ($parts -join '，')
}

# 内核 /providers/proxies/{name} 的 subscriptionInfo（字段 Upload / Download / Total / Expire）
function Get-ProviderUsage([string]$Name = 'nodes') {
    try { $p = Invoke-Api ('/providers/proxies/' + [Uri]::EscapeDataString($Name)) } catch { return $null }
    if ($null -eq $p -or $null -eq $p.subscriptionInfo) { return $null }
    $s = $p.subscriptionInfo
    return [pscustomobject]@{ Upload = [int64]$s.Upload; Download = [int64]$s.Download; Total = [int64]$s.Total; Expire = [int64]$s.Expire }
}

function Set-SubscriptionProviderInConfigText {
    param(
        [string]$ConfigText,
        [string]$Url,
        [object]$NodeNames = $null,
        [int]$IntervalSec = 0      # >0：按订阅响应头 profile-update-interval 设置自动更新间隔
    )
    $cleanUrl = ConvertFrom-SubscriptionFileText $Url
    if (-not $cleanUrl) {
        throw '订阅链接格式无效（必须为单行 http:// 或 https:// 地址）'
    }

    $crlfCount = ([regex]::Matches($ConfigText, "`r`n")).Count
    $bareLfCount = ([regex]::Matches($ConfigText, "(?<!`r)`n")).Count
    $nl = if ($crlfCount -gt $bareLfCount) { "`r`n" } else { "`n" }
    $hadTrailingNewline = ($ConfigText -match '\r?\n$')

    $rawLines = ($ConfigText -replace "`r`n", "`n" -replace "`r", "`n") -split "`n"
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($l in $rawLines) { $lines.Add($l) }
    if ($hadTrailingNewline -and $lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq '') {
        $lines.RemoveAt($lines.Count - 1)
    }

    # 1) 严格限定在顶层 proxy-providers -> nodes 区块内改写
    $ppStart = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^proxy-providers\s*:\s*(?:#.*)?$') { $ppStart = $i; break }
    }
    if ($ppStart -lt 0) { throw 'config.yaml 缺少 proxy-providers 段，无法切换订阅模式' }

    $ppEnd = $lines.Count
    for ($i = $ppStart + 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\S' -and -not $lines[$i].StartsWith('#')) { $ppEnd = $i; break }
    }

    $nodesStart = -1
    for ($i = $ppStart + 1; $i -lt $ppEnd; $i++) {
        if ($lines[$i] -match '^  nodes\s*:\s*(?:#.*)?$') { $nodesStart = $i; break }
    }
    if ($nodesStart -lt 0) { throw 'config.yaml 的 proxy-providers 下缺少 nodes 配置，无法切换订阅模式' }

    $nodesEnd = $ppEnd
    for ($i = $nodesStart + 1; $i -lt $ppEnd; $i++) {
        $l = $lines[$i]
        if ($l -match '^\s*(?:#.*)?$') { continue }
        if ($l -match '^(?:\S|  \S)') { $nodesEnd = $i; break }
    }

    $typeIdx = -1; $typeVal = ''
    $pathIdx = -1
    $urlIdx = -1; $existingUrl = ''
    $intervalIdx = -1
    for ($i = $nodesStart + 1; $i -lt $nodesEnd; $i++) {
        $l = $lines[$i]
        if ($l -match '^    type\s*:\s*(.+)$') { $typeIdx = $i; $typeVal = ConvertFrom-YamlScalar $Matches[1] }
        elseif ($l -match '^    path\s*:\s*(.+)$') { $pathIdx = $i }
        elseif ($l -match '^    url\s*:\s*(.+)$') { $urlIdx = $i; $existingUrl = ConvertFrom-YamlScalar $Matches[1] }
        elseif ($l -match '^    interval\s*:\s*(.+)$') { $intervalIdx = $i }
    }

    $yamlUrl = $cleanUrl.Replace('\', '\\').Replace('"', '\"')
    $urlChanged = $false

    $intervalChanged = $false
    if ($typeVal -eq 'file') {
        $newNodeLines = New-Object System.Collections.Generic.List[string]
        $newNodeLines.Add('    type: http')
        $newNodeLines.Add('    url: "' + $yamlUrl + '"')
        if ($IntervalSec -gt 0) { $newNodeLines.Add('    interval: ' + $IntervalSec) }
        elseif ($intervalIdx -lt 0) { $newNodeLines.Add('    interval: ' + $SubscriptionIntervalDefault) }
        $newNodeLines.Add('    path: ./private/subscription-cache.yaml')
        for ($i = $nodesStart + 1; $i -lt $nodesEnd; $i++) {
            if ($i -eq $typeIdx -or $i -eq $pathIdx -or $i -eq $urlIdx) { continue }
            if ($IntervalSec -gt 0 -and $i -eq $intervalIdx) { continue }
            $newNodeLines.Add($lines[$i])
        }
        $removeCount = $nodesEnd - ($nodesStart + 1)
        if ($removeCount -gt 0) { $lines.RemoveRange($nodesStart + 1, $removeCount) }
        $lines.InsertRange($nodesStart + 1, $newNodeLines)
        $urlChanged = $true
    } elseif ($typeVal -eq 'http') {
        if ($urlIdx -ge 0) {
            if ($existingUrl -cne $cleanUrl) {
                $lines[$urlIdx] = '    url: "' + $yamlUrl + '"'
                $urlChanged = $true
            }
        } else {
            $lines.Insert($typeIdx + 1, '    url: "' + $yamlUrl + '"')
            $urlChanged = $true
        }
        if ($IntervalSec -gt 0) {
            # url 可能刚插入了一行，重新找 nodes 区块里的 interval / url
            $iv = -1; $ul = -1; $end = $lines.Count
            for ($i = $nodesStart + 1; $i -lt $lines.Count; $i++) {
                $l = $lines[$i]
                if ($l -match '^\s*(?:#.*)?$') { continue }
                if ($l -match '^(?:\S|  \S)') { $end = $i; break }
                if ($l -match '^    interval\s*:\s*(.+?)\s*(?:#.*)?$') { $iv = $i; $ivVal = ConvertFrom-YamlScalar $Matches[1] }
                elseif ($l -match '^    url\s*:') { $ul = $i }
            }
            if ($iv -ge 0) {
                if ([string]$ivVal -ne [string]$IntervalSec) { $lines[$iv] = '    interval: ' + $IntervalSec; $intervalChanged = $true }
            } else {
                $at = if ($ul -ge 0) { $ul + 1 } else { $typeIdx + 1 }
                $lines.Insert($at, '    interval: ' + $IntervalSec)
                $intervalChanged = $true
            }
        }
    } else {
        throw 'config.yaml 的 proxy-providers.nodes 不是预期的 file/http 型，请手动检查后再试'
    }

    $resultText = ($lines -join $nl)
    if ($hadTrailingNewline) { $resultText += $nl }

    # 2) 按节点名维护香港组 / 美国组的 filter（一个都匹配不上就去掉，免得整组为空；有了再补回）
    $filterRemovedGroups = @()
    $filterRestoredGroups = @()
    $filterChanged = $false
    if ($null -ne $NodeNames) {
        $rf = Update-RegionFiltersInText $resultText @($NodeNames)
        $resultText = $rf.Text
        $filterChanged = $rf.Changed
        $filterRemovedGroups = $rf.Removed
        $filterRestoredGroups = $rf.Restored
    }

    $status = if ($urlChanged -or $intervalChanged -or $filterChanged) { 'updated' } else { 'already' }
    return [pscustomobject]@{
        Status               = $status
        Text                 = $resultText
        UrlChanged           = $urlChanged
        IntervalChanged      = $intervalChanged
        FilterChanged        = $filterChanged
        FilterRemovedGroups  = @($filterRemovedGroups)
        FilterRestoredGroups = @($filterRestoredGroups)
    }
}

# 把 config.yaml 的 nodes provider 换成在线订阅（file → http），并按订阅节点名有无 HK-/US- 前缀维护分组 filter
function Enable-SubscriptionProvider {
    param([switch]$ForceCheckFilters)
    $url = Get-SubscriptionUrl
    $text = Get-ConfigText

    if (-not $ForceCheckFilters) {
        $probeOnly = Set-SubscriptionProviderInConfigText -ConfigText $text -Url $url -NodeNames $null
        if ($probeOnly.Status -eq 'already') { return 'already' }
    }

    # 订阅里没有对应 HK-/US- 前缀时去掉该组 filter（否则组会是空的）；有前缀时自动恢复；保留 empty-fallback 防误直连
    # 顺带读响应头：面板设的更新间隔、成员页、流量 / 到期
    $fetch = Get-SubscriptionFetch $url
    $names = $null
    $interval = 0
    if ($null -eq $fetch) {
        Write-Warn2 '订阅暂时拉不到（稍后内核会自己再拉），本次跳过节点前缀检测'
    } else {
        $names = $fetch.Names
        $interval = $fetch.Info.IntervalSec
        Write-Info ("订阅节点数：{0}" -f $names.Count)
        $title = $fetch.Info.Title
        if ($title) { Write-Info "订阅名称：$title" }
        $usage = Format-SubscriptionUsage $fetch.Info.Usage
        if ($usage) { Write-Info "订阅流量：$usage" }
        if ($interval -gt 0) { Write-Ok ('按订阅服务端的设置，每 {0}自动更新一次订阅' -f (Format-IntervalText $interval)) }
        if ($fetch.Info.WebPage) { Write-Ok '订阅带了成员页地址：托盘「订阅」菜单里能直接打开' }
        try { Save-SubscriptionMeta $fetch.Info $url } catch { Write-Warn2 ('没能保存订阅信息：' + $_.Exception.Message) }
    }

    $res = Set-SubscriptionProviderInConfigText -ConfigText $text -Url $url -NodeNames $names -IntervalSec $interval
    if ($res.FilterRemovedGroups.Count -gt 0) {
        Write-Warn2 ("订阅里没有这些地区的节点，已取消分组过滤（组里是全部节点）：{0}" -f ($res.FilterRemovedGroups -join '、'))
    }
    if ($res.FilterRestoredGroups.Count -gt 0) {
        Write-Ok ("已按节点名自动归类：{0}" -f ($res.FilterRestoredGroups -join '、'))
    }

    if ($res.Status -eq 'already') { return 'already' }
    [IO.File]::WriteAllText($ConfigFile, $res.Text, (New-Object Text.UTF8Encoding($false)))
    return 'updated'
}

# mihomo -t 不检查 Hy2 证书指纹格式，这里补一道
function Find-FingerprintProblemsInText([string]$Text) {
    if ([string]::IsNullOrEmpty($Text)) { return @() }
    $clean = Remove-YamlComments $Text
    $bad = @()
    foreach ($m in [regex]::Matches($clean, '(?m)^\s*(?:-\s+)?fingerprint\s*:\s*(.+)$')) {
        $rawVal = ConvertFrom-YamlScalar $m.Groups[1].Value
        $hex = ($rawVal -replace ':', '').Trim()
        if ($hex -notmatch '^[0-9A-Fa-f]{64}$') { $bad += "证书指纹格式不对：$rawVal" }
    }
    return $bad
}

function Get-FingerprintProblems {
    if (Test-SubscriptionMode) { return @() }
    $path = Join-Path $PrivDir 'nodes.yaml'
    if (-not (Test-Path $path)) { return @() }
    $text = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
    return (Find-FingerprintProblemsInText $text)
}

function Test-MihomoConfig {
    $problems = @()
    $problems += Get-Placeholders
    $problems += Get-FingerprintProblems
    if ($problems.Count -gt 0) {
        return [pscustomobject]@{ Ok = $false; Lines = $problems }
    }
    $r = Invoke-Native $MihomoExe @('-t', '-d', $ConfDir)
    $ok = ($r.ExitCode -eq 0) -and (($r.Output -join "`n") -match 'test is successful')
    return [pscustomobject]@{ Ok = $ok; Lines = $r.Output }
}

# ---------- DNS 覆写 / 代理模式 ----------
# config.yaml 里整段 dns: 放在两个标记之间，由 dns-override 在 config\dns\off.yaml（出厂默认）与
# on.yaml（防 DNS 泄露）之间整段替换；同一个开关还管 tun.strict-route（on = true，off = false），两处一起改。
# 老版本生成的 config.yaml 没有标记：第一次切换时找到顶层 dns: 段，连同标记一起换掉。
$DnsSchemeDir   = Join-Path $ConfDir 'dns'
$DnsMarkerBegin = '# >>> dns-override >>>'
$DnsMarkerEnd   = '# <<< dns-override <<<'
$ProxyModeNames = [ordered]@{ rule = '规则模式'; global = '全局模式'; direct = '直连模式' }
$DnsStateNames  = @{ on = '开启（防 DNS 泄露）'; off = '关闭（出厂默认）'; custom = '自定义（与两份方案都不一致）'; missing = '找不到 dns: 段' }

function Split-ConfigLines([string]$Text) {
    return ,(($Text -replace "`r`n", "`n" -replace "`r", "`n") -split "`n")
}

function Join-ConfigLines([string[]]$Lines, [string]$Original) {
    $nl = if ($Original -match "`r`n") { "`r`n" } else { "`n" }
    return ($Lines -join $nl)
}

# 顶层 dns: 段在行数组里的位置：[Start, End)，不含段后的空行。找不到返回 $null。
# 段内是缩进行、空行；遇到顶格的注释或键就结束。
function Find-DnsBlock([string[]]$Lines) {
    $start = -1
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i] -match '^dns:[ \t]*(#.*)?$') { $start = $i; break }
    }
    if ($start -lt 0) { return $null }
    $end = $start + 1
    while ($end -lt $Lines.Count -and ($Lines[$end] -match '^[ \t]' -or $Lines[$end] -eq '')) { $end++ }
    while ($end -gt $start + 1 -and $Lines[$end - 1].Trim() -eq '') { $end-- }
    return [pscustomobject]@{ Start = $start; End = $end }
}

# 方案文件里从「dns:」起的那一段（统一为 LF，去掉末尾空行）
function Get-DnsSchemeBlockFromText([string]$Text) {
    $lines = Split-ConfigLines $Text
    $b = Find-DnsBlock $lines
    if (-not $b) { return $null }
    return ($lines[$b.Start..($b.End - 1)] -join "`n")
}

function Get-DnsSchemeBlock([ValidateSet('on', 'off')][string]$Name) {
    $path = Join-Path $DnsSchemeDir "$Name.yaml"
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "缺少 config\dns\$Name.yaml，套件文件不完整，请运行 update.cmd 或重新下载" }
    $block = Get-DnsSchemeBlockFromText ([IO.File]::ReadAllText($path, [Text.Encoding]::UTF8))
    if (-not $block) { throw "config\dns\$Name.yaml 里找不到顶格的 dns: 段" }
    return $block
}

# 去掉注释、行尾空白和空行后再比较：改方案文件里的注释不影响判断，改任何实际内容都会被认出来
function ConvertTo-DnsSignature([string]$Block) {
    if ([string]::IsNullOrEmpty($Block)) { return '' }
    $out = foreach ($l in ((Remove-YamlComments $Block) -split "`n")) {
        $t = $l.TrimEnd()
        if ($t -ne '') { $t }
    }
    return (@($out) -join "`n")
}

# 当前 dns: 段（优先取标记之间的内容）
function Get-DnsBlockFromConfigText([string]$Text) {
    $lines = Split-ConfigLines $Text
    $b = Find-DnsBlock $lines
    if (-not $b) { return $null }
    return ($lines[$b.Start..($b.End - 1)] -join "`n")
}

# tun 段里的 strict-route：'true' / 'false'；没有 tun 段返回 $null，没写这一项按内核默认算 'false'
function Get-StrictRouteFromText([string]$Text) {
    $lines = Split-ConfigLines $Text
    $inTun = $false
    $hasTun = $false
    foreach ($l in $lines) {
        if ($l -match '^tun:[ \t]*(#.*)?$') { $inTun = $true; $hasTun = $true; continue }
        if ($inTun -and $l -match '^[^ \t#]') { $inTun = $false }
        if ($inTun -and $l -match '^[ \t]+strict-route:[ \t]*(true|false)\b') { return $Matches[1] }
    }
    if ($hasTun) { return 'false' }
    return $null
}

function Set-StrictRouteInText([string]$Text, [bool]$Value) {
    $want = if ($Value) { 'true' } else { 'false' }
    $lines = [System.Collections.Generic.List[string]](Split-ConfigLines $Text)
    $tun = -1
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^tun:[ \t]*(#.*)?$') { $tun = $i; break } }
    if ($tun -lt 0) { throw 'config.yaml 里没有 tun: 段，DNS 覆写要配合 TUN 才能覆盖全机' }
    $indent = '  '
    for ($i = $tun + 1; $i -lt $lines.Count; $i++) {
        $l = $lines[$i]
        if ($l -match '^[^ \t#]') { break }
        if ($l -match '^([ \t]+)strict-route:([ \t]*)(true|false)(.*)$') {
            $lines[$i] = $Matches[1] + 'strict-route:' + $Matches[2] + $want + $Matches[4]
            return (Join-ConfigLines $lines.ToArray() $Text)
        }
        if ($l -match '^([ \t]+)\S') { $indent = $Matches[1] }
    }
    $lines.Insert($tun + 1, $indent + 'strict-route: ' + $want)
    return (Join-ConfigLines $lines.ToArray() $Text)
}

# 把 dns: 段整段换成方案内容（带上标记），并按方案设好 tun.strict-route
function Set-DnsOverrideInText([string]$Text, [string]$SchemeBlock, [bool]$StrictRoute) {
    $lines = Split-ConfigLines $Text
    $scheme = Split-ConfigLines $SchemeBlock
    $begin = [array]::IndexOf($lines, $DnsMarkerBegin)
    $end = [array]::IndexOf($lines, $DnsMarkerEnd)
    $new = New-Object System.Collections.Generic.List[string]
    if ($begin -ge 0 -and $end -gt $begin) {
        $new.AddRange([string[]]$lines[0..$begin])
        $new.AddRange([string[]]$scheme)
        $new.AddRange([string[]]$lines[$end..($lines.Count - 1)])
    } else {
        $b = Find-DnsBlock $lines
        if (-not $b) { throw 'config.yaml 里找不到顶格的 dns: 段' }
        if ($b.Start -gt 0) { $new.AddRange([string[]]$lines[0..($b.Start - 1)]) }
        $new.Add($DnsMarkerBegin)
        $new.AddRange([string[]]$scheme)
        $new.Add($DnsMarkerEnd)
        if ($b.End -lt $lines.Count) { $new.AddRange([string[]]$lines[$b.End..($lines.Count - 1)]) }
    }
    return (Set-StrictRouteInText (Join-ConfigLines $new.ToArray() $Text) $StrictRoute)
}

# 当前方案：on / off / custom（与两份方案都对不上，或 dns 段与 strict-route 不配套）/ missing
function Get-DnsOverrideInfoFromText([string]$Text, [string]$OnBlock, [string]$OffBlock) {
    $block = Get-DnsBlockFromConfigText $Text
    $sr = Get-StrictRouteFromText $Text
    $lines = Split-ConfigLines $Text
    $marked = ([array]::IndexOf($lines, $DnsMarkerBegin) -ge 0) -and ([array]::IndexOf($lines, $DnsMarkerEnd) -ge 0)
    $scheme = $null
    if ($block) {
        $sig = ConvertTo-DnsSignature $block
        if ($sig -ceq (ConvertTo-DnsSignature $OnBlock)) { $scheme = 'on' }
        elseif ($sig -ceq (ConvertTo-DnsSignature $OffBlock)) { $scheme = 'off' }
    }
    $state = 'custom'
    if (-not $block) { $state = 'missing' }
    elseif ($scheme -eq 'on' -and $sr -eq 'true') { $state = 'on' }
    elseif ($scheme -eq 'off' -and $sr -ne 'true') { $state = 'off' }
    return [pscustomobject]@{ State = $state; Scheme = $scheme; StrictRoute = $sr; Marked = $marked }
}

function Get-DnsOverrideInfo {
    return (Get-DnsOverrideInfoFromText (Get-ConfigText) (Get-DnsSchemeBlock 'on') (Get-DnsSchemeBlock 'off'))
}

function Get-ProxyModeFromText([string]$Text) {
    foreach ($l in (Split-ConfigLines $Text)) {
        if ($l -match '^mode:[ \t]*"?([A-Za-z]+)"?') { return $Matches[1].ToLowerInvariant() }
    }
    return 'rule'
}

function Set-ProxyModeInText([string]$Text, [ValidateSet('rule', 'global', 'direct')][string]$Mode) {
    $lines = [System.Collections.Generic.List[string]](Split-ConfigLines $Text)
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^mode:([ \t]*)"?[A-Za-z]*"?(.*)$') {
            $lines[$i] = 'mode:' + $(if ($Matches[1]) { $Matches[1] } else { ' ' }) + $Mode + $Matches[2]
            return (Join-ConfigLines $lines.ToArray() $Text)
        }
    }
    # 没写 mode 时插在 log-level 前（找不到就放最前面的空行之后）
    $at = 0
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^log-level:') { $at = $i; break } }
    $lines.Insert($at, "mode: $Mode")
    return (Join-ConfigLines $lines.ToArray() $Text)
}

# 先写同目录临时文件再整体替换：写到一半断电也不会留下半份 config.yaml，原文件的权限保持不变
function Write-ConfigTextSafely([string]$Text) {
    $enc = New-Object Text.UTF8Encoding($false)
    if (-not (Test-Path -LiteralPath $ConfigFile -PathType Leaf)) {
        [IO.File]::WriteAllText($ConfigFile, $Text, $enc)
        return
    }
    $tmp = $ConfigFile + '.tmp-' + [guid]::NewGuid().ToString('N')
    try {
        [IO.File]::WriteAllText($tmp, $Text, $enc)
        [IO.File]::Replace($tmp, $ConfigFile, [System.Management.Automation.Language.NullString]::Value)
    } catch {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        [IO.File]::WriteAllText($ConfigFile, $Text, $enc)
    }
}

# 内核运行时的模式与 tun.strict-route；内核 JSON 对 false 省略键（omitempty），段在键不在按 false 算
function Get-RuntimeDnsState {
    try { $c = Invoke-Api '/configs' } catch { return $null }
    if ($null -eq $c) { return $null }
    $sr = $false; $tunOn = $false
    if ($null -ne $c.tun) {
        if ($c.tun.PSObject.Properties.Name -contains 'strict-route') { $sr = [bool]$c.tun.'strict-route' }
        if ($c.tun.PSObject.Properties.Name -contains 'enable') { $tunOn = [bool]$c.tun.enable }
    }
    return [pscustomobject]@{ Mode = ([string]$c.mode).ToLowerInvariant(); StrictRoute = $sr; TunEnabled = $tunOn }
}

# ---------- 快照 ----------
# 应用新配置时的切换：停 → 启 → 等就绪。任何一步出错或超时，都退回 $Restore 恢复的上一次成功配置，
# 先用 $Validate 单独校验恢复出来的配置，再按切换前的状态决定是否重新启动（原来停着就保持停止）。
# 成功返回内核版本；失败一律抛出，消息里说明是否已经退回。切换前服务状态不稳定（启动中/停止中）就不动。
function Invoke-ApplyTransition([string]$PriorStatus, [bool]$CanRestore, [scriptblock]$Stop, [scriptblock]$Start,
                                [scriptblock]$Ready, [scriptblock]$Restore, [scriptblock]$Validate) {
    if ($PriorStatus -notin @('Running', 'Stopped')) { throw "服务当前状态是 $PriorStatus，未切换配置，请稍后再试" }
    try {
        $null = & $Stop
        $null = & $Start
        $version = & $Ready
        if (-not $version) { throw '新配置下内核 30 秒内没有就绪' }
        return $version
    } catch {
        $original = $_.Exception.Message
        if (-not $CanRestore) { throw "$original；没有可退回的版本，请运行 rescue.cmd 恢复直连" }
        try {
            $null = & $Stop
            $null = & $Restore
            if (-not (& $Validate)) { throw '退回的配置没有通过校验' }
            if ($PriorStatus -eq 'Running') {
                $null = & $Start
                if (-not (& $Ready)) { throw '退回后内核仍没有就绪' }
            }
        } catch {
            throw "$original；自动退回也失败了：$($_.Exception.Message)。请运行 rescue.cmd 恢复直连"
        }
        $after = if ($PriorStatus -eq 'Running') { '已恢复运行' } else { '服务保持原来的停止状态' }
        throw "$original；已自动退回上一次成功应用的配置，$after。出问题的版本保存在 backup\history 的存档里"
    }
}

function Save-Snapshot([string]$Dest) {
    $isSub = Test-SubscriptionMode
    $staleRel = if ($isSub) { 'private\nodes.yaml' } else { 'private\subscription.txt' }
    $stalePath = Join-Path $Dest $staleRel
    if (Test-Path $stalePath) { Remove-Item -Path $stalePath -Force -ErrorAction SilentlyContinue }
    # 导入源每次按当前文件整套保存，删掉的不留在快照里
    $destPriv = Join-Path $Dest 'private'
    if (Test-Path $destPriv) {
        Get-ChildItem -LiteralPath $destPriv -File -ErrorAction SilentlyContinue |
            Where-Object { (Test-ImportedFileName $_.Name) } |
            Remove-Item -Force -ErrorAction SilentlyContinue
    }

    foreach ($rel in (Get-ManagedFiles)) {
        $src = Join-Path $ConfDir $rel
        if (Test-Path $src) {
            $dst = Join-Path $Dest $rel
            New-Item -ItemType Directory -Path (Split-Path -Parent $dst) -Force | Out-Null
            Copy-Item -Path $src -Destination $dst -Force
        }
    }
}

function Restore-Snapshot([string]$Src) {
    $snapHasSub = Test-Path (Join-Path $Src 'private\subscription.txt')
    $candidates = @('config.yaml', 'private\infra-direct.yaml', 'private\nodes.yaml', 'private\subscription.txt')
    foreach ($rel in $candidates) {
        $from = Join-Path $Src $rel
        if (Test-Path $from) {
            $to = Join-Path $ConfDir $rel
            New-Item -ItemType Directory -Path (Split-Path -Parent $to) -Force | Out-Null
            Copy-Item -Path $from -Destination $to -Force
        }
    }
    if (-not $snapHasSub -and (Test-Path $SubscriptionFile)) {
        Remove-Item -Path $SubscriptionFile -Force -ErrorAction SilentlyContinue
    }
    # 快照里的 config.yaml 带导入源标记时，导入源文件和快照保持一致（快照里没有的删掉）
    $snapCfg = Join-Path $Src 'config.yaml'
    if ((Test-Path $snapCfg) -and ([IO.File]::ReadAllText($snapCfg, [Text.Encoding]::UTF8)).Contains($ImportedBegin)) {
        foreach ($rel in (Get-ImportedRelPaths)) {
            if (-not (Test-Path (Join-Path $Src $rel))) { Remove-Item -LiteralPath (Join-Path $ConfDir $rel) -Force -ErrorAction SilentlyContinue }
        }
        $snapPriv = Join-Path $Src 'private'
        if (Test-Path $snapPriv) {
            foreach ($f in @(Get-ChildItem -LiteralPath $snapPriv -File -ErrorAction SilentlyContinue | Where-Object { (Test-ImportedFileName $_.Name) })) {
                New-Item -ItemType Directory -Path $PrivDir -Force | Out-Null
                Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $PrivDir $f.Name) -Force
            }
        }
    }
}

# ---------- 日志 ----------
function Get-LatestCoreLog {
    if (-not (Test-Path $LogDir)) { return $null }
    return Get-ChildItem -Path $LogDir -Filter '*.out.log' -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
}

function Show-RecentLog([int]$Lines = 30) {
    $f = Get-LatestCoreLog
    if (-not $f) { Write-Info '（还没有内核日志）'; return }
    Write-Info "日志文件：$($f.FullName)"
    Get-Content -Path $f.FullName -Tail $Lines -Encoding UTF8 | ForEach-Object { Write-Host ("    " + (Protect-LogLine $_)) }
}

# 导入节点（识别分享链接 / 订阅 / Clash 节点配置，维护 config.yaml 里的导入源）
. "$PSScriptRoot\import-lib.ps1"
# 自建节点（自己的 IP / VPS / 家宽落地，可选前置）
. "$PSScriptRoot\custom-nodes.ps1"
# 面板（zashboard）的套件外观
. "$PSScriptRoot\panel-branding.ps1"
