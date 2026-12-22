# 导入节点：识别粘贴进来的内容（订阅链接、客户端一键导入链接、各种分享链接、base64 订阅、Clash 节点配置），
# 存进 config\private\ 的几个文件，再把它们渲染成 config.yaml 里 proxy-providers 下标记之间的「导入源」。
# 分享链接不在这里转换：mihomo 的 proxy-provider 读到非 YAML 内容时会自己按分享链接 / base64 解析。
# 由 common.ps1 在末尾加载；只放纯文本处理和文件读写，不碰服务。

$ImportedBegin  = '  # >>> imported-providers >>>'
$ImportedEnd    = '  # <<< imported-providers <<<'
$ImportHealthCheck = '{ enable: true, url: https://www.gstatic.com/generate_204, interval: 600, timeout: 5000, lazy: false }'

# 路径每次现算（测试会临时改 $PrivDir）
function Get-LinksFilePath { return (Join-Path $PrivDir 'links.txt') }
function Get-ExtraSubsFilePath { return (Join-Path $PrivDir 'subscriptions.txt') }

# 内核（v1.19.32 convert.ConvertsV2Ray）认得的分享链接；http/https 一律按订阅链接处理
$ShareLinkSchemes = @('vless', 'vmess', 'trojan', 'ss', 'ssr', 'hysteria', 'hysteria2', 'hy2', 'tuic', 'anytls',
                      'socks', 'socks5', 'socks5h', 'mierus')
# 各家客户端的「一键导入订阅」链接：xxx://install-config?url=<编码后的订阅地址>
$ClientImportSchemes = @('clash', 'clash-verge', 'clashx', 'clashmeta', 'clash-meta', 'mihomo', 'mihomo-party',
                         'flclash', 'stash', 'sing-box', 'hiddify', 'nekobox', 'karing')
# 内核不认、需要用户改贴 Clash 格式的
$UnsupportedLinkSchemes = @('wireguard', 'wg', 'juicity', 'naive+https', 'naive+quic', 'brook', 'snell')

# 地区分组：Legacy 是老版本模板里的写法，Filter 是现在的（同时认 HK- 前缀和常见机场命名）
$RegionGroups = @(
    [pscustomobject]@{ Name = '香港组'; Legacy = '^HK-'; Filter = '(?i)^HK-|港|hong ?kong|🇭🇰|\bHK\b' },
    [pscustomobject]@{ Name = '美国组'; Legacy = '^US-'; Filter = '(?i)^US-|美国|美國|united ?states|🇺🇸|\bUSA?\b' }
)

# ---------- 小工具 ----------
function ConvertFrom-Base64Loose([string]$Text) {
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $s = ($Text -replace '\s', '')
    if ($s.Length -lt 4 -or $s -notmatch '^[A-Za-z0-9+/_=-]+$') { return $null }
    $s = $s.TrimEnd('=').Replace('-', '+').Replace('_', '/')
    switch ($s.Length % 4) { 2 { $s += '==' } 3 { $s += '=' } 1 { return $null } }
    try {
        $bytes = [Convert]::FromBase64String($s)
        $strict = New-Object Text.UTF8Encoding($false, $true)
        return $strict.GetString($bytes)
    } catch { return $null }
}

function Get-UrlScheme([string]$Text) {
    $m = [regex]::Match($Text, '^([A-Za-z][A-Za-z0-9+.-]*)://')
    if ($m.Success) { return $m.Groups[1].Value.ToLowerInvariant() }
    return ''
}

function Get-QueryParam([string]$Url, [string]$Name) {
    $q = $Url
    $hash = $q.IndexOf('#'); if ($hash -ge 0) { $q = $q.Substring(0, $hash) }
    $qi = $q.IndexOf('?'); if ($qi -lt 0) { return $null }
    foreach ($pair in $q.Substring($qi + 1).Split('&')) {
        $eq = $pair.IndexOf('=')
        if ($eq -le 0) { continue }
        if ($pair.Substring(0, $eq) -ieq $Name) {
            $v = $pair.Substring($eq + 1)
            try { return [Uri]::UnescapeDataString($v.Replace('+', '%20')) } catch { return $v }
        }
    }
    return $null
}

function Get-ShortHash([string]$Text) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $h = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text))
        return (-join ($h[0..3] | ForEach-Object { $_.ToString('x2') }))
    } finally { $sha.Dispose() }
}

