<#
.SYNOPSIS
  Stage 3e (T-20; 04 D-33, D-66 (f), D-67 (a); design doc 7.4.3, 7.4.5, 7.4.6; spec F-405, F-406, F-408): alert queries,
  Activator act_ama17, pipelines pl_trigger_agent and pl_daily, and the immediate daily run.

.DESCRIPTION
  Path of an alert: KQL query (kqldb_ama17, functions in src/fabric/kqldb_ama17/DatabaseSchema.kql, section Alerts) ->
  Activator rule -> pipeline pl_trigger_agent -> notebook nb_run_agent -> managed private endpoint mpe-func-agentrun ->
  POST /api/runs (or /api/runs/window for AQ-03) of the closed runner. The key is read from Key Vault through
  mpe-kv-ama17 by the user who runs the notebook: for a pipeline, its last modified user (the operator who runs Apply).
  pl_daily: nb_silver -> nb_gold -> nb_run_agent (route daily; A-01 runs only for deteriorated areas).
  (none)          Apply, idempotent: create or alter the alert functions (management commands), update nb_run_agent
                  (3e-fabric-run-agent.ps1), create or update pl_trigger_agent, pl_daily and act_ama17 (rules running
                  unless -Stopped); items equal to the deployed definition are left alone (T-37). Also turn on the workspace Spark setting highConcurrency.notebookPipelineRunEnabled
                  (pipeline notebooks share a session per session tag). With -EnableSchedule also the daily schedule of
                  pl_daily (01:30 Tokyo time).
  -Plan           Show what Apply (or -RunDaily) would change (NOCHANGE / ALTER / UPDATE against the deployed definitions). No changes.
  -RunDaily       F-408: run pl_daily now with -Agents (default A-01), wait, print the minutes and the reconciliation of
                  A-01 (Files/runs/<correlationId>.json). Starts real agent runs (inference cost) when areas deteriorated.
  -Verify         Read-only: functions, pipelines, Activator definition (4 sources, 4 running rules, action on
                  pl_trigger_agent), schedule. With -Since: pl_trigger_agent runs per minute (at most 10) and, per
                  -Scenario, S3/S4 event to alert within 5 minutes or S1 no alert. Exit code 1 on failure.
  Fabric items are not Azure resources and carry no tags.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [switch]$Plan,
  [Parameter(ParameterSetName = 'RunDaily')][switch]$RunDaily,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [Parameter(ParameterSetName = 'Apply')][switch]$EnableSchedule,
  [Parameter(ParameterSetName = 'Apply')][switch]$Stopped,
  [Parameter(ParameterSetName = 'Apply')][switch]$SkipActivator,
  [ValidatePattern('^A-0[1-5](,A-0[1-5])*$')][string]$Agents = 'A-01',
  [ValidatePattern('^$|^[A-Za-z0-9._:-]{1,100}$')][string]$CorrelationId = '',
  [string]$Since = '',
  [ValidateSet('', 'S1', 'S3', 'S4')][string]$Scenario = '',
  [string]$ScheduleEnd = '2027-03-31T00:00:00Z',
  [string]$WorkspaceName = 'ws-ama17-dev-inc',
  [string]$LakehouseName = 'lh_ama17',
  [string]$DatabaseName = 'kqldb_ama17',
  [string]$ActivatorName = 'act_ama17',
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
& (Join-Path $PSScriptRoot '..\predeploy\3a-resource-groups.ps1') @context -Verify

$repo = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
$python = Join-Path $repo '.venv\Scripts\python.exe'
$fabric = 'https://api.fabric.microsoft.com/v1'
$token = az account get-access-token --resource https://api.fabric.microsoft.com --query accessToken -o tsv --only-show-errors
if ($LASTEXITCODE -ne 0 -or -not $token) { throw 'Cannot get a Fabric token.' }
$pipelines = [ordered]@{ pl_trigger_agent = 'AMA-17 alert launch: Activator -> nb_run_agent -> POST /runs (T-20, D-33)'
  pl_daily = 'AMA-17 daily processing: nb_silver -> nb_gold -> nb_run_agent daily (T-20, F-403/F-404/F-408)' }

function Invoke-Fabric([string]$Method, [string]$Path, [object]$Body, [switch]$Raw) {
  $request = @{ Uri = "$fabric/$Path"; Method = $Method; Headers = @{ Authorization = 'Bearer ' + $token }; SkipHttpErrorCheck = $true; TimeoutSec = 120 }
  if ($null -ne $Body) { $request.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 40)); $request.ContentType = 'application/json' }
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

