# Dot-sourced only from common.ps1. No initialization, discovery or dynamic plug-in loading.
# 保留原目录布局。next/previous 只在受保护的备份目录内创建，不把私有文件写到系统临时目录。
function Get-SnapshotHistoryPath([string]$Label) {
    [IO.Directory]::CreateDirectory($HistoryDir) | Out-Null
    return (Join-Path $HistoryDir ($Label + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N')))
}

function Complete-PreviousSnapshot([string]$Path, [string]$Previous) {
    if (-not [IO.Directory]::Exists($Previous)) { return }
    if ($Path -ieq $LastGoodDir) {
        $history = Get-SnapshotHistoryPath 'last-good-before-'
        [IO.Directory]::Move($Previous, $history)
        Write-Info "旧的已知可用版本移到：$history"
    } else {
        [IO.Directory]::Delete($Previous, $true)
    }
}

# One lock per backup parent (not one persistent lock file per history entry). Readers
# and writers both recover the two same-volume renames before they inspect a snapshot.
function Invoke-WithSnapshot([string]$Path, [scriptblock]$Operation) {
    $base = [IO.Path]::GetFullPath($Path)
    $parent = [IO.Path]::GetDirectoryName($base)
    [IO.Directory]::CreateDirectory($parent) | Out-Null
    $lock = [IO.File]::Open((Join-Path $parent '.mihomo-snapshot.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    $next = $base + '.mihomo-next'
    $previous = $base + '.mihomo-previous'
    try {
        if ([IO.Directory]::Exists($previous)) {
            if (-not [IO.Directory]::Exists($base)) { [IO.Directory]::Move($previous, $base) }
            elseif (Test-SnapshotConfig $base) { Complete-PreviousSnapshot $base $previous }
            elseif (Test-SnapshotConfig $previous) {
                # Preserve a corrupt publication for diagnosis; never prune the only valid generation.
                $rejected = $base + '.mihomo-rejected-' + [guid]::NewGuid().ToString('N')
                [IO.Directory]::Move($base, $rejected)
                [IO.Directory]::Move($previous, $base)
            } else { throw '上一版与发布的快照均无有效配置；保留现场，不自动删除' }
        }
        if ([IO.Directory]::Exists($next)) { [IO.Directory]::Delete($next, $true) }
        & $Operation $base $next $previous
    } finally { $lock.Dispose() }
}

function Test-SnapshotConfig([string]$Path) {
    $config = [IO.FileInfo]::new((Join-Path $Path 'config.yaml'))
    return ($config.Exists -and $config.Length -gt 0)
}

function Test-SnapshotAvailable([string]$Path) {
    return (Invoke-WithSnapshot $Path { param($base); Test-SnapshotConfig $base })
}

# Compare the exact managed byte set, including absent providers; never log file contents.
function Assert-SnapshotMatches([string]$Candidate, [string]$Expected) {
    if (-not (Test-SnapshotConfig $Expected)) { throw '缺少最近应用的快照；不能证明新配置已加载' }
    foreach ($rel in @('config.yaml','private\infra-direct.yaml','private\nodes.yaml','private\subscription.txt')) {
        $a=Join-Path $Candidate $rel; $b=Join-Path $Expected $rel
        if ([IO.File]::Exists($a) -ne [IO.File]::Exists($b) -or
            ([IO.File]::Exists($a) -and (Get-FileHash -LiteralPath $a).Hash -cne (Get-FileHash -LiteralPath $b).Hash)) {
            throw '磁盘配置和已验证版本不一致；未替换快照。请先运行 apply-config.cmd'
        }
    }
}

function Save-Snapshot([string]$Dest, [switch]$MarkGood, [string]$Expected) {
    Invoke-WithSnapshot $Dest {
        param($base, $next, $previous)
        try {
            # Read mode once; the new snapshot never inherits a previous provider or stale marker.
            foreach ($rel in (Get-ManagedFiles -StrictRead)) {
                $from = Join-Path $ConfDir $rel
                if (-not (Test-Path -LiteralPath $from)) {
                    if ($rel -eq 'private\subscription.txt') { throw '所选订阅文件在读取期间消失；快照未发布' }
                    continue
                }
                $to = Join-Path $next $rel
                [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($to)) | Out-Null
                [IO.File]::Copy($from, $to)
            }
            if (-not (Test-SnapshotConfig $next)) { throw '缺少非空 config.yaml；原有快照未变更' }
            if ($Expected) { Assert-SnapshotMatches $next $Expected }
            if ($MarkGood) {
                [IO.File]::WriteAllText((Join-Path $next 'marked-at.txt'), (Get-Date).ToString('s'), [Text.Encoding]::UTF8)
            }
            if ([IO.Directory]::Exists($base)) { [IO.Directory]::Move($base, $previous) }
            try { [IO.Directory]::Move($next, $base) } catch {
                if ([IO.Directory]::Exists($previous)) { [IO.Directory]::Move($previous, $base) }
                throw
            }
            Complete-PreviousSnapshot $base $previous
        } finally {
            if ([IO.Directory]::Exists($next)) { [IO.Directory]::Delete($next, $true) }
        }
    }
}

function Set-SnapshotRestoreEntry($Entry) {
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Entry.To)) | Out-Null
    if (-not $Entry.HasSource) { [IO.File]::Move($Entry.To, $Entry.Old) }
    elseif ($Entry.Exists) { [IO.File]::Replace($Entry.New, $Entry.To, $Entry.Old) }
    else { [IO.File]::Move($Entry.New, $Entry.To) }
}

function Restore-Snapshot([string]$Src) {
    Invoke-WithSnapshot $Src {
        param($base)
        if (-not (Test-SnapshotConfig $base)) { throw '快照缺少非空 config.yaml；未恢复' }
        # Stage and undo files stay in the protected backup tree, on the same volume as config.
        # Replace preserves the target DACL and never exposes a truncated file to a reader.
        $work = Join-Path ([IO.Path]::GetDirectoryName($base)) ('.mihomo-restore-' + [guid]::NewGuid().ToString('N'))
        [IO.Directory]::CreateDirectory($work) | Out-Null
        $plan = New-Object 'System.Collections.Generic.List[object]'
        $cleanup = $true
        try {
            foreach ($rel in @('private\infra-direct.yaml','private\nodes.yaml','private\subscription.txt','config.yaml')) {
                $from = [IO.Path]::Combine($base,$rel)
                $to = [IO.Path]::Combine($ConfDir,$rel)
                $hasSource = [IO.File]::Exists($from)
                if ([IO.Directory]::Exists($from) -or [IO.Directory]::Exists($to)) { throw "快照文件路径为目录：$rel" }
                $exists = [IO.File]::Exists($to)
                # A legacy file-mode snapshot removes the subscription marker, but does not delete unrelated files.
                if (-not $hasSource -and (-not $exists -or $rel -ne 'private\subscription.txt')) { continue }
                $entry = [pscustomobject]@{ To=$to; HasSource=$hasSource; Exists=$exists; Done=$false
                    New=[IO.Path]::Combine($work,("new-" + $plan.Count)); Old=[IO.Path]::Combine($work,("old-" + $plan.Count)) }
                if ($hasSource) { [IO.File]::Copy($from, $entry.New) }
                $plan.Add($entry)
            }
            foreach ($entry in $plan) {
                Set-SnapshotRestoreEntry $entry
                $entry.Done = $true
            }
        } catch {
            $failure = $_
            try {
                for ($i=$plan.Count-1; $i -ge 0; $i--) {
                    $entry = $plan[$i]
                    if (-not $entry.Done) { continue }
                    if (-not $entry.Exists) { [IO.File]::Delete($entry.To) }
                    elseif (-not $entry.HasSource) { [IO.File]::Move($entry.Old, $entry.To) }
                    else { [IO.File]::Replace($entry.Old, $entry.To, [System.Management.Automation.Language.NullString]::Value) }
                }
            } catch {
                $cleanup=$false
                throw "恢复和撤销均失败；原文件保留在 $work，请停止服务并人工检查。"
            }
            throw $failure
        } finally {
            if ($cleanup -and [IO.Directory]::Exists($work)) { [IO.Directory]::Delete($work, $true) }
        }
    }
}

# All service operations remain in the existing helpers. This common policy keeps
# start-only conflict checking, restart's stop/start order and former return codes.
function Invoke-KitStart([switch]$Restart) {
    if (-not (Get-MihomoService)) { throw '服务未注册，请先运行 install-service.cmd' }
    if ($Restart) {
        Write-Title '重启'
        Stop-MihomoService
    } else {
        if (Test-VergeRunning) { throw 'Clash Verge 正在运行，两者端口相同不能同时开。请先退出 Clash Verge' }
        Write-Title '启动'
    }
    Start-MihomoService
    $version = Wait-Api 30
    if (-not $version) {
        Write-Fail '内核 30 秒内没有就绪，最近日志：'
        Show-RecentLog 30
        return 1
    }
    if ($Restart) { Write-Ok "内核已就绪：$version" } else { Write-Ok "内核已就绪：$version（开机自启已恢复）" }
    if (Test-Egress) { Write-Ok '默认出口连通' } else { Write-Warn2 '默认出口暂时不通，可在面板里换一个节点' }
    return 0
}

function Invoke-ApplyTransition([string]$PriorStatus, [bool]$CanRestore, [scriptblock]$Stop, [scriptblock]$Start, [scriptblock]$Ready, [scriptblock]$Restore, [scriptblock]$Validate) {
    if ($PriorStatus -notin @('Running','Stopped')) { throw "服务状态不稳定：$PriorStatus；未切换" }
    if (-not $CanRestore) { throw '缺少最近成功快照；未停止服务或切换配置' }
    try {
        & $Stop
        & $Start
        $version = & $Ready
        if (-not $version) { throw '新配置就绪超时' }
        return $version
    } catch {
        $original = $_.Exception.Message
        try {
            & $Stop
            & $Restore
            if (-not (& $Validate)) { throw '恢复的配置未通过独立校验' }
            if ($PriorStatus -eq 'Running') {
                & $Start
                if (-not (& $Ready)) { throw '恢复后服务未就绪' }
            }
        } catch {
            throw "切换失败：$original；回退失败：$($_.Exception.Message)"
        }
        throw "切换失败：$original；已恢复最近成功快照和原服务状态 $PriorStatus"
    }
}
