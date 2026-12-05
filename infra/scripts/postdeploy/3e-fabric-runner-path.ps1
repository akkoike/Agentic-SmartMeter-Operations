<#
.SYNOPSIS
  Stage 3e (T-55, design doc D-Q04, 04 D-33): check the path from Fabric to the agent runner, whose public network
  access is disabled. Candidate 2: a notebook in ws-ama17-dev-inc through a managed private endpoint to the Functions app.

.DESCRIPTION
  Learn "Overview of managed private endpoints for Fabric": managed private endpoints serve notebooks (Spark and Python),
  Spark job definitions and Eventstream, not pipeline activities; Azure Functions (Microsoft.Web/sites) is a supported
  target. Fabric is in Central India and the runner in South India (04 D-56), so the call crosses regions inside India.
  (none)   Apply, idempotent: create managed private endpoints mpe-func-agentrun (Functions app, subresource "sites") and
           mpe-kv-ama17 (Key Vault, subresource "vault"; 04 D-33: the notebook reads the runner key) and approve the
           pending private endpoint connections; create or update notebook nb_probe_runner.
  -Plan    Show what Apply would change. No changes.
  -Run     Run nb_probe_runner: it resolves the runner's host name and sends POST /api/runs WITHOUT a function key
           (expected 401 through the private endpoint; 403 means the public path), then reads secret agentrun-fabric-key
           with notebookutils.credentials.getSecret (as the user who runs it) and calls the read-only tool
           GET /api/tools/get_policy with it (expected 200). Writes Files/probe/runner-path.json in lh_ama17 (addresses,
           statuses, seconds; never the key). Prints the result and the job time.
  -Verify  Read-only: both managed private endpoints succeeded and are approved, and the last probe result is a private
           address, 401 without the key and 200 with it. Exit code 1 on failure.
  Fabric items are not Azure resources and carry no tags. The probe starts no run and calls no agent.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Plan')][switch]$Plan,
  [Parameter(ParameterSetName = 'Run')][switch]$Run,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [string]$WorkspaceName = 'ws-ama17-dev-inc',
  [string]$LakehouseName = 'lh_ama17',
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
& (Join-Path $PSScriptRoot '..\predeploy\3a-resource-groups.ps1') @context -Verify

$outputs = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot "..\..\..\.azure\$Env\outputs.json") | ConvertFrom-Json
$funcName = [string]$outputs.rxFuncAgentrunName
if (-not $funcName) { throw 'Output rxFuncAgentrunName is missing; deploy first.' }
$rxGroup = $env:AMA17_RG ?? 'AMA-17-Dev-rg'
$funcId = "/subscriptions/$SubscriptionId/resourceGroups/$rxGroup/providers/Microsoft.Web/sites/$funcName"
$kvName = [string]$outputs.rxKeyVaultName
$kvId = "/subscriptions/$SubscriptionId/resourceGroups/$rxGroup/providers/Microsoft.KeyVault/vaults/$kvName"
$keyName = 'agentrun-fabric-key'
$endpoints = @(
  @{ Name = 'mpe-func-agentrun'; Target = $funcId; Subresource = 'sites'; Label = $funcName; Message = 'AMA-17 Fabric to the agent runner (T-55)' },
  @{ Name = 'mpe-kv-ama17'; Target = $kvId; Subresource = 'vault'; Label = $kvName; Message = 'AMA-17 Fabric notebook reads the runner key (D-33, T-30)' }
)
$notebookName = 'nb_probe_runner'
$resultPath = 'Files/probe/runner-path.json'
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
function Get-Mpe([string]$Name) {
  @((Invoke-Fabric 'Get' "workspaces/$ws/managedPrivateEndpoints" $null).value | Where-Object name -eq $Name) | Select-Object -First 1
}
$notebook = @((Invoke-Fabric 'Get' "workspaces/$ws/notebooks" $null).value | Where-Object displayName -eq $notebookName) | Select-Object -First 1

function Get-ProbeResult {
  $storageToken = az account get-access-token --resource https://storage.azure.com --query accessToken -o tsv --only-show-errors
  $uri = "https://onelake.dfs.fabric.microsoft.com/$ws/$($lakehouse.id)/$resultPath"
  $response = Invoke-WebRequest -Uri $uri -Headers @{ Authorization = 'Bearer ' + $storageToken; 'x-ms-version' = '2023-11-03' } -SkipHttpErrorCheck
  if ([int]$response.StatusCode -ne 200) { return $null }
  $content = $response.Content
  if ($content -is [byte[]]) { $content = [Text.Encoding]::UTF8.GetString($content) }
  return $content | ConvertFrom-Json
}

