# Safe synthetic data only; no service, account privilege, real credentials, or network.
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/common.ps1')
function Check([bool]$ok, [string]$message) { if (-not $ok) { throw $message } }
$tmp = [IO.Directory]::CreateDirectory([IO.Path]::Combine([IO.Path]::GetTempPath(),[Guid]::NewGuid().ToString('N'))).FullName
try {
    $before = [IO.File]::ReadAllText((Join-Path $ConfDir 'config.template.yaml'))
    $marker = [Guid]::NewGuid().ToString('N')
    $copy = $before.Replace('__API_SECRET__',$marker)
    $r = Set-SubscriptionProviderInConfigText -ConfigText $copy -Url ("https://fixture.invalid/" + $marker) -NodeNames @()
    $dump = (Get-ShareableConfig ($r.Text + "`n# $marker")) -join "`n"
    Check ($dump -match '(?m)^mixed-port: \d+$' -and $dump -notmatch "fixture|$marker|secret:|https?://") 'export leaked a non-allowlisted field'
    Check ($before -ceq [IO.File]::ReadAllText((Join-Path $ConfDir 'config.template.yaml'))) 'export or render changed the tracked template'
    Check ((Get-ShareableConfig "mixed-port: 99999`nallow-lan: $marker" | Measure-Object).Count -eq 1) 'unsafe value accepted'
    Write-Output 'PASS M1: rendered synthetic config, allowlisted export, template unchanged'

    $sid = 'S-1-5-32-544'; $usr = 'S-1-5-32-545'
    function Ace($who,$rights) { [pscustomobject]@{AccessControlType='Allow'; PropagationFlags=[Security.AccessControl.PropagationFlags]'None'; IdentityReference=[pscustomobject]@{Value=$who}; FileSystemRights=[Security.AccessControl.FileSystemRights]$rights } }
    Check (Test-TrustedAccess $sid @((Ace $usr 'ReadAndExecute'))) 'read-only operator denied'
    Check (-not (Test-TrustedAccess $usr @())) 'untrusted owner accepted'
    Check (-not (Test-TrustedAccess $sid @((Ace $usr 'Write')))) 'write-enabled service tree accepted'
    Check (-not (Test-TrustedAccess $sid @((Ace $usr 'DeleteSubdirectoriesAndFiles')) -Ancestor)) 'replaceable parent accepted'
    # ReplaceFile's null backup argument must be a real .NET null, including in Windows PowerShell.
    $a = Join-Path $tmp 'candidate'; $b = Join-Path $tmp 'current'
    [IO.File]::WriteAllText($a,'reviewed'); [IO.File]::WriteAllText($b,'prior')
    [IO.File]::Replace($a,$b,[System.Management.Automation.Language.NullString]::Value)
    Check ([IO.File]::ReadAllText($b) -ceq 'reviewed' -and -not [IO.File]::Exists($a)) 'draft promotion failed'
    Write-Output 'PASS M2: owner, read, write and parent replacement permission fixtures'

    $part = Join-Path $tmp 'sample.bin'; $manifest = Join-Path $tmp 'trusted-assets.sha256'
    [IO.File]::WriteAllText($part,'first'); $hash = (Get-FileHash $part -Algorithm SHA256).Hash.ToLowerInvariant()
    [IO.File]::WriteAllText($manifest,("$hash  sample.bin"))
    Assert-TrustedAsset $part 'sample.bin' $manifest
    [IO.File]::WriteAllText($part,'other')
    $refused = $false; try { Assert-TrustedAsset $part 'sample.bin' $manifest } catch { $refused=$true }; Check $refused 'same-size digest mismatch accepted'
    $refused = $false; try { Assert-TrustedAsset $part 'unlisted' $manifest } catch { $refused=$true }; Check $refused 'unlisted artifact accepted'
    # Invoke the real downloader with an offline transport stand-in. Use a temporary protected
    # fixture pin: this optional internal hash argument is never exposed by the installer.
    $e = $null; $tokens = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $Root 'scripts/prepare.ps1'), [ref]$tokens, [ref]$e)
    $fun = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-File' }, $true)
    $localPins = $manifest
    & {
        . ([ScriptBlock]::Create($fun.Extent.Text))
        $checker = (Get-Command Assert-TrustedAsset).ScriptBlock
        function Assert-TrustedAsset($File, $Name) { & $checker $File $Name $localPins }
        function Invoke-Native($ignored, $argsList) {
            $out = $argsList[[array]::IndexOf($argsList, '-o')+1]
            [IO.File]::WriteAllText($out,'other')
            [pscustomobject]@{ExitCode=0}
        }
        $dest = Join-Path $tmp 'live-file'
        [IO.File]::WriteAllText($dest,'first')
        $failed = $false; try { $null = Get-File 'https://fixture.invalid/input' $dest 'sample.bin' } catch { $failed = $true }
        Check ($failed -and -not (Test-Path "$dest.part") -and [IO.File]::ReadAllText($dest) -ceq 'first') 'installer replaced the previous bytes'
    }
    Write-Output 'PASS M3: valid, same-size mismatch, and unlisted digest contracts'

    foreach ($case in @('ok','stop','start','timeout','read-throws','recover-start','recover-timeout','recover-validation','stopped','missing')) {
        $counter = @{ Start=0; Stop=0; Ready=0; Restore=0; Validate=0 }
        $stop = { $counter.Stop++; if ($case -eq 'stop' -and $counter.Stop -eq 1) { throw 'initial-stop' } }
        $start = { $counter.Start++; if (($case -in @('start','recover-start','stopped') -and $counter.Start -eq 1) -or ($case -eq 'recover-start' -and $counter.Start -eq 2)) { throw 'start-fault' } }
        $ready = { $counter.Ready++; if ($case -eq 'read-throws' -and $counter.Ready -eq 1) { throw 'read-fault' }; if ($case -eq 'recover-timeout' -or ($case -in @('timeout','recover-validation') -and $counter.Ready -eq 1)) { return $null }; 'ready' }
        $restore = { $counter.Restore++ }
        $validate = { $counter.Validate++; $case -ne 'recover-validation' }
        $status = if ($case -eq 'stopped') { 'Stopped' } else { 'Running' }
        $msg = ''; try { $v = Invoke-ApplyTransition $status ($case -ne 'missing') $stop $start $ready $restore $validate } catch { $msg = $_.Exception.Message }
        if ($case -eq 'missing') { Check ($counter.Stop -eq 0 -and $counter.Restore -eq 0 -and $msg) "$case preflight" }
        elseif ($case -eq 'ok') { Check ($v -eq 'ready' -and -not $msg -and $counter.Restore -eq 0) "$case success" }
        else {
            Check ($msg -and $counter.Restore -eq 1 -and $counter.Validate -eq 1) "$case one verified rollback"
            if ($case.StartsWith('recover-')) { Check ($msg -match '切换失败：.+；回退失败：.+') "$case distinct recovery error" }
            else { Check ($msg -match '已恢复' ) "$case original error plus restored status" }
            if ($case -eq 'stopped') { Check ($counter.Start -eq 1) 'originally stopped service restarted during rollback' }
        }
    }
    Write-Output 'PASS M4: all 10 isolated apply/rollback scenarios'
} finally {
    [IO.Directory]::Delete($tmp,$true)
}
