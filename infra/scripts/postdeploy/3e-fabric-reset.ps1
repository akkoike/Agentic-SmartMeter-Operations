<#
.SYNOPSIS
  Stage 3e (T-33): the path and the notebook of the demo reset nb_reset (requirements ① and ②).

.DESCRIPTION
  nb_reset ends the open proposals through the proposal API (POST /api/demo/reset; pending_review, approved, published
  -> expired, received -> failed, WORM first; never towards approval) and rebuilds the live data from the first
  interval that is not the normal data. The proposal store and both Functions apps are private, so the notebook calls
  the proposal API through the managed private endpoint mpe-func-propapi, as the operator who runs it, with the key
  propapi-fabric-key read through mpe-kv-ama17 (infra/main.bicep: enableDemoReset, deployAppKeys; same pattern as
  D-33 for the runner).
  (none)   Apply, idempotent: create managed private endpoint mpe-func-propapi (subresource "sites") and approve the
           pending private endpoint connection on the proposal API; create or update nb_reset (the ama17_data wheel,
           src/fabric/ama17_backfill and ama17_reset embedded, the IDs as constants, a parameters cell).
  -Plan    Show what Apply would change. No changes.
  -Run     Run nb_reset with -Until (the data time the mock resumes from) and wait. -DryRun: the notebook lists the
           proposals and counts the rows it would delete, and changes nothing.
  -Verify  Read-only: mpe-func-propapi succeeded and approved, mpe-kv-ama17 approved, nb_reset exists, and the latest
           report Files/reset/report-*.json (with -RequireApplied: of a run that changed data) ended "ok".
  Names come from .azure/<env>/outputs.json and fabric.json. Fabric items are not Azure resources and carry no tags.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [switch]$Plan,
  [Parameter(ParameterSetName = 'Run')][switch]$Run,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [Parameter(ParameterSetName = 'Run')][ValidatePattern('^\d{4}-\d{2}-\d{2}T\d{2}:(00|15|30|45):00Z$')][string]$Until = '',
  [Parameter(ParameterSetName = 'Run')][switch]$DryRun,
  [Parameter(ParameterSetName = 'Run')][ValidateRange(0.25, 90)][double]$ScanDays = 7,
  [Parameter(ParameterSetName = 'Run')][ValidatePattern('^$|^\d{4}-\d{2}-\d{2}T\d{2}:(00|15|30|45):00Z$')][string]$ResetFrom = '',
  [Parameter(ParameterSetName = 'Run')][ValidateLength(1, 500)][string]$Reason = 'demo initialization (T-33 nb_reset)',
  [Parameter(ParameterSetName = 'Run')][ValidateRange(5, 180)][int]$BronzeWaitMinutes = 60,
  [Parameter(ParameterSetName = 'Verify')][switch]$RequireApplied,
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '..\lib\ops-common.ps1')

Assert-AmaContext -SubscriptionId $SubscriptionId -ExpectedTenantId $ExpectedTenantId -ExpectedAccount $ExpectedAccount
$repo = $script:AmaRepo
$outputs = Read-AmaJson -Env $Env -File 'outputs.json'
$fabricInfo = Read-AmaJson -Env $Env -File 'fabric.json'
$funcName = Get-AmaValue $outputs 'rxFuncPropapiName'
$kvName = Get-AmaValue $outputs 'rxKeyVaultName'
$rxGroup = Get-ResourceGroupOf (Get-AmaValue $outputs 'rxAppInsightsId')
$funcId = "/subscriptions/$SubscriptionId/resourceGroups/$rxGroup/providers/Microsoft.Web/sites/$funcName"
$ws = Get-AmaValue $fabricInfo 'workspaceId'
$lakehouseName = Get-AmaValue $fabricInfo 'lakehouseDatabase'
$keyName = 'propapi-fabric-key'
$mpeName = 'mpe-func-propapi'
$notebookName = 'nb_reset'
$token = Get-FabricToken
function Invoke-Fabric([string]$Method, [string]$Path, [object]$Body, [switch]$Raw) { Invoke-FabricApi -Token $token -Method $Method -Path $Path -Body $Body -Raw:$Raw }

