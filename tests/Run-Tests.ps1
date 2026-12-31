# mihomo-kit 自动化测试套件（非侵入式：仅使用临时目录与本地回环端口，不安装服务、不改动系统设置）
# 兼容 Windows PowerShell 5.1 与 PowerShell 7。本文件必须保存为 UTF-8 with BOM + CRLF。
$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent $PSScriptRoot
$script:Passed = 0
$script:Failed = 0
$script:Failures = New-Object System.Collections.Generic.List[string]

function Invoke-Test([string]$Name, [scriptblock]$Body) {
    try {
        & $Body
        $script:Passed++
        Write-Host ("  [PASS] {0}" -f $Name) -ForegroundColor Green
    } catch {
        $script:Failed++
        $msg = "{0}: {1}" -f $Name, $_.Exception.Message
        $where = @(($_.ScriptStackTrace -split "`r?`n") | Where-Object { $_ -and $_ -notmatch 'Run-Tests\.ps1' } | Select-Object -First 3)
        if ($where.Count -gt 0) { $msg += ' @ ' + ($where -join ' <- ') }
        $script:Failures.Add($msg)
        Write-Host ("  [FAIL] {0}" -f $msg) -ForegroundColor Red
    }
}

function Assert-True([bool]$Condition, [string]$Message = 'Expected condition to be true') {
    if (-not $Condition) { throw $Message }
}

function Assert-Equal($Actual, $Expected, [string]$Message = '') {
    if ($Actual -cne $Expected) {
        $prefix = if ($Message) { "$Message — " } else { '' }
        throw ("{0}Expected '{1}', got '{2}'" -f $prefix, $Expected, $Actual)
    }
}

function Assert-Throws([scriptblock]$Body, [string]$Message = 'Expected exception to be thrown') {
    $threw = $false
    try { & $Body } catch { $threw = $true }
    if (-not $threw) { throw $Message }
}

Write-Host ''
Write-Host ("== mihomo-kit Tests (PowerShell {0} / {1})" -f $PSVersionTable.PSVersion, $PSVersionTable.PSEdition) -ForegroundColor Cyan

# =====================================================================
# 1. 静态语法与编码卫生检查
# =====================================================================
Write-Host ''
Write-Host '== 1. Static AST, Encoding & Hygiene Checks' -ForegroundColor Cyan

Invoke-Test 'All *.ps1 files parse cleanly with PowerShell AST' {
    $psFiles = Get-ChildItem -LiteralPath $RepoRoot -Recurse -File -Filter '*.ps1' |
        Where-Object { $_.FullName -notlike '*\.git\*' }
    Assert-True ($psFiles.Count -ge 20) ("Expected at least 20 .ps1 files, found $($psFiles.Count)")
    $errs = @()
    foreach ($f in $psFiles) {
        $tokens = $null; $parseErrors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$parseErrors)
        if ($parseErrors.Count -gt 0) {
            $errs += ("{0}: {1}" -f $f.FullName, (($parseErrors | ForEach-Object { $_.Message }) -join '; '))
        }
    }
    Assert-True ($errs.Count -eq 0) ($errs -join "`n")
}

Invoke-Test 'All *.ps1 and tray/MihomoTray.cs are UTF-8 with BOM and CRLF' {
    $targets = @(Get-ChildItem -LiteralPath $RepoRoot -Recurse -File -Filter '*.ps1' | Where-Object { $_.FullName -notlike '*\.git\*' })
    $targets += Get-Item -LiteralPath (Join-Path $RepoRoot 'tray\MihomoTray.cs')
    $bad = @()
    foreach ($f in $targets) {
        $b = [IO.File]::ReadAllBytes($f.FullName)
        $hasBom = ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF)
        $text = [Text.Encoding]::UTF8.GetString($b)
        $bareLf = ([regex]::Matches($text, "(?<!`r)`n")).Count
        if (-not $hasBom) { $bad += ("{0}: missing UTF-8 BOM" -f $f.Name) }
        if ($bareLf -gt 0) { $bad += ("{0}: has {1} bare LF line endings" -f $f.Name, $bareLf) }
    }
    Assert-True ($bad.Count -eq 0) ($bad -join '; ')
}

Invoke-Test 'All *.cmd launchers use CRLF and system-tweaks launchers forward %*' {
    $cmds = Get-ChildItem -LiteralPath $RepoRoot -Recurse -File -Filter '*.cmd' |
        Where-Object { $_.FullName -notlike '*\.git\*' }
    Assert-True ($cmds.Count -ge 20) ("Expected at least 20 .cmd files, found $($cmds.Count)")
    $bad = @()
    foreach ($f in $cmds) {
        $text = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)
        $bareLf = ([regex]::Matches($text, "(?<!`r)`n")).Count
        if ($bareLf -gt 0) { $bad += ("{0}: has {1} bare LF" -f $f.FullName.Substring($RepoRoot.Length + 1), $bareLf) }
    }
    Assert-True ($bad.Count -eq 0) ($bad -join '; ')

    foreach ($name in @('system-tweaks-apply.cmd', 'system-tweaks-revert.cmd')) {
        $t = [IO.File]::ReadAllText((Join-Path $RepoRoot $name), [Text.Encoding]::UTF8)
        Assert-True ($t.Contains('%*')) "$name must forward %*"
    }
}

Invoke-Test 'YAML config files use LF without BOM and have no stack:mips typo' {
    $yamls = Get-ChildItem -LiteralPath (Join-Path $RepoRoot 'config') -Recurse -File -Filter '*.yaml'
    foreach ($f in $yamls) {
        $b = [IO.File]::ReadAllBytes($f.FullName)
        $hasBom = ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF)
        Assert-True (-not $hasBom) "$($f.Name) should not have BOM"
        $text = [Text.Encoding]::UTF8.GetString($b)
        $crlf = ([regex]::Matches($text, "`r`n")).Count
        Assert-Equal $crlf 0 "$($f.Name) should use LF only"
    }
    $cfgText = [IO.File]::ReadAllText((Join-Path $RepoRoot 'config\config.template.yaml'), [Text.Encoding]::UTF8)
    Assert-True ($cfgText -notmatch '可试\s+mips|stack:\s*mips') 'config.yaml must not contain invalid TUN stack typo mips'
    Assert-True ($cfgText.Contains('mixed')) 'config.yaml comment should reference valid mixed stack'
}

Invoke-Test 'No broken references to system-tweaks.cmd or [Microsoft.VisualBasic]::Interaction' {
    $files = Get-ChildItem -LiteralPath $RepoRoot -Recurse -File |
        Where-Object {
            $_.FullName -notlike '*\.git\*' -and
            $_.FullName -ne $PSCommandPath -and
            $_.Extension -in '.ps1', '.cmd', '.md', '.txt', '.cs'
        }
    foreach ($f in $files) {
        $text = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)
        Assert-True (-not ($text -match 'system-tweaks\.cmd')) "$($f.Name) references non-existent system-tweaks.cmd"
        Assert-True (-not ($text -match '\[Microsoft\.VisualBasic\]::Interaction')) "$($f.Name) contains invalid double-colon VisualBasic syntax"
    }
}

Invoke-Test '.gitignore protects private secrets, subscription.txt, and doctor reports' {
    $gi = [IO.File]::ReadAllText((Join-Path $RepoRoot '.gitignore'), [Text.Encoding]::UTF8)
    Assert-True ($gi -match '(?m)^config/private/\*\.yaml\s*$') '.gitignore missing config/private/*.yaml'
    Assert-True ($gi -match '(?m)^config/private/subscription\.txt\s*$') '.gitignore missing config/private/subscription.txt'
    Assert-True ($gi -match '(?m)^config/private/\*\.txt\s*$') '.gitignore missing config/private/*.txt'
    Assert-True ($gi -match '(?m)^doctor-report-\*\.txt\s*$') '.gitignore missing doctor-report-*.txt'
    Assert-True ($gi -match '(?m)^config/config\.yaml\s*$') '.gitignore missing config/config.yaml (runtime config holds the panel secret)'
    Assert-True (Test-Path -LiteralPath (Join-Path $RepoRoot 'config\config.template.yaml')) 'config/config.template.yaml must ship with the kit'

    $gitCmd = Get-Command 'git' -ErrorAction SilentlyContinue
    if ($gitCmd) {
        foreach ($sample in @('config/private/subscription.txt', 'config/private/nodes.yaml', 'config/private/links.txt', 'config/private/subscriptions.txt', 'config/private/import-0a1b2c3d.yaml', 'config/private/sub-0a1b2c3d.cache', 'doctor-report-20261204-000000.txt', 'config/config.yaml')) {
            $oldEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
            try {
                $out = & git -C $RepoRoot check-ignore $sample 2>&1
                $code = $LASTEXITCODE
            } finally { $ErrorActionPreference = $oldEap }
            Assert-Equal $code 0 "git check-ignore failed for $sample ($out)"
        }
    }
}

# =====================================================================
# 2. scripts/common.ps1 纯函数单元测试
# =====================================================================
Write-Host ''
Write-Host '== 2. Unit Tests for scripts/common.ps1 Helpers' -ForegroundColor Cyan

. (Join-Path $RepoRoot 'scripts\common.ps1')

Invoke-Test 'ConvertFrom-YamlScalar & Get-ConfigValueFromText handle quotes and inline # comments' {
    $sample = @(
        "mixed-port: '7898'  # single-quoted port"
        'secret: "abc#123"   # hash inside double quotes'
        "alt-secret: 'x#y''z' # single-quoted with escaped quote and hash"
        'esc-secret: "a\"b\\c" # escaped quotes and backslash'
        'plain-val: hello-world # trailing comment'
        'empty-quoted: ""'
    ) -join "`n"

    Assert-Equal (Get-ConfigValueFromText $sample 'mixed-port' '7897') '7898'
    Assert-Equal (Get-ConfigValueFromText $sample 'secret' '') 'abc#123'
    Assert-Equal (Get-ConfigValueFromText $sample 'alt-secret' '') "x#y'z"
    Assert-Equal (Get-ConfigValueFromText $sample 'esc-secret' '') 'a"b\c'
    Assert-Equal (Get-ConfigValueFromText $sample 'plain-val' '') 'hello-world'
    Assert-Equal (Get-ConfigValueFromText $sample 'empty-quoted' 'fallback') ''
    Assert-Equal (Get-ConfigValueFromText $sample 'missing-key' 'default-val') 'default-val'
    Assert-Equal (ConvertFrom-YamlScalar '"\N\R\T\n\r\t"') ("NRT`n`r`t") 'YAML double-quoted escape handling must be case-sensitive'
}

Invoke-Test 'ConvertTo-ApiEndpointInfo normalizes hosts/IPv6 and rejects invalid host chars or out-of-range ports' {
    $e1 = ConvertTo-ApiEndpointInfo '127.0.0.1:9097'
    Assert-Equal $e1.Host '127.0.0.1'; Assert-Equal $e1.Port 9097; Assert-Equal $e1.Base 'http://127.0.0.1:9097'

    $e2 = ConvertTo-ApiEndpointInfo ':9098'
    Assert-Equal $e2.Host '127.0.0.1'; Assert-Equal $e2.Port 9098; Assert-Equal $e2.Base 'http://127.0.0.1:9098'

    $e3 = ConvertTo-ApiEndpointInfo '0.0.0.0:9099'
    Assert-Equal $e3.Host '127.0.0.1'; Assert-Equal $e3.Port 9099; Assert-Equal $e3.Base 'http://127.0.0.1:9099'

    $e4 = ConvertTo-ApiEndpointInfo '[::]:9100'
    Assert-Equal $e4.Host '127.0.0.1'; Assert-Equal $e4.Port 9100; Assert-Equal $e4.Base 'http://127.0.0.1:9100'

    $e5 = ConvertTo-ApiEndpointInfo 'http://localhost:9101/'
    Assert-Equal $e5.Host 'localhost'; Assert-Equal $e5.Port 9101; Assert-Equal $e5.Base 'http://localhost:9101'

    $e6 = ConvertTo-ApiEndpointInfo '[::1]:9102'
    Assert-Equal $e6.Host '[::1]'; Assert-Equal $e6.Port 9102; Assert-Equal $e6.Base 'http://[::1]:9102'

    Assert-Throws { [void](ConvertTo-ApiEndpointInfo '127.0.0.1" --arg:9097') } 'Quote/space injection in host must throw'
    Assert-Throws { [void](ConvertTo-ApiEndpointInfo '127.0.0.1:99999') } 'Port > 65535 must throw'
    Assert-Throws { [void](ConvertTo-ApiEndpointInfo ':0') } 'Port 0 must throw'
    Assert-Throws { [void](ConvertTo-ApiEndpointInfo '127.0.0.1:9097/evil') } 'Path inside controller must throw'
    Assert-Throws { [void](ConvertTo-ApiEndpointInfo '[fe80::1%eth0]:9097') } 'IPv6 scope ID (%) in host must throw'
    Assert-Throws { [void](ConvertTo-ApiEndpointInfo '[fe80::1%251]:9097') } 'Percent-encoded IPv6 scope ID in host must throw'
    Assert-True (-not (Test-ValidHostToken 'fe80::1%eth0')) 'Test-ValidHostToken must reject % in IPv6 zone ID'
    Assert-True (-not (Test-ValidHostToken '127.0.0.1%00')) 'Test-ValidHostToken must reject % in host'
}

Invoke-Test 'Get-PanelUrl escapes secret, handles IPv6 cleanly, and rejects invalid host/port/placeholder' {
    $u = Get-PanelUrl -ApiHost '127.0.0.1' -ApiPort 9098 -Secret 'a+b&c=d#e%f'
    Assert-Equal $u 'http://127.0.0.1:9098/ui/?hostname=127.0.0.1&port=9098&secret=a%2Bb%26c%3Dd%23e%25f'

    $u6 = Get-PanelUrl -ApiHost '[::1]' -ApiPort 9098 -Secret 's1'
    Assert-Equal $u6 'http://[::1]:9098/ui/?hostname=%3A%3A1&port=9098&secret=s1'

    $u6Bare = Get-PanelUrl -ApiHost '::1' -ApiPort 9098 -Secret 's1'
    Assert-Equal $u6Bare 'http://[::1]:9098/ui/?hostname=%3A%3A1&port=9098&secret=s1'

    Assert-Throws { [void](Get-PanelUrl -ApiHost '127.0.0.1' -ApiPort 9097 -Secret '') } 'Empty secret should throw'
    Assert-Throws { [void](Get-PanelUrl -ApiHost '127.0.0.1' -ApiPort 9097 -Secret '__API_SECRET__') } 'Placeholder secret should throw'
    Assert-Throws { [void](Get-PanelUrl -ApiHost '127.0.0.1" --evil' -ApiPort 9097 -Secret 'ok') } 'Unsafe host should throw'
    Assert-Throws { [void](Get-PanelUrl -ApiHost 'fe80::1%eth0' -ApiPort 9097 -Secret 'ok') } 'Host with % should throw'
    Assert-Throws { [void](Get-PanelUrl -ApiHost '127.0.0.1' -ApiPort 70000 -Secret 'ok') } 'Out-of-range port should throw'
}

Invoke-Test 'ConvertFrom-SubscriptionFileText validates single-line URLs and rejects multi-line injection' {
    Assert-Equal (ConvertFrom-SubscriptionFileText "https://panel.example.com/u/abc123") 'https://panel.example.com/u/abc123'
    Assert-Equal (ConvertFrom-SubscriptionFileText (([char]0xFEFF) + "`r`n# comment`r`n  https://panel.example.com/sub?token=xyz  `r`n`r`n")) 'https://panel.example.com/sub?token=xyz'
    Assert-True ($null -eq (ConvertFrom-SubscriptionFileText "https://a.example.com/1`nhttps://b.example.com/2")) 'Multi-line URL must be rejected'
    Assert-True ($null -eq (ConvertFrom-SubscriptionFileText "https://a.example.com/has space")) 'URL with spaces must be rejected'
    Assert-True ($null -eq (ConvertFrom-SubscriptionFileText "file:///C:/Windows/win.ini")) 'Non-HTTP scheme must be rejected'
    Assert-True ($null -eq (ConvertFrom-SubscriptionFileText "   ")) 'Blank text must be rejected'
}

Invoke-Test 'Get-SubscriptionNodeNamesFromText parses block/flow/JSON/nested proxies and ignores proxy-groups' {
    $subYaml = @(
        'proxies:'
        '  - name: HK-Reality   # primary hk'
        '    type: vless'
        '  - "name": "US-Hy2 # fast"'
        '    type: hysteria2'
        '  - type: ss'
        "    'name': 'HK-Alt'"
        '  - reality-opts:'
        '      public-key: abc'
        '      short-id: 1234'
        '    name: HK-AfterNested'
        '  - {name: "US-Flow, 1", type: vless, server: 1.2.3.4}'
        "  - { type: trojan, name: 'JP-Flow # test', port: 443 }"
        '  - {name: SG-Plain, type: ss}'
        '  - {"name": "HK-JsonKey", "type": "vless", "server": "1.2.3.4"}'
        "  - {'name': 'US-SingleKey', 'type': 'hysteria2'}"
        '  - {type: vless, opts: { name: INNER, nested: [1, 2] }, name: HK-OUTER}'
        ''
        'proxy-groups:'
        '  - name: 默认出口'
        '    type: select'
        '  - name: 香港组'
        '    type: select'
        '  - name: 美国组'
        '    type: select'
    ) -join "`n"

    $names = Get-SubscriptionNodeNamesFromText $subYaml
    Assert-Equal $names.Count 10 ("Expected 10 proxy names, got: $($names -join ', ')")
    Assert-Equal $names[0] 'HK-Reality'
    Assert-Equal $names[1] 'US-Hy2 # fast'
    Assert-Equal $names[2] 'HK-Alt'
    Assert-Equal $names[3] 'HK-AfterNested'
    Assert-Equal $names[4] 'US-Flow, 1'
    Assert-Equal $names[5] 'JP-Flow # test'
    Assert-Equal $names[6] 'SG-Plain'
    Assert-Equal $names[7] 'HK-JsonKey'
    Assert-Equal $names[8] 'US-SingleKey'
    Assert-Equal $names[9] 'HK-OUTER'
    Assert-True ($names -notcontains 'INNER') 'Must not pick nested mapping name over top-level name'
    Assert-True ($names -notcontains '默认出口') 'Must not include proxy-groups names'
    Assert-True ($names -notcontains '香港组') 'Must not include proxy-groups names'
}

Invoke-Test 'Set-SubscriptionProviderInConfigText updates ONLY nodes provider, preserves LF/rule-providers, and keeps region filters non-empty' {
    $origCfg = [IO.File]::ReadAllText((Join-Path $RepoRoot 'config\config.template.yaml'), [Text.Encoding]::UTF8)
    $hkLine = '    filter: ' + (Format-YamlSingleQuoted $RegionGroups[0].Filter)
    $usLine = '    filter: ' + (Format-YamlSingleQuoted $RegionGroups[1].Filter)

    # First import: file -> http
    $url1 = 'https://panel.example.com/u/firsttoken12345'
    $r1 = Set-SubscriptionProviderInConfigText -ConfigText $origCfg -Url $url1 -NodeNames @('HK-Reality', 'US-Reality')
    Assert-Equal $r1.Status 'updated'
    Assert-Equal (([regex]::Matches($r1.Text, "`r`n")).Count) 0 'Must preserve LF line endings without introducing CRLF'
    Assert-True ($r1.Text.Contains('    url: "https://panel.example.com/u/firsttoken12345"')) 'nodes.url must be written'
    Assert-Equal (([regex]::Matches($r1.Text, 'https://raw\.githubusercontent\.com/MetaCubeX/meta-rules-dat/')).Count) 6 'All 6 rule-providers URLs must remain intact'
    Assert-True ($r1.Text.Contains($hkLine)) 'HK filter kept'
    Assert-True ($r1.Text.Contains($usLine)) 'US filter kept'
    Assert-True ($r1.Text.Contains($ImportedBegin) -and $r1.Text.Contains($ImportedEnd)) 'imported-providers markers untouched'

    # Second import: http -> http with regex-special $ tokens, quotes, and backslashes
    $url2 = 'https://panel.example.com/sub?a=$1&b=$$&c=$&&d="q"&e=\x'
    $r2 = Set-SubscriptionProviderInConfigText -ConfigText $r1.Text -Url $url2 -NodeNames @('HK-Reality', 'US-Reality')
    Assert-Equal $r2.Status 'updated'
    Assert-Equal (([regex]::Matches($r2.Text, "`r`n")).Count) 0 'Second update must keep LF only'
    Assert-Equal (([regex]::Matches($r2.Text, 'https://raw\.githubusercontent\.com/MetaCubeX/meta-rules-dat/')).Count) 6 'Second update MUST NOT corrupt rule-providers URLs!'
    $expectedEscaped = '    url: "https://panel.example.com/sub?a=$1&b=$$&c=$&&d=\"q\"&e=\\x"'
    Assert-True ($r2.Text.Contains($expectedEscaped)) 'nodes.url must preserve literal $ tokens and escape quotes/backslashes'
    Assert-True (-not $r2.Text.Contains($url1)) 'Old nodes.url must be replaced'

    # Third import: idempotent same URL
    $r3 = Set-SubscriptionProviderInConfigText -ConfigText $r2.Text -Url $url2 -NodeNames $null
    Assert-Equal $r3.Status 'already'

    # 小写 hk-/us- 与机场命名都能归进去：filter 不动
    $rLower = Set-SubscriptionProviderInConfigText -ConfigText $r2.Text -Url $url2 -NodeNames @('hk-1', '🇺🇸 美国 01')
    Assert-Equal $rLower.Status 'already'

    # US-only subscription: drops HK filter (prevents empty 香港组 -> REJECT) while keeping US filter
    $rUsOnly = Set-SubscriptionProviderInConfigText -ConfigText $r2.Text -Url $url2 -NodeNames @('US-1', 'US-2')
    Assert-Equal $rUsOnly.Status 'updated'
    Assert-True (-not $rUsOnly.Text.Contains($hkLine)) 'HK filter must be removed for US-only subscription'
    Assert-True ($rUsOnly.Text.Contains($usLine)) 'US filter must stay for US-only subscription'
    Assert-True (-not $rUsOnly.Text.Contains("`n`n`n")) 'Removing filter must not leave stray blank lines'

    # Non-regional subscription: removes both filters cleanly
    $rGeneric = Set-SubscriptionProviderInConfigText -ConfigText $r2.Text -Url $url2 -NodeNames @('JP-1', 'SG-2')
    Assert-Equal $rGeneric.Status 'updated'
    Assert-True (-not $rGeneric.Text.Contains($hkLine)) 'HK filter removed'
    Assert-True (-not $rGeneric.Text.Contains($usLine)) 'US filter removed'
    Assert-Equal $rGeneric.FilterRemovedGroups.Count 2
    Assert-True (-not $rGeneric.Text.Contains("`n`n`n")) 'Must not leave stray blank lines'

    # Re-importing a regional subscription restores both filters
    $rRestored = Set-SubscriptionProviderInConfigText -ConfigText $rGeneric.Text -Url $url2 -NodeNames @('HK-1', '🇺🇸 United States 1')
    Assert-Equal $rRestored.Status 'updated'
    Assert-True ($rRestored.Text.Contains($hkLine)) 'HK filter must be restored'
    Assert-True ($rRestored.Text.Contains($usLine)) 'US filter must be restored'
    Assert-Equal $rRestored.FilterRestoredGroups.Count 2

    # Multi-line use: YAML sequence must NOT be split when restoring filter:
    $multiUseCfg = $rGeneric.Text -replace '    include-all-providers: true', "    use:`n      - nodes"
    $rMulti = Set-SubscriptionProviderInConfigText -ConfigText $multiUseCfg -Url $url2 -NodeNames @('HK-1', 'US-1')
    Assert-True ($rMulti.Text.Contains("    use:`n      - nodes`n$hkLine")) 'HK filter must be inserted AFTER multi-line use: items'
    Assert-True ($rMulti.Text.Contains("    use:`n      - nodes`n$usLine")) 'US filter must be inserted AFTER multi-line use: items'

    # Multi-line URL rejected
    Assert-Throws { [void](Set-SubscriptionProviderInConfigText -ConfigText $origCfg -Url "https://a.com/1`nhttps://b.com/2") }
}