# 客户端一键导入链接 → 订阅地址；不是或解不出返回 $null
function Get-ClientImportUrl([string]$Line) {
    $scheme = Get-UrlScheme $Line
    if (-not $scheme) { return $null }
    $candidate = $null
    if ($ClientImportSchemes -contains $scheme) {
        $candidate = Get-QueryParam $Line 'url'
    } elseif ($scheme -eq 'sub') {
        # Shadowrocket：sub://<base64(订阅地址)>#备注
        $body = $Line.Substring(6)
        $hash = $body.IndexOf('#'); if ($hash -ge 0) { $body = $body.Substring(0, $hash) }
        $candidate = ConvertFrom-Base64Loose $body
    }
    if (-not $candidate) { return $null }
    return (ConvertFrom-SubscriptionFileText $candidate.Trim())
}

# 一行里可能连着贴了好几条链接（空格隔开）；只在「空白 + 新的 xxx://」处断开，名字里的空格保留
function Split-ImportLines([string]$Text) {
    $out = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrEmpty($Text)) { return @() }
    $clean = $Text.TrimStart([char]0xFEFF) -replace "`r`n", "`n" -replace "`r", "`n"
    foreach ($line in $clean.Split("`n")) {
        foreach ($part in [regex]::Split($line, '\s+(?=[A-Za-z][A-Za-z0-9+.-]*://)')) {
            $t = $part.Trim()
            if ($t.Length -gt 0) { $out.Add($t) }
        }
    }
    return $out.ToArray()
}

# 分享链接规范化：去掉首尾空白，名字（# 后面）里的空格编码成 %20，避免内核按 URL 解析时出错
function Format-ShareLink([string]$Link) {
    $l = $Link.Trim()
    $hash = $l.IndexOf('#')
    if ($hash -ge 0) {
        $l = $l.Substring(0, $hash) + '#' + ($l.Substring($hash + 1) -replace ' ', '%20')
    }
    return $l
}

function Test-ClashYamlText([string]$Text) {
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    if ($Text -match '(?m)^proxies\s*:') { return $true }
    if ($Text -match '(?m)^\s*-\s*\{.*\bname\s*:' -or $Text -match '(?m)^\s*-\s+name\s*:') {
        return (@(Get-SubscriptionNodeNamesFromText $Text).Count -gt 0)
    }
    return $false
}

# ---------- 识别 ----------
# 返回：Subscriptions（订阅地址）、Links（分享链接）、Yaml（Clash 节点配置全文）、Unsupported（内核不认的链接）、Unknown（认不出的行）
function ConvertFrom-ImportText([string]$Text, [int]$Depth = 0) {
    $r = [pscustomobject]@{
        Subscriptions = New-Object System.Collections.Generic.List[string]
        Links         = New-Object System.Collections.Generic.List[string]
        Yaml          = New-Object System.Collections.Generic.List[string]
        Unsupported   = New-Object System.Collections.Generic.List[string]
        Unknown       = New-Object System.Collections.Generic.List[string]
    }
    if ([string]::IsNullOrWhiteSpace($Text)) { return $r }
    $clean = $Text.TrimStart([char]0xFEFF)

    if (Test-ClashYamlText $clean) {
        $r.Yaml.Add(($clean -replace "`r`n", "`n" -replace "`r", "`n"))
        return $r
    }

    # 整段是 base64（常见的「通用订阅」内容）：解开再认一次，只解一层
    if ($Depth -eq 0 -and $clean.Trim() -notmatch '://') {
        $decoded = ConvertFrom-Base64Loose $clean
        if ($decoded -and $decoded -match '://') { return (ConvertFrom-ImportText $decoded 1) }
    }

    foreach ($line in (Split-ImportLines $clean)) {
        if ($line.StartsWith('#') -or $line.StartsWith('//')) { continue }
        $scheme = Get-UrlScheme $line
        if ($scheme -eq 'http' -or $scheme -eq 'https') {
            $u = ConvertFrom-SubscriptionFileText $line
            if ($u) { if (-not $r.Subscriptions.Contains($u)) { $r.Subscriptions.Add($u) } }
            else { $r.Unknown.Add($line) }
        } elseif ($ClientImportSchemes -contains $scheme -or $scheme -eq 'sub') {
            $u = Get-ClientImportUrl $line
            if ($u) { if (-not $r.Subscriptions.Contains($u)) { $r.Subscriptions.Add($u) } }
            else { $r.Unknown.Add($line) }
        } elseif ($ShareLinkSchemes -contains $scheme) {
            $l = Format-ShareLink $line
            if ($l -match '^[^\s]+$' -and -not $r.Links.Contains($l)) { $r.Links.Add($l) }
            elseif ($l -notmatch '^[^\s]+$') { $r.Unknown.Add($line) }
        } elseif ($UnsupportedLinkSchemes -contains $scheme) {
            $r.Unsupported.Add($line)
        } else {
            $r.Unknown.Add($line)
        }
    }
    return $r
}