$lakehouse = @((Invoke-Fabric 'Get' "workspaces/$ws/lakehouses" $null).value | Where-Object displayName -eq $lakehouseName) | Select-Object -First 1
if (-not $lakehouse) { throw "Lakehouse $lakehouseName not found in workspace $ws." }
$database = @((Invoke-Fabric 'Get' "workspaces/$ws/kqlDatabases" $null).value | Where-Object id -eq (Get-AmaValue $fabricInfo 'eventhouseDatabase')) | Select-Object -First 1
if (-not $database) { throw 'The KQL database of fabric.json was not found in the workspace.' }
function Get-Mpe([string]$Name) { @((Invoke-Fabric 'Get' "workspaces/$ws/managedPrivateEndpoints" $null).value | Where-Object name -eq $Name) | Select-Object -First 1 }
$notebook = @((Invoke-Fabric 'Get' "workspaces/$ws/notebooks" $null).value | Where-Object displayName -eq $notebookName) | Select-Object -First 1

function Get-LatestReport {
  $storageToken = az account get-access-token --resource https://storage.azure.com --query accessToken -o tsv --only-show-errors
  $headers = @{ Authorization = 'Bearer ' + $storageToken; 'x-ms-version' = '2023-11-03' }
  $list = Invoke-WebRequest -Uri "https://onelake.dfs.fabric.microsoft.com/$ws`?resource=filesystem&recursive=false&directory=$($lakehouse.id)/Files/reset" -Headers $headers -SkipHttpErrorCheck
  if ([int]$list.StatusCode -ne 200) { return $null }
  $paths = @(([string]$list.Content | ConvertFrom-Json).paths | Where-Object { $_.name -like '*report-*.json' } | Sort-Object name -Descending)
  if (-not $paths) { return $null }
  $file = Invoke-WebRequest -Uri "https://onelake.dfs.fabric.microsoft.com/$ws/$($paths[0].name)" -Headers $headers -SkipHttpErrorCheck
  $content = $file.Content
  if ($content -is [byte[]]) { $content = [Text.Encoding]::UTF8.GetString($content) }
  return $content | ConvertFrom-Json -DateKind String
}

if ($Run) {
  if (-not $Until) { throw '-Until is required: the data time the mock resumes from (infra/scripts/ops/demo-reset.ps1 sets it).' }
  $parameters = @(
    @{ name = 'until'; value = $Until; type = 'Text' }, @{ name = 'dry_run'; value = $(if ($DryRun) { 'true' } else { 'false' }); type = 'Text' },
    @{ name = 'scan_days'; value = [string]$ScanDays; type = 'Text' }, @{ name = 'scan_from'; value = ''; type = 'Text' },
    @{ name = 'reset_from'; value = $ResetFrom; type = 'Text' }, @{ name = 'reason'; value = $Reason; type = 'Text' },
    @{ name = 'bronze_wait_minutes'; value = [string]$BronzeWaitMinutes; type = 'Text' })
  $summary = ($parameters | ForEach-Object { "$($_.name)=$($_.value)" }) -join ' '
  if ($Plan) {
    Write-Host "RUN      $notebookName $summary"
    if ($DryRun) { Write-Host '         dry run: lists the proposals and counts the rows; changes nothing' }
    else { Write-Host '         closes the open proposals (WORM), frees the limit slots, deletes and rebuilds the live data from the first changed interval (irreversible)' }
    return
  }
  if (-not $notebook) { throw "Notebook $notebookName not found; run without -Run first." }
  $response = Invoke-Fabric 'Post' "workspaces/$ws/notebooks/$($notebook.id)/jobs/execute/instances?beta=false" @{ parameters = $parameters } -Raw
  if ([int]$response.StatusCode -ne 202) { throw "Cannot start $notebookName`: HTTP $([int]$response.StatusCode) $($response.Content)" }
  Write-Host "Running $notebookName $summary ..."
  $result = Wait-FabricJob -Token $token -Location ([string]$response.Headers['Location']) -TimeoutMinutes ($BronzeWaitMinutes + 60)
  $report = Get-LatestReport
  if ($report) { Write-Host "REPORT   $($report.runId) dryRun=$($report.dryRun) result=$($report.result)"; foreach ($s in @($report.steps)) { Write-Host "STEP     $($s | ConvertTo-Json -Compress -Depth 6)" } }
  if ($result.Status -ne 'Completed') { throw "$notebookName ended $($result.Status) after $($result.Minutes) min: $($result.Failure | ConvertTo-Json -Compress -Depth 5)" }
  Write-Host "$notebookName completed in $($result.Minutes) min"
  return
}