Invoke-Test 'Subscription headers from a panel: interval, member page, title, traffic and expiry' {
    $hdrLines = @(
        'HTTP/1.1 302 Found', 'Location: https://panel.example.com/sub/abc.yaml', '',
        'HTTP/2 200', 'content-type: text/yaml; charset=utf-8',
        'Subscription-Userinfo: upload=12300000000; download=0; total=100000000000; expire=1800000000',
        'profile-update-interval: 12', ('Profile-Title: base64:' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('安然的节点'))),
        'profile-web-page-url: https://panel.example.com/#/u/abcdefabcdef', '')
    $h = ConvertFrom-HttpHeaderLines $hdrLines
    Assert-True (-not $h.ContainsKey('location')) 'Only the last response block counts'
    $info = Get-SubscriptionHeaderInfo $h
    Assert-Equal $info.IntervalSec 43200 'profile-update-interval is hours'
    Assert-Equal $info.WebPage 'https://panel.example.com/#/u/abcdefabcdef'
    Assert-Equal $info.Title '安然的节点' 'base64: title decoded'
    Assert-Equal $info.Usage.Upload 12300000000
    Assert-Equal $info.Usage.Total 100000000000
    Assert-Equal $info.Usage.Expire 1800000000

    foreach ($bad in @('0', '169', 'abc', '-3', '')) {
        Assert-Equal (Get-SubscriptionHeaderInfo @{ 'profile-update-interval' = $bad }).IntervalSec 0 "interval '$bad' ignored"
    }
    foreach ($bad in @('http://panel.example.com/#/u/x', 'https://u:p@panel.example.com/', 'javascript:alert(1)', 'https://a.com/"x', "https://a.com/`nx")) {
        Assert-Equal (ConvertTo-SafeWebPageUrl $bad) '' "unsafe web page '$bad' dropped"
    }
    Assert-Equal (Get-SubscriptionHeaderInfo @{}).Usage $null 'no userinfo header -> no usage'
    Assert-Equal (ConvertFrom-SubscriptionUserinfo 'upload=1; download=2').Total 0 'missing total is 0'
    Assert-Equal (ConvertFrom-SubscriptionUserinfo 'nonsense') $null

    Assert-Equal (Format-TrafficBytes 12345678901) '12.3 GB'
    Assert-Equal (Format-TrafficBytes 1500000000000) '1.50 TB'
    Assert-Equal (Format-IntervalText 43200) '12 小时'
    Assert-Equal (Format-IntervalText 86400) '1 天'

    $now = [datetime]'2026-12-20T10:00:00'
    $exp = [DateTimeOffset]::new([datetime]'2027-01-13T12:00:00').ToUnixTimeSeconds()
    $u = [pscustomobject]@{ Upload = 12300000000; Download = 0; Total = 100000000000; Expire = $exp }
    Assert-Equal (Format-SubscriptionUsage $u $now) '已用 12.3 GB / 共 100.0 GB，剩 87.7 GB，2027-01-13 到期（还有 24 天）'
    $u2 = [pscustomobject]@{ Upload = 5000000; Download = 0; Total = 0; Expire = 0 }
    Assert-Equal (Format-SubscriptionUsage $u2 $now) '已用 5.0 MB'
    $u3 = [pscustomobject]@{ Upload = 120000000000; Download = 0; Total = 100000000000; Expire = [DateTimeOffset]::new([datetime]'2026-12-01T12:00:00').ToUnixTimeSeconds() }
    Assert-Equal (Format-SubscriptionUsage $u3 $now) '已用 120.0 GB / 共 100.0 GB，已用完，已于 2026-12-01 到期'
}