function Get-FabricItem([string]$Type, [string]$Name) {
  @((Invoke-Fabric 'Get' "workspaces/$ws/items?type=$Type" $null).value | Where-Object displayName -eq $Name) | Select-Object -First 1
}

function Invoke-Kusto([string]$Kind, [string]$Text) {
  $kustoToken = az account get-access-token --resource https://kusto.kusto.windows.net --query accessToken -o tsv --only-show-errors
  $body = @{ db = $database.id; csl = $Text } | ConvertTo-Json
  $response = Invoke-WebRequest -Uri "$($database.properties.queryServiceUri)/v1/rest/$Kind" -Method Post -Body ([Text.Encoding]::UTF8.GetBytes($body)) `
    -ContentType 'application/json' -Headers @{ Authorization = 'Bearer ' + $kustoToken } -SkipHttpErrorCheck -TimeoutSec 120
  if ([int]$response.StatusCode -ge 300) { throw "Kusto $Kind failed: HTTP $([int]$response.StatusCode) $($response.Content)" }
  $table = ([string]$response.Content | ConvertFrom-Json -DateKind String).Tables[0]
  $columns = @($table.Columns | ForEach-Object ColumnName)
  foreach ($row in $table.Rows) {
    $item = [ordered]@{}
    for ($i = 0; $i -lt $columns.Count; $i++) { $item[$columns[$i]] = $row[$i] }
    [pscustomobject]$item
  }
}

function Get-AlertFunctions {
  # The `.create-or-alter function with (folder = 'alerts' ...` blocks of DatabaseSchema.kql, one management command each.
  $lines = Get-Content -LiteralPath (Join-Path $repo 'src\fabric\kqldb_ama17\DatabaseSchema.kql')
  $blocks = @(); $current = $null
  foreach ($line in $lines) {
    if ($line -match "^\.create-or-alter function with \(folder = 'alerts'.*?\) (\w+)\(") { $current = @{ Name = $Matches[1]; Text = @($line) }; continue }
    if ($null -ne $current) {
      $current.Text += $line
      if ($line -eq '}') { $blocks += [pscustomobject]@{ Name = $current.Name; Command = ($current.Text -join "`n") }; $current = $null }
    }
  }
  return $blocks
}

function Get-PipelineDefinition([string]$Name) {
  $text = Get-Content -Raw -LiteralPath (Join-Path $repo "src\fabric\$Name\pipeline-content.json")
  foreach ($k in $ids.Keys) { $text = $text.Replace("{{$k}}", $ids[$k]) }
  if ($text -match '\{\{\w+\}\}') { throw "$Name has an unresolved placeholder $($Matches[0])" }
  @{ parts = @(@{ path = 'pipeline-content.json'; payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($text)); payloadType = 'InlineBase64' }) }
}

function Get-ActivatorDefinition([string]$PipelineId) {
  $arguments = @((Join-Path $repo 'src\fabric\act_ama17\definition.py'), '--workspace', $ws, '--pipeline', $PipelineId, '--database', $database.id)
  if ($Stopped) { $arguments += '--stopped' }
  $json = (& $python @arguments) -join "`n"
  if ($LASTEXITCODE -ne 0) { throw 'Cannot build the Activator definition.' }
  @{ parts = @(@{ path = 'ReflexEntities.json'; payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json)); payloadType = 'InlineBase64' }) }
}

function Get-RunRecord([string]$Id) {
  $storageToken = az account get-access-token --resource https://storage.azure.com --query accessToken -o tsv --only-show-errors
  $uri = "https://onelake.dfs.fabric.microsoft.com/$ws/$($lakehouse.id)/Files/runs/$Id.json"
  $response = Invoke-WebRequest -Uri $uri -Headers @{ Authorization = 'Bearer ' + $storageToken; 'x-ms-version' = '2023-11-03' } -SkipHttpErrorCheck
  if ([int]$response.StatusCode -ne 200) { return $null }
  $content = $response.Content
  if ($content -is [byte[]]) { $content = [Text.Encoding]::UTF8.GetString($content) }
  return $content | ConvertFrom-Json -DateKind String
}

