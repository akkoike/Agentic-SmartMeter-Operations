<#
.SYNOPSIS
  Operations (T-33): run the daily processing now (F-408): pl_daily = nb_silver -> nb_gold -> nb_run_agent (daily).

.DESCRIPTION
  Calls infra/scripts/postdeploy/3e-fabric-alerts.ps1 -RunDaily with the workspace, Lakehouse and KQL database of
  .azure/<env>/fabric.json (names are read from Fabric by ID, not written here).
  (none)   Run pl_daily with -Agents (default A-01: the L4 reconciliation; A-02, A-03, A-05 register proposals that wait
           for approval) and wait. The agents run (inference cost) only for deteriorated areas or candidates.
  -Plan    Show the run. No changes.
  -Verify  Read-only: the latest pl_daily run completed (with its start time and minutes). Exit code 1 otherwise.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Apply')][switch]$Plan,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [ValidatePattern('^A-0[1-5](,A-0[1-5])*$')][string]$Agents = 'A-01',
  [ValidatePattern('^$|^[A-Za-z0-9._:-]{1,100}$')][string]$CorrelationId = '',
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '..\lib\ops-common.ps1')

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
Assert-AmaContext @context
$fabricInfo = Read-AmaJson -Env $Env -File 'fabric.json'
$ws = Get-AmaValue $fabricInfo 'workspaceId'
$token = Get-FabricToken
$workspaceName = (Invoke-FabricApi -Token $token -Method Get -Path "workspaces/$ws").displayName
$databaseName = (Invoke-FabricApi -Token $token -Method Get -Path "workspaces/$ws/kqlDatabases/$(Get-AmaValue $fabricInfo 'eventhouseDatabase')").displayName
$names = @{ WorkspaceName = $workspaceName; LakehouseName = (Get-AmaValue $fabricInfo 'lakehouseDatabase'); DatabaseName = $databaseName; Env = $Env }

if ($Verify) {
  $pipeline = @((Invoke-FabricApi -Token $token -Method Get -Path "workspaces/$ws/dataPipelines").value | Where-Object displayName -eq 'pl_daily') | Select-Object -First 1
  Write-Check ([bool]$pipeline) "pipeline pl_daily exists in $workspaceName"
  if ($pipeline) {
    $last = @((Invoke-FabricApi -Token $token -Method Get -Path "workspaces/$ws/items/$($pipeline.id)/jobs/instances").value) |
      Sort-Object { [string]$_.startTimeUtc } -Descending | Select-Object -First 1
    $minutes = if ($last -and $last.PSObject.Properties['endTimeUtc'] -and $last.endTimeUtc) { [math]::Round(([datetime]$last.endTimeUtc - [datetime]$last.startTimeUtc).TotalMinutes, 1) } else { $null }
    Write-Check ($last -and $last.status -eq 'Completed') "latest pl_daily run $(if ($last) { "$($last.status), started $($last.startTimeUtc) UTC, $minutes min" } else { 'none' })"
  }
  if ($script:OpsFailed) { throw 'Daily processing verification failed. See NG results above.' }
  Write-Host 'OK  all checks passed'
  return
}

$daily = @{ Agents = $Agents }
if ($CorrelationId) { $daily.CorrelationId = $CorrelationId }
& (Join-Path $PSScriptRoot '..\postdeploy\3e-fabric-alerts.ps1') @context @names @daily -RunDaily -Plan:$Plan
