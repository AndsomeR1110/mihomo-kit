# 更新套件：交给本机助手做（kit update）。上网不会断；新版验过签名才装，装坏了自动退回旧版。
# 你的配置、节点、订阅、内核、面板、日志、备份都不动；config\dns\ 里只补缺的方案文件。
# 不想手动跑的话什么都不用做：助手会自己查新版，在托盘和首页提示，更不更新由你选。
param([switch]$CheckOnly, [switch]$NoPause)
. "$PSScriptRoot\common.ps1"

$exitCode = 1
try {
    Write-Title ('更新套件（现在是 ' + (Get-KitVersion) + '）')
    if (-not (Test-Path -LiteralPath $HelperCli)) {
        Write-Info '还没有本机助手，先装上…'
        & "$PSScriptRoot\install-helper.ps1" -NoPause
        if (-not (Test-Path -LiteralPath $HelperCli)) { throw '助手没装上，没法更新。原因见上面' }
    }
    if ($CheckOnly) { & $HelperCli 'update' '--check' } else { & $HelperCli 'update' }
    $exitCode = $LASTEXITCODE
}
catch { Write-Fail $_.Exception.Message }
finally { Wait-Close -NoPause:$NoPause }
exit $exitCode