function ConvertTo-UtcTime([string]$Text) {
  # Fabric job instances give startTimeUtc / endTimeUtc without a zone ("2026-11-06T13:48:29.5987753"). A plain Parse
  # reads them as local time and shifts them by the PC's offset (T-37, 2026-11-06): read every time as UTC.
  [datetime]::Parse($Text, [Globalization.CultureInfo]::InvariantCulture,
    [Globalization.DateTimeStyles]::AdjustToUniversal -bor [Globalization.DateTimeStyles]::AssumeUniversal)
}

function Get-JobRuns([string]$ItemId) {
  @((Invoke-Fabric 'Get' "workspaces/$ws/items/$ItemId/jobs/instances" $null).value)
}

$workspace = @((Invoke-Fabric 'Get' 'workspaces' $null).value | Where-Object displayName -eq $WorkspaceName) | Select-Object -First 1
if (-not $workspace) { throw "Workspace $WorkspaceName not found." }
$ws = $workspace.id
$lakehouse = Get-FabricItem 'Lakehouse' $LakehouseName
$database = @((Invoke-Fabric 'Get' "workspaces/$ws/kqlDatabases" $null).value | Where-Object displayName -eq $DatabaseName) | Select-Object -First 1
if (-not $lakehouse -or -not $database) { throw "Lakehouse $LakehouseName or KQL database $DatabaseName not found; run 3e-fabric-items.ps1 first." }
$notebooks = @{}
foreach ($n in 'nb_silver', 'nb_gold', 'nb_run_agent') { $notebooks[$n] = Get-FabricItem 'Notebook' $n }
$existing = @{}
foreach ($p in $pipelines.Keys) { $existing[$p] = Get-FabricItem 'DataPipeline' $p }
$activator = Get-FabricItem 'Reflex' $ActivatorName
$functions = Get-AlertFunctions
$shown = @(Invoke-Kusto 'mgmt' '.show functions')
$present = @($shown | ForEach-Object Name)

# T-37: compare with what is deployed, so that -Plan shows only real differences and Apply leaves the rest alone.
function Get-DeployedPart([string]$ItemId, [string]$Path) {
  $definition = Invoke-Fabric 'Post' "workspaces/$ws/items/$ItemId/getDefinition" $null
  $part = @($definition.definition.parts | Where-Object path -eq $Path)[0]
  if (-not $part) { return $null }
  [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($part.payload))
}
function Get-LocalPart([hashtable]$Definition) { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Definition.parts[0].payload)) }
function ConvertTo-Canonical($Value) {
  # Fabric returns the same definition with object keys in another order (Activator, 2026-11-06): sort the keys.
  if ($Value -is [System.Management.Automation.PSCustomObject]) {
    $sorted = [ordered]@{}
    foreach ($name in ($Value.PSObject.Properties.Name | Sort-Object -CaseSensitive)) { $sorted[$name] = ConvertTo-Canonical $Value.$name }
    return $sorted
  }
  if ($Value -is [System.Collections.IList]) { return ,@($Value | ForEach-Object { ConvertTo-Canonical $_ }) }
  return $Value
}
function Test-SameJson([string]$A, [string]$B) {
  if (-not $A -or -not $B) { return $false }
  $canonical = { param($s) ConvertTo-Canonical ($s | ConvertFrom-Json -DateKind String -NoEnumerate) | ConvertTo-Json -Depth 60 -Compress }
  (& $canonical $A) -eq (& $canonical $B)
}
function Test-SameFunction($Function) {
  $deployed = @($shown | Where-Object Name -eq $Function.Name)[0]
  if (-not $deployed) { return $false }
  $local = $Function.Command.Substring($Function.Command.IndexOf('{'))
  ($local -replace '\s', '') -eq ([string]$deployed.Body -replace '\s', '')
}
function Get-Ids {
  @{ WORKSPACE_ID = $ws; NB_SILVER_ID = $notebooks['nb_silver'].id; NB_GOLD_ID = $notebooks['nb_gold'].id; NB_RUN_AGENT_ID = $notebooks['nb_run_agent'].id }
}

