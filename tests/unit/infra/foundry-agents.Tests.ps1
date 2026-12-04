[CmdletBinding()]
param()

# T-37: 3d-foundry-agents.ps1 registers the five agents of src/agentrun/config/agents.json (A-01..A-05) and keeps the
# -Plan / -Verify modes; foundry_agents.py accepts the same list.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repo = Join-Path $PSScriptRoot '..\..\..'
$script = Join-Path $repo 'infra\scripts\postdeploy\3d-foundry-agents.ps1'

$configured = @((Get-Content -Raw -LiteralPath (Join-Path $repo 'src\agentrun\config\agents.json') | ConvertFrom-Json).agents.PSObject.Properties.Name | Sort-Object)
if (($configured -join ',') -ne 'A-01,A-02,A-03,A-04,A-05') { throw "agents.json lists $($configured -join ',')" }

$ast = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $script), [ref]$null, [ref]$null)
$agents = $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'Agents' }
if (-not $agents) { throw '-Agents parameter not found.' }
$validate = $agents.Attributes | Where-Object { $_.TypeName.Name -eq 'ValidateSet' }
$allowed = @($validate.PositionalArguments | ForEach-Object { $_.Value } | Sort-Object)
if (($allowed -join ',') -ne ($configured -join ',')) { throw "ValidateSet $($allowed -join ',') differs from agents.json." }
$default = @($agents.DefaultValue.FindAll({ $args[0] -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true) | ForEach-Object Value | Sort-Object)
if (($default -join ',') -ne ($configured -join ',')) { throw "Default $($default -join ',') differs from agents.json." }
Write-Host 'PASS -Agents allows and defaults to A-01..A-05 (agents.json)'

$names = @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
foreach ($name in 'Plan', 'Verify', 'SubscriptionId', 'ExpectedTenantId', 'ExpectedAccount') {
  if ($name -notin $names) { throw "Parameter -$name missing." }
}
$text = Get-Content -Raw -LiteralPath $script
if ($text -notmatch "--agents @Agents") { throw 'The agents are not passed to foundry_agents.py.' }
if ($text -notmatch "3a-resource-groups\.ps1'\) @context -Verify") { throw 'The subscription and account guard is missing.' }
$python = Get-Content -Raw -LiteralPath (Join-Path $repo 'infra\scripts\postdeploy\foundry_agents.py')
if ($python -notmatch 'AGENTS = \["A-01", "A-02", "A-03", "A-04", "A-05"\]' -or $python -notmatch 'choices=AGENTS, default=AGENTS') {
  throw 'foundry_agents.py does not accept and default to A-01..A-05.'
}
Write-Host 'PASS -Plan/-Verify and the account guard are kept; foundry_agents.py accepts the same agents'
Write-Host 'PASS 2 tests'
