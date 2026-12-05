<#
.SYNOPSIS
  Stage 3e (T-19, T-66, T-31): notebooks nb_silver, nb_gold, nb_backfill and nb_backfill_gap in workspace ws-ama17-dev-inc, bound to the
  Lakehouse lh_ama17.

.DESCRIPTION
  Each notebook has two cells: the code it needs embedded as base64 (written to a temporary folder and imported, so
  Fabric runs exactly the code of the unit tests in tests/unit/fabric), then src/fabric/<notebook>/main.py.
  nb_silver, nb_gold: package src/fabric/ama17_daily. nb_backfill, nb_backfill_gap: the ama17_data wheel (src/data/build-wheel.ps1, T-63),
  package src/fabric/ama17_backfill, and the workspace, Lakehouse and KQL database IDs.
  -Notebook selects the notebooks (default nb_silver, nb_gold; -Run runs them in the given order).
  (none)   Apply, idempotent: create or update the notebook definitions.
  -Plan    Show what Apply would create or update. No changes.
  -Run     Run the notebooks one after the other (Fabric job scheduler) and wait for each.
  -Verify  Read-only: the notebooks exist and their latest runs completed; for nb_silver/nb_gold the Silver and Gold
           tables exist in lh_ama17; for nb_backfill_gap every 15-minute interval from the switch time to the latest one holds all
           meters' readings in the Eventhouse (06 open item #21); for nb_backfill the Eventhouse holds the 30 days (5,760,000
           readings, 126,720 grid readings with requestId backfill-*) and bronze_raw holds as many backfill messages as RawIngest. Exit code 1 on failure.
  Fabric items are not Azure resources and carry no tags.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Plan')][switch]$Plan,
  [Parameter(ParameterSetName = 'Run')][switch]$Run,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [ValidateSet('nb_silver', 'nb_gold', 'nb_backfill', 'nb_backfill_gap')][string[]]$Notebook = @('nb_silver', 'nb_gold'),
  [string]$WorkspaceName = 'ws-ama17-dev-inc',
  [string]$LakehouseName = 'lh_ama17',
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
& (Join-Path $PSScriptRoot '..\predeploy\3a-resource-groups.ps1') @context -Verify

$repo = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
$fabric = 'https://api.fabric.microsoft.com/v1'
$token = az account get-access-token --resource https://api.fabric.microsoft.com --query accessToken -o tsv --only-show-errors
if ($LASTEXITCODE -ne 0 -or -not $token) { throw 'Cannot get a Fabric token.' }
$notebooks = $Notebook
$tables = @('silver_readings', 'silver_feeder', 'silver_customers', 'silver_billing', 'gold_energy_balance', 'gold_daily_meter',
  'gold_prepaid_status', 'gold_arrears', 'gold_collection_efficiency', 'gold_theft_features')

function Invoke-Fabric([string]$Method, [string]$Path, [object]$Body, [switch]$Raw) {
  $request = @{ Uri = "$fabric/$Path"; Method = $Method; Headers = @{ Authorization = "Bearer $token" }; SkipHttpErrorCheck = $true; TimeoutSec = 120 }
  if ($null -ne $Body) { $request.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 30)); $request.ContentType = 'application/json' }
  $response = Invoke-WebRequest @request
  if ($Raw) { return $response }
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

$workspace = @((Invoke-Fabric 'Get' 'workspaces' $null).value | Where-Object displayName -eq $WorkspaceName) | Select-Object -First 1
if (-not $workspace) { throw "Workspace $WorkspaceName not found." }
$ws = $workspace.id
$lakehouse = @((Invoke-Fabric 'Get' "workspaces/$ws/lakehouses" $null).value | Where-Object displayName -eq $LakehouseName) | Select-Object -First 1
if (-not $lakehouse) { throw "Lakehouse $LakehouseName not found; run 3e-fabric-items.ps1 first." }
$existing = @{}
foreach ($n in $notebooks) {
  $item = @((Invoke-Fabric 'Get' "workspaces/$ws/notebooks" $null).value | Where-Object displayName -eq $n) | Select-Object -First 1
  if ($item) { $existing[$n] = $item }
}

