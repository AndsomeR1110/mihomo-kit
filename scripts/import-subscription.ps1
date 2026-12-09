# 一键导入订阅：把订阅链接写进套件并切换为在线订阅模式（不再需要 nodes.yaml）。
# 用法：
#   双击 import-subscription.cmd            → 弹出输入框，粘贴分享者/面板给的订阅链接
#   import-subscription.cmd -Url <链接>      → 直接导入（面板下载的「一键导入订阅.cmd」即此形态）
# 改写 config.yaml 前自动备份到 backup\；订阅节点没有 HK-/US- 前缀时自动取消分组过滤。
param([string]$Url = '', [switch]$FromPanel, [switch]$NoRestart, [switch]$NoPause)

# 定位校验：本脚本必须经由套件的 scripts\ 目录运行（面板下载的导入文件会转到这里）
$kitRoot = Split-Path -Parent $PSScriptRoot
if (-not (Test-Path (Join-Path $kitRoot 'panel.cmd'))) {
    Write-Host ''
    Write-Host '[!] 目录结构不对：这不是 mihomo 套件的 scripts 目录。' -ForegroundColor Red
    Write-Host '    正确做法：如果你拿到的是「一键导入订阅.cmd」文件，把它移到套件目录' -ForegroundColor Yellow
    Write-Host '    （能看到 panel.cmd、config 文件夹的那一层），再双击它。' -ForegroundColor Yellow
    exit 1
}

. "$PSScriptRoot\common.ps1"
if ($Root -ieq (Get-TrustedServiceRoot)) {
    if (-not (Test-IsAdmin)) { throw '请在管理员 PowerShell 中打开导入工具，在对话框输入订阅；不要把凭据写入命令行。' }
    Assert-SecureServiceTree
}
Start-RunLog 'import-subscription'

