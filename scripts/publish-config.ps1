# Publish only the protected, administrator-reviewed draft, never an arbitrary input path.
param([switch]$NoPause)
. "$PSScriptRoot\common.ps1"
Invoke-SelfElevate -ScriptPath $PSCommandPath -BoundParams $PSBoundParameters
$draft = Join-Path $PrivDir 'pending.yaml'
if (-not (Test-Path -LiteralPath $draft -PathType Leaf) -or -not (Test-Path -LiteralPath $ConfigFile -PathType Leaf)) { throw '请先 prepare，并把已审阅的草稿存为 config/private/pending.yaml。' }
Assert-TrustedAsset $MihomoExe 'mihomo-windows-amd64.exe'
$r = Invoke-Native $MihomoExe @('-t','-d',$ConfDir,'-f',$draft)
if ($r.ExitCode -ne 0 -or ($r.Output -join "`n") -notmatch 'test is successful') { throw '草稿校验未通过，现有配置未动。' }
[IO.File]::Replace($draft, $ConfigFile, [System.Management.Automation.Language.NullString]::Value)
Write-Ok '已发布受限草稿；运行 apply-config 使配置生效。'