if ($Verify) {
  foreach ($name in $mpeName, 'mpe-kv-ama17') {
    $mpe = Get-Mpe $name
    Write-Check ($mpe -and $mpe.provisioningState -eq 'Succeeded' -and $mpe.connectionState.status -eq 'Approved') "managed private endpoint $name$(if ($mpe) { " ($($mpe.provisioningState), $($mpe.connectionState.status))" } else { ' missing' })"
  }
  Write-Check ([bool]$notebook) "notebook $notebookName exists"
  $setting = az functionapp config appsettings list -g $rxGroup -n $funcName --subscription $SubscriptionId --query "[?name=='AMA17_DEMO_RESET_ENABLED'].value | [0]" -o tsv --only-show-errors
  Write-Check ($setting -eq 'true') "proposal API app setting AMA17_DEMO_RESET_ENABLED=$setting"
  $secret = az rest --method get --url "https://management.azure.com/subscriptions/$SubscriptionId/resourceGroups/$rxGroup/providers/Microsoft.KeyVault/vaults/$kvName/secrets/$keyName`?api-version=2024-11-01" --query name -o tsv --only-show-errors 2>$null
  Write-Check ($secret -eq $keyName) "Key Vault secret $keyName exists (metadata only)"
  $report = Get-LatestReport
  $applied = $report -and -not $report.dryRun
  Write-Check ($report -and $report.result -in 'ok', 'dry run: nothing changed' -and (-not $RequireApplied -or $applied)) "latest nb_reset report$(if ($report) { " $($report.runId): dryRun=$($report.dryRun), result=$($report.result)" } else { ': none' })"
  if ($script:OpsFailed) { throw 'nb_reset verification failed. See NG results above.' }
  Write-Host 'OK  all checks passed'
  return
}

# ---------- notebook definition ----------
function Get-NotebookSource {
  $files = [ordered]@{}
  foreach ($package in 'ama17_backfill', 'ama17_reset') {
    foreach ($f in Get-ChildItem (Join-Path $repo "src\fabric\$package") -Filter '*.py' | Sort-Object Name) {
      $files["$package/$($f.Name)"] = [Convert]::ToBase64String([IO.File]::ReadAllBytes($f.FullName))
    }
  }
  $version = (& (Join-Path $repo '.venv\Scripts\python.exe') -c "import sys; sys.path.insert(0, r'$repo\src\data'); import ama17_data; print(ama17_data.__version__)").Trim()
  $wheel = Join-Path $repo "src\data\dist\ama17_data-$version-py3-none-any.whl"
  if (-not (Test-Path $wheel)) { throw "Wheel $wheel is missing; run src/data/build-wheel.ps1 first." }
  $files[(Split-Path $wheel -Leaf)] = [Convert]::ToBase64String([IO.File]::ReadAllBytes($wheel))
  $filesJson = $files | ConvertTo-Json -Compress
  $pathsJson = @('', (Split-Path $wheel -Leaf)) | ConvertTo-Json -Compress -AsArray
  $setup = @"
# Embedded code and constants (generated by infra/scripts/postdeploy/3e-fabric-reset.ps1; do not edit here). Names only.
import base64, importlib, json, os, sys, tempfile
_root = tempfile.mkdtemp(prefix="ama17_")
for _name, _data in json.loads('$filesJson').items():
    _path = os.path.join(_root, *_name.split("/"))
    os.makedirs(os.path.dirname(_path), exist_ok=True)
    with open(_path, "wb") as _f:
        _f.write(base64.b64decode(_data))
for _p in json.loads('$pathsJson'):
    sys.path.insert(0, os.path.join(_root, _p) if _p else _root)
importlib.invalidate_caches()
WORKSPACE_ID = '$ws'
LAKEHOUSE_ID = '$($lakehouse.id)'
KUSTO_URI = '$($database.properties.queryServiceUri)'
DATABASE_ID = '$($database.id)'
PROPAPI_HOST = '$funcName.azurewebsites.net'
VAULT_URI = 'https://$kvName.vault.azure.net/'
KEY_NAME = '$keyName'
"@
  $parametersCell = @'
until = ""
dry_run = "true"
scan_days = "7"
scan_from = ""
reset_from = ""
reason = "demo initialization (T-33 nb_reset)"
bronze_wait_minutes = "60"
'@
  $main = Get-Content -Raw -LiteralPath (Join-Path $repo 'src\fabric\nb_reset\main.py')
  $meta = @{ kernel_info = @{ name = 'synapse_pyspark' }; dependencies = @{ lakehouse = @{
        default_lakehouse = $lakehouse.id; default_lakehouse_name = $lakehouseName; default_lakehouse_workspace_id = $ws } } } |
    ConvertTo-Json -Depth 5
  $cellMeta = "# META {`n# META   `"language`": `"python`",`n# META   `"language_group`": `"synapse_pyspark`"`n# META }"
  $lines = @('# Fabric notebook source', '', '# METADATA ********************', '')
  $lines += ($meta -split "`r?`n" | ForEach-Object { "# META $_" })
  $lines += @('', '# PARAMETERS CELL ********************', '', $parametersCell.TrimEnd(), '', '# METADATA ********************', '', $cellMeta)
  foreach ($cell in $setup, $main) {
    $lines += @('', '# CELL ********************', '', $cell.TrimEnd(), '', '# METADATA ********************', '', $cellMeta)
  }
  return ($lines -join "`n") + "`n"
}