# ---------- 节点名（只用来判断地区分组会不会变空） ----------
function Get-ShareLinkName([string]$Link) {
    $scheme = Get-UrlScheme $Link
    if (-not $scheme) { return $null }
    $body = $Link.Substring($scheme.Length + 3)
    try {
        if ($scheme -eq 'vmess') {
            $json = ConvertFrom-Base64Loose ($body.Split('#')[0])
            if ($json) {
                $o = $json | ConvertFrom-Json
                if ($o.ps) { return [string]$o.ps }
            }
        } elseif ($scheme -eq 'ssr') {
            $plain = ConvertFrom-Base64Loose $body
            if ($plain) {
                $remarks = Get-QueryParam ('x://h/' + $plain.Substring([Math]::Max(0, $plain.IndexOf('/')))) 'remarks'
                if ($remarks) { $n = ConvertFrom-Base64Loose $remarks; if ($n) { return $n } }
            }
        }
    } catch { }
    $hash = $Link.IndexOf('#')
    if ($hash -ge 0 -and $hash -lt $Link.Length - 1) {
        $frag = $Link.Substring($hash + 1)
        try { return [Uri]::UnescapeDataString($frag) } catch { return $frag }
    }
    return $null
}

function Get-ImportNodeNames($Parsed) {
    $names = New-Object System.Collections.Generic.List[string]
    foreach ($l in $Parsed.Links) { $n = Get-ShareLinkName $l; if ($n) { $names.Add($n) } }
    foreach ($y in $Parsed.Yaml) { foreach ($n in (Get-SubscriptionNodeNamesFromText $y)) { $names.Add($n) } }
    return @($names)
}

# 订阅内容（Clash YAML 或 base64 / 分享链接）里的节点名
function Get-NodeNamesFromSubscriptionContent([string]$Text) {
    $yamlNames = @(Get-SubscriptionNodeNamesFromText $Text)
    if ($yamlNames.Count -gt 0) { return $yamlNames }
    return @(Get-ImportNodeNames (ConvertFrom-ImportText $Text))
}

# ---------- 私有文件 ----------
function Read-LinesFile([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return @() }
    $text = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
    return @(Split-ImportLines $text | Where-Object { -not $_.StartsWith('#') })
}

function Write-LinesFile([string]$Path, [string[]]$Lines, [string]$Header) {
    $body = (@($Header) + @($Lines)) -join "`n"
    New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
    [IO.File]::WriteAllText($Path, $body + "`n", (New-Object Text.UTF8Encoding($false)))
}

