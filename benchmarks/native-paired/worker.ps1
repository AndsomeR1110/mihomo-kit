param([string]$CodeRoot,[string]$Fixture,[string]$BenchLabel)
$ErrorActionPreference='Stop'
[Threading.Thread]::CurrentThread.CurrentCulture=[Globalization.CultureInfo]::InvariantCulture
. (Join-Path $CodeRoot 'scripts/common.ps1')
$ConfDir=Join-Path $Fixture 'live'; $PrivDir=Join-Path $ConfDir 'private'
$ConfigFile=Join-Path $ConfDir 'config.yaml'; $SubscriptionFile=Join-Path $PrivDir 'subscription.txt'
$BackupDir=Join-Path $Fixture 'backup'; $AppliedDir=Join-Path $BackupDir 'applied'
$LastGoodDir=Join-Path $BackupDir 'last-good'; $HistoryDir=Join-Path $BackupDir 'history'
if ($BenchLabel -notmatch '^DotBench[0-9]+$') { throw 'Refusing non-fixture label' }
$ServiceName=$BenchLabel
$MihomoExe=Join-Path $Fixture 'no-core-installed.exe'
$readerBody=(Get-Command Get-ConfigText).ScriptBlock
function Probe {
    $hits=@{count=0}
    function Get-ConfigText {
        $v=& $readerBody @args
        $hits.count++
        return $v
    }
    $data=Invoke-Api '/version'
    if ($data.version -cne 'bench') { throw 'wrong version' }
    return $hits.count
}
[Console]::WriteLine('READY')
while ($null -ne ($cmd=[Console]::ReadLine())) {
    try {
        $result='OK'
        switch -Exact ($cmd) {
            'api' { $data=Invoke-Api '/version'; if ($data.version -cne 'bench') { throw 'wrong version' } }
            'probe' { $result='COUNT '+(Probe) }
            'restore' { Restore-Snapshot $LastGoodDir }
            'start' {
                Start-MihomoService
                $svc=Get-Service -Name $ServiceName
                try { $svc.WaitForStatus('Running',[TimeSpan]::FromSeconds(6)) } finally { $svc.Dispose() }
            }
            'stop' {
                Stop-MihomoService
                $svc=Get-Service -Name $ServiceName
                try { if ($svc.Status -ne 'Stopped') { throw 'fixture not stopped' } } finally { $svc.Dispose() }
            }
            'cpu' { $proc=[Diagnostics.Process]::GetCurrentProcess(); try { $result='CPU '+$proc.TotalProcessorTime.TotalSeconds } finally { $proc.Dispose() } }
            'quit' { [Console]::WriteLine('BYE'); exit 0 }
            default { throw 'bad command' }
        }
        [Console]::WriteLine($result)
    } catch { [Console]::WriteLine('ERR '+($_.Exception.GetType().Name)+': '+$_.Exception.Message.Replace("`n",' ')) }
}
