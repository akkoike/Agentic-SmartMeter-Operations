<#
.SYNOPSIS
  Stage 3e (T-30, T-20; 04 D-33): notebook nb_run_agent that starts launches of the agent runner from Fabric.

.DESCRIPTION
  The notebook reads the runner key from Key Vault (agentrun-fabric-key, through managed private endpoint mpe-kv-ama17,
  as the user who runs it) and sends POST /api/runs through mpe-func-agentrun (both made by 3e-fabric-runner-path.ps1).
  It writes the requests and the runner's answers (never the key) to Files/runs/<correlationId>.json in lh_ama17. T-20
  calls it from pl_trigger_agent (Activator alerts) and pl_daily (daily processing; 3e-fabric-alerts.ps1). -Route:
  runs (one C3 launch), daily (one launch per agent of -Agents), window (AQ-03: the runner reads the meters).
  Route daily (T-99): before the launches the notebook synchronizes the metadata of the SQL analytics endpoint of
  lh_ama17 (Fabric REST refreshMetadata as the user who runs it; Contributor or higher on the workspace), waits at most
  5 min, and records the result (sqlEndpointSync), the latest Gold day Spark sees (lakehouseGoldDate) and the day A-01
  read (goldCheck). A failed synchronization is recorded and the launches still run.
  (none)   Apply, idempotent: create or update nb_run_agent (src/fabric/nb_run_agent/main.py, a parameters cell, and the
           constants RUNNER_HOST, VAULT_URI, KEY_NAME, WORKSPACE_ID, LAKEHOUSE_ID).
  -Plan    Show what Apply would change (NOCHANGE / UPDATE against the deployed notebook, T-37), or with -Run what the launch would send. No changes.
  -Run     Run nb_run_agent once with -Route, -Agent, -Trigger, -Target (JSON), -Rule, -Agents, -DataTime,
           -CorrelationId and print the answer.
           This starts a real launch: the agent runs (inference cost) and proposals may be registered for review.
  -Verify  Read-only: the notebook exists; with -CorrelationId, that launch answered HTTP 200 with status done.
  Fabric items are not Azure resources and carry no tags.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [switch]$Plan,
  [Parameter(ParameterSetName = 'Run')][switch]$Run,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [ValidateSet('A-01', 'A-02', 'A-03', 'A-04', 'A-05')][string]$Agent = 'A-02',
  [ValidateSet('daily', 'alert', 'manual')][string]$Trigger = 'manual',
  [string]$Target = '{}',
  [ValidateSet('runs', 'daily', 'window')][string]$Route = 'runs',
  [ValidatePattern('^$|^AQ-0[1-4]$')][string]$Rule = '',
  [ValidatePattern('^$|^A-0[1-5](,A-0[1-5])*$')][string]$Agents = '',
  [string]$DataTime = '',
  [ValidatePattern('^$|^[A-Za-z0-9._:-]{1,128}$')][string]$CorrelationId = '',
  [string]$WorkspaceName = 'ws-ama17-dev-inc',
  [string]$LakehouseName = 'lh_ama17',
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
& (Join-Path $PSScriptRoot '..\predeploy\3a-resource-groups.ps1') @context -Verify

$repo = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
$outputs = Get-Content -Raw -LiteralPath (Join-Path $repo ".azure\$Env\outputs.json") | ConvertFrom-Json
$funcName = [string]$outputs.rxFuncAgentrunName
$kvName = [string]$outputs.rxKeyVaultName
if (-not $funcName -or -not $kvName) { throw 'Outputs rxFuncAgentrunName / rxKeyVaultName are missing; deploy first.' }
$keyName = 'agentrun-fabric-key'
$notebookName = 'nb_run_agent'
$fabric = 'https://api.fabric.microsoft.com/v1'
$token = az account get-access-token --resource https://api.fabric.microsoft.com --query accessToken -o tsv --only-show-errors
if ($LASTEXITCODE -ne 0 -or -not $token) { throw 'Cannot get a Fabric token.' }

function Invoke-Fabric([string]$Method, [string]$Path, [object]$Body, [switch]$Raw) {
  $request = @{ Uri = "$fabric/$Path"; Method = $Method; Headers = @{ Authorization = 'Bearer ' + $token }; SkipHttpErrorCheck = $true; TimeoutSec = 120 }
  if ($null -ne $Body) { $request.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 30)); $request.ContentType = 'application/json' }
  $response = Invoke-WebRequest @request
  if ($Raw) { return $response }
  $status = [int]$response.StatusCode
  if ($status -eq 202) {
    $location = [string]$response.Headers['Location']
    for ($i = 0; $i -lt 120 -and $location; $i++) {
      Start-Sleep -Seconds 5
      $poll = Invoke-WebRequest -Uri $location -Headers @{ Authorization = 'Bearer ' + $token } -SkipHttpErrorCheck
      $state = ([string]$poll.Content | ConvertFrom-Json -ErrorAction SilentlyContinue)
      if ($state -and $state.PSObject.Properties['status'] -and $state.status -in 'Succeeded', 'Failed') {
        if ($state.status -eq 'Failed') { throw "Fabric $Method $Path failed: $($poll.Content)" }
        $result = Invoke-WebRequest -Uri "$location/result" -Headers @{ Authorization = 'Bearer ' + $token } -SkipHttpErrorCheck
        if ([int]$result.StatusCode -eq 200 -and $result.Content) { return ([string]$result.Content | ConvertFrom-Json -DateKind String) }
        return $state
      }
    }
    throw "Fabric $Method $Path did not finish in time"
  }
  if ($status -ge 300) { throw "Fabric $Method $Path failed: HTTP $status $($response.Content)" }
  $text = [string]$response.Content
  if ($text) { return $text | ConvertFrom-Json -DateKind String }
}