function Test-Private([string[]]$Addresses) {
  @($Addresses | Where-Object { $_ -match '^(10\.|172\.(1[6-9]|2\d|3[01])\.|192\.168\.)' }).Count -gt 0
}

if ($Plan) {
  foreach ($e in $endpoints) {
    $mpe = Get-Mpe $e.Name
    if ($mpe) { Write-Host "NOCHANGE managed private endpoint $($e.Name) ($($mpe.provisioningState), $($mpe.connectionState.status))" }
    else { Write-Host "CREATE   managed private endpoint $($e.Name) -> $($e.Label) (subresource $($e.Subresource)), then approve the connection on $($e.Label)" }
  }
  Write-Host "$(if ($notebook) { 'UPDATE  ' } else { 'CREATE  ' }) notebook $notebookName (POST /api/runs without a key; GET /api/tools/get_policy with $keyName; result to $resultPath)"
  Write-Host 'THEN     -Run, then -Verify'
  return
}

if ($Verify) {
  $failed = $false
  function Check([bool]$Ok, [string]$Message) { if ($Ok) { Write-Host "OK  $Message" } else { Write-Host "NG  $Message"; $script:failed = $true } }
  foreach ($e in $endpoints) {
    $mpe = Get-Mpe $e.Name
    Check ($mpe -and $mpe.provisioningState -eq 'Succeeded') "managed private endpoint $($e.Name) succeeded$(if ($mpe) { " ($($mpe.provisioningState))" })"
    Check ($mpe -and $mpe.connectionState.status -eq 'Approved') "managed private endpoint $($e.Name) approved$(if ($mpe) { " ($($mpe.connectionState.status))" })"
  }
  $result = Get-ProbeResult
  Check ($null -ne $result) "probe result $resultPath exists$(if ($result) { " ($($result.at))" })"
  if ($result) {
    $addresses = @($result.PSObject.Properties['addresses'] | ForEach-Object Value)
    $status = if ($result.PSObject.Properties['status']) { [int]$result.status } else { 0 }
    Check (Test-Private $addresses) "the notebook resolves $funcName to a private address ($($addresses -join ', '))"
    Check ($status -eq 401) "POST /api/runs without a key reached the runner: HTTP $status in $($result.seconds) s"
    $keyed = if ($result.PSObject.Properties['keyedStatus']) { [int]$result.keyedStatus } else { 0 }
    $why = if ($result.PSObject.Properties['keyError']) { " ($($result.keyError))" } else { '' }
    Check ($keyed -eq 200) "the notebook read $keyName through mpe-kv-ama17 and GET /api/tools/get_policy answered HTTP $keyed$why"
  }
  if ($failed) { throw 'Runner path verification failed. See NG results above.' }
  Write-Host 'OK  all checks passed'
  return
}

if ($Run) {
  if (-not $notebook) { throw "Notebook $notebookName not found; run without -Run first." }
  $response = Invoke-Fabric 'Post' "workspaces/$ws/items/$($notebook.id)/jobs/instances?jobType=RunNotebook" $null -Raw
  if ([int]$response.StatusCode -ne 202) { throw "Cannot start $notebookName`: HTTP $([int]$response.StatusCode) $($response.Content)" }
  $location = [string]$response.Headers['Location']
  $started = Get-Date
  Write-Host "Running $notebookName ..."
  do {
    Start-Sleep -Seconds 15
    $state = ([string](Invoke-WebRequest -Uri $location -Headers @{ Authorization = 'Bearer ' + $token } -SkipHttpErrorCheck).Content | ConvertFrom-Json)
  } while ($state.status -in 'NotStarted', 'InProgress' -and ((Get-Date) - $started).TotalMinutes -lt 30)
  $minutes = [math]::Round(((Get-Date) - $started).TotalMinutes, 1)
  if ($state.status -ne 'Completed') { throw "$notebookName ended $($state.status) after $minutes min: $($state.failureReason | ConvertTo-Json -Compress -Depth 5)" }
  Write-Host "$notebookName completed in $minutes min (job start to end, including the session start)"
  Write-Host "RESULT $((Get-ProbeResult) | ConvertTo-Json -Compress)"
  return
}

