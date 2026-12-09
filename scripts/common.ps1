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
$ServiceName = 'mihomo'

function Assert-TrustedAsset([string]$File, [string]$Name, [string]$Manifest = (Join-Path $PSScriptRoot 'trusted-assets.sha256')) {
    $pattern = '^([0-9a-f]{64})  ' + [regex]::Escape($Name) + '$'
    $pins = @(foreach ($line in [IO.File]::ReadAllLines($manifest)) {
        if ($line -cmatch $pattern) { $Matches[1] }
    })
    if ($pins.Count -ne 1 -or (Get-FileHash -LiteralPath $File -Algorithm SHA256 -ErrorAction Stop).Hash -ine $pins[0]) {
        throw "SHA-256 校验失败：$Name；未运行该文件。"
    }
}

# All elevated management must start from an administrator-provisioned release, not
# a writable checkout. The OS-protected script is the trust anchor, not caller input.
function Get-TrustedServiceRoot {
    return [IO.Path]::Combine([Environment]::GetFolderPath('ProgramFiles'), 'MihomoKit')
}
function Test-TrustedAccess([string]$OwnerSid, $Rules, [switch]$Ancestor) {
    $trusted = @('S-1-5-18','S-1-5-32-544','S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
    if ($trusted -notcontains $OwnerSid) { return $false }
    # On parents, adding a *new* sibling cannot replace the existing protected child.
    $write = [Security.AccessControl.FileSystemRights]'Delete,DeleteSubdirectoriesAndFiles,ChangePermissions,TakeOwnership,WriteAttributes,WriteExtendedAttributes'
    if (-not $Ancestor) { $write = $write -bor [Security.AccessControl.FileSystemRights]'Write,WriteExtendedAttributes,WriteAttributes' }
    foreach ($ace in $Rules) {
        if ($ace.AccessControlType -ne 'Allow' -or ($ace.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly)) { continue }
        if ($trusted -notcontains $ace.IdentityReference.Value -and ($ace.FileSystemRights -band $write)) { return $false }
    }
    return $true
}
function Assert-ServicePathNode([string]$Path, [switch]$Ancestor) {
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "拒绝链接或重解析点：$Path" }
    $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    $sidType = [Security.Principal.SecurityIdentifier]
    $raw = [Security.AccessControl.RawSecurityDescriptor]::new($acl.GetSecurityDescriptorBinaryForm(), 0)
    if ($null -eq $raw.DiscretionaryAcl) { throw "缺少可信 DACL：$Path" }
    if (-not (Test-TrustedAccess ($acl.GetOwner($sidType).Value) ($acl.GetAccessRules($true,$true,$sidType)) -Ancestor:$Ancestor)) {
        throw "安装目录必须由系统或管理员所有，且普通账户不可修改：$Path"
    }
}
function Assert-TrustedScriptPath([string]$ScriptPath) {
    $check = Get-Item -LiteralPath (Split-Path -Parent $ScriptPath)
    while ($check) { Assert-ServicePathNode $check.FullName -Ancestor:($check.FullName.Length -lt $Root.Length); $check = $check.Parent }
    Assert-ServicePathNode $ScriptPath
}
function Assert-SecureServiceTree {
    $required = Get-TrustedServiceRoot
    if ($Root -ine $required) { throw "系统服务只允许运行在 $required；请从可信发行包以管理员身份安装，不能从工作副本提权。" }
    # Check existing ancestors and every descendant (including private files),
    # rejecting a junction before descending into it.
    $parent = [IO.Directory]::GetParent($required)
    while ($parent) { Assert-ServicePathNode $parent.FullName -Ancestor; $parent = $parent.Parent }
    $pending = New-Object 'System.Collections.Generic.Stack[string]'
    $pending.Push($required)
    while ($pending.Count) {
        $p = $pending.Pop()
        Assert-ServicePathNode $p
        if ([IO.Directory]::Exists($p)) {
            foreach ($child in [IO.Directory]::EnumerateFileSystemEntries($p)) { $pending.Push($child) }
        }
    }
}
function Set-PrivateRuntimeAcl([string]$Path, [switch]$Directory, [switch]$PrivateData) {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $sys = New-Object Security.Principal.SecurityIdentifier('S-1-5-18')
    $adm = New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')
    $acl = if ($Directory) { New-Object Security.AccessControl.DirectorySecurity } else { New-Object Security.AccessControl.FileSecurity }
    $acl.SetAccessRuleProtection($true,$false)
    $serviceRoot = ($Root -ieq (Get-TrustedServiceRoot))
    $owner = if ($serviceRoot) { $adm } else { $id }
    $acl.SetOwner($owner)
    $inherit = if ($Directory) { [Security.AccessControl.InheritanceFlags]'ContainerInherit,ObjectInherit' } else { [Security.AccessControl.InheritanceFlags]::None }
    $principals = if ($serviceRoot -and ($Directory -or $PrivateData)) { @($adm,$sys) } else { @($adm,$sys,$id) }
    foreach ($principal in $principals) {
        $rights = if ($serviceRoot -and $principal.Value -eq $id.Value -and $id.Value -notin @($sys.Value,$adm.Value)) { 'ReadAndExecute' } else { 'FullControl' }
        $rule = New-Object Security.AccessControl.FileSystemAccessRule($principal,$rights,$inherit,'None','Allow')
        $acl.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $Path -AclObject $acl -ErrorAction Stop
}
function Initialize-PrivateRuntime {
    if (-not (Test-Path -LiteralPath $ConfigFile)) {
        Copy-Item -LiteralPath (Join-Path $ConfDir 'config.template.yaml') -Destination $ConfigFile -ErrorAction Stop
    }
    # Remove broad inherited read access *before* the placeholder is replaced.
    Set-PrivateRuntimeAcl $ConfigFile
    foreach ($p in @($PrivDir,$BackupDir)) {
        [IO.Directory]::CreateDirectory($p) | Out-Null
        Set-PrivateRuntimeAcl $p -Directory
        foreach ($child in (Get-ChildItem -LiteralPath $p -Recurse -Force -ErrorAction Stop)) {
            if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw '私有目录不接受重解析点' }
            Set-PrivateRuntimeAcl -Path $child.FullName -Directory:$child.PSIsContainer -PrivateData
        }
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
    $out = [regex]::Replace($Line, '(?i)((?:^|[\s"''&(;])-(?:url|proxy)(?:\s+|:\s*))(?:"((?:[^"\\]|\\.)*)"|''([^'']*)''|([^\s"''<>)\];]+))', {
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
        $masked = if ($val -match '(?i)^[a-z][a-z0-9+.-]*://') { Protect-SecretUrl $val -Strict } else { '***' }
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

function Test-SubscriptionMode([switch]$StrictRead) {
    if (-not (Test-Path $SubscriptionFile)) { return $false }
    try {
        $u = ConvertFrom-SubscriptionFileText ([IO.File]::ReadAllText($SubscriptionFile, [Text.Encoding]::UTF8))
        return (-not [string]::IsNullOrEmpty($u))
    } catch {
        if ($StrictRead) { throw '无法读取订阅模式标记；快照未发布' }
        return $false
    }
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
function Get-ManagedFiles([switch]$StrictRead) {
    $f = @('config.yaml', 'private\infra-direct.yaml')
    if (Test-SubscriptionMode -StrictRead:$StrictRead) { $f += 'private\subscription.txt' }
    else { $f += 'private\nodes.yaml' }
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
    if ($Root -ine (Get-TrustedServiceRoot)) { throw "拒绝从普通用户可写的工作目录提权。请使用 Program Files\MihomoKit 中的受信任安装副本。" }
    if (Test-IsAdmin) { Assert-SecureServiceTree; return }
    Assert-TrustedScriptPath $ScriptPath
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
    if ($Root -ieq (Get-TrustedServiceRoot) -and -not (Test-IsAdmin)) { $ScriptLogDir = Join-Path $env:LOCALAPPDATA 'MihomoKit\Logs' }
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

# ---------- 读配置 ----------
function Get-ConfigText {
    param([switch]$ApiScalarsOnly)
    $src = if (Test-Path -LiteralPath $ConfigFile) { $ConfigFile } else { Join-Path $ConfDir 'config.template.yaml' }
    if (-not $ApiScalarsOnly) { return [IO.File]::ReadAllText($src, [Text.Encoding]::UTF8) }
    # A fresh handle per call keeps auth/controller in the same generation. Do not allocate a
    # full UTF-16 config on the normal path. Use the original parser and defaults in both cases.
    $reader = [IO.StreamReader]::new($src, [Text.Encoding]::UTF8, $true)
    try {
        $buf = [char[]]::new(2048)
        $n = $reader.ReadBlock($buf, 0, $buf.Length)
        $head = [string]::new($buf, 0, $n)
        if ($n -lt $buf.Length) { return $head }
        $lastLine = $head.LastIndexOf([char]10)
        if ($lastLine -ge 0) {
            $complete = $head.Substring(0, $lastLine + 1)
            if ([regex]::IsMatch($complete, '(?m)^external-controller[ \t]*:[ \t]*[^\r\n]*\r?$') -and
                [regex]::IsMatch($complete, '(?m)^secret[ \t]*:[ \t]*[^\r\n]*\r?$')) { return $complete }
        }
        # Late/missing keys, long scalars and a split CRLF follow the full-parser path on
        # the SAME open stream; never treat a scalar that ends at a buffer edge as complete.
        return $head + $reader.ReadToEnd()
    } finally { $reader.Dispose() }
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
    $m = [regex]::Match($Text, "(?m)^$([regex]::Escape($Key))[ \t]*:[ \t]*([^\r\n]*)\r?$")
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

# One fresh config generation per request, never a persistent credential cache.
function Get-ApiRequestSettings {
    $text = Get-ConfigText -ApiScalarsOnly
    $endpoint = ConvertTo-ApiEndpointInfo (Get-ConfigValueFromText $text 'external-controller' '127.0.0.1:9097')
    return [pscustomobject]@{ Base=$endpoint.Base; Secret=(Get-ConfigValueFromText $text 'secret' '') }
}

function Get-ApiBase   { return (Get-ApiEndpointInfo).Base }
function Get-ApiHost   { return (Get-ApiEndpointInfo).Host }
function Get-ApiPort   { return (Get-ApiEndpointInfo).Port }
function Get-ApiSecret { return (Get-ConfigValue 'secret' '') }
function Get-MixedPort { return [int](Get-ConfigValue 'mixed-port' '7897') }

# ---------- API ----------
# Decode incrementally. A UTF-8 BOM is consumed just as before; untrusted response bytes
# cannot switch this API to another encoding. The caller still owns the response stream.
function Read-ApiUtf8Body([IO.Stream]$Stream) {
    $reader = [IO.StreamReader]::new($Stream, [Text.Encoding]::UTF8, $false, 4096, $true)
    try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
}

function Invoke-Api {
    param([string]$Path, [string]$Method = 'GET', [int]$TimeoutSec = 3)
    $settings = Get-ApiRequestSettings
    $uri = $settings.Base + $Path
    $req = [System.Net.HttpWebRequest]::Create($uri)
    $req.Method = $Method
    $req.Proxy = $null
    $req.Timeout = $TimeoutSec * 1000
    $req.ReadWriteTimeout = $TimeoutSec * 1000
    $req.KeepAlive = $false
    if (-not [string]::IsNullOrEmpty($settings.Secret)) {
        $req.Headers.Add('Authorization', 'Bearer ' + $settings.Secret)
    }
    $text = ''
    $resp = $req.GetResponse()
    try {
        $stream = $resp.GetResponseStream()
        if ($null -ne $stream) {
            try {
                $text = Read-ApiUtf8Body $stream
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
function Get-SubscriptionNodeNames([string]$Url, [int]$TimeoutSec = 25) {
    $r = Invoke-Native 'curl.exe' @('-sSL', '--fail', '-A', 'mihomo/1.19.32', '--max-time', "$TimeoutSec", $Url)
    if ($r.ExitCode -ne 0) { return $null }
    return (Get-SubscriptionNodeNamesFromText ($r.Output -join "`n"))
}

function Set-SubscriptionProviderInConfigText {
    param(
        [string]$ConfigText,
        [string]$Url,
        [object]$NodeNames = $null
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

    if ($typeVal -eq 'file') {
        $newNodeLines = New-Object System.Collections.Generic.List[string]
        $newNodeLines.Add('    type: http')
        $newNodeLines.Add('    url: "' + $yamlUrl + '"')
        if ($intervalIdx -lt 0) { $newNodeLines.Add('    interval: 86400') }
        $newNodeLines.Add('    path: ./private/subscription-cache.yaml')
        for ($i = $nodesStart + 1; $i -lt $nodesEnd; $i++) {
            if ($i -eq $typeIdx -or $i -eq $pathIdx -or $i -eq $urlIdx) { continue }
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
    } else {
        throw 'config.yaml 的 proxy-providers.nodes 不是预期的 file/http 型，请手动检查后再试'
    }

    # 2) 按订阅节点前缀动态维护 proxy-groups 中的香港组/美国组 filter（可移除，也可恢复）
    $filterChanged = $false
    $filterRemovedGroups = New-Object System.Collections.Generic.List[string]
    $filterRestoredGroups = New-Object System.Collections.Generic.List[string]

    if ($null -ne $NodeNames) {
        $nameList = @($NodeNames | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        if ($nameList.Count -gt 0) {
            $hasHK = @($nameList | Where-Object { $_ -clike 'HK-*' }).Count -gt 0
            $hasUS = @($nameList | Where-Object { $_ -clike 'US-*' }).Count -gt 0
            $groupTargets = @(
                @{ Name = '香港组'; Filter = '^HK-'; Want = $hasHK },
                @{ Name = '美国组'; Filter = '^US-'; Want = $hasUS }
            )

            $pgStart = -1
            for ($i = 0; $i -lt $lines.Count; $i++) {
                if ($lines[$i] -match '^proxy-groups\s*:\s*(?:#.*)?$') { $pgStart = $i; break }
            }
            if ($pgStart -ge 0) {
                foreach ($gt in $groupTargets) {
                    $pgEnd = $lines.Count
                    for ($i = $pgStart + 1; $i -lt $lines.Count; $i++) {
                        if ($lines[$i] -match '^\S' -and -not $lines[$i].StartsWith('#')) { $pgEnd = $i; break }
                    }

                    $gStart = -1
                    for ($i = $pgStart + 1; $i -lt $pgEnd; $i++) {
                        if ($lines[$i] -match '^  -\s+name\s*:\s*(.+)$') {
                            if ((ConvertFrom-YamlScalar $Matches[1]) -eq $gt.Name) { $gStart = $i; break }
                        }
                    }
                    if ($gStart -lt 0) { continue }

                    $gEnd = $pgEnd
                    for ($i = $gStart + 1; $i -lt $pgEnd; $i++) {
                        if ($lines[$i] -match '^  -\s+') { $gEnd = $i; break }
                    }

                    $filterIdx = -1; $existingFilter = ''
                    $useIdx = -1
                    for ($i = $gStart + 1; $i -lt $gEnd; $i++) {
                        if ($lines[$i] -match '^    filter\s*:\s*(.+)$') {
                            $filterIdx = $i
                            $existingFilter = ConvertFrom-YamlScalar $Matches[1]
                        } elseif ($lines[$i] -match '^    use\s*:\s*') {
                            $useIdx = $i
                        }
                    }

                    if ($gt.Want) {
                        if ($filterIdx -lt 0) {
                            if ($useIdx -ge 0) {
                                $insertAt = $useIdx + 1
                                while ($insertAt -lt $gEnd -and ($lines[$insertAt] -match '^\s{5,}\S' -or $lines[$insertAt] -match '^\s{4,}-\s')) {
                                    $insertAt++
                                }
                            } else {
                                $insertAt = $gStart + 1
                            }
                            $lines.Insert($insertAt, ('    filter: "{0}"' -f $gt.Filter))
                            $filterChanged = $true
                            $filterRestoredGroups.Add($gt.Name)
                        }
                    } else {
                        if ($filterIdx -ge 0 -and $existingFilter -ceq $gt.Filter) {
                            $lines.RemoveAt($filterIdx)
                            $filterChanged = $true
                            $filterRemovedGroups.Add($gt.Name)
                        }
                    }
                }
            }
        }
    }

    $resultText = ($lines -join $nl)
    if ($hadTrailingNewline) { $resultText += $nl }
    $status = if ($urlChanged -or $filterChanged) { 'updated' } else { 'already' }
    return [pscustomobject]@{
        Status               = $status
        Text                 = $resultText
        UrlChanged           = $urlChanged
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
    $names = Get-SubscriptionNodeNames $url
    if ($null -eq $names) {
        Write-Warn2 '订阅暂时拉不到（稍后内核会自己再拉），本次跳过节点前缀检测'
    } else {
        Write-Info ("订阅节点数：{0}" -f $names.Count)
    }

    $res = Set-SubscriptionProviderInConfigText -ConfigText $text -Url $url -NodeNames $names
    if ($res.FilterRemovedGroups.Count -gt 0) {
        Write-Warn2 ("订阅节点缺少对应前缀，已取消以下分组的过滤（全部节点可用）：{0}" -f ($res.FilterRemovedGroups -join '、'))
    }
    if ($res.FilterRestoredGroups.Count -gt 0) {
        Write-Ok ("订阅节点包含 HK-/US- 前缀，已恢复分组过滤：{0}" -f ($res.FilterRestoredGroups -join '、'))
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
    Assert-TrustedAsset $MihomoExe 'mihomo-windows-amd64.exe'
    $r = Invoke-Native $MihomoExe @('-t', '-d', $ConfDir)
    $ok = ($r.ExitCode -eq 0) -and (($r.Output -join "`n") -match 'test is successful')
    return [pscustomobject]@{ Ok = $ok; Lines = $r.Output }
}

function Get-ShareableConfig([string]$Text) {
    '# Diagnostic summary, not a runnable configuration'
    foreach ($key in @('mixed-port','allow-lan','ipv6')) {
        $m = [regex]::Match($Text, ('(?m)^' + $key + ':[ \t]*([0-9]+|true|false)[ \t]*(?:#[^\r\n]*)?\r?$'))
        if (-not $m.Success) { continue }
        $v = $m.Groups[1].Value
        if ($key -eq 'mixed-port') {
            $port = 0
            if ([int]::TryParse($v, [ref]$port) -and $port -ge 1 -and $port -le 65535) { "mixed-port: $port" }
        } elseif ($v -cin @('true','false')) { "${key}: $v" }
    }
}
# ---------- 快照 ----------
$serviceStateScript = Join-Path $PSScriptRoot 'service-state.ps1'
if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT -and $Root -ieq (Get-TrustedServiceRoot)) {
    # Do not load a new code dependency before verifying its file AND ancestor protection.
    Assert-TrustedScriptPath $serviceStateScript
}
. $serviceStateScript
Remove-Variable serviceStateScript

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