$workspace = @((Invoke-Fabric 'Get' 'workspaces' $null).value | Where-Object displayName -eq $WorkspaceName) | Select-Object -First 1
if (-not $workspace) { throw "Workspace $WorkspaceName not found." }
$ws = $workspace.id
$lakehouse = @((Invoke-Fabric 'Get' "workspaces/$ws/lakehouses" $null).value | Where-Object displayName -eq $LakehouseName) | Select-Object -First 1
if (-not $lakehouse) { throw "Lakehouse $LakehouseName not found." }
$notebook = @((Invoke-Fabric 'Get' "workspaces/$ws/notebooks" $null).value | Where-Object displayName -eq $notebookName) | Select-Object -First 1

function Get-RunRecord([string]$Id) {
  $storageToken = az account get-access-token --resource https://storage.azure.com --query accessToken -o tsv --only-show-errors
  $uri = "https://onelake.dfs.fabric.microsoft.com/$ws/$($lakehouse.id)/Files/runs/$Id.json"
  $response = Invoke-WebRequest -Uri $uri -Headers @{ Authorization = 'Bearer ' + $storageToken; 'x-ms-version' = '2023-11-03' } -SkipHttpErrorCheck
  if ([int]$response.StatusCode -ne 200) { return $null }
  $content = $response.Content
  if ($content -is [byte[]]) { $content = [Text.Encoding]::UTF8.GetString($content) }
  return $content | ConvertFrom-Json -DateKind String
}

if ($Run) {
  if (-not $CorrelationId) { $CorrelationId = "t30-$($Agent.ToLower())-$(Get-Date -Format 'yyyyMMddHHmmss')" }
  $null = $Target | ConvertFrom-Json  # fail early on invalid JSON
  $parameters = @(
    @{ name = 'agent'; value = $Agent; type = 'Text' }, @{ name = 'trigger'; value = $Trigger; type = 'Text' },
    @{ name = 'target'; value = $Target; type = 'Text' }, @{ name = 'correlation_id'; value = $CorrelationId; type = 'Text' },
    @{ name = 'data_time'; value = $DataTime; type = 'Text' }, @{ name = 'route'; value = $Route; type = 'Text' },
    @{ name = 'rule'; value = $Rule; type = 'Text' }, @{ name = 'agents'; value = $Agents; type = 'Text' })
  $summary = ($parameters | ForEach-Object { "$($_.name)=$($_.value)" }) -join ' '
  if ($Plan) { Write-Host "RUN      $notebookName $summary (POST /api/runs; the agent runs and may register proposals)"; return }
  if (-not $notebook) { throw "Notebook $notebookName not found; run without -Run first." }
  $response = Invoke-Fabric 'Post' "workspaces/$ws/notebooks/$($notebook.id)/jobs/execute/instances?beta=false" @{ parameters = $parameters } -Raw
  if ([int]$response.StatusCode -ne 202) { throw "Cannot start $notebookName`: HTTP $([int]$response.StatusCode) $($response.Content)" }
  $location = [string]$response.Headers['Location']
  $started = Get-Date
  Write-Host "Running $notebookName $summary ..."
  do {
    Start-Sleep -Seconds 15
    # Take the token again: the one from the start can expire during the run, and a 401 would read as InProgress.
    $token = az account get-access-token --resource https://api.fabric.microsoft.com --query accessToken -o tsv --only-show-errors
    $state = ([string](Invoke-WebRequest -Uri $location -Headers @{ Authorization = 'Bearer ' + $token } -SkipHttpErrorCheck).Content | ConvertFrom-Json -ErrorAction SilentlyContinue)
    # A poll can answer without a status (transient error body, 2026-11-06): keep waiting instead of failing.
    if (-not $state -or -not $state.PSObject.Properties['status']) { $state = [pscustomobject]@{ status = 'InProgress'; failureReason = $null } }
  } while ($state.status -in 'NotStarted', 'InProgress' -and ((Get-Date) - $started).TotalMinutes -lt 30)
  $minutes = [math]::Round(((Get-Date) - $started).TotalMinutes, 1)
  $record = Get-RunRecord $CorrelationId
  if ($record) { Write-Host "RESULT   HTTP $($record.status) in $($record.seconds) s: $($record.response | ConvertTo-Json -Compress -Depth 8)" }
  if ($state.status -ne 'Completed') { throw "$notebookName ended $($state.status) after $minutes min: $($state.failureReason | ConvertTo-Json -Compress -Depth 5)" }
  Write-Host "$notebookName completed in $minutes min (correlationId $CorrelationId)"
  return
}