function Get-ImportedYamlFiles {
    if (-not (Test-Path -LiteralPath $PrivDir)) { return @() }
    return @(Get-ChildItem -LiteralPath $PrivDir -File -Filter 'import-*.yaml' -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^import-[0-9a-f]{8}\.yaml$' } | Sort-Object Name)
}

function Test-ImportedFileName([string]$Name) {
    return ($Name -ceq 'links.txt' -or $Name -ceq 'subscriptions.txt' -or $Name -cmatch '^import-[0-9a-f]{8}\.yaml$' -or
            $Name -ceq 'custom-nodes.json' -or $Name -ceq 'custom.yaml')
}

# 导入源相关的私有文件（相对 config 目录），备份 / 回滚时一起带上
function Get-ImportedRelPaths {
    $rel = @()
    if (Test-Path -LiteralPath (Get-LinksFilePath)) { $rel += 'private\links.txt' }
    if (Test-Path -LiteralPath (Get-ExtraSubsFilePath)) { $rel += 'private\subscriptions.txt' }
    foreach ($f in (Get-ImportedYamlFiles)) { $rel += ('private\' + $f.Name) }
    if (Test-Path -LiteralPath (Join-Path $PrivDir 'custom-nodes.json')) { $rel += 'private\custom-nodes.json' }
    if (Test-Path -LiteralPath (Join-Path $PrivDir 'custom.yaml')) { $rel += 'private\custom.yaml' }
    return $rel
}

# 当前导入源列表（由私有文件推出来）
function Get-ImportedProviderEntries {
    $entries = New-Object System.Collections.Generic.List[object]
    # 自建节点放最前面：「全部节点」里排在最上
    $customYaml = Join-Path $PrivDir 'custom.yaml'
    if (Test-Path -LiteralPath $customYaml -PathType Leaf) {
        $cn = @(Get-SubscriptionNodeNamesFromText ([IO.File]::ReadAllText($customYaml, [Text.Encoding]::UTF8))).Count
        if ($cn -gt 0) { $entries.Add([pscustomobject]@{ Name = 'custom'; Kind = 'file'; Path = './private/custom.yaml'; Url = $null; Count = $cn }) }
    }
    $links = @(Read-LinesFile (Get-LinksFilePath) | Where-Object { $ShareLinkSchemes -contains (Get-UrlScheme $_) })
    if ($links.Count -gt 0) {
        $entries.Add([pscustomobject]@{ Name = 'links'; Kind = 'file'; Path = './private/links.txt'; Url = $null; Count = $links.Count })
    }
    foreach ($u in (Read-LinesFile (Get-ExtraSubsFilePath))) {
        $clean = ConvertFrom-SubscriptionFileText $u
        if (-not $clean) { continue }
        $id = 'sub-' + (Get-ShortHash $clean)
        if (@($entries | Where-Object { $_.Name -eq $id }).Count -gt 0) { continue }
        $entries.Add([pscustomobject]@{ Name = $id; Kind = 'http'; Path = "./private/$id.cache"; Url = $clean; Count = $null })
    }
    foreach ($f in (Get-ImportedYamlFiles)) {
        $n = [IO.Path]::GetFileNameWithoutExtension($f.Name)
        $entries.Add([pscustomobject]@{ Name = $n; Kind = 'file'; Path = "./private/$($f.Name)"; Url = $null; Count = $null })
    }
    # 不能写 @($entries)：Windows PowerShell 5.1 对 List[object] 做 @() 会报「Argument types do not match」
    return $entries.ToArray()
}

function Format-ImportedProviderLines($Entries) {
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($e in $Entries) {
        $lines.Add("  $($e.Name):")
        $lines.Add("    type: $($e.Kind)")
        if ($e.Kind -eq 'http') {
            $lines.Add('    url: "' + $e.Url.Replace('\', '\\').Replace('"', '\"') + '"')
            $lines.Add('    interval: 86400')
        }
        $lines.Add("    path: $($e.Path)")
        $lines.Add("    health-check: $ImportHealthCheck")
    }
    return $lines.ToArray()
}

# 把导入源写进 config.yaml 的标记之间；老配置没有标记时补在 proxy-providers 段末尾
function Set-ImportedProvidersInText([string]$Text, $Entries) {
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($l in (Split-ConfigLines $Text)) { $lines.Add($l) }
    $begin = $lines.IndexOf($ImportedBegin)
    $end = $lines.IndexOf($ImportedEnd)
    if ($begin -lt 0 -or $end -le $begin) {
        if ($begin -ge 0) { $lines.RemoveAt($begin) }
        if ($end -ge 0) { $lines.Remove($ImportedEnd) | Out-Null }
        $pp = -1
        for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^proxy-providers\s*:\s*(?:#.*)?$') { $pp = $i; break } }
        if ($pp -lt 0) { throw 'config.yaml 缺少 proxy-providers 段，无法添加导入的节点' }
        $last = $pp
        for ($i = $pp + 1; $i -lt $lines.Count; $i++) {
            $l = $lines[$i]
            if ($l -match '^\S') { break }
            if ($l.Trim().Length -gt 0) { $last = $i }
        }
        $lines.Insert($last + 1, $ImportedEnd)
        $lines.Insert($last + 1, $ImportedBegin)
        $begin = $last + 1
        $end = $last + 2
    }
    if ($end - $begin - 1 -gt 0) { $lines.RemoveRange($begin + 1, $end - $begin - 1) }
    # 逐行插入：PowerShell 5.1 把函数返回的 List 传给 InsertRange 会报「Argument types do not match」
    $at = $begin + 1
    foreach ($l in @(Format-ImportedProviderLines $Entries)) { $lines.Insert($at, [string]$l); $at++ }
    $out = Join-ConfigLines $lines.ToArray() $Text
    # 带前置的自建节点不能出现在它能绕回去的分组里（否则内核栈溢出崩溃），见 custom-nodes.ps1
    $guard = Set-RelayGuardInText $out (Read-CustomNodes)
    if ($guard.Errors.Count -gt 0) { throw ('自建节点的前置会绕圈：' + ($guard.Errors -join '；') + '。请在「自建节点」里改前置') }
    return $guard.Text
}

# ---------- 分组 ----------
# 顶层 proxy-groups 里某个组的行范围 [Start, End)
function Find-ProxyGroup($Lines, [string]$Name) {
    $pg = -1
    for ($i = 0; $i -lt $Lines.Count; $i++) { if ($Lines[$i] -match '^proxy-groups\s*:\s*(?:#.*)?$') { $pg = $i; break } }
    if ($pg -lt 0) { return $null }
    $pgEnd = $Lines.Count
    for ($i = $pg + 1; $i -lt $Lines.Count; $i++) { if ($Lines[$i] -match '^\S' -and -not $Lines[$i].StartsWith('#')) { $pgEnd = $i; break } }
    $start = -1
    for ($i = $pg + 1; $i -lt $pgEnd; $i++) {
        if ($Lines[$i] -match '^  -\s+name\s*:\s*(.+)$' -and (ConvertFrom-YamlScalar $Matches[1]) -eq $Name) { $start = $i; break }
    }
    if ($start -lt 0) { return [pscustomobject]@{ Found = $false; SectionStart = $pg; SectionEnd = $pgEnd; Start = -1; End = -1 } }
    $end = $pgEnd
    for ($i = $start + 1; $i -lt $pgEnd; $i++) { if ($Lines[$i] -match '^  -\s+' -or $Lines[$i] -match '^\S') { $end = $i; break } }
    while ($end -gt $start + 1 -and $Lines[$end - 1].Trim() -eq '') { $end-- }
    return [pscustomobject]@{ Found = $true; SectionStart = $pg; SectionEnd = $pgEnd; Start = $start; End = $end }
}

function Format-YamlSingleQuoted([string]$Value) { return "'" + $Value.Replace("'", "''") + "'" }

$NewGroupBlocks = [ordered]@{
    '全部节点' = @(
        '  - name: 全部节点            # 想用哪个点哪个（日本、新加坡等也在这里）',
        '    type: select',
        '    include-all-providers: true',
        '    empty-fallback: REJECT')
    '自动选择' = @(
        '  - name: 自动选择            # 定时测速，自动用延迟最低的节点',
        '    type: url-test',
        '    include-all-providers: true',
        '    url: https://www.gstatic.com/generate_204',
        '    interval: 300',
        '    tolerance: 50',
        '    lazy: true',
        '    empty-fallback: REJECT')
}

# 老版本出厂分组 → 现在的写法。只改认得出的出厂写法，用户改过的保持原样（记进 Skipped）。
function Update-ConfigLayoutInText([string]$Text) {
    $changes = New-Object System.Collections.Generic.List[string]
    $skipped = New-Object System.Collections.Generic.List[string]
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($l in (Split-ConfigLines $Text)) { $lines.Add($l) }

    # 1) 地区组：use: [nodes] → include-all-providers；老 filter → 新 filter
    foreach ($rg in $RegionGroups) {
        $g = Find-ProxyGroup $lines $rg.Name
        if (-not $g -or -not $g.Found) { $skipped.Add("找不到「$($rg.Name)」"); continue }
        $useIdx = -1; $useOk = $false; $hasAll = $false; $filterIdx = -1; $filterVal = $null
        for ($i = $g.Start + 1; $i -lt $g.End; $i++) {
            $l = $lines[$i]
            if ($l -match '^    use\s*:\s*\[\s*nodes\s*\]\s*(?:#.*)?$') { $useIdx = $i; $useOk = $true }
            elseif ($l -match '^    use\s*:') { $useIdx = $i }
            elseif ($l -match '^    include-all-providers\s*:\s*true') { $hasAll = $true }
            elseif ($l -match '^    filter\s*:\s*(.+)$') { $filterIdx = $i; $filterVal = ConvertFrom-YamlScalar $Matches[1] }
        }
        if (-not $hasAll) {
            if ($useOk) { $lines[$useIdx] = '    include-all-providers: true'; $changes.Add("$($rg.Name) 改为包含所有节点来源") }
            else { $skipped.Add("$($rg.Name) 的 use: 改过，没有动") }
        }
        if ($filterIdx -ge 0 -and $filterVal -ceq $rg.Legacy) {
            $lines[$filterIdx] = '    filter: ' + (Format-YamlSingleQuoted $rg.Filter)
            $changes.Add("$($rg.Name) 按名字自动归类（港 / Hong Kong / 🇭🇰 等也算）")
        }
    }

    # 2) 新分组：没有就加在 proxy-groups 段末尾
    foreach ($name in $NewGroupBlocks.Keys) {
        $g = Find-ProxyGroup $lines $name
        if (-not $g) { $skipped.Add('找不到 proxy-groups 段'); break }
        if ($g.Found) { continue }
        $last = $g.SectionStart
        for ($i = $g.SectionStart + 1; $i -lt $g.SectionEnd; $i++) { if ($lines[$i].Trim().Length -gt 0 -and -not ($lines[$i] -match '^#')) { $last = $i } }
        $at = $last + 1
        foreach ($b in @('') + @($NewGroupBlocks[$name])) { $lines.Insert($at, [string]$b); $at++ }
        $changes.Add("新增分组「$name」")
    }

    # 3) 默认出口：出厂的 [香港组, 美国组, DIRECT] 补上两个新分组
    $g = Find-ProxyGroup $lines '默认出口'
    if ($g -and $g.Found) {
        for ($i = $g.Start + 1; $i -lt $g.End; $i++) {
            if ($lines[$i] -match '^(    proxies\s*:\s*)\[(.*)\](\s*(?:#.*)?)$') {
                $prefix = $Matches[1]; $tail = $Matches[3]
                $items = @($Matches[2].Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
                $want = @('全部节点', '自动选择') | Where-Object { $items -notcontains $_ }
                if (@($want).Count -gt 0) {
                    $pos = [Array]::IndexOf($items, 'DIRECT'); if ($pos -lt 0) { $pos = $items.Count }
                    $newItems = @()
                    if ($pos -gt 0) { $newItems += $items[0..($pos - 1)] }
                    $newItems += $want
                    if ($pos -lt $items.Count) { $newItems += $items[$pos..($items.Count - 1)] }
                    $lines[$i] = $prefix + '[' + ($newItems -join ', ') + ']' + $tail
                    $changes.Add('「默认出口」可以选「全部节点」「自动选择」')
                }
                break
            }
        }
    }

    return [pscustomobject]@{
        Text    = (Join-ConfigLines $lines.ToArray() $Text)
        Changes = @($changes)
        Skipped = @($skipped)
    }
}

# 按节点名维护地区组的 filter：现有 filter 一个都匹配不上就换成新写法或去掉（免得整组为空 → REJECT），
# 没有 filter 而节点里有该地区的就补上。只动出厂写法（老的 ^HK- / 新的宽正则），用户自写的 filter 不碰。
function Update-RegionFiltersInText([string]$Text, [string[]]$Names) {
    $removed = New-Object System.Collections.Generic.List[string]
    $restored = New-Object System.Collections.Generic.List[string]
    $nameList = @($Names | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($nameList.Count -eq 0) {
        return [pscustomobject]@{ Text = $Text; Changed = $false; Removed = @(); Restored = @() }
    }
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($l in (Split-ConfigLines $Text)) { $lines.Add($l) }

    foreach ($rg in $RegionGroups) {
        $g = Find-ProxyGroup $lines $rg.Name
        if (-not $g -or -not $g.Found) { continue }
        $filterIdx = -1; $filterVal = $null; $anchor = $g.Start
        for ($i = $g.Start + 1; $i -lt $g.End; $i++) {
            $l = $lines[$i]
            if ($l -match '^    filter\s*:\s*(.+)$') { $filterIdx = $i; $filterVal = ConvertFrom-YamlScalar $Matches[1] }
            elseif ($l -match '^    (?:use|include-all-providers|include-all|type|proxies)\s*:') {
                $anchor = $i
                while ($anchor + 1 -lt $g.End -and $lines[$anchor + 1] -match '^\s{5,}\S|^\s{4,}-\s') { $anchor++ }
            }
        }
        $matchNew = @($nameList | Where-Object { [regex]::IsMatch($_, $rg.Filter) }).Count -gt 0
        $newLine = '    filter: ' + (Format-YamlSingleQuoted $rg.Filter)
        if ($filterIdx -ge 0) {
            $ours = ($filterVal -ceq $rg.Legacy -or $filterVal -ceq $rg.Filter)
            if (-not $ours) { continue }
            $matchCur = $false
            try { $matchCur = @($nameList | Where-Object { [regex]::IsMatch($_, $filterVal) }).Count -gt 0 } catch { }
            if ($matchCur) { continue }
            if ($matchNew) { $lines[$filterIdx] = $newLine; $restored.Add($rg.Name) }
            else { $lines.RemoveAt($filterIdx); $removed.Add($rg.Name) }
        } elseif ($matchNew) {
            $lines.Insert($anchor + 1, $newLine)
            $restored.Add($rg.Name)
        }
    }
    $changed = ($removed.Count + $restored.Count) -gt 0
    return [pscustomobject]@{
        Text     = $(if ($changed) { Join-ConfigLines $lines.ToArray() $Text } else { $Text })
        Changed  = $changed
        Removed  = @($removed)
        Restored = @($restored)
    }
}

# ---------- 把识别结果存进私有文件 ----------
# 返回新增了多少：Links / Subscriptions / Yaml
function Add-ImportedSources($Parsed, [string]$MainUrl = '') {
    $added = [pscustomobject]@{ Links = 0; Subscriptions = 0; Yaml = 0 }
    if ($Parsed.Links.Count -gt 0) {
        $cur = New-Object System.Collections.Generic.List[string]
        foreach ($l in (Read-LinesFile (Get-LinksFilePath))) { if (-not $cur.Contains($l)) { $cur.Add($l) } }
        foreach ($l in $Parsed.Links) { if (-not $cur.Contains($l)) { $cur.Add($l); $added.Links++ } }
        Write-LinesFile (Get-LinksFilePath) ($cur.ToArray()) '# 导入的分享链接，一行一条（由 import-subscription 维护；删掉某行后再运行一次 import-subscription.cmd -Refresh 即生效）'
    }
    if ($Parsed.Subscriptions.Count -gt 0) {
        $cur = New-Object System.Collections.Generic.List[string]
        foreach ($u in (Read-LinesFile (Get-ExtraSubsFilePath))) { if (-not $cur.Contains($u)) { $cur.Add($u) } }
        foreach ($u in $Parsed.Subscriptions) {
            if ($u -ceq $MainUrl) { continue }
            if (-not $cur.Contains($u)) { $cur.Add($u); $added.Subscriptions++ }
        }
        Write-LinesFile (Get-ExtraSubsFilePath) ($cur.ToArray()) '# 额外订阅，一行一条（主订阅在 subscription.txt）'
    }
    foreach ($y in $Parsed.Yaml) {
        $body = $y.TrimEnd() + "`n"
        if ($body -notmatch '(?m)^proxies\s*:') { $body = "proxies:`n" + $body }
        $path = Join-Path $PrivDir ('import-' + (Get-ShortHash $body) + '.yaml')
        if (-not (Test-Path -LiteralPath $path)) {
            [IO.File]::WriteAllText($path, $body, (New-Object Text.UTF8Encoding($false)))
            $added.Yaml++
        }
    }
    return $added
}

function Clear-ImportedSources {
    # 自建节点不算「导入」，单独在「自建节点」里管理
    foreach ($rel in @(Get-ImportedRelPaths | Where-Object { $_ -notlike 'private\custom*' })) {
        Remove-Item -LiteralPath (Join-Path $ConfDir $rel) -Force -ErrorAction SilentlyContinue
    }
    Get-ChildItem -LiteralPath $PrivDir -File -Filter 'sub-*.cache' -ErrorAction SilentlyContinue |
        Remove-Item -Force -ErrorAction SilentlyContinue
}

# 导入源都在、但 nodes.yaml / infra-direct.yaml 还是没填的示例时，换成空文件，内核才能启动
# （只用分享链接或机场订阅的人没有自建 VPS，也就没有这两个文件可填）。原文件存进 backup\history。
function Reset-UnfilledPrivateFiles([string]$BackupDir) {
    $done = @()
    $targets = @(
        @{ Rel = 'private\infra-direct.yaml'; Empty = "# 没有自建 VPS 时为空；有的话按 infra-direct.example.yaml 填写`npayload: []`n" }
    )
    if (-not (Test-SubscriptionMode)) {
        $targets += @{ Rel = 'private\nodes.yaml'; Empty = "# 节点来自导入（links.txt / subscriptions.txt / import-*.yaml）；有自建节点时按 nodes.example.yaml 填写`nproxies: []`n" }
    }
    foreach ($t in $targets) {
        $p = Join-Path $ConfDir $t.Rel
        $needs = $true
        if (Test-Path -LiteralPath $p) {
            $txt = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8)
            $needs = (@(Find-PlaceholdersInText $txt).Count -gt 0)
            if ($needs -and $BackupDir) {
                New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
                Copy-Item -LiteralPath $p -Destination (Join-Path $BackupDir ((Split-Path -Leaf $p) + '.unfilled')) -Force
            }
        }
        if ($needs) {
            New-Item -ItemType Directory -Path (Split-Path -Parent $p) -Force | Out-Null
            [IO.File]::WriteAllText($p, $t.Empty, (New-Object Text.UTF8Encoding($false)))
            $done += $t.Rel
        }
    }
    return $done
}

# ---------- 一次性改写 config.yaml：迁移分组 → 渲染导入源 → 按节点名维护地区 filter ----------
function Sync-ImportedConfigText([string]$Text, [string[]]$Names) {
    $layout = Update-ConfigLayoutInText $Text
    $t = Set-ImportedProvidersInText $layout.Text (Get-ImportedProviderEntries)
    $rf = Update-RegionFiltersInText $t $Names
    return [pscustomobject]@{
        Text           = $rf.Text
        LayoutChanges  = $layout.Changes
        LayoutSkipped  = $layout.Skipped
        FilterRemoved  = $rf.Removed
        FilterRestored = $rf.Restored
    }
}

# 所有节点来源的节点名：主订阅 / 额外订阅（直连拉一次）+ 分享链接 + 粘贴的 YAML + nodes.yaml
function Get-AllNodeNames([int]$TimeoutSec = 20) {
    $names = New-Object System.Collections.Generic.List[string]
    $fetch = @()
    if (Test-SubscriptionMode) { $fetch += (Get-SubscriptionUrl) }
    else {
        $nodesPath = Join-Path $PrivDir 'nodes.yaml'
        if (Test-Path -LiteralPath $nodesPath) {
            foreach ($n in (Get-SubscriptionNodeNamesFromText ([IO.File]::ReadAllText($nodesPath, [Text.Encoding]::UTF8)))) { $names.Add($n) }
        }
    }
    foreach ($e in (Get-ImportedProviderEntries)) { if ($e.Kind -eq 'http') { $fetch += $e.Url } }
    foreach ($u in $fetch) {
        $r = Invoke-Native 'curl.exe' @('-sSL', '--fail', '-A', 'mihomo/1.19.32', '--max-time', "$TimeoutSec", $u)
        if ($r.ExitCode -eq 0) { foreach ($n in (Get-NodeNamesFromSubscriptionContent ($r.Output -join "`n"))) { $names.Add($n) } }
    }
    $p = [pscustomobject]@{ Links = (Read-LinesFile (Get-LinksFilePath)); Yaml = @() }
    foreach ($f in (Get-ImportedYamlFiles)) { $p.Yaml += [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8) }
    $customYaml = Join-Path $PrivDir 'custom.yaml'
    if (Test-Path -LiteralPath $customYaml) { $p.Yaml += [IO.File]::ReadAllText($customYaml, [Text.Encoding]::UTF8) }
    foreach ($n in (Get-ImportNodeNames $p)) { $names.Add($n) }
    return @($names)
}

# 给人看的导入源摘要（订阅地址打码）
function Get-ImportedSummary {
    $out = @()
    if (Test-SubscriptionMode) { $out += ('主订阅：' + (Protect-SecretUrl (Get-SubscriptionUrl) -Strict)) }
    foreach ($e in (Get-ImportedProviderEntries)) {
        switch ($e.Kind) {
            'http' { $out += ('额外订阅 {0}：{1}' -f $e.Name, (Protect-SecretUrl $e.Url -Strict)) }
            default {
                if ($e.Name -eq 'links') { $out += ('分享链接：{0} 条（config\private\links.txt）' -f $e.Count) }
                elseif ($e.Name -eq 'custom') { $out += ('自建节点：{0} 台（托盘「自建节点」或 custom-node.cmd 管理）' -f $e.Count) }
                else { $out += ('Clash 节点配置：config\private\{0}.yaml' -f $e.Name) }
            }
        }
    }
    return $out
}

# 内核重启后看看每个导入源实际加载了多少节点（分享链接里有一条格式不对时，内核会整份拒收）
function Show-ImportedLoadResult {
    foreach ($e in (Get-ImportedProviderEntries)) {
        $n = -1
        for ($try = 0; $try -lt 6 -and $n -le 0; $try++) {
            try { $p = Invoke-Api ('/providers/proxies/' + [Uri]::EscapeDataString($e.Name)); $n = @($p.proxies).Count } catch { $n = -1 }
            if ($n -le 0) { Start-Sleep -Milliseconds 500 }
        }
        $label = if ($e.Name -eq 'links') { '分享链接' } elseif ($e.Name -eq 'custom') { '自建节点' } elseif ($e.Kind -eq 'http') { "额外订阅 $($e.Name)" } else { "Clash 节点配置 $($e.Name)" }
        if ($n -gt 0) {
            if ($null -ne $e.Count -and $n -lt $e.Count) { Write-Warn2 ("{0}：加载了 {1} / {2} 个节点，其余的内核没认出来" -f $label, $n, $e.Count) }
            else { Write-Ok ("{0}：已加载 {1} 个节点" -f $label, $n) }
        } elseif ($e.Kind -eq 'http') {
            Write-Warn2 ("{0}：还没拉到节点（订阅打不开或格式不对），稍后在面板里刷新该订阅" -f $label)
        } else {
            Write-Warn2 ("{0}：内核没有加载任何节点，可能有一条链接格式不对（详见 logs.cmd）。删掉 config\private\links.txt 里可疑的行后运行 import-subscription.cmd -Refresh，或 rollback.cmd 撤销" -f $label)
        }
    }
}
