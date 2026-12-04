<#
.SYNOPSIS
  Stage 3d (T-30, T-37): register the agents A-01..A-05 in Foundry Agent Service.

.DESCRIPTION
  Idempotent wrapper of foundry_agents.py. Each agent is a Prompt agent (model, instructions from
  src/agentrun/agents/<id>.md, temperature, one OpenAPI tool limited to the agent's read-only operations and
  authenticated with the project connection ama17-tools, JSON schema of the output). A new version is created only when
  the definition changed (metadata.fingerprint).
  The Foundry account has no public access. Run inside the D-54 window: redeploy with AMA17_FOUNDRY_TEST_IPS set to this
  PC's public IP (corporate VPN disconnected), run this script, then close the window the same day.
  -Plan    Show CREATE / UPDATE / NOCHANGE per agent. No changes.
  -Verify  Read-only: the latest version of each agent matches the local definition and has the tool. Exit code 1 on failure.
  Agents are data-plane objects of the Foundry project and carry no tags.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Plan')][switch]$Plan,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [ValidateSet('A-01', 'A-02', 'A-03', 'A-04', 'A-05')][string[]]$Agents = @('A-01', 'A-02', 'A-03', 'A-04', 'A-05'),
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
& (Join-Path $PSScriptRoot '..\predeploy\3a-resource-groups.ps1') @context -Verify

# mssql-python and some native wheels fail on the non-ASCII repository path; prefer the junction when it exists.
$junction = Join-Path $env:USERPROFILE 'ama17-repo'
$repo = if (Test-Path -LiteralPath (Join-Path $junction '.venv')) { $junction } else { (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path }
$python = Join-Path $repo '.venv\Scripts\python.exe'
if (-not (Test-Path -LiteralPath $python)) { throw "Python virtual environment not found: $python" }

$mode = if ($Plan) { 'plan' } elseif ($Verify) { 'verify' } else { 'apply' }
& $python (Join-Path $repo 'infra\scripts\postdeploy\foundry_agents.py') $mode --agents @Agents --env $Env
if ($LASTEXITCODE -ne 0) { throw "foundry_agents.py $mode failed (exit $LASTEXITCODE)." }