$exitCode = 1
try {
    Write-Title '导入订阅'

    if (-not $Url) {
        Add-Type -AssemblyName Microsoft.VisualBasic
        $Url = [Microsoft.VisualBasic.Interaction]::InputBox('粘贴分享者或面板给你的订阅链接（https:// 开头）：', '导入订阅', '')
        if ([string]::IsNullOrWhiteSpace($Url)) { Write-Info '已取消，套件未做任何改动'; $exitCode = 0; throw 'CANCEL-STOP' }
    }
    $cleanUrl = ConvertFrom-SubscriptionFileText $Url
    if (-not $cleanUrl) {
        throw '订阅链接格式无效（应为单行 http:// 或 https:// 开头、且不含换行或空格的地址）。请向分享者确认后重试'
    }
    $Url = $cleanUrl
    if ($FromPanel) { Write-Ok '已从面板导入文件接收订阅链接' }

    # 打码显示（面板 token / 查询参数 / Basic Auth 属凭据，日志不整段落盘）
    $masked = Protect-SecretUrl $Url -Strict
    Write-Info "订阅链接：$masked"

    if (-not (Test-Path $MihomoExe)) {
        throw '找不到 bin\mihomo.exe，无法校验配置。请先运行 install.cmd 或 prepare.cmd 完成初始化后再导入订阅'
    }

    # 1) 备份当前 config.yaml 与原订阅状态（改写或校验失败可原子回滚）
    $histDir = Join-Path $HistoryDir 'subscription-import'
    New-Item -ItemType Directory -Path $histDir -Force | Out-Null
    $bakName = 'config-{0}.yaml' -f (Get-Date -Format 'yyyyMMdd-HHmmss')
    $bakPath = Join-Path $histDir $bakName
    Copy-Item $ConfigFile $bakPath -Force
    Write-Ok "已备份当前配置 → backup\history\subscription-import\$bakName"

    $hadSubBefore = Test-Path $SubscriptionFile
    $prevSubBytes = if ($hadSubBefore) { [IO.File]::ReadAllBytes($SubscriptionFile) } else { $null }
    $mutated = $false

    try {
        # 2) 写 subscription.txt（进入订阅模式）
        New-Item -ItemType Directory -Path $PrivDir -Force | Out-Null
        [IO.File]::WriteAllText($SubscriptionFile, $Url, (New-Object Text.UTF8Encoding($false)))
        $mutated = $true
        Write-Ok '已写入 config\private\subscription.txt'

        # 3) 切换 config.yaml 的节点来源为在线订阅（直连试拉一次订阅并验证节点）
        $r = Enable-SubscriptionProvider -ForceCheckFilters
        if ($r -eq 'already') { Write-Ok 'config.yaml 已指向此订阅' }
        else { Write-Ok 'config.yaml 已切换为在线订阅' }

        # 4) 配置校验
        $t = Test-MihomoConfig
        if (-not $t.Ok) {
            $t.Lines | Select-Object -Last 8 | ForEach-Object { Write-Info (Protect-LogLine $_) }
            throw '配置校验未通过：链接可能拉不到节点或配置存在问题'
        }
        Write-Ok '配置校验通过'
    }
    catch {
        if ($mutated) {
            try {
                Copy-Item $bakPath $ConfigFile -Force
                if ($hadSubBefore -and $null -ne $prevSubBytes) {
                    [IO.File]::WriteAllBytes($SubscriptionFile, $prevSubBytes)
                } elseif (Test-Path $SubscriptionFile) {
                    Remove-Item $SubscriptionFile -Force -ErrorAction SilentlyContinue
                }
                Write-Warn2 '已自动回滚 config.yaml 与 subscription.txt 到导入前状态，原配置未受影响'
            } catch {
                Write-Warn2 ("自动回滚失败，请手动从 backup\history\subscription-import\$bakName 还原：{0}" -f (Protect-LogLine $_.Exception.Message))
            }
        }
        throw
    }

    # 5) 生效
    $svc = Get-MihomoService
    $restartFailed = $false
    if ($svc -and $svc.Status -eq 'Running') {
        if ($NoRestart) {
            Write-Warn2 '-NoRestart：本次不重启，稍后双击 restart.cmd 生效'
        }
        else {
            $ans = Read-Host '现在重启内核加载新订阅？[Y/n]'
            if ($ans -notmatch '^[nN]') {
                $restartScript = Join-Path $PSScriptRoot 'restart.ps1'
                if (Test-IsAdmin) {
                    $global:LASTEXITCODE = 0
                    & $restartScript -NoPause
                    $restartExit = $LASTEXITCODE
                } else {
                    Write-Info '正在请求管理员权限重启服务（弹窗请点「是」）…'
                    $restartArgStr = (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Format-WindowsArgument $restartScript), '-NoPause') -join ' ')
                    $restartExit = 1
                    try {
                        $proc = Start-Process -FilePath 'powershell.exe' -Verb RunAs -WindowStyle Hidden `
                            -ArgumentList $restartArgStr -Wait -PassThru
                        if ($proc) { $restartExit = $proc.ExitCode }
                    } catch {
                        Write-Warn2 '已取消管理员授权，服务暂未重启；稍后双击 restart.cmd 即可生效'
                        $restartExit = -1
                    }
                }
                if ($restartExit -eq 0) {
                    $ver = Wait-Api 25
                    if ($ver) {
                        Save-Snapshot $AppliedDir
                        Write-Ok "服务已重启（内核 $ver），订阅已加载并更新最近应用快照"
                    } else {
                        Write-Warn2 '重启完成但内核 API 暂未响应，几秒后请双击 status.cmd 确认'
                        $restartFailed = $true
                    }
                } elseif ($restartExit -gt 0) {
                    Write-Warn2 "服务重启返回异常（退出码 $restartExit），请双击 status.cmd 或 logs.cmd 排查"
                    $restartFailed = $true
                }
            }
            else {
                Write-Info '好的，稍后双击 restart.cmd（会弹管理员窗口）即可生效'
            }
        }
    }
    else {
        Write-Info '服务当前未运行：下次启动（start.cmd 或开机自启）时自动使用新订阅'
    }

    Write-Host ''
    if (-not $restartFailed) {
        Write-Ok '导入完成。打开面板（panel.cmd）就能看到新节点与延迟'
        $exitCode = 0
    } else {
        Write-Warn2 '订阅已写入并校验通过，但重启阶段出现异常；请运行 status.cmd / restart.cmd 确认'
    }
    Write-Info "想换回文件模式：从 backup\history\subscription-import\$bakName 还原 config.yaml（或运行 rollback.cmd），删除 config\private\subscription.txt，放回 nodes.yaml 后双击 apply-config.cmd"
}
catch {
    if ($_.Exception.Message -ne 'CANCEL-STOP') { Write-Fail (Protect-LogLine $_.Exception.Message) }
}
finally { Wait-Close -NoPause:$NoPause }
exit $exitCode
