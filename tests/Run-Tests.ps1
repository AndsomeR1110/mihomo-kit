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
        foreach ($sample in @('config/private/subscription.txt', 'config/private/nodes.yaml', 'doctor-report-20261204-000000.txt', 'config/config.yaml')) {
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

Invoke-Test 'Set-SubscriptionProviderInConfigText updates ONLY nodes provider, preserves LF/rule-providers, handles case-sensitive filters and multi-line use:' {
    $origCfg = [IO.File]::ReadAllText((Join-Path $RepoRoot 'config\config.template.yaml'), [Text.Encoding]::UTF8)

    # First import: file -> http
    $url1 = 'https://panel.example.com/u/firsttoken12345'
    $r1 = Set-SubscriptionProviderInConfigText -ConfigText $origCfg -Url $url1 -NodeNames @('HK-Reality', 'US-Reality')
    Assert-Equal $r1.Status 'updated'
    Assert-Equal (([regex]::Matches($r1.Text, "`r`n")).Count) 0 'Must preserve LF line endings without introducing CRLF'
    Assert-True ($r1.Text.Contains('    url: "https://panel.example.com/u/firsttoken12345"')) 'nodes.url must be written'
    Assert-Equal (([regex]::Matches($r1.Text, 'https://raw\.githubusercontent\.com/MetaCubeX/meta-rules-dat/')).Count) 6 'All 6 rule-providers URLs must remain intact'
    Assert-True ($r1.Text.Contains('    filter: "^HK-"')) 'HK filter kept'
    Assert-True ($r1.Text.Contains('    filter: "^US-"')) 'US filter kept'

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

    # Lowercase hk-/us- names DO NOT match case-sensitive Go regex ^HK-/^US- -> filters must be removed!
    $rLower = Set-SubscriptionProviderInConfigText -ConfigText $r2.Text -Url $url2 -NodeNames @('hk-1', 'us-1')
    Assert-Equal $rLower.Status 'updated'
    Assert-True (-not $rLower.Text.Contains('    filter: "^HK-"')) 'Lowercase hk- must not keep case-sensitive ^HK- filter'
    Assert-True (-not $rLower.Text.Contains('    filter: "^US-"')) 'Lowercase us- must not keep case-sensitive ^US- filter'

    # US-only subscription: drops HK filter (prevents empty 香港组 -> REJECT) while keeping US filter
    $rUsOnly = Set-SubscriptionProviderInConfigText -ConfigText $r2.Text -Url $url2 -NodeNames @('US-1', 'US-2')
    Assert-Equal $rUsOnly.Status 'updated'
    Assert-True (-not $rUsOnly.Text.Contains('    filter: "^HK-"')) 'HK filter must be removed for US-only subscription'
    Assert-True ($rUsOnly.Text.Contains('    filter: "^US-"')) 'US filter must stay for US-only subscription'
    Assert-True (-not $rUsOnly.Text.Contains("`n`n`n")) 'Removing filter must not leave stray blank lines'

    # Non-prefixed subscription: removes both filters cleanly
    $rGeneric = Set-SubscriptionProviderInConfigText -ConfigText $r2.Text -Url $url2 -NodeNames @('JP-1', 'SG-2')
    Assert-Equal $rGeneric.Status 'updated'
    Assert-True (-not $rGeneric.Text.Contains('    filter: "^HK-"')) 'HK filter removed'
    Assert-True (-not $rGeneric.Text.Contains('    filter: "^US-"')) 'US filter removed'
    Assert-True (-not $rGeneric.Text.Contains("`n`n`n")) 'Must not leave stray blank lines'

    # Re-importing HK-/US- subscription restores both filters!
    $rRestored = Set-SubscriptionProviderInConfigText -ConfigText $rGeneric.Text -Url $url2 -NodeNames @('HK-1', 'US-1')
    Assert-Equal $rRestored.Status 'updated'
    Assert-True ($rRestored.Text.Contains('    filter: "^HK-"')) 'HK filter must be restored'
    Assert-True ($rRestored.Text.Contains('    filter: "^US-"')) 'US filter must be restored'
    Assert-Equal $rRestored.FilterRestoredGroups.Count 2

    # Multi-line use: YAML sequence must NOT be split when restoring filter:
    $multiUseCfg = $rGeneric.Text -replace '    use: \[nodes\]', "    use:`n      - nodes"
    $rMulti = Set-SubscriptionProviderInConfigText -ConfigText $multiUseCfg -Url $url2 -NodeNames @('HK-1', 'US-1')
    Assert-True ($rMulti.Text.Contains("    use:`n      - nodes`n    filter: `"^HK-`"")) 'HK filter must be inserted AFTER multi-line use: items'
    Assert-True ($rMulti.Text.Contains("    use:`n      - nodes`n    filter: `"^US-`"")) 'US filter must be inserted AFTER multi-line use: items'

    # Multi-line URL rejected
    Assert-Throws { [void](Set-SubscriptionProviderInConfigText -ConfigText $origCfg -Url "https://a.com/1`nhttps://b.com/2") }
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
        }
    } finally {
        Remove-Item $tmpExe -Force -ErrorAction SilentlyContinue
        Remove-Item $tmpCfgDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host ("== Summary: {0} passed, {1} failed" -f $script:Passed, $script:Failed) -ForegroundColor $(if ($script:Failed -eq 0) { 'Green' } else { 'Red' })
if ($script:Failed -gt 0) {
    Write-Host 'Failures:' -ForegroundColor Red
    foreach ($fail in $script:Failures) { Write-Host "  - $fail" -ForegroundColor Red }
    exit 1
}
exit 0