function Get-Embedded([string]$Name) {
  # (relative path in the temporary folder, bytes) pairs, plus the paths to add to sys.path.
  $files = [ordered]@{}
  $paths = @('')
  $packages = if ($Name -like 'nb_backfill*') { @('ama17_backfill') } else { @('ama17_daily') }
  foreach ($package in $packages) {
    foreach ($f in Get-ChildItem (Join-Path $repo "src\fabric\$package") -Filter '*.py' | Sort-Object Name) {
      $files["$package/$($f.Name)"] = [Convert]::ToBase64String([IO.File]::ReadAllBytes($f.FullName))
    }
  }
  $constants = ''
  if ($Name -like 'nb_backfill*') {
    $version = (& (Join-Path $repo '.venv\Scripts\python.exe') -c "import sys; sys.path.insert(0, r'$repo\src\data'); import ama17_data; print(ama17_data.__version__)").Trim()
    $wheel = Join-Path $repo "src\data\dist\ama17_data-$version-py3-none-any.whl"
    if (-not (Test-Path $wheel)) { & (Join-Path $repo 'src\data\build-wheel.ps1') | Out-Host }
    $files[(Split-Path $wheel -Leaf)] = [Convert]::ToBase64String([IO.File]::ReadAllBytes($wheel))
    $paths += (Split-Path $wheel -Leaf)
    $database = @((Invoke-Fabric 'Get' "workspaces/$ws/kqlDatabases" $null).value | Where-Object displayName -eq 'kqldb_ama17') | Select-Object -First 1
    if (-not $database) { throw 'KQL database kqldb_ama17 not found; run 3e-fabric-items.ps1 first.' }
    $constants = "WORKSPACE_ID = '$ws'`nLAKEHOUSE_ID = '$($lakehouse.id)'`nKUSTO_URI = '$($database.properties.queryServiceUri)'`nDATABASE_ID = '$($database.id)'"
  }
  return @{ Files = $files; Paths = $paths; Constants = $constants }
}

function Get-NotebookSource([string]$Name) {
  $embedded = Get-Embedded $Name
  $filesJson = $embedded.Files | ConvertTo-Json -Compress
  $pathsJson = $embedded.Paths | ConvertTo-Json -Compress -AsArray
  $setup = @"
# Embedded code (generated by infra/scripts/postdeploy/3e-fabric-notebooks.ps1 from the repository; do not edit here).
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
$($embedded.Constants)
"@
  $main = Get-Content -Raw -LiteralPath (Join-Path $repo "src\fabric\$Name\main.py")
  $meta = @{ kernel_info = @{ name = 'synapse_pyspark' }; dependencies = @{ lakehouse = @{
        default_lakehouse = $lakehouse.id; default_lakehouse_name = $LakehouseName; default_lakehouse_workspace_id = $ws } } } |
    ConvertTo-Json -Depth 5
  $cellMeta = "# META {`n# META   `"language`": `"python`",`n# META   `"language_group`": `"synapse_pyspark`"`n# META }"
  $lines = @('# Fabric notebook source', '', '# METADATA ********************', '')
  $lines += ($meta -split "`r?`n" | ForEach-Object { "# META $_" })
  foreach ($cell in $setup, $main) {
    $lines += @('', '# CELL ********************', '', $cell.TrimEnd(), '', '# METADATA ********************', '', $cellMeta)
  }
  return ($lines -join "`n") + "`n"
}

function Get-Definition([string]$Name) {
  $payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((Get-NotebookSource $Name)))
  @{ format = 'fabricGitSource'; parts = @(@{ path = 'notebook-content.py'; payload = $payload; payloadType = 'InlineBase64' }) }
}

function Get-LatestRun([string]$ItemId) {
  @((Invoke-Fabric 'Get' "workspaces/$ws/items/$ItemId/jobs/instances" $null).value) | Sort-Object { $_.startTimeUtc } -Descending | Select-Object -First 1
}

if ($Plan) {
  foreach ($n in $notebooks) {
    $code = if ($n -like 'nb_backfill*') { 'ama17_data wheel + ama17_backfill + workspace/Lakehouse/KQL DB IDs' } else { 'ama17_daily' }
    Write-Host "$(if ($existing.ContainsKey($n)) { 'UPDATE' } else { 'CREATE' }) notebook $n ($code + src/fabric/$n/main.py, lakehouse $LakehouseName)"
  }
  Write-Host "THEN   -Run ($($notebooks -join ', then ')), then -Verify"
  return
}

