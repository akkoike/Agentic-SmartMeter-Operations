<#
.SYNOPSIS
  Stage 3e (T-62): Fabric items behind the Eventstream es_ingest in workspace ws-ama17-dev-inc.

.DESCRIPTION
  Routing decision (06-tasks, T-62, user decision 2026-11-05): the Eventstream writes every APIM message unchanged into
  RawIngest of the KQL database kqldb_ama17; update policies route by the body field dataType and expand the arrays
  (src/fabric/kqldb_ama17/DatabaseSchema.kql). RawIngest and CustomerSnapshots are available in OneLake and appear in
  the Lakehouse lh_ama17 as the Bronze tables bronze_raw and bronze_customers (shortcuts).

  (none)   Apply, idempotent: create Eventhouse evhouse_ama17, KQL database kqldb_ama17 (definition: DatabaseProperties
           + DatabaseSchema.kql; updated when it exists), Lakehouse lh_ama17, and the shortcuts once OneLake has the
           tables. Then run 3e-fabric-ingest.ps1 to add the Eventhouse destination to the Eventstream.
  -Plan    Show what Apply would create or update. No changes.
  -Verify  Read-only: items, tables, update policies and shortcuts exist; over the last -FlowMinutes: rows arrive, the
           time from Event Hubs to a queryable row is within 5 minutes (95th percentile), every routed table holds as
           many rows as the arrays of RawIngest, and every interval since -Since has 4 readings batches and 1 feeder
           batch exactly once. Exit code 1 on failure.
  Fabric items are not Azure resources and carry no tags.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Plan')][switch]$Plan,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [string]$WorkspaceName = 'ws-ama17-dev-inc',
  [string]$EventhouseName = 'evhouse_ama17',
  [string]$DatabaseName = 'kqldb_ama17',
  [string]$LakehouseName = 'lh_ama17',
  [ValidateRange(10, 1440)][int]$FlowMinutes = 60,
  [string]$Since = '2026-11-02T00:00:00Z',
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
& (Join-Path $PSScriptRoot '..\predeploy\3a-resource-groups.ps1') @context -Verify

$repo = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
$schemaPath = Join-Path $repo 'src\fabric\kqldb_ama17\DatabaseSchema.kql'
$fabric = 'https://api.fabric.microsoft.com/v1'
$token = az account get-access-token --resource https://api.fabric.microsoft.com --query accessToken -o tsv --only-show-errors
if ($LASTEXITCODE -ne 0 -or -not $token) { throw 'Cannot get a Fabric token.' }
$shortcuts = @(
  @{ name = 'bronze_raw'; table = 'RawIngest' }
  @{ name = 'bronze_customers'; table = 'CustomerSnapshots' }
)

function Invoke-Fabric([string]$Method, [string]$Path, [object]$Body) {
  $request = @{ Uri = "$fabric/$Path"; Method = $Method; Headers = @{ Authorization = "Bearer $token" }; SkipHttpErrorCheck = $true; TimeoutSec = 120 }
  if ($null -ne $Body) { $request.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 30)); $request.ContentType = 'application/json' }
  $response = Invoke-WebRequest @request
  $status = [int]$response.StatusCode
  if ($status -eq 202) {
    $location = [string]$response.Headers['Location']
    for ($i = 0; $i -lt 120 -and $location; $i++) {
      Start-Sleep -Seconds 5
      $poll = Invoke-WebRequest -Uri $location -Headers @{ Authorization = "Bearer $token" } -SkipHttpErrorCheck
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

function Get-Item([string]$WorkspaceId, [string]$Type, [string]$Name) {
  @((Invoke-Fabric 'Get' "workspaces/$WorkspaceId/$Type" $null).value | Where-Object displayName -eq $Name) | Select-Object -First 1
}

function Get-State {
  $workspace = @((Invoke-Fabric 'Get' 'workspaces' $null).value | Where-Object displayName -eq $WorkspaceName) | Select-Object -First 1
  if (-not $workspace) { throw "Workspace $WorkspaceName not found." }
  $eventhouse = Get-Item $workspace.id 'eventhouses' $EventhouseName
  $database = Get-Item $workspace.id 'kqlDatabases' $DatabaseName
  $lakehouse = Get-Item $workspace.id 'lakehouses' $LakehouseName
  $existing = if ($lakehouse) { @((Invoke-Fabric 'Get' "workspaces/$($workspace.id)/items/$($lakehouse.id)/shortcuts" $null).value) } else { @() }
  return [ordered]@{ Workspace = $workspace; Eventhouse = $eventhouse; Database = $database; Lakehouse = $lakehouse; Shortcuts = $existing }
}

function ConvertTo-Part([string]$Path, [string]$Text) {
  @{ path = $Path; payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Text)); payloadType = 'InlineBase64' }
}

function Get-DatabaseDefinition([string]$EventhouseId) {
  $properties = @{ databaseType = 'ReadWrite'; parentEventhouseItemId = $EventhouseId } | ConvertTo-Json
  @{ parts = @((ConvertTo-Part 'DatabaseProperties.json' $properties), (ConvertTo-Part 'DatabaseSchema.kql' (Get-Content -Raw -LiteralPath $schemaPath))) }
}