if ($Verify) {
  $failed = $false
  function Check([bool]$Ok, [string]$Message) { if ($Ok) { Write-Host "OK  $Message" } else { Write-Host "NG  $Message"; $script:failed = $true } }
  Check ([bool]$notebook) "notebook $notebookName exists"
  if ($CorrelationId) {
    $record = Get-RunRecord $CorrelationId
    $status = if ($record) { [int]$record.status } else { 0 }
    $done = $record -and $record.response.PSObject.Properties['status'] -and $record.response.status -eq 'done'
    Check ($status -eq 200 -and $done) "launch $CorrelationId answered HTTP $status$(if ($record -and $record.response.PSObject.Properties['counts']) { " counts $($record.response.counts | ConvertTo-Json -Compress)" })"
  }
  if ($failed) { throw 'nb_run_agent verification failed. See NG results above.' }
  Write-Host 'OK  all checks passed'
  return
}

$setup = @"
# Constants (generated by infra/scripts/postdeploy/3e-fabric-run-agent.ps1; do not edit here). Names and IDs only.
RUNNER_HOST = "$funcName.azurewebsites.net"
VAULT_URI = "https://$kvName.vault.azure.net/"
KEY_NAME = "$keyName"
WORKSPACE_ID = "$ws"
LAKEHOUSE_ID = "$($lakehouse.id)"
"@
$parametersCell = @'
agent = "A-02"
trigger = "manual"
target = "{}"
correlation_id = ""
data_time = ""
route = "runs"
rule = ""
agents = ""
'@
$main = Get-Content -Raw -LiteralPath (Join-Path $repo 'src\fabric\nb_run_agent\main.py')
$meta = @{ kernel_info = @{ name = 'synapse_pyspark' }; dependencies = @{ lakehouse = @{
      default_lakehouse = $lakehouse.id; default_lakehouse_name = $LakehouseName; default_lakehouse_workspace_id = $ws } } } |
  ConvertTo-Json -Depth 5
$cellMeta = "# META {`n# META   `"language`": `"python`",`n# META   `"language_group`": `"synapse_pyspark`"`n# META }"
$lines = @('# Fabric notebook source', '', '# METADATA ********************', '')
$lines += ($meta -split "`r?`n" | ForEach-Object { "# META $_" })
$lines += @('', '# PARAMETERS CELL ********************', '', $parametersCell.TrimEnd(), '', '# METADATA ********************', '', $cellMeta)
foreach ($cell in $setup, $main) {
  $lines += @('', '# CELL ********************', '', $cell.TrimEnd(), '', '# METADATA ********************', '', $cellMeta)
}
$payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((($lines -join "`n") + "`n")))
$definition = @{ format = 'fabricGitSource'; parts = @(@{ path = 'notebook-content.py'; payload = $payload; payloadType = 'InlineBase64' }) }
# T-37: compare with the deployed notebook (whitespace ignored) so that -Plan shows real differences only.
$same = $false
if ($notebook) {
  $deployed = Invoke-Fabric 'Post' "workspaces/$ws/notebooks/$($notebook.id)/getDefinition?format=fabricGitSource" $null
  $part = @($deployed.definition.parts | Where-Object path -eq 'notebook-content.py')[0]
  if ($part) {
    $text = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($part.payload))
    # The metadata cell is a hashtable rendered as JSON (key order varies), so compare from the parameters cell on.
    $cells = { param($s) $i = $s.IndexOf('# PARAMETERS CELL'); if ($i -lt 0) { $s } else { $s.Substring($i) } }
    $same = $text.Contains([string]$lakehouse.id) -and ((& $cells $text) -replace '\s', '') -eq ((& $cells (($lines -join "`n") + "`n")) -replace '\s', '')
  }
}
if ($Plan) {
  Write-Host "$(if (-not $notebook) { 'CREATE  ' } elseif ($same) { 'NOCHANGE' } else { 'UPDATE  ' }) notebook $notebookName (src/fabric/nb_run_agent/main.py; key $kvName/$keyName; POST https://$funcName.azurewebsites.net/api/runs; route daily: refreshMetadata of the SQL analytics endpoint of $LakehouseName first)"
  return
}
if ($same) {
  Write-Host "Unchanged notebook $notebookName"
} elseif ($notebook) {
  Write-Host "Updating notebook $notebookName ..."
  Invoke-Fabric 'Post' "workspaces/$ws/notebooks/$($notebook.id)/updateDefinition" @{ definition = $definition } | Out-Null
} else {
  Write-Host "Creating notebook $notebookName ..."
  Invoke-Fabric 'Post' "workspaces/$ws/notebooks" @{ displayName = $notebookName; description = 'AMA-17 start one launch of the agent runner (D-33, T-30)'; definition = $definition } | Out-Null
}
Write-Host 'Done. Next: -Run -Plan, then -Run.'