# ---- F-408: the immediate daily run --------------------------------------------------------------------------------
if ($RunDaily) {
  if (-not $CorrelationId) { $CorrelationId = "f408-$(Get-Date -AsUTC -Format 'yyyyMMddHHmmss')" }
  $summary = "pl_daily agents=$Agents correlation_id=$CorrelationId (nb_silver -> nb_gold -> nb_run_agent daily)"
  if ($Plan) { Write-Host "RUN      $summary; the agents run (inference cost) for deteriorated areas or candidates only"; return }
  if (-not $existing['pl_daily']) { throw 'pl_daily not found; run Apply first.' }
  $body = @{ executionData = @{ parameters = @{ agents = $Agents; correlation_id = $CorrelationId } } }
  $response = Invoke-Fabric 'Post' "workspaces/$ws/items/$($existing['pl_daily'].id)/jobs/instances?jobType=Pipeline" $body -Raw
  if ([int]$response.StatusCode -ne 202) { throw "Cannot start pl_daily: HTTP $([int]$response.StatusCode) $($response.Content)" }
  $location = [string]$response.Headers['Location']
  $started = Get-Date
  Write-Host "Running $summary ..."
  do {
    Start-Sleep -Seconds 20
    # Take the token again: the one from the start can expire during the run, and a 401 would read as InProgress.
    $token = az account get-access-token --resource https://api.fabric.microsoft.com --query accessToken -o tsv --only-show-errors
    $state = ([string](Invoke-WebRequest -Uri $location -Headers @{ Authorization = 'Bearer ' + $token } -SkipHttpErrorCheck).Content | ConvertFrom-Json -DateKind String -ErrorAction SilentlyContinue)
    # A poll can answer without a status (transient error body, 2026-11-06): keep waiting instead of failing.
    if (-not $state -or -not $state.PSObject.Properties['status']) { $state = [pscustomobject]@{ status = 'InProgress'; failureReason = $null } }
  } while ($state.status -in 'NotStarted', 'InProgress' -and ((Get-Date) - $started).TotalMinutes -lt 60)
  $minutes = [math]::Round(((Get-Date) - $started).TotalMinutes, 1)
  if ($state.status -ne 'Completed') { throw "pl_daily ended $($state.status) after $minutes min: $($state.failureReason | ConvertTo-Json -Compress -Depth 5)" }
  Write-Host "pl_daily completed in $minutes min (NFR-01: at most 30 min)"
  $record = Get-RunRecord $CorrelationId
  if (-not $record) { throw "No record Files/runs/$CorrelationId.json" }
  foreach ($call in $record.calls) {
    $r = $call.response
    $counts = if ($r.PSObject.Properties['counts']) { $r.counts | ConvertTo-Json -Compress } else { '' }
    Write-Host "LAUNCH   $($call.request.agent) HTTP $($call.status) in $($call.seconds) s $counts"
    if ($call.request.agent -eq 'A-01' -and $r.PSObject.Properties['record']) {
      Write-Host "RECORD   A-01 reconciliation (L4, no approval): $($r.record | ConvertTo-Json -Compress -Depth 5)"
    }
  }
  return
}

# ---- Plan ------------------------------------------------------------------------------------------------------------
if ($Plan) {
  Write-Host "Workspace $WorkspaceName ($ws), KQL database $DatabaseName ($($database.id))"
  foreach ($f in $functions) { Write-Host "$(if ($f.Name -notin $present) { 'CREATE  ' } elseif (Test-SameFunction $f) { 'NOCHANGE' } else { 'ALTER   ' }) KQL function $($f.Name) (folder alerts)" }
  & (Join-Path $PSScriptRoot '3e-fabric-run-agent.ps1') @context -Plan
  $ids = Get-Ids
  foreach ($p in $pipelines.Keys) {
    $same = $existing[$p] -and $notebooks['nb_run_agent'] -and (Test-SameJson (Get-DeployedPart $existing[$p].id 'pipeline-content.json') (Get-LocalPart (Get-PipelineDefinition $p)))
    Write-Host "$(if (-not $existing[$p]) { 'CREATE  ' } elseif ($same) { 'NOCHANGE' } else { 'UPDATE  ' }) pipeline $p (src/fabric/$p/pipeline-content.json)"
  }
  $runs = if ($Stopped) { 'stopped' } else { 'running' }
  $same = $activator -and $existing['pl_trigger_agent'] -and (Test-SameJson (Get-DeployedPart $activator.id 'ReflexEntities.json') (Get-LocalPart (Get-ActivatorDefinition $existing['pl_trigger_agent'].id)))
  Write-Host "$(if (-not $activator) { 'CREATE  ' } elseif ($SkipActivator) { 'SKIP    ' } elseif ($same) { 'NOCHANGE' } else { 'UPDATE  ' }) Activator $ActivatorName (src/fabric/act_ama17/definition.py: 4 KQL sources on $DatabaseName, rules rule_outage/rule_tamper/rule_lowcredit/rule_drop $runs -> pl_trigger_agent)"
  # A-05 is back in the daily run: the mock sets lastNoticeAt from the data time of each snapshot (T-70).
  if ($EnableSchedule) { Write-Host "SCHEDULE pl_daily daily 01:30 Tokyo Standard Time until $ScheduleEnd (agents A-01,A-02,A-03,A-05)" }
  else { Write-Host 'SKIP     pl_daily schedule (add -EnableSchedule)' }
  $hc = [bool](Invoke-Fabric 'Get' "workspaces/$ws/spark/settings" $null).highConcurrency.notebookPipelineRunEnabled
  Write-Host "$(if ($hc) { 'OK      ' } else { 'UPDATE  ' }) workspace Spark setting highConcurrency.notebookPipelineRunEnabled $hc -> True (session tags ama17_agent, ama17_daily)"
  Write-Host 'THEN     -Verify; -RunDaily (F-408); scenarios with -Verify -Since <UTC> -Scenario S1|S3|S4'
  return
}

