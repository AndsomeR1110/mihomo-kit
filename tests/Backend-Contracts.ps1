# Offline integration contracts; only an isolated directory, fake values, and service spies.
param([switch]$Benchmark)
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/common.ps1')
function Check([bool]$ok,[string]$message) { if (-not $ok) { throw $message } }
function MustFail([scriptblock]$action,[string]$message) {
    $failed=$false; try { & $action | Out-Null } catch { $failed=$true }
    Check $failed $message
}
function ReadBytesText($p) { [IO.File]::ReadAllText($p) }
function Put($p,$text) { [IO.File]::WriteAllText($p,$text) }
$tmp=Join-Path ([IO.Path]::GetTempPath()) ('kit-backend-'+[guid]::NewGuid().ToString('N'))
try {
    $ConfDir=Join-Path $tmp 'config'; $PrivDir=Join-Path $ConfDir 'private'; $ConfigFile=Join-Path $ConfDir 'config.yaml'
    $SubscriptionFile=Join-Path $PrivDir 'subscription.txt'; $BackupDir=Join-Path $tmp 'backup'
    $AppliedDir=Join-Path $BackupDir 'applied'; $LastGoodDir=Join-Path $BackupDir 'last-good'; $HistoryDir=Join-Path $BackupDir 'history'
    [IO.Directory]::CreateDirectory($PrivDir) | Out-Null
    $nodes=Join-Path $PrivDir 'nodes.yaml'; $infra=Join-Path $PrivDir 'infra-direct.yaml'
    $nl=[string][char]13+[char]10
    & {
        $mem=@{ Reads=0 }
        function Get-ConfigText {
            $mem.Reads++
            return ('external-controller: 127.0.0.1:' + (8000+$mem.Reads) + $nl + 'secret: ' + $mem.Reads + $nl)
        }
        $a=Get-ApiRequestSettings; $b=Get-ApiRequestSettings
        Check ($mem.Reads -eq 2 -and $a.Base -ceq 'http://127.0.0.1:8001' -and $a.Secret -ceq '1' -and $b.Base -ceq 'http://127.0.0.1:8002' -and $b.Secret -ceq '2') 'settings were cached, mixed, or repeatedly read'
        Check ((Get-ConfigValueFromText ('secret: '+$nl+'next: value'+$nl) 'secret' 'fallback') -ceq 'fallback') 'blank YAML scalar took the following key'
        Check ((Get-ConfigValueFromText ("secret: 'a # b'"+$nl) 'secret' '') -ceq 'a # b') 'quoted CRLF scalar changed'
    }
    foreach ($data in @(
        ('external-controller: 127.0.0.1:8101'+$nl+'secret: "a # b"'+$nl+('#'*8192)),
        ('external-controller: 127.0.0.1:8102'+$nl+'#'+('p'*8192)+$nl+'secret: late'+$nl),
        ('external-controller: 127.0.0.1:8103'+$nl+'secret: '+('z'*3000)+$nl+'secret: ignored'+$nl),
        ('secret: '+$nl+'secret: ignored'+$nl+'#'+('p'*8192)+$nl),
        (('#'*2047)+$nl+'external-controller: 127.0.0.1:8104'+$nl+'secret: end')
    )) {
        Put $ConfigFile $data
        $pair=Get-ApiRequestSettings
        Check ($pair.Base -ceq (Get-ApiBase) -and $pair.Secret -ceq (Get-ApiSecret)) 'prefix/late/missing/long/duplicate scalar mismatch'
    }
    Write-Output 'PASS 1: same-generation endpoint + auth, rotation, CRLF and blank scalars'

    & {
        $trace=New-Object 'System.Collections.Generic.List[string]'
        $state=@{Service=$true;Conflict=$false;Ready=$true;Advisory=$true}
        function Get-MihomoService { $trace.Add('service'); return $state.Service }
        function Test-VergeRunning { $trace.Add('conflict'); return $state.Conflict }
        function Start-MihomoService { $trace.Add('start') }
        function Stop-MihomoService { $trace.Add('stop') }
        function Wait-Api($seconds) { $trace.Add("wait:$seconds"); return $state.Ready }
        function Test-Egress { $trace.Add('advisory'); return $state.Advisory }
        function Show-RecentLog($count) { $trace.Add("log:$count") }
        function Write-Title($text) {}; function Write-Ok($text) {}; function Write-Fail($text) {}; function Write-Warn2($text) {}
        Check ((Invoke-KitStart) -eq 0 -and ($trace -join ',') -ceq 'service,conflict,start,wait:30,advisory') 'start sequence'
        $trace.Clear(); $state.Conflict=$true; $state.Advisory=$false
        Check ((Invoke-KitStart -Restart) -eq 0 -and ($trace -join ',') -ceq 'service,stop,start,wait:30,advisory') 'restart or advisory exit code'
        $trace.Clear(); MustFail { Invoke-KitStart } 'conflicting local service accepted'
        Check (($trace -join ',') -ceq 'service,conflict') 'started despite conflict'
        $trace.Clear(); $state.Conflict=$false; $state.Ready=$false
        Check ((Invoke-KitStart) -eq 1 -and ($trace -join ',') -ceq 'service,conflict,start,wait:30,log:30') 'timeout behavior'
        $trace.Clear(); $state.Service=$false; MustFail { Invoke-KitStart -Restart } 'missing service accepted'
        Check (($trace -join ',') -ceq 'service') 'mutated absent service'
    }
    Write-Output 'PASS 2: five start/restart outcomes without a Windows service'

    Put $ConfigFile 'baseline'; Put $nodes 'n0'; Put $infra 'i0'
    & {
        $mem=@{Reads=0}
        function Test-SubscriptionMode { $mem.Reads++; return $false }
        Save-Snapshot $AppliedDir
        Check ($mem.Reads -eq 1) 'snapshot mode read more than once'
    }
    Save-Snapshot $LastGoodDir -Expected $AppliedDir -MarkGood
    $marked=Join-Path $LastGoodDir 'marked-at.txt'; $live=Join-Path $LastGoodDir 'config.yaml'
    Check ((Test-Path $marked) -and (ReadBytesText $live) -ceq 'baseline') 'legacy snapshot layout missing'
    Put $ConfigFile 'edited-not-applied'
    MustFail { Save-Snapshot $LastGoodDir -Expected $AppliedDir -MarkGood } 'unapplied disk changes accepted'
    Check ((ReadBytesText $live) -ceq 'baseline' -and -not [IO.Directory]::Exists($HistoryDir)) 'mismatched generation claimed or archived'
    Put $ConfigFile 'baseline'; Put $nodes 'changed'
    MustFail { Save-Snapshot $LastGoodDir -Expected $AppliedDir -MarkGood } 'provider-only change accepted'
    Put $nodes 'n0'; Put $ConfigFile 'replacement'; Save-Snapshot $AppliedDir
    Save-Snapshot $LastGoodDir -Expected $AppliedDir -MarkGood
    $archives=@(Get-ChildItem -LiteralPath $HistoryDir -Directory)
    Check ($archives.Count -eq 1 -and (ReadBytesText (Join-Path $archives[0].FullName 'config.yaml')) -ceq 'baseline' -and (ReadBytesText $live) -ceq 'replacement') 'previous marked version not archived'
    Write-Output 'PASS 3: one mode read; exact config/provider evidence required; marked history retained'

    Put $ConfigFile ''
    MustFail { Save-Snapshot $AppliedDir } 'saved an empty replacement'
    Check ((ReadBytesText (Join-Path $AppliedDir 'config.yaml')) -ceq 'replacement') 'failed save damaged previous bytes'
    [IO.Directory]::Move($AppliedDir, ($AppliedDir+'.mihomo-previous'))
    [IO.Directory]::CreateDirectory(($AppliedDir+'.mihomo-next')) | Out-Null
    Put (Join-Path ($AppliedDir+'.mihomo-next') 'config.yaml') 'not-published'
    Check ((Test-SnapshotAvailable $AppliedDir) -and (ReadBytesText (Join-Path $AppliedDir 'config.yaml')) -ceq 'replacement' -and -not (Test-Path ($AppliedDir+'.mihomo-next'))) 'interrupted rename was not recovered before read'
    [IO.Directory]::Move($AppliedDir, ($AppliedDir+'.mihomo-previous'))
    [IO.Directory]::CreateDirectory($AppliedDir) | Out-Null
    Check ((Test-SnapshotAvailable $AppliedDir) -and (ReadBytesText (Join-Path $AppliedDir 'config.yaml')) -ceq 'replacement' -and @(Get-ChildItem $BackupDir -Directory -Filter 'applied.mihomo-rejected-*').Count -eq 1) 'invalid publication destroyed last valid snapshot'
    $lease=[IO.File]::Open((Join-Path $BackupDir '.mihomo-snapshot.lock'),'Open','ReadWrite','None')
    try { MustFail { Save-Snapshot $AppliedDir } 'overlapping writer accepted' } finally { $lease.Dispose() }
    Check ((ReadBytesText (Join-Path $AppliedDir 'config.yaml')) -ceq 'replacement') 'writer damaged leased snapshot'
    Write-Output 'PASS 4: empty write, interrupted swap, concurrent writer cannot replace known backup'

    Put $ConfigFile 'live0'; Put $infra 'live-infra'; [IO.File]::Delete($nodes)
    Put $SubscriptionFile 'https://fixture.invalid/marker'
    # Fail deterministically on the last commit, after replace, create and remove ran.
    & {
        $original=(Get-Command Set-SnapshotRestoreEntry).ScriptBlock
        function Set-SnapshotRestoreEntry($Entry) {
            if ($Entry.To -eq $ConfigFile) { throw 'injected final commit failure' }
            & $original $Entry
        }
        MustFail { Restore-Snapshot $AppliedDir } 'injected restore failure ignored'
    }
    Check ((ReadBytesText $ConfigFile) -ceq 'live0' -and (ReadBytesText $infra) -ceq 'live-infra' -and -not (Test-Path $nodes) -and (Test-Path $SubscriptionFile)) 'multi-file rollback lost original files'
    Check (@(Get-ChildItem -LiteralPath $BackupDir -Directory -Force -Filter '.mihomo-restore-*').Count -eq 0) 'completed undo leaked scratch'
    Restore-Snapshot $AppliedDir
    Check ((ReadBytesText $ConfigFile) -ceq 'replacement' -and (ReadBytesText $infra) -ceq 'i0' -and (ReadBytesText $nodes) -ceq 'n0' -and -not (Test-Path $SubscriptionFile)) 'successful restore did not reproduce legacy file mode'
    Write-Output 'PASS 5: reverse rollback of replace/create/remove and successful legacy restore'

    $utf=[Text.Encoding]::UTF8
    foreach ($vector in @(
        @{ Bytes=[byte[]]@() }, @{ Bytes=$utf.GetBytes(('字'*3000)+'🙂') },
        @{ Bytes=[byte[]]($utf.GetPreamble()+$utf.GetBytes('带前缀')) },
        @{ Bytes=[byte[]]@(0xff,0xfe,0x7b,0x00) }, @{ Bytes=[byte[]]@(0x61,0x80,0x62) }
    )) {
        $ms=[IO.MemoryStream]::new($vector.Bytes)
        try {
            Check ((Read-ApiUtf8Body $ms) -ceq (ConvertFrom-Utf8Bytes $vector.Bytes)) 'UTF-8 response decoding changed'
            Check $ms.CanRead 'decoder closed the caller-owned stream'
        } finally { $ms.Dispose() }
    }
    Write-Output 'PASS 6: streaming response decoder matches legacy UTF-8/BOM/invalid-byte behavior'

    if ($Benchmark) {
        $body='external-controller: 127.0.0.1:9097'+[char]10+'secret: '+[guid]::NewGuid().ToString('N')+[char]10+('# synthetic padding only'+[char]10)*4800
        Put $ConfigFile $body
        $n=40; $before=@(); $after=@()
        function Trial([bool]$new) {
            $watch=[Diagnostics.Stopwatch]::StartNew()
            for ($j=0;$j -lt $n;$j++) {
                if ($new) { $null=Get-ApiRequestSettings } else { $null=Get-ApiBase; $null=Get-ApiSecret }
            }
            $watch.Stop(); return $watch.Elapsed.TotalMilliseconds
        }
        $null=Trial $false; $null=Trial $true
        for ($i=0;$i -lt 7;$i++) {
            if ($i % 2) { $after+=Trial $true; $before+=Trial $false }
            else { $before+=Trial $false; $after+=Trial $true }
        }
        Write-Output ('BENCH powershell={0}; bytes={1}; rounds=7; calls/round={2}; old_reads/call=2; new_reads/call=1; old_median_ms={3:N1}; new_median_ms={4:N1}' -f $PSVersionTable.PSVersion,([IO.FileInfo]::new($ConfigFile)).Length,$n,($before|Sort-Object)[3],($after|Sort-Object)[3])
    }
} finally { if ([IO.Directory]::Exists($tmp)) { [IO.Directory]::Delete($tmp,$true) } }