Invoke-Test 'Set-SubscriptionProviderInConfigText follows the panel''s update interval' {
    $tpl = [IO.File]::ReadAllText((Join-Path $RepoRoot 'config\config.template.yaml'), [Text.Encoding]::UTF8)
    $url = 'https://panel.example.com/sub/abcdefabcdef.yaml'
    $dayCount = { param([string]$T) ([regex]::Matches($T, '(?m)^\s+interval: 86400\b')).Count }
    $base = & $dayCount $tpl
    $r1 = Set-SubscriptionProviderInConfigText -ConfigText $tpl -Url $url -NodeNames $null -IntervalSec 43200
    Assert-True ($r1.Text.Contains("    url: `"$url`"`n    interval: 43200`n")) 'file -> http writes the panel interval'
    Assert-Equal (& $dayCount $r1.Text) $base 'no default interval when the panel set one'
    $r0 = Set-SubscriptionProviderInConfigText -ConfigText $tpl -Url $url -NodeNames $null
    Assert-Equal (& $dayCount $r0.Text) ($base + 1) 'without a panel interval the default is added'
    $r2 = Set-SubscriptionProviderInConfigText -ConfigText $r0.Text -Url $url -NodeNames $null -IntervalSec 21600
    Assert-Equal $r2.Status 'updated'
    Assert-True $r2.IntervalChanged 'interval change reported'
    Assert-True ($r2.Text.Contains('    interval: 21600') -and (& $dayCount $r2.Text) -eq $base) 'existing interval replaced in place'
    Assert-Equal (([regex]::Matches($r2.Text, '(?m)^    interval: 21600$')).Count) 1 'still one interval line in nodes'
    $r3 = Set-SubscriptionProviderInConfigText -ConfigText $r2.Text -Url $url -NodeNames $null -IntervalSec 21600
    Assert-Equal $r3.Status 'already' 'same interval is idempotent'
    $r4 = Set-SubscriptionProviderInConfigText -ConfigText $r2.Text -Url $url -NodeNames $null
    Assert-Equal $r4.Status 'already' 'no panel interval keeps whatever is there'
    $noIv = $r0.Text -replace "(?m)^    interval: 86400`n", ''
    $r5 = Set-SubscriptionProviderInConfigText -ConfigText $noIv -Url $url -NodeNames $null -IntervalSec 3600
    Assert-True ($r5.Text.Contains("    url: `"$url`"`n    interval: 3600`n")) 'missing interval inserted after url'
    $r6 = Set-SubscriptionProviderInConfigText -ConfigText $r0.Text -Url 'https://panel.example.com/sub/other.yaml' -NodeNames $null -IntervalSec 7200
    Assert-True ($r6.Text.Contains('    url: "https://panel.example.com/sub/other.yaml"') -and $r6.Text.Contains('    interval: 7200')) 'url and interval change together'
}

Invoke-Test 'Find-PlaceholdersInText ignores YAML comment lines (infra-direct.example.yaml line 5)' {
    $tpl = [IO.File]::ReadAllText((Join-Path $RepoRoot 'config\private\infra-direct.example.yaml'), [Text.Encoding]::UTF8)
    $rawPh = Find-PlaceholdersInText $tpl
    Assert-Equal $rawPh.Count 3 ("Expected 3 placeholders in unfilled template, got: $($rawPh -join ', ')")

    # Fill payload lines 9-11 while leaving comment line 5 (# __OWN_ROOT_DOMAIN__ ...) completely untouched
    $filled = $tpl -replace 'IP-CIDR,__HK_IP__/32', 'IP-CIDR,1.2.3.4/32' `
                   -replace 'IP-CIDR,__US_IP__/32', 'IP-CIDR,5.6.7.8/32' `
                   -replace 'DOMAIN-SUFFIX,__OWN_ROOT_DOMAIN__', 'DOMAIN-SUFFIX,example.org'
    Assert-True ($filled.Contains('# __OWN_ROOT_DOMAIN__')) 'Test precondition: comment line 5 still present'
    $filledPh = Find-PlaceholdersInText $filled
    Assert-Equal $filledPh.Count 0 ("Filled infra-direct.yaml should have 0 placeholders, got: $($filledPh -join ', ')")

    # Config template secret placeholder still detected despite trailing inline comment
    $cfgText = [IO.File]::ReadAllText((Join-Path $RepoRoot 'config\config.template.yaml'), [Text.Encoding]::UTF8)
    $cfgPh = Find-PlaceholdersInText $cfgText
    Assert-True ($cfgPh -contains '__API_SECRET__') 'config.yaml must detect __API_SECRET__'
}

Invoke-Test 'Find-FingerprintProblemsInText validates 64-hex SHA256 and skips comments' {
    $goodHex = '01:23:45:67:89:ab:cd:ef:01:23:45:67:89:ab:cd:ef:01:23:45:67:89:ab:cd:ef:01:23:45:67:89:ab:cd:ef'
    $yamlOk = @(
        '# fingerprint: __COMMENT_IGNORED__'
        'proxies:'
        "  - fingerprint: `"$goodHex`" # valid"
        "  - fingerprint: '$($goodHex -replace ':', '')'"
    ) -join "`n"
    Assert-Equal (Find-FingerprintProblemsInText $yamlOk).Count 0

    $yamlBad = @(
        'proxies:'
        '  - fingerprint: __HK_HY2_CERT_SHA256__'
        '  - fingerprint: "deadbeef"'
    ) -join "`n"
    Assert-Equal (Find-FingerprintProblemsInText $yamlBad).Count 2
}

Invoke-Test 'Protect-SecretUrl and Protect-LogLine redact URLs, strict paths, JSON keys, quoted spaces, and bearer headers' {
    $m1 = Protect-SecretUrl 'https://panel.example.com/u/SuperSecretToken98765/clash'
    Assert-True (-not $m1.Contains('SuperSecretToken98765')) "Full /u/ token leaked: $m1"
    Assert-True ($m1.StartsWith('https://panel.example.com/u/Supe')) "Unexpected /u/ format: $m1"

    $m2 = Protect-SecretUrl 'https://alice:TopSecretPass@sub.example.com/api/sub?token=TOK123456&key=KEY999#fragsecret'
    Assert-True (-not $m2.Contains('alice') -and -not $m2.Contains('TopSecretPass')) "Basic auth leaked: $m2"
    Assert-True (-not $m2.Contains('TOK123456') -and -not $m2.Contains('KEY999')) "Query tokens leaked: $m2"
    Assert-True (-not $m2.Contains('fragsecret')) "Fragment leaked: $m2"
    Assert-True ($m2.Contains('token=***') -and $m2.Contains('key=***')) "Expected masked query keys: $m2"

    $m3 = Protect-SecretUrl 'https://sub.example.com/api/v1/client/subscribe/deadbeef1234567890abcdef'
    Assert-True (-not $m3.Contains('deadbeef1234567890abcdef')) "Long subscribe path token leaked: $m3"

    $mStrict1 = Protect-SecretUrl 'https://sub.example.com/abcdef1234567890' -Strict
    Assert-True (-not $mStrict1.Contains('abcdef1234567890')) "Strict mode must mask 16-char root token: $mStrict1"
    $mStrict2 = Protect-SecretUrl 'https://sub.example.com/MyVeryLongSecretTokenWithoutDigits' -Strict
    Assert-True (-not $mStrict2.Contains('MyVeryLongSecretTokenWithoutDigits')) "Strict mode must mask alpha-only token: $mStrict2"

    $benign = Protect-SecretUrl 'https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo/geosite/cn.mrs'
    Assert-Equal $benign 'https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo/geosite/cn.mrs'

    $logRaw = 'level=warning msg="fetch https://u:p@x.example/sub?token=SEC123 failed, Authorization: Bearer AbCdEfGh123456, secret=MyApiSec99"'
    $logSafe = Protect-LogLine $logRaw
    Assert-True (-not $logSafe.Contains('SEC123')) "URL token leaked in log: $logSafe"
    Assert-True (-not $logSafe.Contains('AbCdEfGh123456')) "Bearer leaked in log: $logSafe"
    Assert-True (-not $logSafe.Contains('MyApiSec99')) "Secret leaked in log: $logSafe"
    Assert-True (-not $logSafe.Contains('u:p@')) "Basic auth leaked in log: $logSafe"

    # JSON-quoted keys & quoted values containing spaces
    $jsonLog = '{"secret": "MyJsonSecret99", "token": "TokVal88", "Authorization": "Bearer JsonBearer7777"}'
    $jsonSafe = Protect-LogLine $jsonLog
    Assert-True (-not $jsonSafe.Contains('MyJsonSecret99')) "JSON secret leaked: $jsonSafe"
    Assert-True (-not $jsonSafe.Contains('TokVal88')) "JSON token leaked: $jsonSafe"
    Assert-True (-not $jsonSafe.Contains('JsonBearer7777')) "JSON bearer leaked: $jsonSafe"

    $spaceLog = 'password="my space pass" secret=''single space val'''
    $spaceSafe = Protect-LogLine $spaceLog
    Assert-True (-not $spaceSafe.Contains('my space pass')) "Double-quoted space password leaked: $spaceSafe"
    Assert-True (-not $spaceSafe.Contains('single space val')) "Single-quoted space secret leaked: $spaceSafe"

    # Go logrus format: escaped quotes, escaped JSON, and key/value immediately after msg="
    $logrusEsc = 'time="2026-12-04" level=error msg="failed secret=\"MyEscapedSecret77\" end"'
    $logrusEscSafe = Protect-LogLine $logrusEsc
    Assert-True (-not $logrusEscSafe.Contains('MyEscapedSecret77')) "Go logrus escaped-quote secret leaked: $logrusEscSafe"
    Assert-True ($logrusEscSafe.Contains('secret=\"***\"')) "Unexpected Go logrus escaped-quote output: $logrusEscSafe"

    $logrusJson = 'time="2026-12-04T08:00:00+08:00" level=error msg="{\"Authorization\":\"Bearer MyBearer9999\",\"secret\":\"MyJsonSec888\"}"'
    $logrusJsonSafe = Protect-LogLine $logrusJson
    Assert-True (-not $logrusJsonSafe.Contains('MyBearer9999')) "Go logrus escaped-JSON Bearer leaked: $logrusJsonSafe"
    Assert-True (-not $logrusJsonSafe.Contains('MyJsonSec888')) "Go logrus escaped-JSON secret leaked: $logrusJsonSafe"
    Assert-True ($logrusJsonSafe.Contains('\"Authorization\":\"Bearer ***\"')) "Unexpected Go logrus escaped-JSON Authorization output: $logrusJsonSafe"
    Assert-True ($logrusJsonSafe.Contains('\"secret\":\"***\"')) "Unexpected Go logrus escaped-JSON secret output: $logrusJsonSafe"

    $logrusMsgTok = 'time="2026-12-04T08:00:00+08:00" level=error msg="token=MyMsgToken123 failed"'
    $logrusMsgTokSafe = Protect-LogLine $logrusMsgTok
    Assert-True (-not $logrusMsgTokSafe.Contains('MyMsgToken123')) "Go logrus msg=\"token=... leaked: $logrusMsgTokSafe"
    Assert-True ($logrusMsgTokSafe.Contains('msg="token=*** failed"')) "Unexpected Go logrus msg=\"token=... output: $logrusMsgTokSafe"

    $logrusTight = 'level=error msg="secret:MyTightSecret99"'
    $logrusTightSafe = Protect-LogLine $logrusTight
    Assert-True (-not $logrusTightSafe.Contains('MyTightSecret99')) "Go logrus msg=\"secret:... leaked: $logrusTightSafe"
    Assert-True ($logrusTightSafe.Contains('msg="secret:***"')) "Unexpected Go logrus msg=\"secret:... output: $logrusTightSafe"

    $logrusInnerEsc = 'time="2026-12-04" level=error msg="{\"password\":\"p@ss\\\"word99\",\"Authorization\":\"Bearer Ab12\"}"'
    $logrusInnerEscSafe = Protect-LogLine $logrusInnerEsc
    Assert-True (-not $logrusInnerEscSafe.Contains('p@ss') -and -not $logrusInnerEscSafe.Contains('word99')) "Go logrus inner-escaped password leaked: $logrusInnerEscSafe"
    Assert-True (-not $logrusInnerEscSafe.Contains('Ab12')) "Go logrus short Bearer leaked: $logrusInnerEscSafe"

    $logrusUrl = 'time="2026-12-04" level=error msg="Get \"https://panel.example.com/u/SuperSecret999\": dial tcp"'
    $logrusUrlSafe = Protect-LogLine $logrusUrl
    Assert-True (-not $logrusUrlSafe.Contains('SuperSecret999')) "Go logrus escaped URL token leaked: $logrusUrlSafe"
    Assert-True ($logrusUrlSafe.Contains('\": dial tcp"')) "Go logrus URL redaction corrupted escaped closing quote: $logrusUrlSafe"

    # Protect-SecretUrl -Strict idempotency & non-http proxy schemes
    $onceMasked = Protect-SecretUrl 'https://127.0.0.1:1/u/SUPER_SECRET_TOKEN_XYZ987' -Strict
    Assert-Equal (Protect-SecretUrl $onceMasked -Strict) $onceMasked 'Protect-SecretUrl -Strict should be idempotent'
    $socksMasked = Protect-SecretUrl 'socks5://alice:MySocksPass@127.0.0.1:1080' -Strict
    Assert-True (-not $socksMasked.Contains('alice') -and -not $socksMasked.Contains('MySocksPass')) "SOCKS5 Basic Auth leaked: $socksMasked"

    # Protect-TranscriptText unwraps wrapped Host Application (EN & ZH) and masks -Url / -Proxy strictly
    $wrappedEn = @(
        '**********************'
        'Windows PowerShell transcript start'
        'Start time: 20261204084500'
        'Username: HOST\User'
        'RunAs User: HOST\User'
        'Configuration Name: '
        'Machine: HOST (Microsoft Windows NT 10.0.26300.0)'
        'Host Application: powershell.exe -NoProfile -File C:\tmp\scripts\import-subscription.ps1 -Url https://127.0.0.1:1/u/WRAPPED_'
        'SECRET_TOKEN_999 -Proxy socks5://bob:ProxyPass88@127.0.0.1:1080 -NoPause'
        'Process ID: 1234'
        'PSVersion: 5.1.26100.1'
        '**********************'
        'level=error msg="secret=\"BodySecret77\""'
    ) -join "`r`n"
    $safeEn = Protect-TranscriptText $wrappedEn
    Assert-True (-not $safeEn.Contains('WRAPPED_SECRET_TOKEN_999') -and -not $safeEn.Contains('SECRET_TOKEN_999')) "Wrapped EN Host Application token leaked: $safeEn"
    Assert-True (-not $safeEn.Contains('ProxyPass88')) "Wrapped EN Host Application -Proxy password leaked: $safeEn"
    Assert-True (-not $safeEn.Contains('BodySecret77')) "Transcript body secret leaked: $safeEn"

    $wrappedZh = @(
        '**********************'
        'PowerShell 记录开始'
        '开始时间: 20261204084500'
        '用户名: HOST\User'
        'RunAs 用户: HOST\User'
        '配置名称: '
        '计算机: HOST (Microsoft Windows NT 10.0.26300.0)'
        '主机应用程序: pwsh.dll -NoProfile -File C:\tmp\scripts\import-subscription.ps1 -Url https://sub.example.com/AlphaOnly'
        'SecretTokenPath -NoPause'
        '进程 ID: 5678'
        'PSVersion: 7.6.10'
        '**********************'
    ) -join "`n"
    $safeZh = Protect-TranscriptText $wrappedZh
    Assert-True (-not $safeZh.Contains('AlphaOnlySecretTokenPath') -and -not $safeZh.Contains('SecretTokenPath')) "Wrapped ZH Host Application alpha-only URL token leaked: $safeZh"
}

Invoke-Test 'Test-TrustedAsset accepts only the pinned SHA-256, and pins match scripts\trusted-assets.sha256' {
    $manifest = [IO.File]::ReadAllLines((Join-Path $RepoRoot 'scripts\trusted-assets.sha256'))
    Assert-True ($TrustedAssetHashes.Count -ge 3) 'common.ps1 must pin kernel zip, kernel exe and WinSW'
    foreach ($k in @($TrustedAssetHashes.Keys)) {
        $line = @($manifest | Where-Object { $_ -cmatch ('^[0-9a-f]{64}  ' + [regex]::Escape($k) + '$') })
        Assert-Equal $line.Count 1 "trusted-assets.sha256 must pin $k exactly once"
        Assert-Equal $line[0].Substring(0, 64) $TrustedAssetHashes[$k] "$k pin differs between common.ps1 and trusted-assets.sha256"
    }
    $prep = [IO.File]::ReadAllText((Join-Path $RepoRoot 'scripts\prepare.ps1'), [Text.Encoding]::UTF8)
    $kver = [regex]::Match($prep, 'mihomo/releases/download/v([0-9.]+)/').Groups[1].Value
    Assert-True ($TrustedAssetHashes.ContainsKey("mihomo-windows-amd64-v$kver.zip")) "kernel v$kver in prepare.ps1 has no pinned zip hash"
    Assert-True ($prep.Contains("'mihomo-windows-amd64-v$kver.zip'")) 'prepare.ps1 must download the kernel with its pin name'

    $tmp = Join-Path $env:TEMP ('mihomo-test-asset-' + [guid]::NewGuid().ToString('N'))
    try {
        [IO.File]::WriteAllText($tmp, 'hello', (New-Object Text.UTF8Encoding($false)))
        $TrustedAssetHashes['__test__'] = (Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash.ToLowerInvariant()
        Assert-True (Test-TrustedAsset $tmp '__test__') 'matching file must pass'
        Assert-True (-not (Test-TrustedAsset $tmp 'no-such-pin')) 'unknown name must fail'
        Assert-True (-not (Test-TrustedAsset ($tmp + '.missing') '__test__')) 'missing file must fail'
        Assert-TrustedAsset $tmp '__test__'
        [IO.File]::WriteAllText($tmp, 'tampered', (New-Object Text.UTF8Encoding($false)))
        Assert-True (-not (Test-TrustedAsset $tmp '__test__')) 'changed file must fail'
        Assert-Throws { Assert-TrustedAsset $tmp '__test__' } 'Assert-TrustedAsset must throw on mismatch'
    } finally {
        $TrustedAssetHashes.Remove('__test__')
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test 'Initialize-RuntimeConfig creates config.yaml from the template once and never overwrites it' {
    $tmp = Join-Path $env:TEMP ('mihomo-test-tpl-' + [guid]::NewGuid().ToString('N'))
    $savedConf = $ConfDir; $savedCfg = $ConfigFile
    try {
        $ConfDir = Join-Path $tmp 'config'
        $ConfigFile = Join-Path $ConfDir 'config.yaml'
        New-Item -ItemType Directory -Path $ConfDir -Force | Out-Null
        Assert-Throws { Initialize-RuntimeConfig } 'missing template must throw'
        $tplText = "mixed-port: 7890`nsecret: `"__API_SECRET__`"`n"
        [IO.File]::WriteAllText((Join-Path $ConfDir 'config.template.yaml'), $tplText, (New-Object Text.UTF8Encoding($false)))
        Assert-Equal (Get-ConfigText) $tplText 'Get-ConfigText falls back to the template before config.yaml exists'
        Assert-True (-not (Test-Path -LiteralPath $ConfigFile)) 'reading must not create config.yaml'
        Assert-True (Initialize-RuntimeConfig) 'first call creates config.yaml'
        Assert-Equal ([IO.File]::ReadAllText($ConfigFile, [Text.Encoding]::UTF8)) $tplText
        [IO.File]::WriteAllText($ConfigFile, "secret: `"mine`"`n", (New-Object Text.UTF8Encoding($false)))
        Assert-True (-not (Initialize-RuntimeConfig)) 'second call must not recreate'
        Assert-Equal ([IO.File]::ReadAllText($ConfigFile, [Text.Encoding]::UTF8)) "secret: `"mine`"`n" 'existing config.yaml must stay untouched'
        Assert-Equal (Get-ConfigText) "secret: `"mine`"`n" 'Get-ConfigText reads config.yaml once it exists'
    } finally {
        $ConfDir = $savedConf; $ConfigFile = $savedCfg
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test 'Protect-PrivateRuntime limits config.yaml, private and backup to SYSTEM/Administrators/current user and skips links' {
    $tmp = Join-Path $env:TEMP ('mihomo-test-acl-' + [guid]::NewGuid().ToString('N'))
    $outside = Join-Path $env:TEMP ('mihomo-test-acl-outside-' + [guid]::NewGuid().ToString('N'))
    $savedConf = $ConfDir; $savedCfg = $ConfigFile; $savedPriv = $PrivDir; $savedBak = $BackupDir
    try {
        $ConfDir = Join-Path $tmp 'config'
        $ConfigFile = Join-Path $ConfDir 'config.yaml'
        $PrivDir = Join-Path $ConfDir 'private'
        $BackupDir = Join-Path $tmp 'backup'
        $nested = Join-Path $BackupDir 'history\20261214-000000\private'
        New-Item -ItemType Directory -Path $PrivDir, $nested, $outside -Force | Out-Null
        foreach ($f in @($ConfigFile, (Join-Path $PrivDir 'subscription.txt'), (Join-Path $nested 'nodes.yaml'), (Join-Path $outside 'keep.txt'))) {
            [IO.File]::WriteAllText($f, 'x', (New-Object Text.UTF8Encoding($false)))
        }
        New-Item -ItemType Junction -Path (Join-Path $BackupDir 'link') -Target $outside | Out-Null

        Assert-True (Protect-PrivateRuntime) 'Protect-PrivateRuntime should succeed on NTFS temp dir'

        $sidType = [Security.Principal.SecurityIdentifier]
        $allowed = @('S-1-5-18', 'S-1-5-32-544', [Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
        $owner = (Get-Acl -LiteralPath $tmp).GetOwner($sidType).Value
        if ($owner -like 'S-1-5-21-*' -or $owner -like 'S-1-12-1-*') { $allowed += $owner }
        foreach ($p in @($ConfigFile, $PrivDir, (Join-Path $PrivDir 'subscription.txt'), $BackupDir, (Join-Path $nested 'nodes.yaml'))) {
            $acl = Get-Acl -LiteralPath $p
            Assert-True $acl.AreAccessRulesProtected "$p must not inherit parent permissions"
            foreach ($r in $acl.GetAccessRules($true, $true, $sidType)) {
                Assert-True ($allowed -contains $r.IdentityReference.Value) ("{0} grants access to {1}" -f $p, $r.IdentityReference.Value)
            }
        }
        Assert-True (-not (Get-Acl -LiteralPath $outside).AreAccessRulesProtected) 'junction target outside the kit must stay untouched'
        Assert-True (-not (Get-Acl -LiteralPath (Join-Path $outside 'keep.txt')).AreAccessRulesProtected) 'files behind a junction must stay untouched'
        Assert-Equal ([IO.File]::ReadAllText($ConfigFile)) 'x' 'current user can still read config.yaml'
    } finally {
        $ConfDir = $savedConf; $ConfigFile = $savedCfg; $PrivDir = $savedPriv; $BackupDir = $savedBak
        $link = Join-Path $tmp 'backup\link'
        if (Test-Path -LiteralPath $link) { [IO.Directory]::Delete($link) }
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item $outside -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test 'Invoke-ApplyTransition rolls back on start failure or timeout and restores the prior service state' {
    $script:steps = New-Object System.Collections.Generic.List[string]
    $script:readyQueue = New-Object System.Collections.Generic.Queue[object]
    $stop     = { $script:steps.Add('stop') }
    $start    = { $script:steps.Add('start') }
    $failStart = { $script:steps.Add('start'); if ($script:steps.Count -le 2) { throw 'boom' } }
    $ready    = { $script:steps.Add('ready'); $script:readyQueue.Dequeue() }
    $restore  = { $script:steps.Add('restore') }
    $validOk  = { $script:steps.Add('validate'); $true }
    $validBad = { $script:steps.Add('validate'); $false }

    # 成功：停 → 启 → 就绪，返回版本，不碰快照
    $script:readyQueue.Enqueue('v1.19')
    $v = Invoke-ApplyTransition 'Running' $true $stop $start $ready $restore $validOk
    Assert-Equal $v 'v1.19'
    Assert-Equal ($script:steps -join ',') 'stop,start,ready'

    # 超时且原来在运行：退回、校验、重新启动
    $script:steps.Clear(); $script:readyQueue.Clear()
    $script:readyQueue.Enqueue($null); $script:readyQueue.Enqueue('v-old')
    $msg = ''
    try { Invoke-ApplyTransition 'Running' $true $stop $start $ready $restore $validOk; throw 'should have thrown' } catch { $msg = $_.Exception.Message }
    Assert-True ($msg -like '*已自动退回*已恢复运行*') "timeout message: $msg"
    Assert-Equal ($script:steps -join ',') 'stop,start,ready,stop,restore,validate,start,ready'

    # 启动抛错且原来是停止的：退回、校验，保持停止，不再启动
    $script:steps.Clear(); $script:readyQueue.Clear()
    try { Invoke-ApplyTransition 'Stopped' $true $stop $failStart $ready $restore $validOk; throw 'should have thrown' } catch { $msg = $_.Exception.Message }
    Assert-True ($msg -like 'boom*已自动退回*保持原来的停止状态*') "start failure message: $msg"
    Assert-Equal ($script:steps -join ',') 'stop,start,stop,restore,validate'

    # 退回的配置校验不过：不再启动，提示 rescue
    $script:steps.Clear(); $script:readyQueue.Clear(); $script:readyQueue.Enqueue($null)
    try { Invoke-ApplyTransition 'Running' $true $stop $start $ready $restore $validBad; throw 'should have thrown' } catch { $msg = $_.Exception.Message }
    Assert-True ($msg -like '*自动退回也失败*rescue.cmd*') "bad restore message: $msg"
    Assert-Equal ($script:steps -join ',') 'stop,start,ready,stop,restore,validate'

    # 没有快照（第一次应用）：照旧报错并提示 rescue，不尝试退回
    $script:steps.Clear(); $script:readyQueue.Clear(); $script:readyQueue.Enqueue($null)
    try { Invoke-ApplyTransition 'Running' $false $stop $start $ready $restore $validOk; throw 'should have thrown' } catch { $msg = $_.Exception.Message }
    Assert-True ($msg -like '*没有可退回的版本*rescue.cmd*') "no snapshot message: $msg"
    Assert-Equal ($script:steps -join ',') 'stop,start,ready'

    # 服务正在启动或停止：什么都不做
    $script:steps.Clear()
    Assert-Throws { Invoke-ApplyTransition 'StartPending' $true $stop $start $ready $restore $validOk } 'pending state must refuse'
    Assert-Equal $script:steps.Count 0 'pending state must not touch the service'
}

Invoke-Test 'Get-ShareableConfig prints only allow-listed keys with valid values and never secrets or servers' {
    $cfg = @(
        'mixed-port: 7890', 'allow-lan: "false"', 'ipv6: true', 'mode: rule # comment', 'log-level: verbose',
        'secret: "S3CRET-TOKEN"', 'secret: S3CRETTOKEN', 'external-controller: 10.9.8.7:9097',
        'proxy-providers:', '  sub:', '    url: "https://sub.invalid/x?token=SUB-TOKEN"',
        'mixed-port: 1111', 'tcp-concurrent: yes'
    ) -join "`r`n"
    $out = (Get-ShareableConfig $cfg) -join "`n"
    foreach ($want in @('mixed-port: 7890', 'allow-lan: false', 'ipv6: true', 'mode: rule')) {
        Assert-True ($out -match ('(?m)^' + [regex]::Escape($want) + '$')) "summary should contain '$want': $out"
    }
    foreach ($bad in @('S3CRET', 'SUB-TOKEN', 'sub.invalid', '10.9.8.7', 'secret', 'url', 'verbose', '1111', 'tcp-concurrent')) {
        Assert-True (-not $out.Contains($bad)) "summary must not contain '$bad': $out"
    }
    $tpl = (Get-ShareableConfig ([IO.File]::ReadAllText((Join-Path $RepoRoot 'config\config.template.yaml'), [Text.Encoding]::UTF8))) -join "`n"
    Assert-True ($tpl -match '(?m)^mixed-port: \d+$') "template summary should include mixed-port: $tpl"
    Assert-True (Test-Path -LiteralPath (Join-Path $RepoRoot 'export-config.cmd')) 'export-config.cmd launcher must exist'
}

Invoke-Test 'Compare-KitVersion, Format-WindowsArgument, Resolve-TeredoRevertState, Get-AnsiEncoding, Test-UpdateRootFileAllowed, ConvertFrom-Utf8Bytes' {
    Assert-Equal (Compare-KitVersion '1.1.0' '1.1.1') -1
    Assert-Equal (Compare-KitVersion '1.1.1' '1.1.1') 0
    Assert-Equal (Compare-KitVersion '1.2.0' '1.1.1') 1
    Assert-Equal (Compare-KitVersion '1.10.0' '1.2.0') 1
    Assert-True ($null -eq (Compare-KitVersion 'unknown' '1.1.1'))

    Assert-Equal (Format-WindowsArgument 'C:\mihomo\restart.ps1') 'C:\mihomo\restart.ps1'
    Assert-Equal (Format-WindowsArgument 'C:\my folder\restart.ps1') '"C:\my folder\restart.ps1"'
    Assert-Equal (Format-WindowsArgument 'a"b') '"a\"b"'
    Assert-Equal (Format-WindowsArgument 'C:\dir with space\') '"C:\dir with space\\"'
    Assert-Equal (Format-WindowsArgument '') '""'

    Assert-Equal (Resolve-TeredoRevertState 'disabled') 'disabled'
    Assert-Equal (Resolve-TeredoRevertState 'disabled (default)') 'disabled'
    Assert-Equal (Resolve-TeredoRevertState '禁用') 'disabled'
    Assert-Equal (Resolve-TeredoRevertState '已禁用') 'disabled'
    Assert-Equal (Resolve-TeredoRevertState 'client') 'client'
    Assert-Equal (Resolve-TeredoRevertState 'natawareclient') 'client'
    Assert-Equal (Resolve-TeredoRevertState '客户端') 'client'
    Assert-Equal (Resolve-TeredoRevertState 'enterpriseclient') 'enterpriseclient'
    Assert-Equal (Resolve-TeredoRevertState 'unknown') 'default'

    $acp = Get-SystemAnsiCodePage
    Assert-True ($acp -gt 0) "Get-SystemAnsiCodePage must return positive codepage, got $acp"
    $ansiEnc = Get-AnsiEncoding
    Assert-True ($null -ne $ansiEnc) 'Get-AnsiEncoding must return a valid encoding'
    Assert-Equal $ansiEnc.CodePage $acp "Get-AnsiEncoding CodePage ($($ansiEnc.CodePage)) must match Get-SystemAnsiCodePage ($acp)"

    Assert-True (Test-UpdateRootFileAllowed 'install.cmd')
    Assert-True (Test-UpdateRootFileAllowed 'VERSION')
    Assert-True (Test-UpdateRootFileAllowed 'panel-icon.ico')
    Assert-True (-not (Test-UpdateRootFileAllowed '.gitignore'))
    Assert-True (-not (Test-UpdateRootFileAllowed '.gitattributes'))
    Assert-True (-not (Test-UpdateRootFileAllowed '使用说明.txt'))

    $cjk = '默认出口/香港组/美国组'
    $rawBytes = [Text.Encoding]::UTF8.GetBytes($cjk)
    $bomBytes = [byte[]](0xEF, 0xBB, 0xBF) + $rawBytes
    Assert-Equal (ConvertFrom-Utf8Bytes $rawBytes) $cjk
    Assert-Equal (ConvertFrom-Utf8Bytes $bomBytes) $cjk
}

Invoke-Test 'DNS override: template is the off scheme, on/off round-trips byte-for-byte (LF and CRLF), legacy configs gain markers' {
    $tpl = [IO.File]::ReadAllText((Join-Path $RepoRoot 'config\config.template.yaml'), [Text.Encoding]::UTF8)
    $on = Get-DnsSchemeBlock 'on'
    $off = Get-DnsSchemeBlock 'off'
    Assert-True ($on -match '(?m)^dns:') 'on.yaml must contain a top-level dns: block'
    Assert-Equal (Get-DnsOverrideInfoFromText $tpl $on $off).State 'off' 'Template must start in the off scheme'
    Assert-Equal (Set-DnsOverrideInText $tpl $off $false) $tpl 'Applying off to the template must be a no-op'

    $onText = Set-DnsOverrideInText $tpl $on $true
    $i = Get-DnsOverrideInfoFromText $onText $on $off
    Assert-Equal $i.State 'on'
    Assert-Equal $i.StrictRoute 'true'
    Assert-True ($onText.Contains('https://1.1.1.1/dns-query#美国组')) 'on text must carry the US-group DoH'
    Assert-True (-not $onText.Contains('https://223.5.5.5/dns-query')) 'on text must not keep mainland DoH'
    Assert-Equal (Set-DnsOverrideInText $onText $off $false) $tpl 'on -> off must restore the template exactly'

    $crlf = $tpl -replace "`n", "`r`n"
    $crlfOn = Set-DnsOverrideInText $crlf $on $true
    Assert-True (-not ($crlfOn -replace "`r`n", '').Contains("`n")) 'CRLF config must stay CRLF'
    Assert-Equal (Set-DnsOverrideInText $crlfOn $off $false) $crlf 'CRLF round trip must be exact'

    $legacy = ((Split-ConfigLines $tpl) | Where-Object { $_ -ne $DnsMarkerBegin -and $_ -ne $DnsMarkerEnd }) -join "`n"
    $legacyOn = Set-DnsOverrideInText $legacy $on $true
    Assert-Equal (Get-DnsOverrideInfoFromText $legacyOn $on $off).State 'on' 'Legacy config must switch to on'
    Assert-Equal @((Split-ConfigLines $legacyOn) | Where-Object { $_ -eq $DnsMarkerBegin }).Count 1 'Legacy config must gain exactly one begin marker'
    Assert-Equal (Set-DnsOverrideInText $legacyOn $off $false) $tpl 'Legacy on -> off must equal the marked template'

    $mixed = Set-StrictRouteInText $tpl $true
    Assert-Equal (Get-DnsOverrideInfoFromText $mixed $on $off).State 'custom' 'off dns block with strict-route true is not a known scheme'
    Assert-Equal (Get-DnsOverrideInfoFromText "mode: rule`n" $on $off).State 'missing'
}

Invoke-Test 'DNS override helpers: signature ignores comments but keeps #group inside quotes; strict-route read, replace and insert' {
    $a = "dns:`n  # comment`n  nameserver:`n    - `"https://1.1.1.1/dns-query#美国组`"   # trailing`n`n"
    $b = "dns:`n  nameserver:`n    - `"https://1.1.1.1/dns-query#美国组`""
    Assert-Equal (ConvertTo-DnsSignature $a) (ConvertTo-DnsSignature $b)
    Assert-True ((ConvertTo-DnsSignature $a).Contains('#美国组')) 'Quoted # must not be treated as a comment'
    Assert-True ((ConvertTo-DnsSignature $b) -cne (ConvertTo-DnsSignature ($b -replace '1\.1\.1\.1', '9.9.9.9'))) 'Real changes must change the signature'

    $t = "tun:`n  enable: true`n  strict-route: false   # note`n  stack: gvisor`ndns:`n  enable: true`n"
    Assert-Equal (Get-StrictRouteFromText $t) 'false'
    $t2 = Set-StrictRouteInText $t $true
    Assert-True ($t2.Contains("  strict-route: true   # note")) 'Value replaced, trailing comment kept'
    $noKey = "tun:`n  enable: true`nsniffer:`n  enable: true`n"
    Assert-Equal (Get-StrictRouteFromText $noKey) 'false' 'Missing key means kernel default false'
    $t3 = Set-StrictRouteInText $noKey $true
    Assert-Equal (Get-StrictRouteFromText $t3) 'true'
    Assert-True ($t3.StartsWith("tun:`n  strict-route: true`n")) 'Inserted right under tun:'
    Assert-Equal (Get-StrictRouteFromText "mode: rule`n") $null 'No tun block'
    Assert-Throws { Set-StrictRouteInText "mode: rule`n" $true } 'No tun block must refuse'
}

Invoke-Test 'Proxy mode text helpers only touch the top-level mode: line' {
    $t = "mixed-port: 7897`nmode: rule              # 注释`nlog-level: info`nproxy-groups:`n  - name: x`n    mode: keep`n"
    Assert-Equal (Get-ProxyModeFromText $t) 'rule'
    $g = Set-ProxyModeInText $t 'global'
    Assert-Equal (Get-ProxyModeFromText $g) 'global'
    Assert-True ($g.Contains("mode: global              # 注释")) 'Comment kept'
    Assert-True ($g.Contains("    mode: keep")) 'Nested keys untouched'
    $none = "mixed-port: 7897`nlog-level: info`n"
    $d = Set-ProxyModeInText $none 'direct'
    Assert-Equal $d "mixed-port: 7897`nmode: direct`nlog-level: info`n"
    Assert-Equal (Get-ProxyModeFromText $none) 'rule' 'Missing mode means rule'
    Assert-Throws { Set-ProxyModeInText $t 'bogus' } 'Unknown mode must be refused'
}

Invoke-Test 'ConvertFrom-ImportText sorts subscriptions, client import links, share links, base64, YAML and unsupported lines' {
    $vmessJson = '{"v":"2","ps":"🇭🇰 香港 02","add":"192.0.2.2","port":"443","id":"00000000-0000-4000-8000-000000000002","aid":"0","net":"ws","type":"none","tls":"tls"}'
    $vmess = 'vmess://' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($vmessJson))
    $clash = 'clash://install-config?url=' + [Uri]::EscapeDataString('https://sub.example.com/api/v1/client/subscribe?token=abc&flag=clash') + '&name=Air'
    $text = @(
        '# 注释会被忽略',
        'https://sub.example.com/link/AAA',
        $clash,
        'vless://00000000-0000-4000-8000-000000000001@192.0.2.1:443?security=reality&type=tcp#HK 01',
        "trojan://pw@192.0.2.3:443#US-3  hysteria2://pw@192.0.2.4:443?sni=a.example.com#JP%2004",
        $vmess,
        'ss://YWVzLTI1Ni1nY206cGFzcw@192.0.2.5:8388#SS',
        'tuic://uuid:pw@192.0.2.6:443#TUIC',
        'wireguard://key@192.0.2.7:51820#WG',
        'just some words',
        'https://sub.example.com/link/AAA'
    ) -join "`r`n"
    $r = ConvertFrom-ImportText $text
    Assert-Equal $r.Subscriptions.Count 2 'two distinct subscriptions (duplicate dropped)'
    Assert-Equal $r.Subscriptions[1] 'https://sub.example.com/api/v1/client/subscribe?token=abc&flag=clash' 'clash:// url decoded'
    Assert-Equal $r.Links.Count 6 'six share links'
    Assert-True ($r.Links -contains 'vless://00000000-0000-4000-8000-000000000001@192.0.2.1:443?security=reality&type=tcp#HK%2001') 'space inside the name is encoded'
    Assert-True ($r.Links -contains 'trojan://pw@192.0.2.3:443#US-3') 'two links on one line are split'
    Assert-Equal $r.Unsupported.Count 1 'wireguard is reported as unsupported'
    Assert-Equal $r.Unknown.Count 1 'plain words are unknown'
    Assert-Equal $r.Yaml.Count 0

    # base64 订阅内容整段：解开再认
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("vless://u@192.0.2.1:443#A`ntrojan://p@192.0.2.2:443#B`n"))
    $rb = ConvertFrom-ImportText ($b64.Substring(0, 30) + "`r`n" + $b64.Substring(30))
    Assert-Equal $rb.Links.Count 2 'base64 content is decoded (line-wrapped too)'

    # Clash YAML
    $ry = ConvertFrom-ImportText "proxies:`n  - {name: WG-1, type: wireguard, server: 192.0.2.9, port: 51820}`n"
    Assert-Equal $ry.Yaml.Count 1
    Assert-Equal $ry.Links.Count 0

    # Shadowrocket sub:// 与 mihomo:// 也算订阅
    $rs = ConvertFrom-ImportText ('sub://' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('https://s.example.com/x')) + '#n' + "`n" +
                                  'mihomo://install-config?url=https%3A%2F%2Fm.example.com%2Fy')
    Assert-Equal ($rs.Subscriptions -join ',') 'https://s.example.com/x,https://m.example.com/y'

    # 只有不认识的内容
    $rn = ConvertFrom-ImportText 'hello world'
    Assert-Equal ($rn.Subscriptions.Count + $rn.Links.Count + $rn.Yaml.Count) 0
    Assert-Equal (ConvertFrom-ImportText '').Links.Count 0
}

Invoke-Test 'Get-ShareLinkName reads fragment, vmess ps and ssr remarks; Get-NodeNamesFromSubscriptionContent handles YAML and base64' {
    Assert-Equal (Get-ShareLinkName 'trojan://p@h:1#%F0%9F%87%AD%F0%9F%87%B0%20HK%2001') '🇭🇰 HK 01'
    $vm = 'vmess://' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('{"ps":"美国 01","add":"h"}'))
    Assert-Equal (Get-ShareLinkName $vm) '美国 01'
    $remarks = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('香港 SSR')).TrimEnd('=').Replace('+', '-').Replace('/', '_')
    $ssrBody = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("192.0.2.1:443:origin:aes-256-cfb:plain:cGFzcw/?remarks=$remarks"))
    Assert-Equal (Get-ShareLinkName ('ssr://' + $ssrBody)) '香港 SSR'
    Assert-Equal (Get-ShareLinkName 'ss://abc@h:1') $null
    Assert-Equal (Protect-LogLine 'bad: trojan://pw@h:1#n and vmess://eyJ9 end') 'bad: trojan://*** and vmess://*** end'
    Assert-True (-not (Protect-TranscriptLine 'Host Application: powershell.exe -File a.ps1 -Text "vless://u@h:1#A trojan://PW@h:2"').Contains('PW@')) 'transcript hides -Text'

    $yamlNames = @(Get-NodeNamesFromSubscriptionContent "proxies:`n  - name: HK-1`n    type: ss`n")
    Assert-Equal ($yamlNames -join ',') 'HK-1'
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("vless://u@h:1#US%2001`nss://x@h:2#JP`n"))
    Assert-Equal (@(Get-NodeNamesFromSubscriptionContent $b64) -join ',') 'US 01,JP'
}

Invoke-Test 'Region filters: template matches HK-/US- prefixes and common airport names, and not other regions' {
    $tpl = [IO.File]::ReadAllText((Join-Path $RepoRoot 'config\config.template.yaml'), [Text.Encoding]::UTF8)
    foreach ($rg in $RegionGroups) {
        Assert-True ($tpl.Contains('    filter: ' + (Format-YamlSingleQuoted $rg.Filter))) "template filter for $($rg.Name) must equal `$RegionGroups"
    }
    $hk = $RegionGroups[0].Filter; $us = $RegionGroups[1].Filter
    foreach ($n in @('HK-Reality', 'hk-1', '🇭🇰 香港 01', 'Hong Kong 02', 'HongKong-IEPL', '[HK] 03')) { Assert-True ([regex]::IsMatch($n, $hk)) "HK should match $n" }
    foreach ($n in @('US-Reality', '🇺🇸 美国 01', '美國 02', 'United States', 'USA LA', 'US 01')) { Assert-True ([regex]::IsMatch($n, $us)) "US should match $n" }
    foreach ($n in @('JP-1', '🇯🇵 日本', 'Singapore', 'HKG-cdn')) { Assert-True (-not [regex]::IsMatch($n, $hk)) "HK must not match $n" }
    foreach ($n in @('JP-1', 'Australia', 'Russia', '南美 01')) { Assert-True (-not [regex]::IsMatch($n, $us)) "US must not match $n" }
}

Invoke-Test 'Update-ConfigLayoutInText migrates the old factory groups once and leaves customised groups alone' {
    $tpl = [IO.File]::ReadAllText((Join-Path $RepoRoot 'config\config.template.yaml'), [Text.Encoding]::UTF8)
    # 还原成 1.1.x 的出厂写法
    $legacy = $tpl.Replace('    proxies: [香港组, 美国组, 全部节点, 自动选择, DIRECT]', '    proxies: [香港组, 美国组, DIRECT]')
    $legacy = $legacy.Replace('    include-all-providers: true', '    use: [nodes]')
    $legacy = $legacy.Replace('    filter: ' + (Format-YamlSingleQuoted $RegionGroups[0].Filter), '    filter: "^HK-"')
    $legacy = $legacy.Replace('    filter: ' + (Format-YamlSingleQuoted $RegionGroups[1].Filter), '    filter: "^US-"')
    $cut = $legacy.IndexOf('  - name: 全部节点'); $end = $legacy.IndexOf('# ---------- 规则集')
    $legacy = $legacy.Substring(0, $cut).TrimEnd() + "`n`n" + $legacy.Substring($end)
    Assert-True (-not $legacy.Contains('全部节点            #')) 'legacy text must not contain new groups'

    $m = Update-ConfigLayoutInText $legacy
    Assert-True ($m.Changes.Count -ge 5) ("expected several changes, got: " + ($m.Changes -join ' | '))
    Assert-True ($m.Text.Contains('    proxies: [香港组, 美国组, 全部节点, 自动选择, DIRECT]')) '默认出口 gains the new groups before DIRECT'
    Assert-Equal ([regex]::Matches($m.Text, '(?m)^  - name: 全部节点').Count) 1
    Assert-Equal ([regex]::Matches($m.Text, '(?m)^  - name: 自动选择').Count) 1
    Assert-Equal ([regex]::Matches($m.Text, '(?m)^    use: \[nodes\]').Count) 0 'use: [nodes] replaced'
    Assert-True ($m.Text.Contains('    filter: ' + (Format-YamlSingleQuoted $RegionGroups[0].Filter))) 'HK filter upgraded'
    Assert-True ($m.Text.IndexOf('  - name: 自动选择') -lt $m.Text.IndexOf('# ---------- 规则集')) 'new groups stay inside proxy-groups'
    Assert-Equal (([regex]::Matches($m.Text, "`r`n")).Count) 0 'LF preserved'

    $again = Update-ConfigLayoutInText $m.Text
    Assert-Equal $again.Changes.Count 0 'second run changes nothing'
    Assert-Equal $again.Text $m.Text

    $fresh = Update-ConfigLayoutInText $tpl
    Assert-Equal $fresh.Changes.Count 0 'template is already current'

    $custom = $legacy.Replace("  - name: 香港组`n    type: select`n    use: [nodes]", "  - name: 香港组`n    type: select`n    use: [nodes, mine]")
    $mc = Update-ConfigLayoutInText $custom
    Assert-True ($mc.Text.Contains('    use: [nodes, mine]')) 'customised use: left untouched'
    Assert-True (@($mc.Skipped | Where-Object { $_ -like '香港组*' }).Count -eq 1) 'skip is reported'

    $crlf = Update-ConfigLayoutInText ($legacy -replace "`n", "`r`n")
    Assert-Equal (([regex]::Matches($crlf.Text, "(?<!`r)`n")).Count) 0 'CRLF preserved'
}

Invoke-Test 'Set-ImportedProvidersInText renders providers between markers, adds markers to old configs, and is idempotent' {
    $tpl = [IO.File]::ReadAllText((Join-Path $RepoRoot 'config\config.template.yaml'), [Text.Encoding]::UTF8)
    $entries = @(
        [pscustomobject]@{ Name = 'links'; Kind = 'file'; Path = './private/links.txt'; Url = $null; Count = 2 },
        [pscustomobject]@{ Name = 'sub-0a1b2c3d'; Kind = 'http'; Path = './private/sub-0a1b2c3d.cache'; Url = 'https://s.example.com/x?a="b"'; Count = $null }
    )
    $t1 = Set-ImportedProvidersInText $tpl $entries
    $block = $t1.Substring($t1.IndexOf($ImportedBegin), $t1.IndexOf($ImportedEnd) - $t1.IndexOf($ImportedBegin))
    Assert-True ($block.Contains("`n  links:`n    type: file`n    path: ./private/links.txt`n")) 'links provider'
    Assert-True ($block.Contains('    url: "https://s.example.com/x?a=\"b\""')) 'url escaped'
    Assert-True ($t1.IndexOf($ImportedBegin) -lt $t1.IndexOf('# ---------- 出口分组')) 'block stays inside proxy-providers'
    Assert-Equal (Set-ImportedProvidersInText $t1 $entries) $t1 'idempotent'
    $t0 = Set-ImportedProvidersInText $t1 @()
    Assert-Equal $t0 $tpl 'empty list restores the bare markers'

    # 老配置没有标记：插在 nodes 段后面
    $old = $tpl.Replace("$ImportedBegin`n", '').Replace("$ImportedEnd`n", '')
    Assert-True (-not $old.Contains($ImportedBegin))
    $t2 = Set-ImportedProvidersInText $old $entries
    $iNodes = $t2.IndexOf('      lazy: false'); $iBegin = $t2.IndexOf($ImportedBegin); $iGroups = $t2.IndexOf('# ---------- 出口分组')
    Assert-True ($iNodes -lt $iBegin -and $iBegin -lt $iGroups) 'markers inserted after the nodes provider'
    Assert-Throws { Set-ImportedProvidersInText "mode: rule`n" $entries } 'no proxy-providers section -> error'
}

Invoke-Test 'Update-RegionFiltersInText keeps, upgrades, removes and restores only the factory filters' {
    $tpl = [IO.File]::ReadAllText((Join-Path $RepoRoot 'config\config.template.yaml'), [Text.Encoding]::UTF8)
    $hkLine = '    filter: ' + (Format-YamlSingleQuoted $RegionGroups[0].Filter)
    $usLine = '    filter: ' + (Format-YamlSingleQuoted $RegionGroups[1].Filter)

    $keep = Update-RegionFiltersInText $tpl @('🇭🇰 香港 01', '🇺🇸 美国 01')
    Assert-True (-not $keep.Changed) 'airport names match the new filters'

    $usOnly = Update-RegionFiltersInText $tpl @('US-1')
    Assert-True (-not $usOnly.Text.Contains($hkLine)) 'HK filter removed when no HK node'
    Assert-True ($usOnly.Text.Contains($usLine))
    Assert-Equal ($usOnly.Removed -join ',') '香港组'
    Assert-True (-not $usOnly.Text.Contains("`n`n`n")) 'no stray blank lines'

    $back = Update-RegionFiltersInText $usOnly.Text @('HK-1', 'US-1')
    Assert-True ($back.Text.Contains("    include-all-providers: true`n$hkLine`n")) 'HK filter restored right after include-all-providers'
    Assert-Equal ($back.Restored -join ',') '香港组'

    Assert-True (-not (Update-RegionFiltersInText $tpl @()).Changed) 'no names -> no change'

    # 老写法 ^HK- 而节点叫「香港 01」：换成新写法而不是删掉
    $legacy = $tpl.Replace($hkLine, '    filter: "^HK-"')
    $up = Update-RegionFiltersInText $legacy @('香港 01', 'US-1')
    Assert-True ($up.Text.Contains($hkLine)) 'legacy filter upgraded'
    Assert-Equal ($up.Restored -join ',') '香港组'

    # 用户自己写的 filter 不动
    $custom = $tpl.Replace($hkLine, '    filter: "(?i)mine"')
    Assert-True (-not (Update-RegionFiltersInText $custom @('US-1')).Text.Contains($hkLine))
    Assert-True ((Update-RegionFiltersInText $custom @('US-1')).Text.Contains('    filter: "(?i)mine"')) 'custom filter kept'
}

Invoke-Test 'Custom nodes: shared cases render the same kernel fields as macOS' {
    $cases = [IO.File]::ReadAllText((Join-Path $RepoRoot 'tests\custom-nodes-cases.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
    foreach ($c in $cases.render) {
        Assert-Equal (@(Test-CustomNode $c.in) -join '; ') '' ("valid case " + $c.in.name)
        $got = ConvertTo-Json -InputObject (ConvertTo-CustomProxy $c.in) -Compress -Depth 6
        $want = ConvertTo-Json -InputObject $c.out -Compress -Depth 6
        Assert-Equal $got $want ("render " + $c.in.name)
    }
    foreach ($c in $cases.invalid) {
        $others = @(); if ($c.others) { $others = @($c.others) }
        $errs = (@(Test-CustomNode $c.in $others) -join '; ')
        Assert-True ($errs.Contains($c.error)) ("expected error '" + $c.error + "', got '" + $errs + "'")
    }
}

Invoke-Test 'Custom nodes: relay guard stays inside the groups generated by the helper' {
    # 和 kit/confedit.go 写出来的样子一致：标记顶格，分组按出厂缩进
    $cfg = @('proxy-groups:', '  - name: 默认出口', '    type: select', '    proxies: [香港组, 日本组, DIRECT]', '', '  - name: 香港组', '    type: select', '    include-all-providers: true',
        '# >>> kit-regions >>>  说明', '  - name: 日本组', '    type: url-test', '    include-all: true', '# <<< kit-regions <<<',
        '# >>> kit-routes >>>  说明', '  - name: ChatGPT', '    type: select', '    include-all: true', '    proxies: [默认出口, 日本组]', '# <<< kit-routes <<<', '',
        '# ---------- 规则 ----------', 'rules:', '  - MATCH,默认出口', '') -join "`n"
    foreach ($case in @(@('日本组', 'kit-regions'), @('香港组', ''))) {
        $nodes = @([pscustomobject]@{ name = '家宽'; type = 'socks5'; server = '192.0.2.1'; port = 1080; dialer = $case[0] })
        $r = Set-RelayGuardInText $cfg $nodes
        Assert-Equal (@($r.Errors) -join '; ') '' ('front ' + $case[0])
        $lines = @($r.Text -split "`n"); $cur = ''; $box = ''; $seen = @{}
        foreach ($l in $lines) {
            if ($l -match '^# >>> (\S+) >>>') { $box = $Matches[1] } elseif ($l -match '^# <<<') { $box = '' }
            elseif ($l -match '^  - name: (.+)$') { $cur = $Matches[1] } elseif ($l.Contains($RelayGuardMark)) { $seen[$cur] = $box }
        }
        Assert-True ($seen.ContainsKey($case[0])) ('guard added to ' + $case[0])
        Assert-Equal $seen[$case[0]] $case[1] ('guard of ' + $case[0] + ' inside its block')
        Assert-Equal (Set-RelayGuardInText $r.Text @()).Text $cfg 'guard removed'
    }
}

Invoke-Test 'Custom nodes: relay nodes are kept out of the groups they dial through (shared cases)' {
    $cases = [IO.File]::ReadAllText((Join-Path $RepoRoot 'tests\custom-nodes-cases.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
    $cfg = $cases.guard.config
    foreach ($c in $cases.guard.cases) {
        $r = Set-RelayGuardInText $cfg @($c.nodes)
        $errs = @($r.Errors) -join '; '
        if ($c.error) { Assert-True ($errs.Contains($c.error)) ("guard: expected '" + $c.error + "', got '" + $errs + "'"); continue }
        Assert-Equal $errs '' ('guard errors for ' + $c.nodes[0].name)
        $got = @(); $cur = $null
        foreach ($l in ($r.Text -split "`n")) {
            if ($l -match '^  -\s+name\s*:\s*(.+)$') { $cur = $Matches[1].Trim() } elseif ($l.Contains($RelayGuardMark)) { $got += $cur }
        }
        Assert-Equal ($got -join ',') (@($c.excluded) -join ',') ('guard groups for ' + $c.nodes[0].name)
        if ($c.line) { Assert-True (@($r.Text -split "`n") -ccontains $c.line) ('guard line: ' + $r.Text) }
        $fr = @(@($r.Text -split "`n") | Where-Object { $_.Contains($RelayFrontMark) } | ForEach-Object { if ($_ -match "^  - name: '(.*)'") { $Matches[1] } })
        Assert-Equal ($fr -join ',') (@($c.fronts) -join ',') ('front groups for ' + $c.nodes[0].name)
        if ($c.fronts) { Assert-True ($r.Text.Contains("    hidden: true`n`n# ---------- 规则 ----------")) ('front group stays inside proxy-groups: ' + $r.Text) }
        Assert-Equal (Set-RelayGuardInText $r.Text @($c.nodes)).Text $r.Text 'guard is idempotent'
        Assert-Equal (Set-RelayGuardInText $r.Text @()).Text $cfg 'guard line removed when no relays'
    }
}

Invoke-Test 'Custom nodes: YAML is one JSON line per node, names readable, provider listed first' {
    $savedPriv = $PrivDir
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('mk-custom-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    try {
        $PrivDir = $tmp
        $nodes = @(
            [pscustomobject]@{ name = '家宽 "落地" #1'; type = 'socks5'; server = '198.51.100.9'; port = '1080'; dialer = '香港组'; uuid = 'dropped' },
            [pscustomobject]@{ name = "it's me"; type = 'ss'; server = 'a.example.com'; port = 8388; password = 'p:w'; cipher = 'aes-128-gcm' }
        )
        Save-CustomNodes $nodes
        $yaml = [IO.File]::ReadAllText((Get-CustomYamlPath), [Text.Encoding]::UTF8)
        Assert-Equal ((Get-SubscriptionNodeNamesFromText $yaml) -join '|') ('家宽 "落地" #1|' + "it's me")
        Assert-True ($yaml.Contains('"name":"it''s me"')) 'apostrophe written as-is (PS 5.1 would escape it)'
        Assert-Equal (ConvertTo-CompactJson ([ordered]@{ a = "x'<>&\u0027" })) ('{"a":"x''<>&\\u0027"}') 'escaped backslash kept'
        $back = @(Read-CustomNodes)
        Assert-Equal $back.Count 2
        Assert-True ($null -eq $back[0].PSObject.Properties['uuid']) 'fields of other types are dropped'
        Assert-Equal $back[0].dialer '香港组'
        $e = @(Get-ImportedProviderEntries)
        Assert-Equal $e[0].Name 'custom'
        Assert-Equal $e[0].Count 2
        Assert-True ((Get-ImportedRelPaths) -contains 'private\custom-nodes.json') 'json is backed up with imports'
        Assert-True (Test-ImportedFileName 'custom.yaml')
        Clear-ImportedSources
        Assert-True (Test-Path (Get-CustomYamlPath)) 'clearing imports keeps custom nodes'
        Save-CustomNodes @()
        Assert-True (-not (Test-Path (Get-CustomYamlPath))) 'no nodes → yaml removed'
        Assert-True (-not (Test-Path (Get-CustomNodesJsonPath))) 'no nodes → json removed'
    } finally {
        $PrivDir = $savedPriv
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test 'Panel branding: preset script and title are injected once, before the app scripts' {
    $html = "<!doctype html>`n<html>`n  <head>`n    <meta charset=`"UTF-8`" />`n    <title>zashboard</title>`n    <script type=`"module`" src=`"./assets/index-x.js`"></script>`n  </head>`n</html>`n"
    $once = Set-PanelIndexBranding $html
    Assert-Equal (Set-PanelIndexBranding $once) $once 'idempotent'
    Assert-Equal ([regex]::Matches($once, 'kit-preset\.js')).Count 1
    Assert-True ($once.IndexOf('kit-preset.js') -lt $once.IndexOf('assets/index-x.js')) 'preset runs before the app'
    Assert-True ($once.Contains('<title>mihomo 面板</title>'))
    Assert-True ($PanelPresetJs.Contains("'config/custom-themes'")) 'uses zashboard settings keys'
    # 没有 meta charset 的页面：插在 <head> 后面；连 <head> 都没有就原样返回
    Assert-True ((Set-PanelIndexBranding '<html><head><title>x</title></head></html>').Contains('<head>' + "`n    " + '<script src="./kit-preset.js">'))
    Assert-Equal (Set-PanelIndexBranding '<p>no head</p>') '<p>no head</p>'
}

Invoke-Test 'Custom nodes: proxy-group names for the chain picker' {
    $t = "proxies: []`nproxy-groups:`n  - name: 默认出口`n    type: select`n  - name: '香港组'   # c`n  - {name: 自定, type: select, proxies: [DIRECT]}`nrules:`n  - MATCH,默认出口`n"
    Assert-Equal ((Get-ProxyGroupNamesFromText $t) -join ',') '默认出口,香港组,自定'
}

# =====================================================================
# 3. 隔离临时目录状态测试（订阅模式 / 快照回滚 / 快捷方式编码）
# =====================================================================
Write-Host ''
Write-Host '== 3. Isolated Temp-Directory Stateful Tests' -ForegroundColor Cyan

Invoke-Test 'Get-FingerprintProblems skips nodes.yaml in subscription mode and validates in file mode' {
    $tmp = Join-Path $env:TEMP ('mihomo-test-fp-' + [guid]::NewGuid().ToString('N'))
    $savedConf = $ConfDir; $savedPriv = $PrivDir; $savedSub = $SubscriptionFile
    try {
        $ConfDir = Join-Path $tmp 'config'
        $PrivDir = Join-Path $ConfDir 'private'
        $SubscriptionFile = Join-Path $PrivDir 'subscription.txt'
        New-Item -ItemType Directory -Path $PrivDir -Force | Out-Null
        Copy-Item (Join-Path $RepoRoot 'config\private\nodes.example.yaml') (Join-Path $PrivDir 'nodes.yaml')

        # File mode: template nodes.yaml has placeholder fingerprints -> fails
        Assert-True (-not (Test-SubscriptionMode))
        Assert-True ((Get-FingerprintProblems).Count -ge 2) 'File mode should flag placeholder fingerprints'

        # Subscription mode: even with stale/template nodes.yaml on disk -> 0 problems!
        [IO.File]::WriteAllText($SubscriptionFile, 'https://panel.example.com/u/testtoken123', (New-Object Text.UTF8Encoding($false)))
        Assert-True (Test-SubscriptionMode)
        Assert-Equal (Get-FingerprintProblems).Count 0 'Subscription mode must skip nodes.yaml fingerprint validation'
    } finally {
        $ConfDir = $savedConf; $PrivDir = $savedPriv; $SubscriptionFile = $savedSub
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test 'Save-Snapshot and Restore-Snapshot safely handle file <-> subscription mode transitions' {
    $tmp = Join-Path $env:TEMP ('mihomo-test-snap-' + [guid]::NewGuid().ToString('N'))
    $savedConf = $ConfDir; $savedPriv = $PrivDir; $savedSub = $SubscriptionFile; $savedCfg = $ConfigFile
    try {
        $ConfDir = Join-Path $tmp 'config'
        $PrivDir = Join-Path $ConfDir 'private'
        $ConfigFile = Join-Path $ConfDir 'config.yaml'
        $SubscriptionFile = Join-Path $PrivDir 'subscription.txt'
        $snapFileMode = Join-Path $tmp 'snap-file'
        $snapSubMode  = Join-Path $tmp 'snap-sub'
        $snapOverwrite = Join-Path $tmp 'snap-overwrite'
        New-Item -ItemType Directory -Path $PrivDir -Force | Out-Null

        # Setup file mode
        [IO.File]::WriteAllText($ConfigFile, "proxy-providers:`n  nodes:`n    type: file`n", (New-Object Text.UTF8Encoding($false)))
        [IO.File]::WriteAllText((Join-Path $PrivDir 'infra-direct.yaml'), "payload:`n  - IP-CIDR,1.1.1.1/32,no-resolve`n", (New-Object Text.UTF8Encoding($false)))
        [IO.File]::WriteAllText((Join-Path $PrivDir 'nodes.yaml'), "proxies:`n  - name: HK-1`n", (New-Object Text.UTF8Encoding($false)))
        Save-Snapshot $snapFileMode
        Save-Snapshot $snapOverwrite
        Assert-True (Test-Path (Join-Path $snapOverwrite 'private\nodes.yaml'))

        # Switch to subscription mode
        [IO.File]::WriteAllText($ConfigFile, "proxy-providers:`n  nodes:`n    type: http`n", (New-Object Text.UTF8Encoding($false)))
        [IO.File]::WriteAllText($SubscriptionFile, 'https://panel.example.com/u/subtoken123', (New-Object Text.UTF8Encoding($false)))
        Remove-Item (Join-Path $PrivDir 'nodes.yaml') -Force
        Assert-True (Test-SubscriptionMode)
        Save-Snapshot $snapSubMode
        Save-Snapshot $snapOverwrite
        Assert-True (Test-Path (Join-Path $snapOverwrite 'private\subscription.txt')) 'Overwritten snapshot must contain subscription.txt'
        Assert-True (-not (Test-Path (Join-Path $snapOverwrite 'private\nodes.yaml'))) 'Overwritten snapshot must remove stale nodes.yaml'

        # Rollback from subscription mode -> file mode snapshot
        Restore-Snapshot $snapFileMode
        Assert-True (-not (Test-Path $SubscriptionFile)) 'Restoring file-mode snapshot must remove stale subscription.txt'
        Assert-True (-not (Test-SubscriptionMode)) 'Test-SubscriptionMode must be false after restoring file-mode snapshot'
        Assert-True (Test-Path (Join-Path $PrivDir 'nodes.yaml')) 'Restoring file-mode snapshot must restore nodes.yaml'
        Assert-True (([IO.File]::ReadAllText($ConfigFile, [Text.Encoding]::UTF8)).Contains('type: file'))

        # Rollback from file mode -> subscription mode snapshot
        Restore-Snapshot $snapSubMode
        Assert-True (Test-Path $SubscriptionFile) 'Restoring subscription snapshot must restore subscription.txt'
        Assert-True (Test-SubscriptionMode) 'Test-SubscriptionMode must be true after restoring subscription snapshot'
        Assert-True (([IO.File]::ReadAllText($ConfigFile, [Text.Encoding]::UTF8)).Contains('type: http'))
    } finally {
        $ConfDir = $savedConf; $PrivDir = $savedPriv; $SubscriptionFile = $savedSub; $ConfigFile = $savedCfg
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test 'Fresh subscription-mode config passes Get-Placeholders & Get-FingerprintProblems even if nodes.yaml exists' {
    $tmp = Join-Path $env:TEMP ('mihomo-test-freshsub-' + [guid]::NewGuid().ToString('N'))
    $savedConf = $ConfDir; $savedPriv = $PrivDir; $savedSub = $SubscriptionFile; $savedCfg = $ConfigFile
    try {
        $ConfDir = Join-Path $tmp 'config'
        $PrivDir = Join-Path $ConfDir 'private'
        $ConfigFile = Join-Path $ConfDir 'config.yaml'
        $SubscriptionFile = Join-Path $PrivDir 'subscription.txt'
        New-Item -ItemType Directory -Path $PrivDir -Force | Out-Null

        # Real config.yaml with secret generated and subscription provider enabled
        $cfgText = ([IO.File]::ReadAllText((Join-Path $RepoRoot 'config\config.template.yaml'), [Text.Encoding]::UTF8)).Replace('__API_SECRET__', 'deadbeef0123456789abcdef')
        $subUrl = 'https://panel.example.com/u/freshtoken123456'
        $rewritten = Set-SubscriptionProviderInConfigText -ConfigText $cfgText -Url $subUrl -NodeNames @('HK-1', 'US-1')
        [IO.File]::WriteAllText($ConfigFile, $rewritten.Text, (New-Object Text.UTF8Encoding($false)))
        [IO.File]::WriteAllText($SubscriptionFile, $subUrl, (New-Object Text.UTF8Encoding($false)))

        # Filled infra-direct.yaml (leaving comment line 5 untouched) + stale template nodes.yaml
        $infra = ([IO.File]::ReadAllText((Join-Path $RepoRoot 'config\private\infra-direct.example.yaml'), [Text.Encoding]::UTF8)) `
            -replace 'IP-CIDR,__HK_IP__/32', 'IP-CIDR,1.2.3.4/32' `
            -replace 'IP-CIDR,__US_IP__/32', 'IP-CIDR,5.6.7.8/32' `
            -replace 'DOMAIN-SUFFIX,__OWN_ROOT_DOMAIN__', 'DOMAIN-SUFFIX,example.org'
        [IO.File]::WriteAllText((Join-Path $PrivDir 'infra-direct.yaml'), $infra, (New-Object Text.UTF8Encoding($false)))
        Copy-Item (Join-Path $RepoRoot 'config\private\nodes.example.yaml') (Join-Path $PrivDir 'nodes.yaml')

        Assert-True (Test-SubscriptionMode)
        Assert-Equal (Get-Placeholders).Count 0 ("Unexpected placeholders: $((Get-Placeholders) -join '; ')")
        Assert-Equal (Get-FingerprintProblems).Count 0 ("Unexpected fingerprint problems: $((Get-FingerprintProblems) -join '; ')")
    } finally {
        $ConfDir = $savedConf; $PrivDir = $savedPriv; $SubscriptionFile = $savedSub; $ConfigFile = $savedCfg
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test 'make-panel-shortcut.ps1 writes ANSI .url with escaped secret and rejects __API_SECRET__' {
    $tmp = Join-Path $env:TEMP ('mihomo-test-lnk-' + [guid]::NewGuid().ToString('N'))
    try {
        $ansiEnc = Get-AnsiEncoding
        $cjkDirName = '中文套件目录'
        $latinDirName = 'mihomo-café-kit'
        $folderName = if ($ansiEnc.GetString($ansiEnc.GetBytes($cjkDirName)) -ceq $cjkDirName) {
            $cjkDirName
        } elseif ($ansiEnc.GetString($ansiEnc.GetBytes($latinDirName)) -ceq $latinDirName) {
            $latinDirName
        } else {
            'mihomo-kit-dir'
        }

        $kitTmp = Join-Path $tmp $folderName
        $scriptsTmp = Join-Path $kitTmp 'scripts'
        $confTmp = Join-Path $kitTmp 'config'
        $destTmp = Join-Path $tmp 'desktop'
        New-Item -ItemType Directory -Path $scriptsTmp, $confTmp, $destTmp -Force | Out-Null
        Copy-Item (Join-Path $RepoRoot 'scripts\common.ps1') $scriptsTmp
        foreach ($lib in 'import-lib.ps1', 'custom-nodes.ps1', 'panel-branding.ps1') { Copy-Item (Join-Path $RepoRoot "scripts\$lib") $scriptsTmp }
        Copy-Item (Join-Path $RepoRoot 'scripts\make-panel-shortcut.ps1') $scriptsTmp
        Copy-Item (Join-Path $RepoRoot 'panel-icon.ico') $kitTmp

        # Placeholder secret must fail with non-zero exit code
        [IO.File]::WriteAllText((Join-Path $confTmp 'config.yaml'), "external-controller: `":9098`"`nsecret: `"__API_SECRET__`"`n", (New-Object Text.UTF8Encoding($false)))
        $psExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell.exe' }
        $rFail = Invoke-Native $psExe @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $scriptsTmp 'make-panel-shortcut.ps1'), '-DestinationDir', $destTmp, '-NoPause')
        Assert-True ($rFail.ExitCode -ne 0) 'Placeholder secret must cause non-zero exit code'

        # Valid secret with special URL chars succeeds and encodes IconFile in system ANSI codepage
        [IO.File]::WriteAllText((Join-Path $confTmp 'config.yaml'), "external-controller: `":9098`"`nsecret: `"sec#1&2+3`"`n", (New-Object Text.UTF8Encoding($false)))
        $rOk = Invoke-Native $psExe @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $scriptsTmp 'make-panel-shortcut.ps1'), '-DestinationDir', $destTmp, '-NoPause')
        Assert-Equal $rOk.ExitCode 0 ("make-panel-shortcut.ps1 failed:`n" + ($rOk.Output -join "`n"))

        $lnkPath = Join-Path $destTmp 'mihomo 面板.url'
        Assert-True (Test-Path $lnkPath) 'Shortcut file not created'
        $contentAnsi = [IO.File]::ReadAllText($lnkPath, $ansiEnc)
        Assert-True ($contentAnsi.Contains('URL=http://127.0.0.1:9098/ui/?hostname=127.0.0.1&port=9098&secret=sec%231%262%2B3')) "Unexpected URL in shortcut: $contentAnsi"
        $iconMatch = [regex]::Match($contentAnsi, '(?m)^IconFile=(.+?)\r?$')
        Assert-True $iconMatch.Success "Missing IconFile line in shortcut: $contentAnsi"
        $writtenIcon = $iconMatch.Groups[1].Value.Trim()
        Assert-True ($writtenIcon.EndsWith("\$folderName\panel-icon.ico")) "ANSI decode failed for IconFile folder '$folderName' under CP$($ansiEnc.CodePage): $writtenIcon"
        Assert-True (Test-Path -LiteralPath $writtenIcon) "IconFile target does not exist on disk: $writtenIcon"
    } finally {
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test 'import-subscription.ps1 guards missing mihomo.exe and atomically rolls back on validation failure' {
    $tmp = Join-Path $env:TEMP ('mihomo-test-import-' + [guid]::NewGuid().ToString('N'))
    try {
        $scriptsTmp = Join-Path $tmp 'scripts'
        $confTmp    = Join-Path $tmp 'config'
        $privTmp    = Join-Path $confTmp 'private'
        $binTmp     = Join-Path $tmp 'bin'
        New-Item -ItemType Directory -Path $scriptsTmp, $privTmp, $binTmp -Force | Out-Null
        Copy-Item (Join-Path $RepoRoot 'panel.cmd') $tmp
        Copy-Item (Join-Path $RepoRoot 'scripts\common.ps1') $scriptsTmp
        Copy-Item (Join-Path $RepoRoot 'scripts\import-subscription.ps1') $scriptsTmp
        foreach ($lib in 'import-lib.ps1', 'custom-nodes.ps1', 'panel-branding.ps1') { Copy-Item (Join-Path $RepoRoot "scripts\$lib") $scriptsTmp }
        Copy-Item (Join-Path $RepoRoot 'config\config.template.yaml') (Join-Path $confTmp 'config.yaml')
        Copy-Item (Join-Path $RepoRoot 'config\private\infra-direct.example.yaml') (Join-Path $privTmp 'infra-direct.yaml')

        $cfgPath = Join-Path $confTmp 'config.yaml'
        $subPath = Join-Path $privTmp 'subscription.txt'
        $origCfg = [IO.File]::ReadAllText($cfgPath, [Text.Encoding]::UTF8)
        $psExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell.exe' }

        # Case A: bin\mihomo.exe missing -> fails non-zero before touching config.yaml or subscription.txt
        $rNoExe = Invoke-Native $psExe @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $scriptsTmp 'import-subscription.ps1'), '-Url', 'https://127.0.0.1:1/u/secret123456', '-NoRestart', '-NoPause')
        Assert-True ($rNoExe.ExitCode -ne 0) 'Expected non-zero exit when bin\mihomo.exe is missing'
        Assert-True (-not (Test-Path $subPath)) 'subscription.txt must not be created when mihomo.exe is missing'
        Assert-Equal ([IO.File]::ReadAllText($cfgPath, [Text.Encoding]::UTF8)) $origCfg 'config.yaml must stay untouched'

        # Case B: bin\mihomo.exe present, but Test-MihomoConfig fails on placeholders -> rolls back both config.yaml and subscription.txt!
        [IO.File]::WriteAllText((Join-Path $binTmp 'mihomo.exe'), 'stub', (New-Object Text.UTF8Encoding($false)))
        $rRollback = Invoke-Native $psExe @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $scriptsTmp 'import-subscription.ps1'), '-Url', 'https://127.0.0.1:1/u/secret123456', '-NoRestart', '-NoPause')
        Assert-True ($rRollback.ExitCode -ne 0) 'Expected non-zero exit when Test-MihomoConfig fails'
        Assert-True (-not (Test-Path $subPath)) 'Failed import must remove newly written subscription.txt'
        Assert-Equal ([IO.File]::ReadAllText($cfgPath, [Text.Encoding]::UTF8)) $origCfg 'Failed import must restore original config.yaml'
        Assert-True (-not (($rRollback.Output -join "`n").Contains('secret123456'))) 'Output must not leak unmasked subscription token'
    } finally {
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test 'import-subscription.ps1 sanitizes transcript logs in logs\scripts\*.log with zero raw token leaks' {
    $tmp = Join-Path $env:TEMP ('mihomo-test-logleak-' + [guid]::NewGuid().ToString('N'))
    try {
        $scriptsTmp = Join-Path $tmp 'scripts'
        $confTmp    = Join-Path $tmp 'config'
        $privTmp    = Join-Path $confTmp 'private'
        $logsTmp    = Join-Path $tmp 'logs\scripts'
        New-Item -ItemType Directory -Path $scriptsTmp, $privTmp -Force | Out-Null
        Copy-Item (Join-Path $RepoRoot 'panel.cmd') $tmp
        Copy-Item (Join-Path $RepoRoot 'scripts\common.ps1') $scriptsTmp
        Copy-Item (Join-Path $RepoRoot 'scripts\import-subscription.ps1') $scriptsTmp
        foreach ($lib in 'import-lib.ps1', 'custom-nodes.ps1', 'panel-branding.ps1') { Copy-Item (Join-Path $RepoRoot "scripts\$lib") $scriptsTmp }
        Copy-Item (Join-Path $RepoRoot 'config\config.template.yaml') (Join-Path $confTmp 'config.yaml')
        Copy-Item (Join-Path $RepoRoot 'config\private\infra-direct.example.yaml') (Join-Path $privTmp 'infra-direct.yaml')

        $psExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell.exe' }
        $secretTok = 'SUPER_SECRET_TOKEN_XYZ987'
        $r = Invoke-Native $psExe @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $scriptsTmp 'import-subscription.ps1'), '-Url', "https://127.0.0.1:1/u/$secretTok", '-NoRestart', '-NoPause')
        Assert-True ($r.ExitCode -ne 0) 'Expected non-zero exit when bin\mihomo.exe is missing'
        Assert-True (-not (($r.Output -join "`n").Contains($secretTok))) 'Console output must not leak raw subscription token'

        $logFiles = @(Get-ChildItem -LiteralPath $logsTmp -Filter '*.log' -File -ErrorAction SilentlyContinue)
        Assert-True ($logFiles.Count -ge 1) "Expected at least one transcript log in $logsTmp"
        foreach ($lf in $logFiles) {
            $logText = [IO.File]::ReadAllText($lf.FullName, [Text.Encoding]::UTF8)
            Assert-True (-not $logText.Contains($secretTok)) ("Transcript log $($lf.Name) leaked raw token '$secretTok':`n$logText")
            Assert-True ($logText.Contains('导入订阅')) "Transcript log $($lf.Name) should preserve UTF-8 Chinese output"
        }
    } finally {
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test 'Add-ImportedSources, provider entries, placeholder reset and snapshots cover imported files' {
    $tmp = Join-Path $env:TEMP ('mihomo-test-imported-' + [guid]::NewGuid().ToString('N'))
    $savedConf = $ConfDir; $savedPriv = $PrivDir; $savedSub = $SubscriptionFile; $savedCfg = $ConfigFile
    try {
        $ConfDir = Join-Path $tmp 'config'
        $PrivDir = Join-Path $ConfDir 'private'
        $ConfigFile = Join-Path $ConfDir 'config.yaml'
        $SubscriptionFile = Join-Path $PrivDir 'subscription.txt'
        New-Item -ItemType Directory -Path $PrivDir -Force | Out-Null
        [IO.File]::WriteAllText($ConfigFile, ([IO.File]::ReadAllText((Join-Path $RepoRoot 'config\config.template.yaml'), [Text.Encoding]::UTF8)).Replace('__API_SECRET__', 'testsecret'), (New-Object Text.UTF8Encoding($false)))
        Copy-Item (Join-Path $RepoRoot 'config\private\nodes.example.yaml') (Join-Path $PrivDir 'nodes.yaml')
        Copy-Item (Join-Path $RepoRoot 'config\private\infra-direct.example.yaml') (Join-Path $PrivDir 'infra-direct.yaml')

        $p1 = ConvertFrom-ImportText "vless://u@192.0.2.1:443#HK-1`nhttps://air.example.com/s?token=1`nhttps://main.example.com/m"
        $a1 = Add-ImportedSources $p1 'https://main.example.com/m'
        Assert-Equal $a1.Links 1; Assert-Equal $a1.Subscriptions 1
        $a2 = Add-ImportedSources $p1 'https://main.example.com/m'
        Assert-Equal ($a2.Links + $a2.Subscriptions) 0 'duplicates are skipped'
        $a3 = Add-ImportedSources (ConvertFrom-ImportText "proxies:`n  - {name: WG-1, type: wireguard}") ''
        Assert-Equal $a3.Yaml 1

        $e = @(Get-ImportedProviderEntries)
        Assert-Equal (($e | ForEach-Object { $_.Kind }) -join ',') 'file,http,file'
        Assert-Equal $e[0].Name 'links'
        Assert-True ($e[1].Name -match '^sub-[0-9a-f]{8}$')
        Assert-True ($e[2].Name -match '^import-[0-9a-f]{8}$')
        Assert-Equal @(Get-ImportedRelPaths).Count 3
        Assert-True ((Get-ManagedFiles) -contains 'private\links.txt') 'managed files include imported sources'

        # 示例文件换成空文件，原件存进备份目录
        $reset = @(Reset-UnfilledPrivateFiles (Join-Path $tmp 'bak'))
        Assert-Equal $reset.Count 2
        Assert-Equal @(Get-Placeholders).Count 0 'no placeholders left'
        Assert-True (Test-Path (Join-Path $tmp 'bak\nodes.yaml.unfilled'))
        Assert-Equal @(Reset-UnfilledPrivateFiles (Join-Path $tmp 'bak')).Count 0 'second run does nothing'

        $sync = Sync-ImportedConfigText ([IO.File]::ReadAllText($ConfigFile, [Text.Encoding]::UTF8)) @('HK-1', 'WG-1')
        Assert-True ($sync.Text.Contains("  links:`n    type: file`n    path: ./private/links.txt")) 'links provider rendered'
        Assert-True (-not $sync.Text.Contains('    filter: ' + (Format-YamlSingleQuoted $RegionGroups[1].Filter))) 'no US node -> US filter dropped'
        Write-ConfigTextSafely $sync.Text

        # 快照：保存 → 清空导入 → 还原，导入文件回来；还原到没有导入的快照，导入文件被删
        $snap = Join-Path $tmp 'snap'
        Save-Snapshot $snap
        Assert-True (Test-Path (Join-Path $snap 'private\links.txt'))
        Clear-ImportedSources
        Assert-Equal @(Get-ImportedRelPaths).Count 0
        Restore-Snapshot $snap
        Assert-Equal @(Get-ImportedRelPaths).Count 3 'restore brings imported files back'

        $snapEmpty = Join-Path $tmp 'snap-empty'
        Clear-ImportedSources
        Write-ConfigTextSafely (Set-ImportedProvidersInText ([IO.File]::ReadAllText($ConfigFile, [Text.Encoding]::UTF8)) @())
        Save-Snapshot $snapEmpty
        Restore-Snapshot $snap
        Restore-Snapshot $snapEmpty
        Assert-Equal @(Get-ImportedRelPaths).Count 0 'restoring a snapshot without imports removes them'
    } finally {
        $ConfDir = $savedConf; $PrivDir = $savedPriv; $SubscriptionFile = $savedSub; $ConfigFile = $savedCfg
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test 'import-subscription.ps1 -Text with share links rolls back every file when validation fails, and -List works' {
    $tmp = Join-Path $env:TEMP ('mihomo-test-importlinks-' + [guid]::NewGuid().ToString('N'))
    try {
        $scriptsTmp = Join-Path $tmp 'scripts'
        $confTmp    = Join-Path $tmp 'config'
        $privTmp    = Join-Path $confTmp 'private'
        $binTmp     = Join-Path $tmp 'bin'
        New-Item -ItemType Directory -Path $scriptsTmp, $privTmp, $binTmp -Force | Out-Null
        Copy-Item (Join-Path $RepoRoot 'panel.cmd') $tmp
        foreach ($n in 'common.ps1', 'import-lib.ps1', 'custom-nodes.ps1', 'panel-branding.ps1', 'import-subscription.ps1') { Copy-Item (Join-Path $RepoRoot "scripts\$n") $scriptsTmp }
        Copy-Item (Join-Path $RepoRoot 'config\config.template.yaml') (Join-Path $confTmp 'config.yaml')
        Copy-Item (Join-Path $RepoRoot 'config\private\nodes.example.yaml') (Join-Path $privTmp 'nodes.yaml')
        Copy-Item (Join-Path $RepoRoot 'config\private\infra-direct.example.yaml') (Join-Path $privTmp 'infra-direct.yaml')
        [IO.File]::WriteAllText((Join-Path $binTmp 'mihomo.exe'), 'stub', (New-Object Text.UTF8Encoding($false)))

        $before = @{}
        foreach ($f in (Get-ChildItem -LiteralPath $confTmp -Recurse -File)) { $before[$f.FullName] = [IO.File]::ReadAllText($f.FullName) }
        $psExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell.exe' }
        $text = "vless://u@192.0.2.1:443#HK-1 trojan://SECRETPW123@192.0.2.2:443#US-1"
        $r = Invoke-Native $psExe @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $scriptsTmp 'import-subscription.ps1'), '-Text', $text, '-Yes', '-NoRestart', '-NoPause')
        $out = $r.Output -join "`n"
        Assert-True ($r.ExitCode -ne 0) "stub kernel must fail validation:`n$out"
        $logText = (Get-ChildItem -LiteralPath (Join-Path $tmp 'logs\scripts') -Filter '*.log' -File | ForEach-Object { [IO.File]::ReadAllText($_.FullName, [Text.Encoding]::UTF8) }) -join "`n"
        Assert-True ($logText.Contains('分享链接：2 条')) "links were recognised:`n$logText"
        Assert-True ($logText.Contains('已自动退回')) 'rollback reported'
        Assert-True (-not $logText.Contains('SECRETPW123')) 'no secret in the transcript'
        Assert-True (-not (Test-Path (Join-Path $privTmp 'links.txt'))) 'links.txt removed on rollback'
        foreach ($k in $before.Keys) { Assert-Equal ([IO.File]::ReadAllText($k)) $before[$k] "$k restored byte-for-byte" }
        Assert-True (-not $out.Contains('SECRETPW123')) 'no secret in console output'

        $rl = Invoke-Native $psExe @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $scriptsTmp 'import-subscription.ps1'), '-List', '-NoPause')
        Assert-Equal $rl.ExitCode 0 ("-List failed:`n" + ($rl.Output -join "`n"))

        $rn = Invoke-Native $psExe @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $scriptsTmp 'import-subscription.ps1'), '-Text', 'nothing useful here', '-Yes', '-NoRestart', '-NoPause')
        Assert-True ($rn.ExitCode -ne 0) 'unrecognised input fails'
        $logText2 = (Get-ChildItem -LiteralPath (Join-Path $tmp 'logs\scripts') -Filter '*.log' -File | ForEach-Object { [IO.File]::ReadAllText($_.FullName, [Text.Encoding]::UTF8) }) -join "`n"
        Assert-True ($logText2.Contains('没有认出可以导入的内容')) 'explains what is supported'
    } finally {
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test 'tray/install.ps1 -TestOnly passes cleanly with exit code 0' {
    $psExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell.exe' }
    $r = Invoke-Native $psExe @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $RepoRoot 'tray\install.ps1'), '-TestOnly')
    Assert-Equal $r.ExitCode 0 ("tray/install.ps1 -TestOnly failed:`n" + ($r.Output -join "`n"))
}

# =====================================================================
# 4. 本地回环 Invoke-Api UTF-8 中文解码与绕过系统代理测试
# =====================================================================
Write-Host ''
Write-Host '== 4. Local Loopback Invoke-Api UTF-8 CJK & Proxy-Bypass Tests' -ForegroundColor Cyan

Invoke-Test 'Invoke-Api decodes UTF-8 CJK cleanly with and without charset=utf-8 and bypasses HTTP_PROXY' {
    $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port

    $ps = [powershell]::Create()
    [void]$ps.AddScript({
        param($Listener)
        $body = '{"name":"默认出口","now":"美国组","group":"香港组"}'
        $bodyBytes = [Text.Encoding]::UTF8.GetBytes($body)
        $authHeaders = @()
        for ($i = 0; $i -lt 2; $i++) {
            $client = $Listener.AcceptTcpClient()
            try {
                $stream = $client.GetStream()
                $stream.ReadTimeout = 5000
                $buf = New-Object byte[] 4096
                $n = $stream.Read($buf, 0, $buf.Length)
                $reqText = [Text.Encoding]::ASCII.GetString($buf, 0, $n)
                $authMatch = [regex]::Match($reqText, '(?mi)^Authorization:\s*(.+?)\r?$')
                $authHeaders += $(if ($authMatch.Success) { $authMatch.Groups[1].Value.Trim() } else { '' })
                $ct = if ($reqText -match 'GET /with-charset ') { 'application/json; charset=utf-8' } else { 'application/json' }
                $hdr = "HTTP/1.1 200 OK`r`nContent-Type: $ct`r`nContent-Length: $($bodyBytes.Length)`r`nConnection: close`r`n`r`n"
                $hdrBytes = [Text.Encoding]::ASCII.GetBytes($hdr)
                $stream.Write($hdrBytes, 0, $hdrBytes.Length)
                $stream.Write($bodyBytes, 0, $bodyBytes.Length)
                $stream.Flush()
            } finally {
                $client.Close()
            }
        }
        return $authHeaders
    }).AddArgument($listener)
    $async = $ps.BeginInvoke()

    $tmp = Join-Path $env:TEMP ('mihomo-test-api-' + [guid]::NewGuid().ToString('N'))
    $savedCfg = $ConfigFile
    $savedHttpProxy = $env:HTTP_PROXY
    try {
        New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        $ConfigFile = Join-Path $tmp 'config.yaml'
        [IO.File]::WriteAllText($ConfigFile, "external-controller: `":$port`"`nsecret: `"test#sec`"`n", (New-Object Text.UTF8Encoding($false)))
        $env:HTTP_PROXY = 'http://127.0.0.1:1'

        $rNoCharset = Invoke-Api '/no-charset' -TimeoutSec 5
        Assert-Equal $rNoCharset.name '默认出口' 'CJK without charset corrupted'
        Assert-Equal $rNoCharset.now '美国组' 'CJK without charset corrupted'
        Assert-Equal $rNoCharset.group '香港组' 'CJK without charset corrupted'

        $rWithCharset = Invoke-Api '/with-charset' -TimeoutSec 5
        Assert-Equal $rWithCharset.name '默认出口' 'CJK with charset=utf-8 corrupted'
        Assert-Equal $rWithCharset.now '美国组' 'CJK with charset=utf-8 corrupted'
        Assert-Equal $rWithCharset.group '香港组' 'CJK with charset=utf-8 corrupted'

        $receivedAuth = @($ps.EndInvoke($async))
        Assert-Equal $receivedAuth.Count 2
        Assert-Equal $receivedAuth[0] 'Bearer test#sec'
        Assert-Equal $receivedAuth[1] 'Bearer test#sec'
    } finally {
        $ConfigFile = $savedCfg
        $env:HTTP_PROXY = $savedHttpProxy
        try { $listener.Stop() } catch { }
        try { $ps.Dispose() } catch { }
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test 'Get-SubscriptionFetch reads a panel subscription: node names plus interval / traffic / member page headers' {
    $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
    $ps = [powershell]::Create()
    [void]$ps.AddScript({
        param($Listener)
        $body = "proxies:`n  - {name: `"🇺🇸 洛杉矶 Reality`", type: vless, server: 192.0.2.1, port: 443}`n  - {name: `"🇭🇰 香港 家宽落地`", type: socks5, server: 192.0.2.2, port: 1080, dialer-proxy: `"🇺🇸 洛杉矶 Reality`"}`nrules:`n  - MATCH,DIRECT`n"
        $bodyBytes = [Text.Encoding]::UTF8.GetBytes($body)
        $client = $Listener.AcceptTcpClient()
        try {
            $stream = $client.GetStream()
            $stream.ReadTimeout = 5000
            $buf = New-Object byte[] 4096
            $n = $stream.Read($buf, 0, $buf.Length)
            $reqText = [Text.Encoding]::ASCII.GetString($buf, 0, $n)
            $title = 'base64:' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('安然的节点'))
            $hdr = "HTTP/1.1 200 OK`r`nContent-Type: text/yaml; charset=utf-8`r`n" +
                   "Subscription-Userinfo: upload=12300000000; download=0; total=100000000000; expire=0`r`n" +
                   "profile-update-interval: 6`r`nprofile-title: $title`r`n" +
                   "profile-web-page-url: https://panel.example.com/#/u/tok-abcdefabcdef`r`n" +
                   "Content-Length: $($bodyBytes.Length)`r`nConnection: close`r`n`r`n"
            $hdrBytes = [Text.Encoding]::ASCII.GetBytes($hdr)
            $stream.Write($hdrBytes, 0, $hdrBytes.Length)
            $stream.Write($bodyBytes, 0, $bodyBytes.Length)
            $stream.Flush()
            return [regex]::Match($reqText, '(?mi)^User-Agent:\s*(.+?)\r?$').Groups[1].Value
        } finally {
            $client.Close()
        }
    }).AddArgument($listener)
    $async = $ps.BeginInvoke()
    try {
        $f = Get-SubscriptionFetch "http://127.0.0.1:$port/sub/tok-abcdefabcdef.yaml" 10
        Assert-True ($null -ne $f) 'fetch returned nothing'
        Assert-Equal (@($f.Names) -join '|') '🇺🇸 洛杉矶 Reality|🇭🇰 香港 家宽落地' 'node names (UTF-8, emoji)'
        Assert-Equal $f.Info.IntervalSec 21600
        Assert-Equal $f.Info.Title '安然的节点'
        Assert-Equal $f.Info.WebPage 'https://panel.example.com/#/u/tok-abcdefabcdef'
        Assert-Equal $f.Info.Usage.Upload 12300000000
        $ua = @($ps.EndInvoke($async))
        Assert-True ($ua[0] -match 'mihomo') 'panel sees a mihomo User-Agent and serves Clash YAML'
    } finally {
        try { $listener.Stop() } catch { }
        try { $ps.Dispose() } catch { }
    }
}

Invoke-Test 'Invoke-Api sends a JSON body with PATCH (proxy-mode hot switch)' {
    $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
    $ps = [powershell]::Create()
    [void]$ps.AddScript({
        param($Listener)
        $client = $Listener.AcceptTcpClient()
        try {
            $stream = $client.GetStream()
            $stream.ReadTimeout = 5000
            $all = New-Object System.Collections.Generic.List[byte]
            $buf = New-Object byte[] 4096
            $deadline = (Get-Date).AddSeconds(5)
            while ((Get-Date) -lt $deadline) {
                $n = $stream.Read($buf, 0, $buf.Length)
                if ($n -le 0) { break }
                for ($k = 0; $k -lt $n; $k++) { $all.Add($buf[$k]) }
                $text = [Text.Encoding]::UTF8.GetString($all.ToArray())
                $h = $text.IndexOf("`r`n`r`n")
                if ($h -ge 0) {
                    $m = [regex]::Match($text, '(?mi)^Content-Length:\s*(\d+)')
                    if (-not $m.Success -or ($all.Count - ($h + 4)) -ge [int]$m.Groups[1].Value) { break }
                }
            }
            $resp = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 204 No Content`r`nConnection: close`r`n`r`n")
            $stream.Write($resp, 0, $resp.Length)
            $stream.Flush()
            return $text
        } finally { $client.Close() }
    }).AddArgument($listener)
    $async = $ps.BeginInvoke()
    $tmp = Join-Path $env:TEMP ('mihomo-test-patch-' + [guid]::NewGuid().ToString('N'))
    $savedCfg = $ConfigFile
    try {
        New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        $ConfigFile = Join-Path $tmp 'config.yaml'
        [IO.File]::WriteAllText($ConfigFile, "external-controller: `":$port`"`nsecret: `"s`"`n", (New-Object Text.UTF8Encoding($false)))
        $r = Invoke-Api '/configs' -Method 'PATCH' -Body '{"mode":"global"}' -TimeoutSec 5
        Assert-Equal $r $null '204 has no body'
        $req = [string](@($ps.EndInvoke($async))[0])
        Assert-True ($req.StartsWith('PATCH /configs HTTP/1.1')) ("Request line: " + $req.Split("`n")[0])
        Assert-True ($req -match '(?mi)^Content-Type:\s*application/json') 'JSON content type'
        Assert-True ($req.EndsWith('{"mode":"global"}')) 'Body sent verbatim'
    } finally {
        $ConfigFile = $savedCfg
        try { $listener.Stop() } catch { }
        try { $ps.Dispose() } catch { }
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# =====================================================================
# 4b. 界面：窗口的 C# 能编译、字段读写正确；公用画法两份一致；粘贴预览
# =====================================================================
Write-Host ''
Write-Host '== 4b. Windows UI (kit-ui.ps1)' -ForegroundColor Cyan

Invoke-Test 'kit-art block is identical in tray/MihomoTray.cs and scripts/kit-ui.ps1' {
    $re = '(?s)// >>> kit-art >>>.*?// <<< kit-art <<<'
    $a = [regex]::Match([IO.File]::ReadAllText((Join-Path $RepoRoot 'tray\MihomoTray.cs'), [Text.Encoding]::UTF8), $re).Value
    $b = [regex]::Match([IO.File]::ReadAllText((Join-Path $RepoRoot 'scripts\kit-ui.ps1'), [Text.Encoding]::UTF8), $re).Value
    Assert-True ($a.Length -gt 5000) 'kit-art block not found in tray'
    Assert-True ($a -ceq $b) 'kit-art 两份不一致：改了一边要同步另一边'
}

Invoke-Test 'kit-ui.ps1 compiles; node window reads and writes fields, hides the ones a type does not use' {
    . (Join-Path $RepoRoot 'scripts\kit-ui.ps1')
    Initialize-KitUi 'light'
    $none = [string[]]@()
    $w = New-Object MihomoKit.NodeWindow('t', (Join-Path $RepoRoot 'panel-icon.ico'))
    try {
        $w.AddType('ss', 'Shadowsocks', [string[]]@('password'))
        $w.AddType('socks5', 'SOCKS5', [string[]]@('username', 'tls'))
        foreach ($k in 'name', 'type', 'server', 'port') { $w.AddField($k, $k, $(if ($k -eq 'type') { 'list' } else { 'text' }), $false, $none, '') }
        $w.AddField('password', 'p', 'text', $true, $none, '')
        $w.AddField('username', 'u', 'text', $false, $none, '')
        $w.AddField('tls', 'tls', 'check', $false, $none, '')
        $w.AddField('dialer', 'd', 'combo', $false, $none, '')
        $w.SetWide('dialer', 'help')
        $w.Build('不用前置', 'empty')
        $w.CreateControl()
        Assert-Equal $w.TypeKey 'ss'
        $w.TypeKey = 'socks5'
        Assert-Equal $w.TypeKey 'socks5'
        $w.SetText('name', '🇭🇰 香港家宽'); $w.SetText('server', '198.51.100.9'); $w.SetText('port', '1080')
        $w.SetChecked('tls', $true)
        Assert-Equal $w.GetText('name') '🇭🇰 香港家宽'
        Assert-True $w.GetChecked('tls')
        $w.SetDialers([string[]]@('香港组'))
        $w.SetText('dialer', '')
        Assert-Equal $w.GetText('dialer') '' '「不用前置」读出来是空'
        $w.SetText('dialer', '香港组')
        Assert-Equal $w.GetText('dialer') '香港组'
        $w.ClearNodes(); $w.AddNode('a', 'SOCKS5 · x:1', '142 ms', 'good'); $w.SelectedNode = 0
        $w.SetEditing($true, '142 ms'); $w.SetStatus('ok', 'good')
        $S = @{ Saved = 0 }
        $w.OnSave = { $S.Saved++ }
        $w.OnSave.Invoke()
        Assert-Equal $S.Saved 1 'callback'
    } finally { $w.Dispose() }
}

Invoke-Test 'Import window: live preview tells what was recognised, never blocks' {
    . (Join-Path $RepoRoot 'scripts\kit-ui.ps1')
    Initialize-KitUi 'dark'
    $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot 'scripts\import-subscription.ps1'), [ref]$null, [ref]$null)
    foreach ($f in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-ImportInspection' }, $true)) { . ([scriptblock]::Create($f.Extent.Text)) }
    $r = @(Get-ImportInspection "https://sub.example.com/s?token=1`nvless://00000000-0000-4000-8000-000000000001@192.0.2.1:443#A`ntrojan://p@192.0.2.2:443#B`nhello")
    Assert-Equal $r[0] '3'
    Assert-True ($r[1].Contains('1 个订阅') -and $r[1].Contains('2 条分享链接') -and $r[1].Contains('1 行认不出')) $r[1]
    $r = @(Get-ImportInspection 'hello')
    Assert-Equal $r[0] '0'
    $w = New-Object MihomoKit.ImportWindow('')
    try {
        $w.OnInspect = { param($t) return [string[]](Get-ImportInspection $t) }
        $w.Content = 'trojan://p@192.0.2.2:443#B'
        Assert-Equal $w.Content 'trojan://p@192.0.2.2:443#B'
        $w.OnInspect = { param($t) throw 'boom' }
        $w.Content = 'trojan://q@192.0.2.2:443#B'
        Assert-Equal $w.Content 'trojan://q@192.0.2.2:443#B' '预览出错不影响内容'
    } finally { $w.Dispose() }
}

# =====================================================================
# 5. tray/MihomoTray.cs 编译验证与安全助手反射测试
# =====================================================================
Write-Host ''
Write-Host '== 5. tray/MihomoTray.cs Compilation & Security Tests' -ForegroundColor Cyan

Invoke-Test 'tray/MihomoTray.cs compiles cleanly with .NET Framework csc.exe (and passes unit checks on Desktop PS)' {
    $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    if (-not (Test-Path $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
    Assert-True (Test-Path $csc) 'Could not find .NET Framework 4.x csc.exe'

    $tmpExe = Join-Path $env:TEMP ('MihomoTray-test-' + [guid]::NewGuid().ToString('N') + '.exe')
    $tmpCfgDir = Join-Path $env:TEMP ('MihomoTray-cfg-' + [guid]::NewGuid().ToString('N'))
    try {
        $cscArgs = @(
            '/nologo', '/target:winexe', '/optimize+', '/codepage:65001',
            "/out:$tmpExe",
            ("/win32manifest:" + (Join-Path $RepoRoot 'tray\MihomoTray.manifest')),
            '/reference:System.dll', '/reference:System.Drawing.dll',
            '/reference:System.Windows.Forms.dll', '/reference:System.ServiceProcess.dll',
            '/reference:System.Web.Extensions.dll',
            (Join-Path $RepoRoot 'tray\MihomoTray.cs')
        )
        $r = Invoke-Native $csc $cscArgs
        Assert-Equal $r.ExitCode 0 ("csc.exe failed:`n" + ($r.Output -join "`n"))
        Assert-True (Test-Path $tmpExe) 'Compiled exe not produced'

        if ($PSVersionTable.PSEdition -eq 'Desktop') {
            $asm = [System.Reflection.Assembly]::Load([IO.File]::ReadAllBytes($tmpExe))
            $panelLink = $asm.GetType('MihomoTray.PanelLink', $true)
            $procArgs  = $asm.GetType('MihomoTray.ProcessArgs', $true)
            $svcOps    = $asm.GetType('MihomoTray.ServiceOps', $true)
            $svcAction = $asm.GetType('MihomoTray.ServiceAction', $true)

            # 托盘的 DNS 覆写状态判断与 common.ps1 一致
            $dnsType = $asm.GetType('MihomoTray.DnsOverride', $true)
            $tplText = [IO.File]::ReadAllText((Join-Path $RepoRoot 'config\config.template.yaml'), [Text.Encoding]::UTF8)
            $onYaml = [IO.File]::ReadAllText((Join-Path $RepoRoot 'config\dns\on.yaml'), [Text.Encoding]::UTF8)
            $offYaml = [IO.File]::ReadAllText((Join-Path $RepoRoot 'config\dns\off.yaml'), [Text.Encoding]::UTF8)
            $stateOf = {
                param([string]$Cfg)
                $a = New-Object object[] 3
                $a[0] = $Cfg; $a[1] = $onYaml; $a[2] = $offYaml
                return $dnsType.GetMethod('StateFromText').Invoke($null, $a)
            }
            Assert-Equal (& $stateOf $tplText) 'off' 'Tray: template is off'
            Assert-Equal (& $stateOf (Set-DnsOverrideInText $tplText (Get-DnsSchemeBlock 'on') $true)) 'on' 'Tray: on config is on'
            Assert-Equal (& $stateOf ((Set-DnsOverrideInText $tplText (Get-DnsSchemeBlock 'on') $true) -replace "`n", "`r`n")) 'on' 'Tray: CRLF on config is on'
            Assert-Equal (& $stateOf (Set-StrictRouteInText $tplText $true)) 'custom' 'Tray: mismatched strict-route is custom'
            Assert-Equal (& $stateOf "mode: rule`n") 'missing' 'Tray: no dns block'

            # 托盘节点菜单：分组顺序跟 GLOBAL.all，只列 select 组；延迟取最近一次
            Add-Type -AssemblyName System.Web.Extensions
            $js = New-Object System.Web.Script.Serialization.JavaScriptSerializer
            $json = '{"proxies":{"GLOBAL":{"type":"Selector","now":"DIRECT","all":["默认出口","香港组","自动选择","全部节点"]},' +
                    '"全部节点":{"type":"Selector","now":"HK-2","all":["HK-1","HK-2"]},"自动选择":{"type":"URLTest","now":"HK-1","all":["HK-1"]},' +
                    '"香港组":{"type":"Selector","now":"HK-1","all":["HK-1","HK-2"]},"默认出口":{"type":"Selector","now":"香港组","all":["香港组","DIRECT"]},' +
                    '"HK-1":{"type":"Vless","history":[{"delay":0},{"delay":123}]},"HK-2":{"type":"Vless","history":[{"delay":0}]}}}'
            $snapType = $asm.GetType('MihomoTray.ProxySnapshot', $true)
            $pa = New-Object object[] 1
            $pa[0] = $js.DeserializeObject($json)
            $snap = $snapType.GetMethod('Parse').Invoke($null, $pa)
            Assert-Equal (($snapType.GetMethod('SelectableGroups').Invoke($snap, $null)) -join ',') '默认出口,香港组,全部节点' 'Tray: selectable groups in config order'
            $da = New-Object object[] 1
            $da[0] = 'HK-1'; Assert-Equal ($snapType.GetMethod('Delay').Invoke($snap, $da)) 123
            $da[0] = 'HK-2'; Assert-Equal ($snapType.GetMethod('Delay').Invoke($snap, $da)) 0
            $da[0] = 'nope'; Assert-Equal ($snapType.GetMethod('Delay').Invoke($snap, $da)) -1

            # 托盘「订阅」：内核 subscriptionInfo → 已用 / 剩余 / 到期；成员页只认 https
            $subType = $asm.GetType('MihomoTray.SubscriptionStatus', $true)
            $useType = $asm.GetType('MihomoTray.SubUsage', $true)
            $metaType = $asm.GetType('MihomoTray.SubscriptionMeta', $true)
            $exp = [DateTimeOffset]::new([datetime]'2027-01-13T12:00:00').ToUnixTimeSeconds()
            $pa[0] = $js.DeserializeObject('{"name":"nodes","vehicleType":"HTTP","updatedAt":"2026-12-20T02:00:00.5Z","subscriptionInfo":{"Upload":12300000000,"Download":0,"Total":100000000000,"Expire":' + $exp + '}}')
            $st = $subType.GetMethod('Parse').Invoke($null, $pa)
            Assert-True $st.HasUsage 'Tray: subscriptionInfo parsed'
            $sa = New-Object object[] 1; $sa[0] = $st
            Assert-Equal ($useType.GetMethod('UsedLine').Invoke($null, $sa)) '已用 12.3 GB / 共 100.0 GB'
            Assert-Equal ($useType.GetMethod('ShortHint').Invoke($null, $sa)) '剩 87.7 GB'
            $sn = New-Object object[] 2; $sn[0] = $st; $sn[1] = [datetime]'2026-12-20T10:00:00'
            Assert-Equal ($useType.GetMethod('ExpireLine').Invoke($null, $sn)) '2027-01-13 到期'
            Assert-Equal ($useType.GetMethod('DaysHint').Invoke($null, $sn)) '还有 24 天'
            Assert-Equal ($st.UpdatedAt.ToUniversalTime().ToString('yyyy-MM-dd HH:mm')) '2026-12-20 02:00' 'Tray: updatedAt parsed as UTC'
            $pa[0] = $js.DeserializeObject('{"name":"nodes","subscriptionInfo":{"upload":5,"download":120000000000,"total":100000000000,"expire":0}}')
            $sa[0] = $subType.GetMethod('Parse').Invoke($null, $pa)
            Assert-Equal ($useType.GetMethod('ShortHint').Invoke($null, $sa)) '已用完' 'Tray: lower-case fields accepted, over quota'
            $pa[0] = $js.DeserializeObject('{"name":"nodes","proxies":[]}')
            Assert-True (-not ($subType.GetMethod('Parse').Invoke($null, $pa)).HasUsage) 'Tray: no subscriptionInfo -> no usage'
            $wa = New-Object object[] 1
            $wa[0] = 'https://panel.example.com/#/u/abcdefabcdef'; Assert-Equal ($metaType.GetMethod('SafeWebPage').Invoke($null, $wa)) 'https://panel.example.com/#/u/abcdefabcdef'
            foreach ($bad in @('http://panel.example.com/', 'https://u:p@panel.example.com/', 'javascript:alert(1)', 'file:///C:/x', 'https://a.com/"x')) {
                $wa[0] = $bad; Assert-Equal ($metaType.GetMethod('SafeWebPage').Invoke($null, $wa)) $null "Tray: unsafe member page '$bad' rejected"
            }

            $invokeOne = {
                param([type]$Type, [string]$MethodName, $Arg)
                $arr = New-Object object[] 1
                $arr[0] = $Arg
                return $Type.GetMethod($MethodName).Invoke($null, $arr)
            }
            $invokeTwo = {
                param([type]$Type, [string]$MethodName, $Arg1, $Arg2)
                $arr = New-Object object[] 2
                $arr[0] = $Arg1
                $arr[1] = $Arg2
                return $Type.GetMethod($MethodName).Invoke($null, $arr)
            }

            # URL scheme & injection character validation
            Assert-True ([bool](& $invokeOne $panelLink 'IsSafeHttpUrl' 'http://127.0.0.1:9097/ui/'))
            Assert-True ([bool](& $invokeOne $panelLink 'IsSafeHttpUrl' 'https://panel.example.com/'))
            Assert-True ([bool](& $invokeOne $panelLink 'IsSafeHttpUrl' 'http://[::1]:9098/ui/?hostname=%3A%3A1&port=9098'))
            Assert-True (-not [bool](& $invokeOne $panelLink 'IsSafeHttpUrl' 'file:///C:/Windows/System32/calc.exe'))
            Assert-True (-not [bool](& $invokeOne $panelLink 'IsSafeHttpUrl' 'javascript:alert(1)'))
            Assert-True (-not [bool](& $invokeOne $panelLink 'IsSafeHttpUrl' 'cmd.exe'))
            Assert-True (-not [bool](& $invokeOne $panelLink 'IsSafeHttpUrl' 'http://127.0.0.1:9097/ui/" --evil'))
            Assert-True (-not [bool](& $invokeOne $panelLink 'IsSafeHttpUrl' ("http://127.0.0.1:9097/ui/`nfoo")))
            Assert-True (-not [bool](& $invokeOne $panelLink 'IsSafeHttpUrl' 'http://127.0.0.1:9097/ui/ space'))
            Assert-True (-not [bool](& $invokeOne $panelLink 'IsSafeHttpUrl' 'http://127.0.0.1:99999/ui/'))
            Assert-True (-not [bool](& $invokeOne $panelLink 'IsSafeHttpUrl' 'http://user:pass@127.0.0.1:9097/ui/'))
            Assert-True (-not [bool](& $invokeOne $panelLink 'IsSafeHttpUrl' 'http://[fe80::1%25eth0]:9097/ui/'))

            # QuoteArg escaping
            Assert-Equal (& $invokeOne $procArgs 'Quote' 'C:\a b\status.ps1') '"C:\a b\status.ps1"'
            Assert-Equal (& $invokeOne $procArgs 'Quote' 'a"b') '"a\"b"'

            # Fixed ServiceAction enum command builder (Start / Stop / Restart)
            $startVal   = [Enum]::Parse($svcAction, 'Start')
            $stopVal    = [Enum]::Parse($svcAction, 'Stop')
            $restartVal = [Enum]::Parse($svcAction, 'Restart')
            Assert-True ((& $invokeOne $svcOps 'BuildElevatedCommand' $startVal).Contains('Start-Service'))
            Assert-True ((& $invokeOne $svcOps 'BuildElevatedCommand' $stopVal).Contains('Stop-Service'))
            Assert-True ((& $invokeOne $svcOps 'BuildElevatedCommand' $restartVal).Contains('Restart-Service'))

            # config.yaml fallback when desktop .url shortcut is absent
            New-Item -ItemType Directory -Path $tmpCfgDir -Force | Out-Null
            $cfgPath = Join-Path $tmpCfgDir 'config.yaml'
            [IO.File]::WriteAllText($cfgPath, "external-controller: `":9099`"`nsecret: `"ab#c&1`" # comment`n", (New-Object Text.UTF8Encoding($false)))
            $ep = & $invokeOne $panelLink 'ReadApiFromConfig' ([string]$cfgPath)
            Assert-Equal $ep.Base 'http://127.0.0.1:9099'
            Assert-Equal $ep.Secret 'ab#c&1'

            $builtUrl = & $invokeOne $panelLink 'BuildPanelUrlFromConfig' ([string]$cfgPath)
            Assert-Equal $builtUrl 'http://127.0.0.1:9099/ui/?hostname=127.0.0.1&port=9099&secret=ab%23c%261'

            # Cross-host / different-port shortcut MUST NOT reuse config.yaml secret
            $epExternal = & $invokeTwo $panelLink 'ReadApiFromShortcutAndConfig' 'http://attacker.example:80/ui/?hostname=attacker.example&port=80' ([string]$cfgPath)
            Assert-Equal $epExternal.Base 'http://attacker.example:80'
            Assert-Equal $epExternal.Secret '' 'Must not leak config.yaml secret to external shortcut host'

            $epDiffPort = & $invokeTwo $panelLink 'ReadApiFromShortcutAndConfig' 'http://127.0.0.1:9097/ui/' ([string]$cfgPath)
            Assert-Equal $epDiffPort.Base 'http://127.0.0.1:9097'
            Assert-Equal $epDiffPort.Secret '' 'Must not reuse config.yaml secret on mismatched port'

            $epSame = & $invokeTwo $panelLink 'ReadApiFromShortcutAndConfig' 'http://127.0.0.1:9099/ui/' ([string]$cfgPath)
            Assert-Equal $epSame.Base 'http://127.0.0.1:9099'
            Assert-Equal $epSame.Secret 'ab#c&1' 'Same-endpoint shortcut without secret reuses config.yaml secret'

            # IPv6 symmetry: BuildPanelUrlFromConfig strips brackets in hostname=, ReadApi re-brackets bare ::1
            [IO.File]::WriteAllText($cfgPath, "external-controller: `"[::1]:9098`"`nsecret: `"v6sec`"`n", (New-Object Text.UTF8Encoding($false)))
            $ep6 = & $invokeOne $panelLink 'ReadApiFromConfig' ([string]$cfgPath)
            Assert-Equal $ep6.Base 'http://[::1]:9098'
            $url6 = & $invokeOne $panelLink 'BuildPanelUrlFromConfig' ([string]$cfgPath)
            Assert-Equal $url6 'http://[::1]:9098/ui/?hostname=%3A%3A1&port=9098&secret=v6sec'
            $ep6RoundTrip = & $invokeTwo $panelLink 'ReadApiFromShortcutAndConfig' ([string]$url6) ([string]$cfgPath)
            Assert-Equal $ep6RoundTrip.Base 'http://[::1]:9098'
            Assert-Equal $ep6RoundTrip.Secret 'v6sec'

            # Invalid host/port in config.yaml safely falls back to ApiFallback
            [IO.File]::WriteAllText($cfgPath, "external-controller: `"127.0.0.1`" --arg:9097`"`nsecret: `"__API_SECRET__`"`n", (New-Object Text.UTF8Encoding($false)))
            $epBadHost = & $invokeOne $panelLink 'ReadApiFromConfig' ([string]$cfgPath)
            Assert-Equal $epBadHost.Base 'http://127.0.0.1:9097'
            Assert-Equal $epBadHost.Secret ''

            [IO.File]::WriteAllText($cfgPath, "external-controller: `":99999`"`nsecret: `"ok`"`n", (New-Object Text.UTF8Encoding($false)))
            $epBadPort = & $invokeOne $panelLink 'ReadApiFromConfig' ([string]$cfgPath)
            Assert-Equal $epBadPort.Base 'http://127.0.0.1:9097'

            [IO.File]::WriteAllText($cfgPath, "external-controller: `"[fe80::1%eth0]:9098`"`nsecret: `"ok`"`n", (New-Object Text.UTF8Encoding($false)))
            $epPctHost = & $invokeOne $panelLink 'ReadApiFromConfig' ([string]$cfgPath)
            Assert-Equal $epPctHost.Base 'http://127.0.0.1:9097' 'Host containing % must fall back to ApiFallback'

            # M1: CRLF config.yaml parsing for external-controller, secret, and mixed-port
            $mihomoApi = $asm.GetType('MihomoTray.MihomoApi', $true)
            [IO.File]::WriteAllText($cfgPath, "mixed-port: 17898`r`nexternal-controller: `"127.0.0.1:19099`"`r`nsecret: `"crlf-sec#1`" # trailing`r`n", (New-Object Text.UTF8Encoding($false)))
            $epCrlf = & $invokeOne $panelLink 'ReadApiFromConfig' ([string]$cfgPath)
            Assert-Equal $epCrlf.Base 'http://127.0.0.1:19099' 'CRLF external-controller must parse cleanly'
            Assert-Equal $epCrlf.Secret 'crlf-sec#1' 'CRLF secret must parse cleanly'
            $portCrlf = & $invokeOne $mihomoApi 'ReadMixedPortFromConfig' ([string]$cfgPath)
            Assert-Equal $portCrlf 17898 'CRLF mixed-port must parse cleanly'

            # B1: WinSysProxy third-party proxy ownership guard + read-failure refusal + non-stale mixed-port resolution
            $winSysProxy = $asm.GetType('MihomoTray.WinSysProxy', $true)
            $validateToggle = $winSysProxy.GetMethod('ValidateToggle')
            $validateChecked = $winSysProxy.GetMethod('ValidateToggleChecked')
            $verifyCleared = $winSysProxy.GetMethod('VerifyCleared')
            $tArgs = New-Object object[] 4
            $tArgs[0] = $true; $tArgs[1] = ''; $tArgs[2] = 7897; $tArgs[3] = $false
            $msg = $validateToggle.Invoke($null, $tArgs)
            Assert-Equal $msg $null 'Empty system proxy allows enable'
            Assert-True ([bool]$tArgs[3]) 'Enable on empty proxy writes registry'

            $tArgs[0] = $true; $tArgs[1] = '127.0.0.1:10809'; $tArgs[2] = 7897; $tArgs[3] = $false
            $msg = $validateToggle.Invoke($null, $tArgs)
            Assert-True (-not [string]::IsNullOrEmpty($msg)) 'Third-party proxy blocks overwrite on enable'
            Assert-True (-not [bool]$tArgs[3]) 'Third-party proxy must not write registry on enable'

            $tArgs[0] = $false; $tArgs[1] = '127.0.0.1:10809'; $tArgs[2] = 7897; $tArgs[3] = $false
            $msg = $validateToggle.Invoke($null, $tArgs)
            Assert-True (-not [string]::IsNullOrEmpty($msg)) 'Third-party proxy blocks clearing on disable'
            Assert-True (-not [bool]$tArgs[3]) 'Third-party proxy must not write registry on disable'

            $tArgs[0] = $false; $tArgs[1] = 'http://127.0.0.1:7897'; $tArgs[2] = 7897; $tArgs[3] = $false
            $msg = $validateToggle.Invoke($null, $tArgs)
            Assert-Equal $msg $null 'Our own proxy clears cleanly'
            Assert-True ([bool]$tArgs[3]) 'Disable on our proxy writes registry'

            # B1: Registry read failure MUST refuse write (never treat read failure as empty proxy)
            $cArgs = New-Object object[] 7
            $cArgs[0] = $false; $cArgs[1] = $false; $cArgs[2] = ''; $cArgs[3] = 'access denied'; $cArgs[4] = $true; $cArgs[5] = 7897; $cArgs[6] = $false
            $msg = $validateChecked.Invoke($null, $cArgs)
            Assert-True (-not [string]::IsNullOrEmpty($msg)) 'Read failure must refuse enable'
            Assert-True (-not [bool]$cArgs[6]) 'Read failure must not write registry'

            # B1: Offline mixed-port resolution MUST re-read config.yaml instead of trusting stale LiveMixedPort
            $resolvePort = $mihomoApi.GetMethod('ResolveMixedPort')
            Assert-Equal ([int]$resolvePort.Invoke($null, @($false, 7897, [string]$cfgPath))) 17898 'Offline must re-read config.yaml port (17898), not stale 7897'
            Assert-Equal ([int]$resolvePort.Invoke($null, @($true, 18888, [string]$cfgPath))) 18888 'Online prefers live kernel mixed-port'

            # M2: VerifyCleared rejects read failure or still-enabled kit proxy so stop aborts
            $vArgs = New-Object object[] 6
            $vArgs[0] = $true; $vArgs[1] = $true; $vArgs[2] = '127.0.0.1:7897'; $vArgs[3] = $null; $vArgs[4] = 7897; $vArgs[5] = $null
            Assert-True (-not [bool]$verifyCleared.Invoke($null, $vArgs)) 'Still pointing to kit proxy must fail VerifyCleared'
            Assert-True (-not [string]::IsNullOrEmpty([string]$vArgs[5])) 'VerifyCleared provides clear error message'
            $vArgs[0] = $false; $vArgs[1] = $false; $vArgs[2] = ''; $vArgs[3] = 'reg error'; $vArgs[4] = 7897; $vArgs[5] = $null
            Assert-True (-not [bool]$verifyCleared.Invoke($null, $vArgs)) 'Read failure must fail VerifyCleared'
            $vArgs[0] = $true; $vArgs[1] = $false; $vArgs[2] = ''; $vArgs[3] = $null; $vArgs[4] = 7897; $vArgs[5] = $null
            Assert-True ([bool]$verifyCleared.Invoke($null, $vArgs)) 'Disabled proxy passes VerifyCleared'

            # M3: RefreshGate discards any GET started during an in-flight mutation
            $gateType = $asm.GetType('MihomoTray.RefreshGate', $true)
            $gate = [Activator]::CreateInstance($gateType)
            [void]$gateType.GetMethod('BeginMutation').Invoke($gate, $null)
            $genDuring = [int]$gateType.GetMethod('CaptureForRefresh').Invoke($gate, $null)
            Assert-True (-not [bool]$gateType.GetMethod('CanApplyRefresh').Invoke($gate, @($genDuring))) 'Cannot apply GET while mutation is still in flight'
            [void]$gateType.GetMethod('EndMutation').Invoke($gate, $null)
            Assert-True (-not [bool]$gateType.GetMethod('CanApplyRefresh').Invoke($gate, @($genDuring))) 'GET started during mutation MUST be discarded after EndMutation bumps stateGen'
            $genAfter = [int]$gateType.GetMethod('CaptureForRefresh').Invoke($gate, $null)
            Assert-True ([bool]$gateType.GetMethod('CanApplyRefresh').Invoke($gate, @($genAfter))) 'Fresh GET after EndMutation applies cleanly'

            # M5: ClassifyError distinguishes pre-connect Unreachable vs Ambiguous vs Timeout vs HttpRejected
            $httpEx = [Activator]::CreateInstance($asm.GetType('MihomoTray.ApiHttpException', $true), @(409, 'tun_failed'))
            $unrEx  = [Activator]::CreateInstance($asm.GetType('MihomoTray.ApiUnreachableException', $true), @('down', $null))
            $toEx   = [Activator]::CreateInstance($asm.GetType('MihomoTray.ApiTimeoutException', $true), @('timeout', $null))
            $ambEx  = [Activator]::CreateInstance($asm.GetType('MihomoTray.ApiAmbiguousException', $true), @('dropped', $null))
            Assert-Equal (& $invokeOne $mihomoApi 'ClassifyError' $httpEx).ToString() 'HttpRejected'
            Assert-Equal (& $invokeOne $mihomoApi 'ClassifyError' $unrEx).ToString() 'Unreachable'
            Assert-Equal (& $invokeOne $mihomoApi 'ClassifyError' $toEx).ToString() 'Timeout'
            Assert-Equal (& $invokeOne $mihomoApi 'ClassifyError' $ambEx).ToString() 'Ambiguous'
            foreach ($st in @([System.Net.WebExceptionStatus]::ConnectFailure, [System.Net.WebExceptionStatus]::NameResolutionFailure, [System.Net.WebExceptionStatus]::ProxyNameResolutionFailure)) {
                [Exception]$we = New-Object System.Net.WebException('pre-connect', $st)
                Assert-Equal (& $invokeOne $mihomoApi 'ClassifyError' $we).ToString() 'Unreachable' "WebException($st) -> Unreachable"
            }
            [Exception]$sockRefused = New-Object System.Net.Sockets.SocketException(10061) # ConnectionRefused
            [Exception]$weRefused = New-Object System.Net.WebException('refused', $sockRefused, [System.Net.WebExceptionStatus]::UnknownError, $null)
            Assert-Equal (& $invokeOne $mihomoApi 'ClassifyError' $weRefused).ToString() 'Unreachable' 'Socket ConnectionRefused -> Unreachable'
            foreach ($st in @([System.Net.WebExceptionStatus]::ReceiveFailure, [System.Net.WebExceptionStatus]::ConnectionClosed, [System.Net.WebExceptionStatus]::KeepAliveFailure, [System.Net.WebExceptionStatus]::SendFailure)) {
                [Exception]$we = New-Object System.Net.WebException('in-flight', $st)
                Assert-Equal (& $invokeOne $mihomoApi 'ClassifyError' $we).ToString() 'Ambiguous' "WebException($st) -> Ambiguous (never duplicate offline ops)"
            }
            [Exception]$weTo = New-Object System.Net.WebException('timeout', [System.Net.WebExceptionStatus]::Timeout)
            Assert-Equal (& $invokeOne $mihomoApi 'ClassifyError' $weTo).ToString() 'Timeout' 'WebException(Timeout) -> Timeout'

            # M3 (round 3): concurrent switch writes are serialized, and only a write with no overlap may apply its own POST snapshot;
            # any overlap (either finish order) falls back to a single authoritative refresh so stale POST replies never overwrite newer state
            $beginWrite = $gateType.GetMethod('BeginWrite')
            $finishWrite = $gateType.GetMethod('FinishWrite')
            $g2 = [Activator]::CreateInstance($gateType)
            $tSolo = [int]$beginWrite.Invoke($g2, $null)
            Assert-Equal ([int]$gateType.GetProperty('ActiveMutations').GetValue($g2, $null)) 1 'ActiveMutations counts an in-flight write'
            Assert-True ([bool]$finishWrite.Invoke($g2, @($tSolo))) 'Solo write (no overlap) may apply its own POST snapshot'
            Assert-Equal ([int]$gateType.GetProperty('ActiveMutations').GetValue($g2, $null)) 0 'ActiveMutations back to 0 after FinishWrite'
            $tA = [int]$beginWrite.Invoke($g2, $null)
            $tB = [int]$beginWrite.Invoke($g2, $null)
            Assert-True (-not [bool]$finishWrite.Invoke($g2, @($tB))) 'Newer write finishing while older is still in flight must NOT apply its snapshot'
            Assert-True (-not [bool]$finishWrite.Invoke($g2, @($tA))) 'Older write finishing last (ActiveMutations==0) must NOT overwrite newer state with its stale snapshot'
            $tC = [int]$beginWrite.Invoke($g2, $null)
            $tD = [int]$beginWrite.Invoke($g2, $null)
            Assert-True (-not [bool]$finishWrite.Invoke($g2, @($tC))) 'Overlap, older finishes first -> no snapshot apply'
            Assert-True (-not [bool]$finishWrite.Invoke($g2, @($tD))) 'Overlap, newer finishes last -> still no snapshot apply (authoritative refresh instead)'
            $tE = [int]$beginWrite.Invoke($g2, $null)
            [void]$gateType.GetMethod('BeginMutation').Invoke($g2, $null)   # e.g. SelectNode overlapping a switch write
            [void]$gateType.GetMethod('EndMutation').Invoke($g2, $null)
            Assert-True (-not [bool]$finishWrite.Invoke($g2, @($tE))) 'Any other mutation overlapping a switch write taints its POST snapshot'
            $tF = [int]$beginWrite.Invoke($g2, $null)
            Assert-True ([bool]$finishWrite.Invoke($g2, @($tF))) 'After all writes settle, a fresh solo write applies cleanly again'
            $genIdle = [int]$gateType.GetMethod('CaptureForRefresh').Invoke($g2, $null)
            Assert-True ([bool]$gateType.GetMethod('CanApplyRefresh').Invoke($g2, @($genIdle))) 'Authoritative refresh after contention applies cleanly'
            $trayType = $asm.GetType('MihomoTray.TrayApp', $true)
            $npInst = [System.Reflection.BindingFlags]'NonPublic,Instance'
            $lockField = $trayType.GetField('switchLock', $npInst)
            Assert-True ($null -ne $lockField -and $lockField.FieldType -eq [object] -and $lockField.IsInitOnly) 'TrayApp has a readonly switchLock serializing switch writes'
            Assert-True ($null -ne $trayType.GetMethod('RefreshNow', $npInst)) 'TrayApp exposes RefreshNow() authoritative refresh'
            $traySrc = [IO.File]::ReadAllText((Join-Path $RepoRoot 'tray\MihomoTray.cs'), [Text.Encoding]::UTF8)
            $methodBody = {
                param([string]$Name)
                $m = [regex]::Match($traySrc, '(?s)\r?\n        (?:static )?\w+ ' + [regex]::Escape($Name) + '\(.*?(?=\r?\n        [^ {}\r\n])')
                Assert-True $m.Success "Could not locate TrayApp.$Name source"
                return $m.Value
            }
            foreach ($mn in 'ToggleProxy', 'ToggleTun', 'ToggleSystemProxy', 'SetMode', 'ToggleDns') {
                $body = & $methodBody $mn
                Assert-True ($body.Contains('lock (switchLock)')) "$mn must run its write under switchLock"
                Assert-True ($body.Contains('int ticket = gate.BeginWrite();') -and $body.Contains('bool exclusive = gate.FinishWrite(ticket);')) "$mn must use BeginWrite/FinishWrite"
                Assert-True ($body.Contains('if (exclusive) ApplySwitchState(next);')) "$mn applies POST snapshot only when exclusive"
                Assert-True ($body.Contains('RefreshNow();')) "$mn converges via RefreshNow()"
                Assert-True (-not $body.Contains('gate.EndMutation()')) "$mn must not bypass FinishWrite"
            }

            # M5 (round 3): PostSwitch never returns null — a 2xx empty / stateless reply throws ApiAmbiguousException so callers only re-check state
            $kitHelper = $asm.GetType('MihomoTray.KitHelper', $true)
            $parseResp = $kitHelper.GetMethod('ParseSwitchResponse')
            Assert-True ($null -ne $parseResp) 'KitHelper.ParseSwitchResponse exists'
            $assertAmbiguous = {
                param($Dict, [string]$Label)
                $ra = New-Object object[] 1
                $ra[0] = $Dict
                $thrown = $null
                try { [void]$parseResp.Invoke($null, $ra) } catch {
                    $thrown = $_.Exception
                    while ($null -ne $thrown -and $thrown.GetType().Namespace -ne 'MihomoTray') { $thrown = $thrown.InnerException }
                }
                Assert-True ($null -ne $thrown) "$Label must throw instead of returning null"
                Assert-Equal $thrown.GetType().FullName 'MihomoTray.ApiAmbiguousException' "$Label throws ApiAmbiguousException"
                Assert-Equal $thrown.Message '助手返回空响应，正在核对最新状态' "$Label message"
                Assert-Equal (& $invokeOne $mihomoApi 'ClassifyError' $thrown).ToString() 'Ambiguous' "$Label classifies as Ambiguous (no offline fallback)"
            }
            & $assertAmbiguous $null 'null body'
            foreach ($badJson in @('{}', '{"running":true}', '{"running":true,"on":true,"tun":false}', '{"running":"true","on":true,"tun":false,"system_proxy":false}', '{"error":{"message":"x"}}')) {
                & $assertAmbiguous ($js.DeserializeObject($badJson)) "reply $badJson"
            }
            $okArgs = New-Object object[] 1
            $okArgs[0] = $js.DeserializeObject('{"running":true,"on":true,"way":"system","tun":false,"system_proxy":true,"can_system_proxy":true,"mode":"rule"}')
            $okState = $parseResp.Invoke($null, $okArgs)
            Assert-True ($null -ne $okState -and $okState.Running -and $okState.On -and $okState.SystemProxy -and -not $okState.Tun) 'Complete state reply parses'
            # End-to-end over a real socket: HTTP 200 with empty body / literal null -> SendAndRead null -> ParseSwitchResponse throws
            if (-not ('KitTrayTestOneShotHttp' -as [type])) {
                Add-Type -TypeDefinition @'
using System; using System.Net; using System.Net.Sockets; using System.Text; using System.Threading;
public sealed class KitTrayTestOneShotHttp
{
    readonly TcpListener listener;
    readonly Thread worker;
    public readonly int Port;
    public KitTrayTestOneShotHttp(string body)
    {
        listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        Port = ((IPEndPoint)listener.LocalEndpoint).Port;
        worker = new Thread(delegate() { Serve(body); });
        worker.IsBackground = true;
        worker.Start();
    }
    void Serve(string body)
    {
        try
        {
            using (TcpClient c = listener.AcceptTcpClient())
            {
                NetworkStream s = c.GetStream();
                s.ReadTimeout = 5000;
                byte[] buf = new byte[65536];
                int got = 0, headEnd = -1, need = -1;
                while (got < buf.Length)
                {
                    int n = s.Read(buf, got, buf.Length - got);
                    if (n <= 0) break;
                    got += n;
                    string text = Encoding.ASCII.GetString(buf, 0, got);
                    if (headEnd < 0)
                    {
                        headEnd = text.IndexOf("\r\n\r\n", StringComparison.Ordinal);
                        if (headEnd >= 0)
                        {
                            int cl = 0;
                            foreach (string line in text.Substring(0, headEnd).Split('\n'))
                                if (line.StartsWith("Content-Length:", StringComparison.OrdinalIgnoreCase))
                                    int.TryParse(line.Substring(15).Trim(), out cl);
                            need = headEnd + 4 + cl;
                        }
                    }
                    if (need >= 0 && got >= need) break;
                }
                byte[] payload = Encoding.UTF8.GetBytes(body ?? "");
                byte[] head = Encoding.ASCII.GetBytes("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: " + payload.Length + "\r\nConnection: close\r\n\r\n");
                s.Write(head, 0, head.Length);
                if (payload.Length > 0) s.Write(payload, 0, payload.Length);
                s.Flush();
            }
        }
        catch { }
        finally { listener.Stop(); }
    }
    public void Join() { worker.Join(5000); }
}
'@
            }
            $sendAndRead = $mihomoApi.GetMethod('SendAndRead', [System.Reflection.BindingFlags]'NonPublic,Static')
            foreach ($emptyBody in @('', '   ', 'null')) {
                $srv = [KitTrayTestOneShotHttp]::new([string]$emptyBody)
                try {
                    $epT = [Activator]::CreateInstance($asm.GetType('MihomoTray.ApiEndpoint', $true))
                    $epT.Base = 'http://127.0.0.1:' + $srv.Port
                    $epT.Secret = ''
                    $sArgs = New-Object object[] 5
                    $sArgs[0] = $epT; $sArgs[1] = 'POST'; $sArgs[2] = '/api/switch'; $sArgs[3] = '{"on":true}'; $sArgs[4] = 5000
                    $raw = $sendAndRead.Invoke($null, $sArgs)
                    Assert-True ($null -eq $raw) "HTTP 200 body '$emptyBody' yields no state dictionary"
                    & $assertAmbiguous $raw "HTTP 200 body '$emptyBody'"
                } finally { $srv.Join() }
            }
            Assert-True (-not $traySrc.Contains('usedHelper = next != null')) 'Callers no longer infer helper success from a null snapshot'

            # N4 (round 3): offline main-switch TUN->system-proxy fallback shares ToggleSystemProxy's live mixed-port verification
            $checkPort = $mihomoApi.GetMethod('CheckLiveMixedPort')
            $pArgs = New-Object object[] 3
            $pArgs[0] = $false; $pArgs[1] = $js.DeserializeObject('{"mixed-port":17898}'); $pArgs[2] = 0
            Assert-True (-not [string]::IsNullOrEmpty([string]$checkPort.Invoke($null, $pArgs))) 'Kernel not ready -> abort'
            Assert-Equal ([int]$pArgs[2]) 0 'Kernel not ready -> no port (never default 7897)'
            foreach ($badCfg in @('{"mode":"rule"}', '{"mixed-port":0}', '{"mixed-port":70000}', '{"mixed-port":"abc"}')) {
                $pArgs[0] = $true; $pArgs[1] = $js.DeserializeObject($badCfg); $pArgs[2] = 0
                Assert-True (-not [string]::IsNullOrEmpty([string]$checkPort.Invoke($null, $pArgs))) "Live configs $badCfg -> abort write"
                Assert-Equal ([int]$pArgs[2]) 0 "Live configs $badCfg -> no fallback to config.yaml / 7897"
            }
            $pArgs[0] = $true; $pArgs[1] = $null; $pArgs[2] = 0
            Assert-True (-not [string]::IsNullOrEmpty([string]$checkPort.Invoke($null, $pArgs))) 'Ready but null configs -> abort'
            $pArgs[0] = $true; $pArgs[1] = $js.DeserializeObject('{"mixed-port":17898}'); $pArgs[2] = 0
            Assert-Equal ($checkPort.Invoke($null, $pArgs)) $null 'Valid live mixed-port passes'
            Assert-Equal ([int]$pArgs[2]) 17898 'Valid live mixed-port returned'
            $tpBody = & $methodBody 'ToggleProxy'
            $spBody = & $methodBody 'ToggleSystemProxy'
            Assert-True ($tpBody.Contains('livePort = RequireLiveMixedPort();') -and $tpBody.Contains('WinSysProxy.ToggleSafe(true, livePort)')) 'ToggleProxy TUN fallback writes only the verified live port'
            Assert-True (-not $tpBody.Contains('ToggleSafe(true, port)')) 'ToggleProxy no longer writes config/default port'
            Assert-True ($spBody.Contains('RequireLiveMixedPort()')) 'ToggleSystemProxy uses the same RequireLiveMixedPort()'
            $rlBody = & $methodBody 'RequireLiveMixedPort'
            Assert-True ($rlBody.Contains('WaitKernelConfigs(out readyCfg)') -and $rlBody.Contains('CheckLiveMixedPort(')) 'RequireLiveMixedPort = WaitKernelConfigs + live mixed-port check'

            # 更新中心：提示、进度、失败自动换回、需要恢复，托盘都认得
            $kuType = $asm.GetType('MihomoTray.KitUpdate', $true)
            $jsT = New-Object System.Web.Script.Serialization.JavaScriptSerializer
            $parseUp = { param($json) $kuType.GetMethod('Parse').Invoke($null, @(,$jsT.DeserializeObject($json))) }
            $ku = & $parseUp '{"components":[{"id":"kit","latest":"1.3.0","notify":true,"state":"idle"},{"id":"kernel","latest":"1.19.36","notify":true,"state":"idle"}]}'
            Assert-True ($ku.Notify -and -not $ku.Busy -and $ku.Items.Count -eq 2) 'two updates to offer'
            Assert-Equal $ku.Text '有新版：套件 1.3.0、内核 1.19.36' 'update bar text'
            $ku = & $parseUp '{"components":[{"id":"kernel","latest":"1.19.36","notify":true,"state":"switching","phase":"back"}]}'
            Assert-True ($ku.Busy -and $ku.Text -match '换回旧内核') 'switching phase is shown'
            $ku = & $parseUp '{"components":[{"id":"kernel","notify":false,"state":"idle","last":{"ok":false,"rolled_back":true,"to":"1.19.36","error":"x"}}]}'
            $ra = New-Object object[] 3; $ra[0] = 'kernel'
            Assert-True ([bool]$kuType.GetMethod('Result').Invoke($ku, $ra) -and $ra[1] -match '已自动换回') 'rolled back result'
            Assert-True (-not $ku.LastOk('kernel') -and -not $ku.Restore) 'rolled back is not ok, needs no restore'
            $ku = & $parseUp '{"components":[{"id":"kernel","notify":false,"state":"idle","last":{"ok":false,"needs_restore":true}}]}'
            Assert-True ($ku.Restore -and $ku.Text -match '恢复') 'needs restore is shown'
            Assert-Equal $kuType.GetMethod('Ask').Invoke($null, @('kernel', '1.19.36')) '{"component":"kernel","version":"1.19.36"}' 'request body'

            # M4: Low work-area height (720px @ 175% DPI) clamps expanded More drawer with zero overflow even with UpdateNotify+UpdateExpanded both set (enforces mutual exclusion)
            $popupType = $asm.GetType('MihomoTray.PopupMenu', $true)
            $modelType = $asm.GetType('MihomoTray.CockpitModel', $true)
            $pm = [Activator]::CreateInstance($popupType)
            try {
                $cm = [Activator]::CreateInstance($modelType)
                $modelType.GetField('Running').SetValue($cm, $true)
                $modelType.GetField('Live').SetValue($cm, $true)
                $modelType.GetField('ProxyOn').SetValue($cm, $true)
                $modelType.GetField('UpdateNotify').SetValue($cm, $true)
                $modelType.GetField('UpdateText').SetValue($cm, '有新版：套件 1.9.0、内核 1.19.99')
                $modelType.GetField('UpdateExpanded').SetValue($cm, $true)
                $modelType.GetField('MoreExpanded').SetValue($cm, $true)
                $modelType.GetField('DnsState').SetValue($cm, 'on')
                $noop = [Action]{ }
                foreach ($cb in 'OnToggleDns', 'OnRestart', 'OnOpenImport', 'OnOpenCustomNodes', 'OnOpenUpdates', 'OnOpenRescue', 'OnOpenReport', 'OnExitApp', 'OnToggleUpdate', 'OnUpdateApply', 'OnOpenHome', 'OnUpdateSnooze', 'OnUpdateSkip') {
                    $popupType.GetField($cb).SetValue($pm, $noop)
                }
                $maxAllowed = 720 - [int][Math]::Round(16.0 * 168 / 96.0)
                $lArgs = New-Object object[] 6
                $lArgs[0] = $cm; $lArgs[1] = 168; $lArgs[2] = 720; $lArgs[3] = $false; $lArgs[4] = 0; $lArgs[5] = 0
                $totalH = [int]$popupType.GetMethod('LayoutForWorkHeight').Invoke($pm, $lArgs)
                Assert-True ($totalH -le $maxAllowed) ("720px @ 175% DPI with UpdateNotify+UpdateExpanded+MoreExpanded MUST NOT overflow ($totalH <= $maxAllowed)")
                Assert-True ([bool]$lArgs[3]) 'Low-height 720px @ 175% DPI expanded More drawer must enable scrolling'
                Assert-True ([int]$lArgs[5] -gt [int]$lArgs[4]) 'contentH must exceed viewportH when clamped'

                $vp = $popupType.GetMethod('GetMoreViewportRect').Invoke($pm, $null)
                $midX = $vp.Left + [int]($vp.Width / 2)
                $hitTop = $popupType.GetMethod('HitTestZoneIdAt').Invoke($pm, @($midX, ($vp.Top + 10)))
                Assert-Equal $hitTop 'more-dns' 'Top of More viewport hits first item before scrolling'

                $popupType.GetMethod('ScrollMoreToForTest').Invoke($pm, @([int]$lArgs[5]))
                $hitBot = $popupType.GetMethod('HitTestZoneIdAt').Invoke($pm, @($midX, ($vp.Bottom - 10)))
                Assert-Equal $hitBot 'more-quit' 'Bottom of More viewport hits last item (退出托盘) after scrolling'
            } finally {
                $pm.Dispose()
            }
        }
    } finally {
        Remove-Item $tmpExe -Force -ErrorAction SilentlyContinue
        Remove-Item $tmpCfgDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test 'Get-ReleaseSha256 picks the exact file line; update.ps1 and kit.cmd hand over to the helper' {
    . (Join-Path $RepoRoot 'scripts\common.ps1')
    $dir = Join-Path $env:TEMP ('kit-sums-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir | Out-Null
    try {
        $f = Join-Path $dir 'SHA256SUMS.txt'
        $a = 'a' * 64; $b = 'b' * 64
        [IO.File]::WriteAllText($f, "$a  mihomo-kit-1.2.0-offline.zip`n$b  mihomo-kit-1.2.0-lite.zip`n")
        $url = ([uri]$f).AbsoluteUri
        Assert-Equal (Get-ReleaseSha256 $url 'mihomo-kit-1.2.0-lite.zip') $b
        Assert-Equal ([string](Get-ReleaseSha256 $url 'mihomo-kit-1.2.0')) ''
        Assert-Equal ([string](Get-ReleaseSha256 ($url + '.none') 'mihomo-kit-1.2.0-lite.zip')) ''
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    $u = [IO.File]::ReadAllText((Join-Path $RepoRoot 'scripts\update.ps1'), [Text.Encoding]::UTF8)
    Assert-True ($u -notmatch 'archive/refs/heads/main') 'update.ps1 must not install unsigned main.zip any more'
}

Invoke-Test 'setup: inspect.ps1 reports the machine; setup.ps1 keeps TUN off without nodes; installer keeps user files' {
    $out = Join-Path $env:TEMP ('kit-inspect-' + [guid]::NewGuid().ToString('N') + '.txt')
    try {
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot 'setup\inspect.ps1') -Out $out -Root $RepoRoot | Out-Null
        $lines = @([IO.File]::ReadAllLines($out, [Text.Encoding]::UTF8))
        foreach ($key in 'kit', 'foreign', 'version', 'verge', 'ports') { Assert-True (@($lines | Where-Object { $_ -like "$key=*" }).Count -eq 1) "inspect.ps1 writes $key=" }
        Assert-True ($lines -contains "kit=$RepoRoot") 'an existing kit folder is recognised'
        Assert-True ($lines -contains 'verge=0') 'no Clash Verge here'
    } finally { Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue }

    # 只取 setup.ps1 里的函数来测，不真的跑安装
    $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot 'scripts\setup.ps1'), [ref]$null, [ref]$null)
    $fn = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Set-TunOff' }, $true)
    Assert-True ($null -ne $fn) 'Set-TunOff exists'
    $tpl = [IO.File]::ReadAllText((Join-Path $RepoRoot 'config\config.template.yaml'), [Text.Encoding]::UTF8)
    $got = & {
        $script:written = $null
        function Get-ConfigText { return $tpl }
        function Write-ConfigTextSafely([string]$t) { $script:written = $t }
        . ([scriptblock]::Create($fn.Extent.Text))
        Set-TunOff
        $script:written
    }
    Assert-True ($tpl -match '(?m)^tun:\r?\n  enable: true') 'factory config takes over by default'
    Assert-True ($got -match '(?m)^tun:\r?\n  enable: false') 'TUN is off until there are nodes'
    Assert-Equal ($got.Length - $tpl.Length) 1 'only that one word changes'

    $iss = [IO.File]::ReadAllText((Join-Path $RepoRoot 'setup\mihomo-kit.iss'), [Text.Encoding]::UTF8)
    foreach ($f in 'bin\mihomo.exe', 'bin\mihomo-service.exe', 'config\ruleset\*', 'config\dns\*') {
        Assert-True ($iss -match ('(?m)^Source: "\{#Source\}\\' + [regex]::Escape($f) + '".*onlyifdoesntexist')) "installer never replaces an existing $f"
    }
    Assert-True ($iss -notmatch 'config\\config\.yaml"') 'installer does not ship a config.yaml'
}

Write-Host ''
Write-Host ("== Summary: {0} passed, {1} failed" -f $script:Passed, $script:Failed) -ForegroundColor $(if ($script:Failed -eq 0) { 'Green' } else { 'Red' })
if ($script:Failed -gt 0) {
    Write-Host 'Failures:' -ForegroundColor Red
    foreach ($fail in $script:Failures) { Write-Host "  - $fail" -ForegroundColor Red }
    exit 1
}
exit 0
