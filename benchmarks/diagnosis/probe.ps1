# Separate synthetic diagnostic pass; these timings are NEVER mixed with the uninstrumented latency sample.
param([string]$RootDir,[string]$Fixture,[string]$OutDir,[string]$Arm,[int]$Rep)
$ErrorActionPreference='Stop'
[Threading.Thread]::CurrentThread.CurrentCulture=[Globalization.CultureInfo]::InvariantCulture
. (Join-Path $RootDir 'scripts/common.ps1')
$ConfDir=Join-Path $Fixture 'live'; $PrivDir=Join-Path $ConfDir 'private'; $ConfigFile=Join-Path $ConfDir 'config.yaml'
$SubscriptionFile=Join-Path $PrivDir 'subscription.txt'; $BackupDir=Join-Path $Fixture 'backup'
$LastGoodDir=Join-Path $BackupDir 'last-good'
$rows=[Collections.Generic.List[object]]::new()
$ticks=[double][Diagnostics.Stopwatch]::Frequency/1000
# CLR's own per-process totals are sampled outside the timed call; monotonic counts, not inferred from wall time.
$jit=$null
try {
    $mem=[Diagnostics.PerformanceCounterCategory]::new('.NET CLR Memory')
    foreach($name in $mem.GetInstanceNames()) {
        if ($name -notlike 'powershell*') { continue }
        $p=[Diagnostics.PerformanceCounter]::new('.NET CLR Memory','Process ID',$name)
        try { if($p.RawValue -eq $PID) { $jit=[Diagnostics.PerformanceCounter]::new('.NET CLR Jit','# of Methods Jitted',$name); $unused=$jit.RawValue; break } } finally { $p.Dispose() }
    }
} catch { $jit=$null }
$body=(Get-Command Invoke-Api).ScriptBlock.ToString()
$body=$body.Replace('$req = [System.Net.HttpWebRequest]::Create($uri)', '$script:s1=[Diagnostics.Stopwatch]::GetTimestamp(); $req = [System.Net.HttpWebRequest]::Create($uri)')
$body=$body.Replace('$resp = $req.GetResponse()', '$script:s2=[Diagnostics.Stopwatch]::GetTimestamp(); $resp = $req.GetResponse(); $script:s3=[Diagnostics.Stopwatch]::GetTimestamp()')
$body=$body.Replace('return $text | ConvertFrom-Json', '$script:s4=[Diagnostics.Stopwatch]::GetTimestamp(); return $text | ConvertFrom-Json')
Set-Item Function:Invoke-Api ([scriptblock]::Create($body))
for($i=-12;$i -lt 140;$i++) {
  $a=if($null -ne $jit){$jit.RawValue}else{-1}; $g0=[GC]::CollectionCount(0); $g2=[GC]::CollectionCount(2)
  $t=[Diagnostics.Stopwatch]::GetTimestamp()
  $r=Invoke-Api '/version'
  $e=[Diagnostics.Stopwatch]::GetTimestamp()
  if($r.version -cne 'bench'){throw 'fixture validation failed'}
  $j=if($null -ne $jit){$jit.RawValue-$a}else{-1}
  if($i -ge 0){$rows.Add([pscustomobject]@{
    seq=$i; total=($e-$t)/$ticks; settings=($s1-$t)/$ticks; setup=($s2-$s1)/$ticks
    firstbyte=($s3-$s2)/$ticks; body=($s4-$s3)/$ticks; json=($e-$s4)/$ticks
    gc0=[GC]::CollectionCount(0)-$g0; gc2=[GC]::CollectionCount(2)-$g2; jitted_methods_delta=$j})}
}
$rows|Export-Csv -NoTypeInformation -Path (Join-Path $OutDir ("api-{0}-{1}.csv" -f $Arm,$Rep))
if($null -ne $jit){$jit.Dispose()}
if($Arm -eq 'main'){exit}
# Isolate provider path resolution and transaction costs using the real restore function on a disposable fixture.
# Each change is applied to function bodies in THIS shell only; no product checkout or protection is modified.
$stateText=[IO.File]::ReadAllText((Join-Path $RootDir 'scripts/service-state.ps1'),[Text.Encoding]::UTF8)
$variants=if($Rep%2 -eq 0){@('control','nativepaths')}else{@('nativepaths','control')}
function FixtureDigest([string]$Path) {
    $h=[Security.Cryptography.SHA256]::Create()
    try {
        $f=[IO.File]::OpenRead($Path)
        try { return [BitConverter]::ToString($h.ComputeHash($f)) } finally { $f.Dispose() }
    } finally { $h.Dispose() }
}
$rows.Clear()
foreach($var in $variants) {
 $s=$stateText
 if($var -eq 'nativepaths'){
   $s=$s.Replace('Join-Path $base $rel','[IO.Path]::Combine($base,$rel)').Replace('Join-Path $ConfDir $rel','[IO.Path]::Combine($ConfDir,$rel)')
   $s=$s.Replace('Join-Path $work ("new-" + $plan.Count)','[IO.Path]::Combine($work,("new-" + $plan.Count))').Replace('Join-Path $work ("old-" + $plan.Count)','[IO.Path]::Combine($work,("old-" + $plan.Count))')
 }
 $s=$s.Replace('if ($hasSource) { [IO.File]::Copy($from, $entry.New) }','if ($hasSource) { $tb=[Diagnostics.Stopwatch]::GetTimestamp(); [IO.File]::Copy($from, $entry.New); $script:copy += [Diagnostics.Stopwatch]::GetTimestamp()-$tb }')
 $s=$s.Replace('Set-SnapshotRestoreEntry $entry','$tb=[Diagnostics.Stopwatch]::GetTimestamp(); Set-SnapshotRestoreEntry $entry; $script:commit += [Diagnostics.Stopwatch]::GetTimestamp()-$tb')
 $s=$s.Replace('[IO.Directory]::Delete($work, $true)','$tb=[Diagnostics.Stopwatch]::GetTimestamp(); [IO.Directory]::Delete($work, $true); $script:cleanup += [Diagnostics.Stopwatch]::GetTimestamp()-$tb')
 $s=$s.Replace('& $Operation $base $next $previous','$script:guard=[Diagnostics.Stopwatch]::GetTimestamp(); & $Operation $base $next $previous')
 # Preserve native function parameter declarations and nested scriptblock scope.
 . ([scriptblock]::Create($s))
 for($i=-4;$i -lt 45;$i++) {
   $copy=0L;$commit=0L;$cleanup=0L;$guard=0L
   foreach($p in @($ConfigFile,(Join-Path $PrivDir 'nodes.yaml'),(Join-Path $PrivDir 'infra-direct.yaml'))){
     $f=[IO.File]::OpenWrite($p);try {$f.WriteByte(33)}finally{$f.Dispose()}
   }
   $t=[Diagnostics.Stopwatch]::GetTimestamp(); Restore-Snapshot $LastGoodDir; $e=[Diagnostics.Stopwatch]::GetTimestamp()
   foreach($rel in @('config.yaml','private\nodes.yaml','private\infra-direct.yaml')){
      if((FixtureDigest (Join-Path $ConfDir $rel)) -ne (FixtureDigest (Join-Path $LastGoodDir $rel))){throw 'restore mismatch'}
   }
   if($i -ge 0){$rows.Add([pscustomobject]@{variant=$var;seq=$i;total=($e-$t)/$ticks;guard=($guard-$t)/$ticks;stage_copy=$copy/$ticks;commit=$commit/$ticks;cleanup=$cleanup/$ticks;other=($e-$guard-$copy-$commit-$cleanup)/$ticks})}
 }
}
$rows|Export-Csv -NoTypeInformation -Path (Join-Path $OutDir ("restore-{0}-{1}.csv" -f $Arm,$Rep))
