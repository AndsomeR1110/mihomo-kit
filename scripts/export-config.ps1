# Default support export: stdout only, no secrets or provider fields.
. "$PSScriptRoot\common.ps1"
Get-ShareableConfig (Get-ConfigText)