# ---- Verify ----------------------------------------------------------------------------------------------------------
if ($Verify) {
  $failed = $false
  function Check([bool]$Ok, [string]$Message) { if ($Ok) { Write-Host "OK  $Message" } else { Write-Host "NG  $Message"; $script:failed = $true } }
  $missing = @($functions | Where-Object { $_.Name -notin $present } | ForEach-Object Name)
  Check ($missing.Count -eq 0) "KQL alert functions $($functions.Count - $missing.Count)/$($functions.Count)$(if ($missing) { " missing: $($missing -join ', ')" })"
  foreach ($p in $pipelines.Keys) { Check ([bool]$existing[$p]) "pipeline $p exists" }
  Check ([bool]$activator) "Activator $ActivatorName exists"
  if ($activator -and $existing['pl_trigger_agent']) {
    $definition = Invoke-Fabric 'Post' "workspaces/$ws/items/$($activator.id)/getDefinition" $null
    $part = @($definition.definition.parts | Where-Object path -eq 'ReflexEntities.json')[0]
    $entities = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($part.payload)) | ConvertFrom-Json -DateKind String
    $sources = @($entities | Where-Object type -eq 'kqlSource-v1')
    $rules = @($entities | Where-Object { $_.type -eq 'timeSeriesView-v1' -and $_.payload.definition.type -eq 'Rule' })
    $running = @($rules | Where-Object { $_.payload.definition.PSObject.Properties['settings'] -and $_.payload.definition.settings.shouldRun })
    $actions = @($entities | Where-Object { $_.type -eq 'fabricItemAction-v1' -and $_.payload.fabricItem.itemId -eq $existing['pl_trigger_agent'].id })
    Check ($sources.Count -eq 4) "Activator KQL sources $($sources.Count)/4: $(($sources | ForEach-Object { "$($_.payload.name) every $($_.payload.runSettings.executionIntervalInSeconds) s" }) -join '; ')"
    Check ($running.Count -eq 4) "Activator rules running $($running.Count)/4 ($(($rules | ForEach-Object { $_.payload.name }) -join ', '))"
    Check ($actions.Count -eq 1) 'Activator action starts pl_trigger_agent'
  }
  if ($existing['pl_daily']) {
    $schedules = @((Invoke-Fabric 'Get' "workspaces/$ws/items/$($existing['pl_daily'].id)/jobs/Pipeline/schedules" $null).value)
    $daily = @($schedules | Where-Object { $_.enabled -and $_.configuration.type -eq 'Daily' -and '01:30' -in @($_.configuration.times) })
    Check ($daily.Count -ge 1) "pl_daily schedule: $(if ($schedules) { ($schedules | ForEach-Object { "enabled=$($_.enabled) $($_.configuration | ConvertTo-Json -Compress)" }) -join '; ' } else { 'none' })"
  }
  $hc = [bool](Invoke-Fabric 'Get' "workspaces/$ws/spark/settings" $null).highConcurrency.notebookPipelineRunEnabled
  Check $hc "workspace Spark setting highConcurrency.notebookPipelineRunEnabled = $hc"
  if ($Since -and $existing['pl_trigger_agent']) {
    $from = ConvertTo-UtcTime $Since
    $runs = @(Get-JobRuns $existing['pl_trigger_agent'].id | Where-Object { $_.startTimeUtc -and (ConvertTo-UtcTime $_.startTimeUtc) -ge $from } |
        Sort-Object { $_.startTimeUtc })
    $perMinute = @($runs | Group-Object { (ConvertTo-UtcTime $_.startTimeUtc).ToString('yyyy-MM-ddTHH:mm') })
    $peak = if ($perMinute.Count) { [int]($perMinute | Measure-Object Count -Maximum).Maximum } else { 0 }
    Check ($peak -le 10) "pl_trigger_agent runs since $($from.ToString('o')): $($runs.Count), at most $peak in one minute (target 10; Activator limit 50)"
    foreach ($r in $runs) { Write-Host "INFO   run $($r.id) $($r.status) start $($r.startTimeUtc) end $($r.endTimeUtc)" }
    $iso = $from.ToString('yyyy-MM-ddTHH:mm:ssZ')
    if ($Scenario -eq 'S1') {
      Check ($runs.Count -eq 0) "S1: no alert since $iso"
      if ($CorrelationId) {
        $record = Get-RunRecord $CorrelationId
        $a01 = if ($record) { @($record.calls | Where-Object { $_.request.agent -eq 'A-01' }) | Select-Object -First 1 } else { $null }
        $ok = $a01 -and $a01.status -eq 200 -and $a01.response.status -eq 'done'
        Check $ok "S1: immediate run $CorrelationId reconciled (A-01 $(if ($a01) { "HTTP $($a01.status)" } else { 'no record' }))"
        if ($ok) {
          $rec = $a01.response.record
          Check (@($rec.thresholdExceeded).Count -gt 0) "S1: threshold exceedance recorded for $(@($rec.thresholdExceeded).Count) of $($rec.assets) areas (gold date $($rec.goldDate))"
          Check ([int]$a01.response.counts.registered -eq 0 -and @($rec.deteriorated).Count -eq 0) "S1: no deteriorated area, no proposal (registered $($a01.response.counts.registered))"
        }
      }
    }
    if ($Scenario -in 'S3', 'S4') {
      $rule = if ($Scenario -eq 'S3') { "eventType in ('MAGNETIC_TAMPER', 'COVER_OPEN') and meterId == 'MTR-0001'" } else { "eventType == 'POWER_OUTAGE'" }
      $event = @(Invoke-Kusto 'query' @"
let ev = MeterEvents | where ingestion_time() >= datetime($iso) and $rule
    | extend ingested = ingestion_time() | summarize arg_min(ingested, occurredAt, batchId);
ev | join kind=inner (RawIngest | where ingestion_time() >= datetime($iso) and dataType == 'events' | summarize enqueued = min(EventEnqueuedUtcTime) by batchId) on batchId
| project ingested = IsoUtc(ingested), occurred = IsoUtc(occurredAt), enqueued = IsoUtc(enqueued)
"@)
      if (-not $event -or -not $event[0].ingested) { Check $false "${Scenario}: no matching event in MeterEvents since $iso" }
      else {
        $arrived = ConvertTo-UtcTime $event[0].enqueued
        $alert = @($runs | Where-Object { (ConvertTo-UtcTime $_.startTimeUtc) -ge $arrived.AddMinutes(-1) }) | Select-Object -First 1
        if (-not $alert) { Check $false "${Scenario}: no pl_trigger_agent run after the event (Event Hubs $($event[0].enqueued))" }
        else {
          $seconds = ((ConvertTo-UtcTime $alert.startTimeUtc) - $arrived).TotalSeconds
          Check ($seconds -le 300) ("{0}: event (Event Hubs {1}, queryable {2}, data time {3}) to alert (pl_trigger_agent start {4}) {5:N0} s; limit 300 s" -f $Scenario, $event[0].enqueued, $event[0].ingested, $event[0].occurred, $alert.startTimeUtc, $seconds)
          if ($alert.endTimeUtc) {
            Write-Host ("INFO   {0}: alert to launch answered (pl_trigger_agent end {1}) {2:N0} s, including the Spark start" -f $Scenario, $alert.endTimeUtc, ((ConvertTo-UtcTime $alert.endTimeUtc) - (ConvertTo-UtcTime $alert.startTimeUtc)).TotalSeconds)
          }
        }
      }
    }
  }
  if ($failed) { throw 'Alert verification failed. See NG results above.' }
  Write-Host 'OK  all checks passed'
  return
}