function Invoke-Kusto([string]$Uri, [string]$Kind, [string]$Text) {
  # The Kusto database name of a Fabric KQL database is its item ID; the display name is only its pretty name.
  $kustoToken = az account get-access-token --resource https://kusto.kusto.windows.net --query accessToken -o tsv --only-show-errors
  $body = @{ db = $state.Database.id; csl = $Text } | ConvertTo-Json
  $response = Invoke-WebRequest -Uri "$Uri/v1/rest/$Kind" -Method Post -Body ([Text.Encoding]::UTF8.GetBytes($body)) -ContentType 'application/json' `
    -Headers @{ Authorization = "Bearer $kustoToken" } -SkipHttpErrorCheck -TimeoutSec 120
  if ([int]$response.StatusCode -ge 300) { throw "Kusto $Kind failed: HTTP $([int]$response.StatusCode) $($response.Content)" }
  $table = ([string]$response.Content | ConvertFrom-Json).Tables[0]
  $columns = @($table.Columns | ForEach-Object ColumnName)
  foreach ($row in $table.Rows) {
    $item = [ordered]@{}
    for ($i = 0; $i -lt $columns.Count; $i++) { $item[$columns[$i]] = $row[$i] }
    [pscustomobject]$item
  }
}

$state = Get-State
$ws = $state.Workspace.id

if ($Plan) {
  Write-Host "Workspace $WorkspaceName ($ws)"
  Write-Host $(if ($state.Eventhouse) { "OK     eventhouse $EventhouseName" } else { "CREATE eventhouse $EventhouseName" })
  Write-Host $(if ($state.Database) { "UPDATE KQL database $DatabaseName definition from src/fabric/kqldb_ama17/DatabaseSchema.kql" } else { "CREATE KQL database $DatabaseName with src/fabric/kqldb_ama17/DatabaseSchema.kql" })
  Write-Host $(if ($state.Lakehouse) { "OK     lakehouse $LakehouseName" } else { "CREATE lakehouse $LakehouseName" })
  foreach ($s in $shortcuts) {
    $has = @($state.Shortcuts | Where-Object name -eq $s.name).Count
    Write-Host $(if ($has) { "OK     shortcut Tables/$($s.name)" } else { "CREATE shortcut Tables/$($s.name) -> $DatabaseName/Tables/$($s.table) (when OneLake has the table)" })
  }
  Write-Host 'NEXT   3e-fabric-ingest.ps1 (Eventhouse destination of es_ingest)'
  return
}

if ($Verify) {
  $failed = $false
  function Check([bool]$Ok, [string]$Message) { if ($Ok) { Write-Host "OK  $Message" } else { Write-Host "NG  $Message"; $script:failed = $true } }
  Check ([bool]$state.Eventhouse) "eventhouse $EventhouseName exists"
  Check ([bool]$state.Database) "KQL database $DatabaseName exists"
  Check ([bool]$state.Lakehouse) "lakehouse $LakehouseName exists"
  foreach ($s in $shortcuts) { Check (@($state.Shortcuts | Where-Object name -eq $s.name).Count -eq 1) "shortcut Tables/$($s.name) -> $($s.table)" }
  if ($state.Database) {
    $uri = $state.Database.properties.queryServiceUri
    $tables = @(Invoke-Kusto $uri 'mgmt' '.show tables' | ForEach-Object TableName)
    foreach ($t in 'RawIngest', 'Readings', 'MeterEvents', 'FeederReadings', 'CustomerSnapshots') { Check ($t -in $tables) "table $t" }
    $policies = @(Invoke-Kusto $uri 'mgmt' '.show table * policy update' | Where-Object { $_.Policy -and $_.Policy -notin @('null', '[]') })
    Check ($policies.Count -eq 4) "update policies on the routed tables ($($policies.Count)/4)"
    $flow = @(Invoke-Kusto $uri 'query' @"
RawIngest | where ingestion_time() > ago($($FlowMinutes)m)
| extend latency = ingestion_time() - EventEnqueuedUtcTime
| summarize messages = count(), p95 = percentile(latency, 95), maxLatency = max(latency),
    readingsRows = sumif(array_length(readings), dataType == 'readings'), eventRows = sumif(array_length(events), dataType == 'events'),
    feederRows = sumif(array_length(feederReadings), dataType == 'feeder-readings'), parts = countif(dataType == 'customers')
"@)[0]
    Check ($flow.messages -gt 0) "RawIngest received $($flow.messages) messages in the last $FlowMinutes minutes"
    $p95 = [timespan]::Parse([string]$flow.p95)
    Check ($p95 -le [timespan]::FromMinutes(5)) "Event Hubs to queryable row: 95th percentile $p95 (max $($flow.maxLatency)); limit 5 minutes"
    $routed = @(Invoke-Kusto $uri 'query' @"
let batches = RawIngest | where ingestion_time() > ago($($FlowMinutes)m) | distinct batchId;
union
  (Readings | where batchId in (batches) | summarize n = count() | extend t = 'readings'),
  (MeterEvents | where batchId in (batches) | summarize n = count() | extend t = 'events'),
  (FeederReadings | where batchId in (batches) | summarize n = count() | extend t = 'feeder'),
  (CustomerSnapshots | where ingestedAt > ago($($FlowMinutes + 10)m) | summarize n = count() | extend t = 'customers')
"@)
    $n = @{}; foreach ($r in $routed) { $n[$r.t] = [long]$r.n }
    Check ($n['readings'] -eq [long]$flow.readingsRows) "Readings rows $($n['readings']) = readings in RawIngest $($flow.readingsRows)"
    Check ($n['events'] -eq [long]$flow.eventRows) "MeterEvents rows $($n['events']) = events in RawIngest $($flow.eventRows)"
    Check ($n['feeder'] -eq [long]$flow.feederRows) "FeederReadings rows $($n['feeder']) = feeder readings in RawIngest $($flow.feederRows)"
    Write-Host "INFO  customer snapshot parts routed in the window: $($n['customers']) (RawIngest: $($flow.parts))"
    $intervals = @(Invoke-Kusto $uri 'query' @"
RawIngest | where dataType in ('readings', 'feeder-readings') and batchId startswith 'HES-JW-'
| extend stamp = todatetime(strcat(substring(batchId, 7, 4), '-', substring(batchId, 11, 2), '-', substring(batchId, 13, 2), 'T', substring(batchId, 16, 2), ':', substring(batchId, 18, 2), ':00Z'))
| where stamp >= datetime($Since)
| summarize rd = dcountif(batchId, dataType == 'readings'), fdr = dcountif(batchId, dataType == 'feeder-readings'), messages = count() by stamp
| summarize intervals = count(), t0 = min(stamp), t1 = max(stamp), incomplete = countif(rd != 4 or fdr != 1),
    duplicates = sum(messages - rd - fdr), gaps = make_list_if(stamp, rd != 4 or fdr != 1, 10)
"@)[0]
    Check ([long]$intervals.incomplete -eq 0) "intervals $($intervals.t0) .. $($intervals.t1): $($intervals.intervals) complete, $($intervals.incomplete) incomplete $($intervals.gaps)"
    Write-Host "INFO  duplicate messages (same batchId more than once): $($intervals.duplicates)"
  }
  if ($failed) { throw 'Fabric items verification failed. See NG results above.' }
  Write-Host 'OK  all checks passed'
  return
}

if (-not $state.Eventhouse) {
  Write-Host "Creating eventhouse $EventhouseName ..."
  Invoke-Fabric 'Post' "workspaces/$ws/eventhouses" @{ displayName = $EventhouseName; description = 'AMA-17 analytics (synthetic data only)' } | Out-Null
  $state = Get-State
}
$definition = Get-DatabaseDefinition $state.Eventhouse.id
if (-not $state.Database) {
  Write-Host "Creating KQL database $DatabaseName ..."
  Invoke-Fabric 'Post' "workspaces/$ws/kqlDatabases" @{ displayName = $DatabaseName; description = 'AMA-17 ingest and routing'; definition = $definition } | Out-Null
} else {
  Write-Host "Updating KQL database $DatabaseName definition ..."
  Invoke-Fabric 'Post' "workspaces/$ws/kqlDatabases/$($state.Database.id)/updateDefinition" @{ definition = $definition } | Out-Null
}
if (-not $state.Lakehouse) {
  Write-Host "Creating lakehouse $LakehouseName ..."
  Invoke-Fabric 'Post' "workspaces/$ws/lakehouses" @{ displayName = $LakehouseName; description = 'AMA-17 Bronze, Silver, Gold' } | Out-Null
}
$state = Get-State
foreach ($command in (Get-Content -LiteralPath (Join-Path $repo 'src\fabric\kqldb_ama17\OneLake.kql') | Where-Object { $_ -match '^\.' })) {
  Invoke-Kusto $state.Database.properties.queryServiceUri 'mgmt' $command | Out-Null
  Write-Host "Applied: $($command.Substring(0, [Math]::Min(80, $command.Length)))"
}
foreach ($s in $shortcuts) {
  if (@($state.Shortcuts | Where-Object name -eq $s.name).Count) { continue }
  try {
    Invoke-Fabric 'Post' "workspaces/$ws/items/$($state.Lakehouse.id)/shortcuts" @{
      path = 'Tables'; name = $s.name
      target = @{ oneLake = @{ workspaceId = $ws; itemId = $state.Database.id; path = "Tables/$($s.table)" } }
    } | Out-Null
    Write-Host "Created shortcut Tables/$($s.name)"
  } catch {
    Write-Host "WAIT   shortcut Tables/$($s.name): OneLake does not have $($s.table) yet (rerun after data arrives). $($_.Exception.Message)"
  }
}
Write-Host 'Done. Next: 3e-fabric-ingest.ps1 (Eventhouse destination), then this script with -Verify.'