foreach ($e in $endpoints) {
  $mpe = Get-Mpe $e.Name
  if (-not $mpe) {
    Write-Host "Creating managed private endpoint $($e.Name) ..."
    Invoke-Fabric 'Post' "workspaces/$ws/managedPrivateEndpoints" @{
      name = $e.Name; targetPrivateLinkResourceId = $e.Target; targetSubresourceType = $e.Subresource; requestMessage = $e.Message
    } | Out-Null
  }
  $pending = @()
  for ($i = 0; $i -lt 40; $i++) {
    $pending = @(az network private-endpoint-connection list --id $e.Target --subscription $SubscriptionId --only-show-errors -o json |
      ConvertFrom-Json | Where-Object { ($_.id -split '/')[-1] -like "*$($e.Name)*" -and $_.properties.privateLinkServiceConnectionState.status -eq 'Pending' })
    if ($pending.Count) { break }
    $mpe = Get-Mpe $e.Name
    if ($mpe -and $mpe.connectionState.status -eq 'Approved') { break }
    Start-Sleep -Seconds 15
  }
  foreach ($connection in $pending) {
    Write-Host "Approving private endpoint connection $(($connection.id -split '/')[-1]) on $($e.Label) ..."
    az network private-endpoint-connection approve --id $connection.id --description "Approved for AMA-17 Fabric workspace ($($e.Name))" `
      --subscription $SubscriptionId --only-show-errors --output none
    if ($LASTEXITCODE -ne 0) { throw 'Approving the private endpoint connection failed.' }
  }
}

$probe = @"
# Generated by infra/scripts/postdeploy/3e-fabric-runner-path.ps1 (T-55, T-30). Starts no run; never writes the key.
import json, os, socket, time, urllib.error, urllib.request
from datetime import datetime, timezone

HOST = "$funcName.azurewebsites.net"
result = {"host": HOST, "at": datetime.now(timezone.utc).isoformat()}
try:
    result["addresses"] = sorted({a[4][0] for a in socket.getaddrinfo(HOST, 443)})
except OSError as error:
    result["dnsError"] = repr(error)
started = time.monotonic()
request = urllib.request.Request(f"https://{HOST}/api/runs", data=b"{}", method="POST", headers={"Content-Type": "application/json"})
try:
    with urllib.request.urlopen(request, timeout=60) as response:
        result["status"] = response.status
except urllib.error.HTTPError as error:
    result["status"] = error.code
    result["body"] = error.read()[:300].decode("utf-8", "replace")
except OSError as error:
    result["error"] = repr(error)
result["seconds"] = round(time.monotonic() - started, 3)
try:
    key = notebookutils.credentials.getSecret("https://$kvName.vault.azure.net/", "$keyName")
    started = time.monotonic()
    keyed = urllib.request.Request(f"https://{HOST}/api/tools/get_policy?topic=all", headers={"x-functions-key": key})
    try:
        with urllib.request.urlopen(keyed, timeout=60) as response:
            result["keyedStatus"] = response.status
    except urllib.error.HTTPError as error:
        result["keyedStatus"] = error.code
    result["keyedSeconds"] = round(time.monotonic() - started, 3)
except Exception as error:  # noqa: BLE001 - record why the key could not be read (no secret value in the message)
    result["keyError"] = type(error).__name__ + ": " + str(error)[:200]
os.makedirs("/lakehouse/default/Files/probe", exist_ok=True)
with open("/lakehouse/default/$resultPath", "w") as f:
    json.dump(result, f)
print(json.dumps(result))
"@
$meta = @{ kernel_info = @{ name = 'synapse_pyspark' }; dependencies = @{ lakehouse = @{
      default_lakehouse = $lakehouse.id; default_lakehouse_name = $LakehouseName; default_lakehouse_workspace_id = $ws } } } |
  ConvertTo-Json -Depth 5
$cellMeta = "# META {`n# META   `"language`": `"python`",`n# META   `"language_group`": `"synapse_pyspark`"`n# META }"
$lines = @('# Fabric notebook source', '', '# METADATA ********************', '')
$lines += ($meta -split "`r?`n" | ForEach-Object { "# META $_" })
$lines += @('', '# CELL ********************', '', $probe.TrimEnd(), '', '# METADATA ********************', '', $cellMeta)
$payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((($lines -join "`n") + "`n")))
$definition = @{ format = 'fabricGitSource'; parts = @(@{ path = 'notebook-content.py'; payload = $payload; payloadType = 'InlineBase64' }) }
if ($notebook) {
  Write-Host "Updating notebook $notebookName ..."
  Invoke-Fabric 'Post' "workspaces/$ws/notebooks/$($notebook.id)/updateDefinition" @{ definition = $definition } | Out-Null
} else {
  Write-Host "Creating notebook $notebookName ..."
  Invoke-Fabric 'Post' "workspaces/$ws/notebooks" @{ displayName = $notebookName; description = 'AMA-17 path check Fabric to the agent runner (T-55)'; definition = $definition } | Out-Null
}
Write-Host 'Done. Next: -Run, then -Verify.'