$source = Get-NotebookSource
$same = $false
if ($notebook) {
  $deployed = Invoke-Fabric 'Post' "workspaces/$ws/notebooks/$($notebook.id)/getDefinition?format=fabricGitSource" $null
  $part = if ($deployed -and $deployed.PSObject.Properties['definition']) { @($deployed.definition.parts | Where-Object path -eq 'notebook-content.py') | Select-Object -First 1 } else { $null }
  if ($part) {
    $text = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($part.payload))
    $cells = { param($s) $i = $s.IndexOf('# PARAMETERS CELL'); if ($i -lt 0) { $s } else { $s.Substring($i) } }
    $same = ((& $cells $text) -replace '\s', '') -eq ((& $cells $source) -replace '\s', '')
  }
}

if ($Plan) {
  $mpe = Get-Mpe $mpeName
  if ($mpe) { Write-Host "NOCHANGE managed private endpoint $mpeName ($($mpe.provisioningState), $($mpe.connectionState.status))" }
  else { Write-Host "CREATE   managed private endpoint $mpeName -> $funcName (subresource sites), then approve the connection on $funcName" }
  if (-not (Get-Mpe 'mpe-kv-ama17')) { Write-Host 'MISSING  mpe-kv-ama17: run 3e-fabric-runner-path.ps1 first' }
  Write-Host "$(if (-not $notebook) { 'CREATE  ' } elseif ($same) { 'NOCHANGE' } else { 'UPDATE  ' }) notebook $notebookName (src/fabric/nb_reset/main.py, ama17_reset, ama17_backfill, ama17_data wheel; key $kvName/$keyName; POST https://$funcName.azurewebsites.net/api/demo/reset)"
  Write-Host 'THEN     -Run -Until <UTC> -DryRun, then -Verify (the order of the whole reset: infra/scripts/ops/demo-reset.ps1)'
  return
}

$mpe = Get-Mpe $mpeName
if (-not $mpe) {
  Write-Host "Creating managed private endpoint $mpeName ..."
  Invoke-Fabric 'Post' "workspaces/$ws/managedPrivateEndpoints" @{
    name = $mpeName; targetPrivateLinkResourceId = $funcId; targetSubresourceType = 'sites'; requestMessage = 'AMA-17 Fabric nb_reset to the proposal API (T-33)'
  } | Out-Null
}
for ($i = 0; $i -lt 40; $i++) {
  $pending = @(az network private-endpoint-connection list --id $funcId --subscription $SubscriptionId --only-show-errors -o json |
    ConvertFrom-Json | Where-Object { ($_.id -split '/')[-1] -like "*$mpeName*" -and $_.properties.privateLinkServiceConnectionState.status -eq 'Pending' })
  foreach ($connection in $pending) {
    Write-Host "Approving private endpoint connection $(($connection.id -split '/')[-1]) on $funcName ..."
    az network private-endpoint-connection approve --id $connection.id --description "Approved for AMA-17 Fabric workspace ($mpeName)" `
      --subscription $SubscriptionId --only-show-errors --output none
    if ($LASTEXITCODE -ne 0) { throw 'Approving the private endpoint connection failed.' }
  }
  $mpe = Get-Mpe $mpeName
  if ($mpe -and $mpe.connectionState.status -eq 'Approved') { break }
  Start-Sleep -Seconds 15
}
$definition = @{ format = 'fabricGitSource'; parts = @(@{ path = 'notebook-content.py'; payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($source)); payloadType = 'InlineBase64' }) }
if ($same) { Write-Host "Unchanged notebook $notebookName" }
elseif ($notebook) {
  Write-Host "Updating notebook $notebookName ..."
  Invoke-Fabric 'Post' "workspaces/$ws/notebooks/$($notebook.id)/updateDefinition" @{ definition = $definition } | Out-Null
} else {
  Write-Host "Creating notebook $notebookName ..."
  Invoke-Fabric 'Post' "workspaces/$ws/notebooks" @{ displayName = $notebookName; description = 'AMA-17 demo reset (T-33)'; definition = $definition } | Out-Null
}
Write-Host 'Done. Next: -Run -Until <UTC> -DryRun, then -Verify.'