# ---- Apply -----------------------------------------------------------------------------------------------------------
foreach ($f in $functions) {
  if (Test-SameFunction $f) { Write-Host "Unchanged KQL function $($f.Name)"; continue }
  Invoke-Kusto 'mgmt' $f.Command | Out-Null
  Write-Host "Applied KQL function $($f.Name)"
}
& (Join-Path $PSScriptRoot '3e-fabric-run-agent.ps1') @context
$notebooks['nb_run_agent'] = Get-FabricItem 'Notebook' 'nb_run_agent'
foreach ($n in $notebooks.Keys) { if (-not $notebooks[$n]) { throw "Notebook $n not found; run 3e-fabric-notebooks.ps1 / 3e-fabric-run-agent.ps1 first." } }
$ids = Get-Ids
foreach ($p in $pipelines.Keys) {
  $definition = Get-PipelineDefinition $p
  if ($existing[$p] -and (Test-SameJson (Get-DeployedPart $existing[$p].id 'pipeline-content.json') (Get-LocalPart $definition))) {
    Write-Host "Unchanged pipeline $p"
  } elseif ($existing[$p]) {
    Write-Host "Updating pipeline $p ..."
    Invoke-Fabric 'Post' "workspaces/$ws/items/$($existing[$p].id)/updateDefinition" @{ definition = $definition } | Out-Null
  } else {
    Write-Host "Creating pipeline $p ..."
    Invoke-Fabric 'Post' "workspaces/$ws/items" @{ displayName = $p; type = 'DataPipeline'; description = $pipelines[$p]; definition = $definition } | Out-Null
    $existing[$p] = Get-FabricItem 'DataPipeline' $p
  }
}
if ($EnableSchedule) {
  $path = "workspaces/$ws/items/$($existing['pl_daily'].id)/jobs/Pipeline/schedules"
  $schedule = @{ enabled = $true; configuration = @{ type = 'Daily'; times = @('01:30'); localTimeZoneId = 'Tokyo Standard Time'
      startDateTime = (Get-Date -AsUTC).Date.AddDays(1).ToString('yyyy-MM-ddTHH:mm:ssZ'); endDateTime = $ScheduleEnd } }
  if (@((Invoke-Fabric 'Get' $path $null).value).Count -eq 0) {
    Invoke-Fabric 'Post' $path $schedule | Out-Null
    Write-Host 'Created the pl_daily schedule (daily 01:30 Tokyo Standard Time).'
  } else { Write-Host 'pl_daily already has a schedule; unchanged.' }
}
if (-not [bool](Invoke-Fabric 'Get' "workspaces/$ws/spark/settings" $null).highConcurrency.notebookPipelineRunEnabled) {
  Invoke-Fabric 'Patch' "workspaces/$ws/spark/settings" @{ highConcurrency = @{ notebookPipelineRunEnabled = $true } } | Out-Null
  Write-Host 'Enabled high concurrency for pipelines running notebooks (workspace Spark setting).'
}
if ($SkipActivator) { Write-Host "Skipped the Activator $ActivatorName definition (-SkipActivator)."; return }
$definition = Get-ActivatorDefinition $existing['pl_trigger_agent'].id
if ($activator -and (Test-SameJson (Get-DeployedPart $activator.id 'ReflexEntities.json') (Get-LocalPart $definition))) {
  Write-Host "Unchanged Activator $ActivatorName"
} elseif ($activator) {
  Write-Host "Updating Activator $ActivatorName ..."
  Invoke-Fabric 'Post' "workspaces/$ws/items/$($activator.id)/updateDefinition" @{ definition = $definition } | Out-Null
} else {
  Write-Host "Creating Activator $ActivatorName ..."
  # Create with a definition answers "importArtifactRequest field is required" (2026-11-06): create empty, then update.
  Invoke-Fabric 'Post' "workspaces/$ws/items" @{ displayName = $ActivatorName; type = 'Reflex'; description = 'AMA-17 alerts AQ-01..AQ-04 -> pl_trigger_agent (T-20)' } | Out-Null
  $activator = Get-FabricItem 'Reflex' $ActivatorName
  Invoke-Fabric 'Post' "workspaces/$ws/items/$($activator.id)/updateDefinition" @{ definition = $definition } | Out-Null
}
Write-Host 'Done. Next: -Verify (the Activator definition), then -RunDaily and the scenarios.'