if ($Verify) {
  $failed = $false
  function Check([bool]$Ok, [string]$Message) { if ($Ok) { Write-Host "OK  $Message" } else { Write-Host "NG  $Message"; $script:failed = $true } }
  foreach ($n in $notebooks) {
    Check $existing.ContainsKey($n) "notebook $n exists"
    if ($existing.ContainsKey($n)) {
      $runInfo = Get-LatestRun $existing[$n].id
      Check ($runInfo -and $runInfo.status -eq 'Completed') "latest run of $n $(if ($runInfo) { "$($runInfo.status) at $($runInfo.startTimeUtc)" } else { 'none' })"
    }
  }
  $present = @((Invoke-Fabric 'Get' "workspaces/$ws/lakehouses/$($lakehouse.id)/tables" $null).data | ForEach-Object name)
  if ($notebooks | Where-Object { $_ -notlike 'nb_backfill*' }) {
    foreach ($t in $tables) { Check ($t -in $present) "table $t in $LakehouseName" }
  }
  if ('nb_backfill' -in $notebooks) {
    $database = @((Invoke-Fabric 'Get' "workspaces/$ws/kqlDatabases" $null).value | Where-Object displayName -eq 'kqldb_ama17') | Select-Object -First 1
    $kustoToken = az account get-access-token --resource https://kusto.kusto.windows.net --query accessToken -o tsv --only-show-errors
    # The 30 days of nb_backfill only; nb_backfill_gap rows (backfill-gap-*) are checked separately.
    $bf = "requestId startswith 'backfill-' and requestId !startswith 'backfill-gap-'"
    $csl = "union (RawIngest | where $bf | summarize n = count(), t0 = min(sentAt), t1 = max(sentAt) | extend t = 'messages'), " +
      "(Readings | where $bf | summarize n = count(), t0 = min(intervalStart), t1 = max(intervalStart) | extend t = 'readings'), " +
      "(FeederReadings | where $bf | summarize n = count(), t0 = min(intervalStart), t1 = max(intervalStart) | extend t = 'feeder')"
    $body = @{ db = $database.id; csl = $csl } | ConvertTo-Json
    $result = Invoke-RestMethod -Uri "$($database.properties.queryServiceUri)/v1/rest/query" -Method Post -Body $body -ContentType 'application/json' -Headers @{ Authorization = "Bearer $kustoToken" }
    $counts = @{}; foreach ($row in $result.Tables[0].Rows) { $counts[$row[3]] = $row }
    foreach ($expected in @(@('readings', 5760000), @('feeder', 126720))) {
      $row = $counts[$expected[0]]
      Check ($row -and [long]$row[0] -eq $expected[1]) "Eventhouse backfill $($expected[0]): $(if ($row) { "$($row[0]) ($($row[1]) .. $($row[2]))" } else { 0 }), expected $($expected[1])"
    }
    $row = $counts['messages']
    Check ([bool]$row) "Eventhouse backfill messages in RawIngest: $(if ($row) { "$($row[0]) ($($row[1]) .. $($row[2]))" } else { 0 })"
    # Bronze (bronze_raw, OneLake availability of RawIngest) through the Lakehouse SQL analytics endpoint.
    $endpoint = (Invoke-Fabric 'Get' "workspaces/$ws/lakehouses/$($lakehouse.id)" $null).properties.sqlEndpointProperties.connectionString
    $connection = [System.Data.SqlClient.SqlConnection]::new("Server=$endpoint,1433;Database=$LakehouseName;Encrypt=True;Connect Timeout=60")
    $connection.AccessToken = az account get-access-token --resource https://database.windows.net --query accessToken -o tsv --only-show-errors
    $connection.Open()
    try {
      $command = $connection.CreateCommand()
      $command.CommandText = "SELECT COUNT(*) FROM bronze_raw WHERE requestId LIKE 'backfill-%' AND requestId NOT LIKE 'backfill-gap-%'"
      $command.CommandTimeout = 180
      $bronze = [long]$command.ExecuteScalar()
    } finally { $connection.Close() }
    Check ($row -and $bronze -eq [long]$row[0]) "Bronze bronze_raw backfill messages: $bronze (SQL endpoint; equals RawIngest)"
  }
  if ('nb_backfill_gap' -in $notebooks) {
    $database = @((Invoke-Fabric 'Get' "workspaces/$ws/kqlDatabases" $null).value | Where-Object displayName -eq 'kqldb_ama17') | Select-Object -First 1
    $kustoToken = az account get-access-token --resource https://kusto.kusto.windows.net --query accessToken -o tsv --only-show-errors
    $switch = (& (Join-Path $repo '.venv\Scripts\python.exe') -c "import sys; sys.path.insert(0, r'$repo\src\data'); from ama17_data import GeneratorConfig; print(GeneratorConfig().end.strftime('%Y-%m-%dT%H:%M:%SZ'))").Trim()
    $csl = "Readings | where intervalStart >= datetime($switch) | summarize n = count() by intervalStart " +
      "| summarize intervals = count(), complete = countif(n == 2000), duplicated = countif(n > 2000), firstAt = min(intervalStart), lastAt = max(intervalStart) " +
      "| project intervals, complete, duplicated, t0 = strcat(format_datetime(firstAt, 'yyyy-MM-dd'), 'T', format_datetime(firstAt, 'HH:mm:ss'), 'Z'), " +
      "t1 = strcat(format_datetime(lastAt, 'yyyy-MM-dd'), 'T', format_datetime(lastAt, 'HH:mm:ss'), 'Z'), " +
      "expected = datetime_diff('minute', lastAt, datetime($switch)) / 15 + 1"
    $body = @{ db = $database.id; csl = $csl } | ConvertTo-Json
    $row = (Invoke-RestMethod -Uri "$($database.properties.queryServiceUri)/v1/rest/query" -Method Post -Body $body -ContentType 'application/json' -Headers @{ Authorization = 'Bearer ' + $kustoToken }).Tables[0].Rows[0]
    $utc = { param($v) if ($v -is [datetime]) { $v.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') } else { [string]$v } }
    Check ((& $utc $row[3]) -eq $switch) "live data starts at the switch time $switch (first interval $(& $utc $row[3]))"
    Check ([long]$row[0] -eq [long]$row[5] -and [long]$row[1] -eq [long]$row[5] -and [long]$row[2] -eq 0) "every interval from $switch to $(& $utc $row[4]) holds 2,000 readings: $($row[1])/$($row[5]) complete, $($row[2]) duplicated"
    # Bronze is the OneLake mirror of RawIngest (target latency 5 minutes): nb_silver must not run before it catches up.
    $body = @{ db = $database.id; csl = "RawIngest | where requestId startswith 'backfill-gap-' | count" } | ConvertTo-Json
    $gap = [long](Invoke-RestMethod -Uri "$($database.properties.queryServiceUri)/v1/rest/query" -Method Post -Body $body -ContentType 'application/json' -Headers @{ Authorization = 'Bearer ' + $kustoToken }).Tables[0].Rows[0][0]
    $endpoint = (Invoke-Fabric 'Get' "workspaces/$ws/lakehouses/$($lakehouse.id)" $null).properties.sqlEndpointProperties.connectionString
    $connection = [System.Data.SqlClient.SqlConnection]::new("Server=$endpoint,1433;Database=$LakehouseName;Encrypt=True;Connect Timeout=60")
    $connection.AccessToken = az account get-access-token --resource https://database.windows.net --query accessToken -o tsv --only-show-errors
    $connection.Open()
    try {
      $command = $connection.CreateCommand()
      $command.CommandText = "SELECT COUNT(*) FROM bronze_raw WHERE requestId LIKE 'backfill-gap-%'"
      $command.CommandTimeout = 180
      $bronze = [long]$command.ExecuteScalar()
    } finally { $connection.Close() }
    Check ($gap -gt 0 -and $bronze -eq $gap) "Bronze bronze_raw holds the gap messages: $bronze of $gap (wait for the OneLake mirror before nb_silver)"
  }
  if ($failed) { throw 'Notebook verification failed. See NG results above.' }
  Write-Host 'OK  all checks passed'
  return
}

if ($Run) {
  foreach ($n in $notebooks) {
    if (-not $existing.ContainsKey($n)) { throw "Notebook $n not found; run without -Run first." }
    $response = Invoke-Fabric 'Post' "workspaces/$ws/items/$($existing[$n].id)/jobs/instances?jobType=RunNotebook" $null -Raw
    if ([int]$response.StatusCode -ne 202) { throw "Cannot start $n`: HTTP $([int]$response.StatusCode) $($response.Content)" }
    $location = [string]$response.Headers['Location']
    $started = Get-Date
    Write-Host "Running $n ..."
    do {
      Start-Sleep -Seconds 20
      $job = Invoke-WebRequest -Uri $location -Headers @{ Authorization = "Bearer $token" } -SkipHttpErrorCheck
      $state = ([string]$job.Content | ConvertFrom-Json)
    } while ($state.status -in 'NotStarted', 'InProgress' -and ((Get-Date) - $started).TotalMinutes -lt 45)
    $minutes = [math]::Round(((Get-Date) - $started).TotalMinutes, 1)
    if ($state.status -ne 'Completed') { throw "$n ended $($state.status) after $minutes min: $($state.failureReason | ConvertTo-Json -Compress -Depth 5)" }
    Write-Host "$n completed in $minutes min"
  }
  return
}

foreach ($n in $notebooks) {
  $definition = Get-Definition $n
  if ($existing.ContainsKey($n)) {
    Write-Host "Updating notebook $n ..."
    Invoke-Fabric 'Post' "workspaces/$ws/notebooks/$($existing[$n].id)/updateDefinition" @{ definition = $definition } | Out-Null
  } else {
    Write-Host "Creating notebook $n ..."
    Invoke-Fabric 'Post' "workspaces/$ws/notebooks" @{ displayName = $n; description = 'AMA-17 daily processing (T-19)'; definition = $definition } | Out-Null
  }
}
Write-Host 'Done. Next: -Run, then -Verify.'
