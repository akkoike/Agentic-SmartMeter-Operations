<#
.SYNOPSIS
  T-35 E2E (06-tasks.md): S2, S2' and S3, latency (NFR-01), closed network (spec AC-02, AC-03) and the trace of one
  proposal (AC-05). Run records go to tests/integration/e2e/runs/ (Git-ignored); a sanitized summary goes to
  tests/integration/e2e/records/.

.DESCRIPTION
  -Plan      Time table from -Start (default: the next 00:30Z), clashes with the daily jobs (pl_daily 16:30Z, mock custpush
             18:30Z), what each step changes in Azure and Fabric, the user steps and the irreversible operations. No changes.
  -Run       CHANGES the demo environment (only after the user approved the plan): injects -Scenario on the mock HES/MDMS
             screen (POST /scenarios/<name>/activate), waits for the event in the Eventhouse, the Activator run of
             pl_trigger_agent and the run record of nb_run_agent, then clears the scenario (POST /scenarios/clear, also on
             failure). The real agent runs (inference cost) and registers proposals for review. For S2 (and S2') it then
             waits for the user's decision on the review screen and, after an approval, for the mock's answers.
  -Verify    Read only. -Part:
               Ready     the environment is ready for -Run (ops scripts -Verify, alerts, mock screen idle in normal mode)
               Closed    AC-02 and AC-03: Foundry, Application Insights, Event Hubs, Fabric capacity and workspaces, the
                         Event Hubs private endpoint connections, 3a-deploy.ps1 -Verify (Azure Policy compliance), and no
                         connection from Azure to the mock side (ingress, HTTP logs of the mock screen, dependencies,
                         APIM backends, peerings, role assignments)
               Scenario  the checks of -Scenario for the injection at -Since (what -Run checks, without waiting)
               Trace     AC-05 for -ProposalId: launch -> run -> proposal -> decision -> mock answers
               Latency   NFR-01: batch to queryable per interval since -Since, event to alert of the scenario records of
                         -RunId, pl_daily durations over -Days
  Exit code 1 when a check fails.
#>
[CmdletBinding(DefaultParameterSetName = 'Verify')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Plan')][switch]$Plan,
  [Parameter(ParameterSetName = 'Plan')][string]$Start = '',
  [Parameter(ParameterSetName = 'Run')][switch]$Run,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [Parameter(ParameterSetName = 'Verify')][ValidateSet('Ready', 'Closed', 'Scenario', 'Trace', 'Latency')][string]$Part = 'Ready',
  [ValidateSet('', 'S2', 'S2p', 'S3', 'S4', 'S5', 'S6')][string]$Scenario = '',
  [string]$Since = '',
  [ValidatePattern('^$|^PRP-\d{8}-[0-9A-F]{12}$')][string]$ProposalId = '',
  [ValidatePattern('^$|^[0-9a-f]{32}$')][string]$TraceId = '',
  [hashtable]$ProposalTypes = @{},
  [ValidatePattern('^[A-Za-z0-9-]{1,40}$')][string]$RunId = (Get-Date -AsUTC -Format 'yyyyMMdd'),
  [ValidatePattern('^T-\d{2}$')][string]$Task = 'T-35',  # prefix of the public summary in records/ (T-39 runs S1 to S7)
  [ValidateRange(1, 14)][int]$Days = 3,
  [ValidateRange(0, 180)][int]$EventTimeoutMinutes = 0,  # 0: the scenario's EventMinutes (S6: 120)
  [ValidatePattern('^$|^e2e-[a-z0-9]+-\d{12}$')][string]$CorrelationId = '',  # -Verify -Part Scenario of a daily scenario (S5)
  [ValidateRange(0, 120)][int]$DecisionTimeoutMinutes = 30,
  [switch]$SkipSubVerify,
  [string]$ExpectedFabricLocation = 'centralindia',
  [string]$WorkspaceName = 'ws-ama17-dev-inc',
  [string]$LegacyWorkspaceName = 'ws-ama17-dev',
  [string]$LegacyCapacityName = 'fcama17devins001',
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '..\..\..\infra\scripts\lib\ops-common.ps1')
. (Join-Path $PSScriptRoot 'E2E.Common.ps1')

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
$repo = $script:AmaRepo
$scripts = Join-Path $repo 'infra\scripts'
$outRoot = if ($env:AMA17_E2E_OUT) { $env:AMA17_E2E_OUT } else { $PSScriptRoot }
$script:Checks = [System.Collections.Generic.List[object]]::new()
function Add-Check([bool]$Ok, [string]$Id, [string]$Text) {
  $c = New-E2ECheck $Ok $Id $Text
  $script:Checks.Add($c)
  Write-Host "$(if ($Ok) { 'OK ' } else { 'NG ' }) $Id $Text"
}

Assert-AmaContext @context

# ---- Plan (no Azure call besides the context) ----------------------------------------------------------------------------
if ($Plan) {
  $from = if ($Start) { ConvertTo-E2EUtc $Start } else { Get-E2ENextStart (Get-E2ENow) }
  $table = @(Get-E2ETimetable $from)
  $end = $table[-1].End
  Write-Host "PLAN T-35 E2E from $(Format-E2EUtc $from) to $(Format-E2EUtc $end) (UTC; JST = UTC+9, IST = UTC+5:30)"
  foreach ($s in $table) {
    Write-Host ("  {0,-6} {1:HH\:mm}-{2:HH\:mm}Z {3,4} min {4}{5}" -f $s.Id, $s.Start, $s.End, $s.Minutes, $(if ($s.User) { '[USER] ' } else { '' }), $s.Title)
  }
  $hits = @(Test-E2EWindow $from $end)
  if ($hits) { foreach ($h in $hits) { Write-Host "CLASH  $($h.Name) $(Format-E2EUtc $h.From) .. $(Format-E2EUtc $h.To): choose another -Start" } }
  else { Write-Host 'WINDOW free of pl_daily (16:30Z) and the mock custpush job (18:30Z)' }
  Write-Host @'
CHANGES in Azure and Fabric (only by -Run and demo-reset.ps1, after approval):
  mock screen      POST /scenarios/<name>/activate, POST /scenarios/clear (mock Table storage: active scenario; normal mode only)
  mock jobs        metersim/hespush generate and send the scenario intervals (APIM -> Event Hubs -> Eventhouse, Bronze)
  Fabric           Activator act_ama17 starts pl_trigger_agent -> nb_run_agent (Spark) -> runner (A-03 x2, A-02): inference
                   cost, proposals registered pending_review (ledger + WORM), run records Files/runs/<correlationId>.json
  user             review screen decisions (approve S2, reject S2' proposals); hespull fetches the approved one and answers
                   received + executed (ledger + WORM)
  demo-reset.ps1   nb_reset (open proposals -> expired/failed, limit rows, scenario intervals deleted and rebuilt), mock reset,
                   nb_backfill, custpush + 20 min, pl_daily (A-01): see infra/scripts/ops/README.md
IRREVERSIBLE: decisions and mock answers (WORM, cannot be reopened), inference cost, Eventhouse soft delete in nb_reset,
  deleted mock rows. Not used: accelerated mode (keeps the data clock on real time), deployments, access windows.
DO NOT run during: T-68 deployments (3b-app-code.ps1 opens the Functions temporarily), pl_daily 16:30Z, custpush 18:30Z.
'@
  return
}

# ---- shared readers --------------------------------------------------------------------------------------------------------
$outputs = Read-AmaJson -Env $Env -File 'outputs.json'
$fabricOut = Read-AmaJson -Env $Env -File 'fabric.json'
$rxGroup = Get-ResourceGroupOf (Get-AmaValue $outputs 'rxLogAnalyticsId')
$mockGroup = Get-ResourceGroupOf (Get-AmaValue $outputs 'mockEnvironmentId')
$ws = Get-AmaValue $fabricOut 'workspaceId'
$script:LaIds = @{}

function Get-LaCustomerId([string]$ResourceId) {
  if (-not $script:LaIds.ContainsKey($ResourceId)) {
    $id = az monitor log-analytics workspace show --ids $ResourceId --query customerId -o tsv --only-show-errors 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $id) { throw "Cannot read the Log Analytics workspace $(($ResourceId -split '/')[-1])." }
    $script:LaIds[$ResourceId] = [string]$id
  }
  return $script:LaIds[$ResourceId]
}

function Invoke-Logs([string]$Query, [switch]$Mock) {
  # KQL in Log Analytics (Application Insights tables of the receiving side, or the mock side). Strings use single quotes
  # and the query goes on one line: az on Windows is a batch wrapper that drops double quotes and everything after a newline.
  $id = Get-LaCustomerId $(if ($Mock) { Get-AmaValue $outputs 'mockLogAnalyticsId' } else { Get-AmaValue $outputs 'rxLogAnalyticsId' })
  $line = ConvertTo-E2EOneLine $Query
  $json = az monitor log-analytics query -w $id --analytics-query $line -o json --only-show-errors 2>$null
  if ($LASTEXITCODE -ne 0) { throw "Log Analytics query failed: $line" }
  if (-not $json) { return @() }
  return @(($json | Out-String) | ConvertFrom-Json)
}

function Invoke-Kql([string]$Query) {
  $token = az account get-access-token --resource https://kusto.kusto.windows.net --query accessToken -o tsv --only-show-errors
  if ($LASTEXITCODE -ne 0 -or -not $token) { throw 'Cannot get a Kusto token.' }
  $body = @{ db = (Get-AmaValue $fabricOut 'eventhouseDatabase'); csl = $Query } | ConvertTo-Json
  $response = Invoke-WebRequest -Uri "$((Get-AmaValue $fabricOut 'eventhouseUri').TrimEnd('/'))/v1/rest/query" -Method Post -ContentType 'application/json' `
    -Body ([Text.Encoding]::UTF8.GetBytes($body)) -Headers @{ Authorization = 'Bearer ' + $token } -SkipHttpErrorCheck -TimeoutSec 120
  if ([int]$response.StatusCode -ge 300) { throw "Kusto query failed: HTTP $([int]$response.StatusCode)" }
  $table = ([string]$response.Content | ConvertFrom-Json -DateKind String).Tables[0]
  $columns = @($table.Columns | ForEach-Object ColumnName)
  foreach ($row in $table.Rows) {
    $item = [ordered]@{}
    for ($i = 0; $i -lt $columns.Count; $i++) { $item[$columns[$i]] = $row[$i] }
    [pscustomobject]$item
  }
}

function Get-FabricItemId([string]$Type, [string]$Name) {
  $items = Invoke-FabricApi -Token (Get-FabricToken) -Method Get -Path "workspaces/$ws/items?type=$Type"
  $item = @($items.value | Where-Object displayName -eq $Name) | Select-Object -First 1
  if (-not $item) { throw "$Type $Name not found in the workspace." }
  return [string]$item.id
}

function Get-PipelineRuns([string]$Name, [datetime]$From) {
  $id = Get-FabricItemId 'DataPipeline' $Name
  $list = Invoke-FabricApi -Token (Get-FabricToken) -Method Get -Path "workspaces/$ws/items/$id/jobs/instances"
  @($list.value | Where-Object { $_ -and $_.startTimeUtc -and (ConvertTo-E2EUtc $_.startTimeUtc) -ge $From } | Sort-Object { ConvertTo-E2EUtc $_.startTimeUtc })
}

function Get-OneLake([string]$Path, [switch]$List) {
  $token = az account get-access-token --resource https://storage.azure.com --query accessToken -o tsv --only-show-errors
  if ($LASTEXITCODE -ne 0 -or -not $token) { throw 'Cannot get a storage token.' }
  $lakehouse = Get-FabricItemId 'Lakehouse' 'lh_ama17'
  $uri = if ($List) { "https://onelake.dfs.fabric.microsoft.com/$ws`?resource=filesystem&recursive=false&directory=$lakehouse/$Path" }
  else { "https://onelake.dfs.fabric.microsoft.com/$ws/$lakehouse/$Path" }
  $response = Invoke-WebRequest -Uri $uri -Headers @{ Authorization = 'Bearer ' + $token; 'x-ms-version' = '2023-11-03' } -SkipHttpErrorCheck -TimeoutSec 120
  if ([int]$response.StatusCode -eq 404) { return $null }
  if ([int]$response.StatusCode -ge 300) { throw "OneLake GET $Path failed: HTTP $([int]$response.StatusCode)" }
  $content = $response.Content
  if ($content -is [byte[]]) { $content = [Text.Encoding]::UTF8.GetString($content) }
  return ([string]$content | ConvertFrom-Json -DateKind String)
}

function Invoke-Mock([ValidateSet('Get', 'Post')][string]$Method, [string]$Path) {
  # The mock HES/MDMS screen (IP-restricted to the operator). Only the scenario and clear forms are posted (in -Run).
  # Since T-80 the screen also requires Entra ID sign-in in a browser; a script ends on the sign-in page and stops here.
  $fqdn = Get-AmaValue $outputs 'mockScreenFqdn'
  $response = Invoke-WebRequest -Uri "https://$fqdn$Path" -Method $Method -SkipHttpErrorCheck -TimeoutSec 120
  $content = [string]$response.Content
  if ([int]$response.StatusCode -in @(401, 403) -or $content -match 'login\.microsoftonline\.com') {
    throw "The mock HES/MDMS screen requires Entra ID sign-in (T-80; HTTP $([int]$response.StatusCode)): inject and clear scenarios on the screen in a browser."
  }
  [pscustomobject]@{ Status = [int]$response.StatusCode; Content = $content
    Active = $(if ($content -match 'Active scenario:\s*([^<\s]+)') { $Matches[1] } else { '' })
    Mode = $(if ($content -match 'Mode:\s*<strong>(\w+)</strong>') { $Matches[1] } else { '' }) }
}

# ---- observations of a scenario (read only) ---------------------------------------------------------------------------------
function Find-Event([object]$Sc, [datetime]$From) {
  $iso = Format-E2EUtc $From
  $row = @(Invoke-Kql @"
let s = datetime($iso);
MeterEvents | where ingestion_time() >= s and meterId == '$($Sc.Meter)' and eventType == '$($Sc.EventType)'
| extend ingested = ingestion_time() | summarize arg_min(ingested, occurredAt, batchId)
| join kind=inner (RawIngest | where ingestion_time() >= s and dataType == 'events' | summarize enqueued = min(EventEnqueuedUtcTime) by batchId) on batchId
| project ingested = IsoUtc(ingested), occurred = IsoUtc(occurredAt), enqueued = IsoUtc(enqueued)
"@) | Where-Object { $_ -and $_.enqueued } | Select-Object -First 1
  return $row
}

function Find-Alert([datetime]$After) {
  @(Get-PipelineRuns 'pl_trigger_agent' $After.AddMinutes(-1)) | Select-Object -First 1
}

function Find-Launch([object]$Sc, [datetime]$From) {
  $listing = Get-OneLake 'Files/runs' -List
  $paths = if ($listing -and $listing.PSObject.Properties['paths']) { @($listing.paths) } else { @() }
  $name = @(Select-E2ERecordName -Paths $paths -Scenario $Sc -Since $From) | Select-Object -First 1
  if (-not $name) { return $null }
  $record = Get-OneLake "Files/runs/$name.json"
  if (-not $record) { return $null }
  return [pscustomobject]@{ Name = $name; Launch = (Get-E2ELaunch -Record $record -Scenario $Sc) }
}

function Find-Registered([string[]]$Ids, [datetime]$From) {
  $ids = @($Ids | Where-Object { $_ -match '^PRP-\d{8}-[0-9A-F]{12}$' })
  if (-not $ids) { return @() }
  $list = ($ids | ForEach-Object { "'$_'" }) -join ','
  $rows = Invoke-Logs @"
union (AppTraces | where TimeGenerated >= datetime($(Format-E2EUtc $From.AddMinutes(-5))) | project t = Message),
  (AppDependencies | where TimeGenerated >= datetime($(Format-E2EUtc $From.AddMinutes(-5))) | project t = Data)
| where t has '/001-pending_review.json'
| extend id = extract('(PRP-[0-9]{8}-[0-9A-F]{12})', 1, t) | where id in ($list) | distinct id
"@
  return @($rows | ForEach-Object { [string]$_.id })
}

function Find-Span([string]$Name, [string]$Key, [string]$Value, [datetime]$From) {
  Invoke-Logs @"
AppDependencies | where TimeGenerated >= datetime($(Format-E2EUtc $From.AddMinutes(-5))) and Name == '$Name'
| where tostring(Properties['$Key']) == '$Value'
| project TimeGenerated, OperationId, P = tostring(Properties) | order by TimeGenerated asc
"@
}

function Measure-Wait([scriptblock]$Probe, [int]$Minutes, [string]$What, [int]$Seconds = 30) {
  $started = Get-Date
  while ($true) {
    $value = & $Probe
    if ($value) { return $value }
    if (((Get-Date) - $started).TotalMinutes -ge $Minutes) { Write-Host "TIMEOUT $What after $Minutes min"; return $null }
    Write-Host "WAIT    $What ($([int]((Get-Date) - $started).TotalMinutes) min)"
    Start-Sleep -Seconds $Seconds
  }
}

function Find-DailyLaunch([object]$Sc, [string]$Name) {
  # The pl_daily run record of a daily scenario (S5): Files/runs/<correlationId>.json, one call per agent.
  $record = Get-OneLake "Files/runs/$Name.json"
  if (-not $record) { return $null }
  return [pscustomobject]@{ Name = $Name; Launch = (Get-E2ELaunch -Record $record -Scenario $Sc) }
}

function Get-LaunchModelCalls([string]$LaunchId, [datetime]$From) {
  # Model calls (Foundry responses) in the operation of one launch: 0 when every run stopped before the model (S6).
  $span = @(Find-Span 'ama17.launch' 'ama17.launch_id' $LaunchId $From) | Select-Object -First 1
  if (-not $span) { return $null }
  $calls = @(Invoke-Logs "AppDependencies | where TimeGenerated >= datetime($(Format-E2EUtc $From.AddMinutes(-5))) and OperationId == '$($span.OperationId)' and Name has '/openai/v1/responses' | summarize n = count()")
  return $(if ($calls) { [int]$calls[0].n } else { 0 })
}

function Get-ScenarioObservation([object]$Sc, [datetime]$From, [switch]$Wait, [hashtable]$Obs = @{}, [string]$Correlation = '') {
  $obs = $Obs
  if ($Sc.Route -eq 'daily') {
    if (-not $Correlation) { return $obs }
    $found = Find-DailyLaunch $Sc $Correlation
    if ($found) { $obs['RecordName'] = $found.Name; $obs['Launch'] = $found.Launch }
    $since = $From
  } else {
    $minutes = if ($EventTimeoutMinutes) { $EventTimeoutMinutes } else { $Sc.EventMinutes }
    $event = if ($Wait) { Measure-Wait { Find-Event $Sc $From } $minutes "event $($Sc.EventType) of $($Sc.Meter)" } else { Find-Event $Sc $From }
    if (-not $event) { return $obs }
    $obs['EventEnqueued'] = ConvertTo-E2EUtc $event.enqueued
    $obs['EventQueryable'] = ConvertTo-E2EUtc $event.ingested
    $obs['EventDataTime'] = [string]$event.occurred
    $alert = if ($Wait) { Measure-Wait { Find-Alert $obs['EventEnqueued'] } 10 'pl_trigger_agent run' } else { Find-Alert $obs['EventEnqueued'] }
    if (-not $alert) { return $obs }
    $obs['AlertStart'] = ConvertTo-E2EUtc $alert.startTimeUtc
    if ($Wait) {
      $done = Measure-Wait { $r = Find-Alert $obs['EventEnqueued']; if ($r -and $r.status -notin 'NotStarted', 'InProgress') { $r } } 15 'pl_trigger_agent end'
      if ($done) { $alert = $done }
    }
    $obs['AlertStatus'] = [string]$alert.status
    if ($alert.endTimeUtc) { $obs['AlertEnd'] = ConvertTo-E2EUtc $alert.endTimeUtc }
    $found = if ($Wait) { Measure-Wait { Find-Launch $Sc $obs['AlertStart'] } 5 'run record' } else { Find-Launch $Sc $obs['AlertStart'] }
    if ($found) { $obs['RecordName'] = $found.Name; $obs['Launch'] = $found.Launch }
    $since = $obs['AlertStart']
  }
  # @() around the if: a single id would otherwise come out as a string without .Count (StrictMode). A daily launch runs
  # every candidate: only the scenario meter's proposals are followed.
  $ids = @(if ($found -and $found.Launch) {
      if ($Sc.Route -eq 'daily') { $found.Launch.Runs | Where-Object { $_.Meter -eq $Sc.Meter } | ForEach-Object { $_.ProposalIds } }
      else { $found.Launch.ProposalIds } })
  if ($ids) {
    # Application Insights shows the writes a few minutes later.
    if ($Wait) { $null = Measure-Wait { if (@(Find-Registered $ids $since).Count -ge $ids.Count) { $true } } 10 'proposal registration in Application Insights' 60 }
    $obs['Registered'] = @(Find-Registered $ids $since)
  }
  if ($Sc.Key -eq 'S6' -and $found -and $found.Launch) { $obs['ModelCallsOfBlocked'] = Get-LaunchModelCalls $found.Launch.LaunchId $since }
  if ($ProposalTypes.Count) { $obs['ProposalTypes'] = $ProposalTypes }
  return $obs
}

function Test-NotFetched([string[]]$Ids, [datetime]$After) {
  # AC-04: waits for a hespull execution of the mock that starts after $After and succeeds, then reads the mock screen:
  # none of the proposals waiting for approval may be listed under Received proposals.
  $job = (Get-AmaMockJobs -SubscriptionId $SubscriptionId -EnvironmentId (Get-AmaValue $outputs 'mockEnvironmentId'))['hespull']
  $pull = Measure-Wait {
    $list = Invoke-ArmJson get "$($job.Id)/executions" $script:JobsApi -AllowNotFound
    @(@($list.value) | Where-Object { $_ -and $_.properties.status -eq 'Succeeded' -and $_.properties.startTime -and (ConvertTo-E2EUtc $_.properties.startTime) -gt $After }) |
      Sort-Object { [string]$_.properties.startTime } | Select-Object -First 1
  } 12 'a hespull run after the registration' 30
  $content = (Invoke-Mock Get '/').Content
  $listed = @($Ids | Where-Object { $content -match [regex]::Escape($_) })
  return [pscustomobject]@{ Ok = [bool]$pull -and -not $listed; Execution = $(if ($pull) { [string]$pull.name } else { '' })
    EndedAt = $(if ($pull -and $pull.properties.endTime) { Format-E2EUtc $pull.properties.endTime } else { '' }); Listed = $listed }
}

function Get-TraceFound([string]$Id, [datetime]$From, [object]$Observation) {
  $found = @{ TraceId = $TraceId }
  $launch = if ($Observation -and $Observation.ContainsKey('Launch')) { $Observation['Launch'] } else { $null }
  if (-not $launch) {
    # The record that holds the proposal: the newest records written since -Since (AQ-03 window, AQ-02 alert, daily).
    $listing = Get-OneLake 'Files/runs' -List
    $all = if ($listing -and $listing.PSObject.Properties['paths']) { @($listing.paths) } else { @() }
    $paths = @($all | Where-Object { (ConvertFrom-E2EHttpDate $_.lastModified) -ge $From } | Sort-Object { ConvertFrom-E2EHttpDate $_.lastModified })
    foreach ($p in $paths) {
      $name = [IO.Path]::GetFileNameWithoutExtension(([string]$p.name -split '/')[-1])
      $record = Get-OneLake "Files/runs/$name.json"
      foreach ($sc in $script:E2EScenarios.Values) {
        $l = if ($record) { Get-E2ELaunch -Record $record -Scenario $sc } else { $null }
        if ($l -and $Id -in @($l.ProposalIds)) { $launch = $l; $found['RecordName'] = $name; break }
      }
      if ($launch) { break }
    }
  } else { $found['RecordName'] = $Observation['RecordName'] }
  $found['Launch'] = $launch
  if ($launch -and $launch.LaunchId -match '^L-\d{8}-[0-9A-F]{12}$') {
    $span = @(Find-Span 'ama17.launch' 'ama17.launch_id' $launch.LaunchId $From) | Select-Object -First 1
    if ($span) {
      $p = $span.P | ConvertFrom-Json -ErrorAction SilentlyContinue
      $found['LaunchSpan'] = [pscustomobject]@{ OperationId = [string]$span.OperationId; LaunchId = $launch.LaunchId
        CorrelationId = [string]$p.'ama17.correlation_id'; Status = [string]$p.'ama17.status'; Registered = [string]$p.'ama17.registered' }
      $calls = @(Invoke-Logs "AppDependencies | where TimeGenerated >= datetime($(Format-E2EUtc $From.AddMinutes(-5))) and OperationId == '$($span.OperationId)' and Name has '/openai/v1/responses' | summarize n = count()")
      $found['ModelCalls'] = if ($calls) { [int]$calls[0].n } else { 0 }
    }
    $runIds = @($launch.RunIds | Where-Object { $_ -match '^R-\d{8}-[0-9A-F]{12}$' })
    if ($runIds) {
      $list = ($runIds | ForEach-Object { "'$_'" }) -join ','
      $found['RunSpan'] = @(Invoke-Logs "AppDependencies | where TimeGenerated >= datetime($(Format-E2EUtc $From.AddMinutes(-5))) and Name == 'ama17.run' and tostring(Properties['ama17.run_id']) in ($list) | take 1").Count -gt 0
      # The runner's log line per run (same operation, IDs only). The span is missing for runs that reach the model
      # (the distro's rate-limited sampler set a low percentage on it: T-39), so the line is the evidence of the run step.
      $op = if ($found.ContainsKey('LaunchSpan')) { " and OperationId == '$($found['LaunchSpan'].OperationId)'" } else { '' }
      $found['RunLog'] = @(Invoke-Logs "AppTraces | where TimeGenerated >= datetime($(Format-E2EUtc $From.AddMinutes(-5)))$op and Message startswith 'ama17.run ' | extend j = parse_json(substring(Message, 10)) | where tostring(j.runId) in ($list) and Message has '$Id' | take 1").Count -gt 0
    }
  }
  $found['Registered'] = $Id -in @(Find-Registered @($Id) $From)
  $decision = @(Find-Span 'ama17.proposal.decision' 'ama17.proposal_id' $Id $From) | Select-Object -Last 1
  if ($decision) {
    $p = $decision.P | ConvertFrom-Json -ErrorAction SilentlyContinue
    $found['Decision'] = [pscustomobject]@{ Decision = [string]$p.'ama17.decision'; Mode = [string]$p.'ama17.approval_mode'; At = (Format-E2EUtc $decision.TimeGenerated) }
  }
  $found['Acks'] = @(Find-Span 'ama17.proposal.ack' 'ama17.proposal_id' $Id $From | ForEach-Object {
      $p = $_.P | ConvertFrom-Json -ErrorAction SilentlyContinue
      [pscustomobject]@{ Status = [string]$p.'ama17.status'; At = (Format-E2EUtc $_.TimeGenerated) } })
  $mockIp = Get-AmaValue $outputs 'mockOutboundIp'
  $found['ApimAcks'] = @(Invoke-Logs @"
ApiManagementGatewayLogs | where TimeGenerated >= datetime($(Format-E2EUtc $From.AddMinutes(-5))) and ApiId == 'ama17-proposals' and OperationId == 'ack-proposal'
| where Url has '$Id' and CallerIpAddress == '$mockIp' | project TimeGenerated, Code = ResponseCode
"@)
  try { $found['MockScreen'] = (Invoke-Mock Get '/').Content -match [regex]::Escape($Id) } catch { $found['MockScreen'] = $false }
  return $found
}

function Save-Result([string]$Label, [string]$Title, [hashtable]$Raw, [System.Collections.IDictionary]$Times) {
  $dir = Join-Path $outRoot "runs\$RunId"
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  $Raw['checks'] = @($script:Checks)
  ($Raw | ConvertTo-Json -Depth 12) | Set-Content -LiteralPath (Join-Path $dir "$Label.json") -Encoding utf8
  $section = [pscustomobject]@{ Title = $Title; Checks = @($script:Checks); Times = $Times }
  $records = Join-Path $outRoot 'records'
  New-Item -ItemType Directory -Force -Path $records | Out-Null
  New-E2ESummary -RunId "$RunId $Label" -Sections @($section) -Task $Task | Set-Content -LiteralPath (Join-Path $records "$Task-$RunId-$Label.md") -Encoding utf8
  Write-Host "SAVED   runs\$RunId\$Label.json (Git-ignored), records\$Task-$RunId-$Label.md (sanitized)"
}

function Get-ObservationTimes([hashtable]$Obs, [datetime]$Injected) {
  $t = [ordered]@{ injected = (Format-E2EUtc $Injected) }
  foreach ($k in 'EventEnqueued', 'EventQueryable', 'AlertStart', 'AlertEnd') { if ($Obs.ContainsKey($k)) { $t[$k] = Format-E2EUtc $Obs[$k] } }
  if ($Obs.ContainsKey('EventDataTime')) { $t['eventDataTime'] = $Obs['EventDataTime'] }
  if ($Obs.ContainsKey('AlertEnd') -and $Obs.ContainsKey('EventEnqueued')) {
    $t['eventToLaunchAnswered'] = "$([math]::Round(($Obs['AlertEnd'] - $Obs['EventEnqueued']).TotalSeconds)) s"
  }
  return $t
}

function Complete([string]$What) {
  $bad = @($script:Checks | Where-Object { -not $_.Ok })
  if ($bad) { Write-Host "NG  $What`: $($bad.Count) check(s) failed"; exit 1 }
  Write-Host "OK  $What`: all checks passed"
}

# ---- Run (changes the demo environment) ---------------------------------------------------------------------------------------
if ($Run) {
  if (-not $Scenario) { throw '-Run needs -Scenario S2, S2p, S3, S4, S5 or S6.' }
  $sc = Get-E2EScenario $Scenario
  $now = Get-E2ENow
  # S6 waits about two hours (customers, pl_daily, the delayed low credit): keep the whole run out of the daily jobs.
  $hits = @(Test-E2EWindow $now $now.AddMinutes([math]::Max(90, $sc.EventMinutes + 30)))
  if ($hits) { throw "Not now: $($hits[0].Name) from $(Format-E2EUtc $hits[0].From). Nothing injected." }
  $screen = Invoke-Mock Get '/'
  if ($screen.Status -ne 200) { throw "Mock screen answered HTTP $($screen.Status) (the screen allows the operator's IP only). Nothing injected." }
  if ($screen.Active -ne 'None' -or $screen.Mode -ne 'normal') { throw "Mock screen not idle (active $($screen.Active), mode $($screen.Mode)). Nothing injected." }
  $injected = Get-Date -AsUTC
  $obs = @{}
  $correlation = ''
  try {
    $answer = Invoke-Mock Post "/scenarios/$($sc.Mock)/activate"
    if ($answer.Status -ne 200 -or $answer.Active -ne $sc.Mock) { throw "Injection of $($sc.Mock) failed: HTTP $($answer.Status), active $($answer.Active)" }
    Write-Host "INJECTED $($sc.Mock) at $(Format-E2EUtc $injected) (normal mode: the event is sent after its 15-minute interval ends)"
    if ($sc.Customers) {
      Write-Host "SEND     customers (I-04, all parts, scenario applied) and wait for Bronze ..."
      $jobs = Get-AmaMockJobs -SubscriptionId $SubscriptionId -EnvironmentId (Get-AmaValue $outputs 'mockEnvironmentId')
      $obs['CustomerSync'] = Send-CustomerSnapshot -Job $jobs['custpush'] -FabricInfo $fabricOut
    }
    if ($sc.DailyAgents) {
      $correlation = "e2e-$($sc.Key.ToLower())-$((Get-Date -AsUTC).ToString('yyyyMMddHHmm'))"
      $dailyFrom = Get-Date -AsUTC
      Write-Host "DAILY    pl_daily agents=$($sc.DailyAgents) correlation=$correlation ..."
      & (Join-Path $repo 'infra\scripts\ops\demo-daily.ps1') @context -Agents $sc.DailyAgents -CorrelationId $correlation -Env $Env
      $dailyRun = @(Get-PipelineRuns 'pl_daily' $dailyFrom.AddMinutes(-1)) | Select-Object -Last 1
      if ($dailyRun) {
        $obs['Daily'] = [pscustomobject]@{ Status = [string]$dailyRun.status; Start = (ConvertTo-E2EUtc $dailyRun.startTimeUtc)
          Minutes = $(if ($dailyRun.endTimeUtc) { [math]::Round(((ConvertTo-E2EUtc $dailyRun.endTimeUtc) - (ConvertTo-E2EUtc $dailyRun.startTimeUtc)).TotalMinutes, 1) } else { $null }) }
      }
    }
    $obs = Get-ScenarioObservation $sc $injected -Wait -Obs $obs -Correlation $(if ($sc.Route -eq 'daily') { $correlation } else { '' })
  } finally {
    $cleared = Invoke-Mock Post '/scenarios/clear'
    Write-Host "CLEARED  scenario at $(Format-E2EUtc (Get-Date -AsUTC)) (HTTP $($cleared.Status), active $($cleared.Active))"
  }
  $launch = if ($obs.ContainsKey('Launch')) { $obs['Launch'] } else { $null }
  # The proposals to decide: a daily launch also runs other customers; only the scenario meter's are followed.
  $decide = @(if ($launch) {
      if ($sc.Route -eq 'daily') { $launch.Runs | Where-Object { $_.Meter -eq $sc.Meter } | ForEach-Object { $_.ProposalIds } }
      else { $launch.ProposalIds } })
  if ($decide -and $sc.Decision -ne 'none') { $obs['NotFetched'] = Test-NotFetched $decide (Get-Date -AsUTC) }
  foreach ($c in (Get-E2EScenarioChecks -Scenario $sc -Observed $obs)) { Add-Check $c.Ok $c.Id $c.Text }
  if ($decide -and $sc.Decision -ne 'none' -and $DecisionTimeoutMinutes -gt 0) {
    Write-Host ''
    Write-Host "USER    Open the review screen https://$(Get-AmaValue $outputs 'rxReviewAppHostName') and, for $($decide -join ', '):"
    if ($sc.Decision -eq 'approve') { Write-Host "        read the proposal (type, message, applied guardrails, run and trace IDs), then APPROVE with a reason (e.g. ""T-39 E2E $($sc.Key)"")." }
    else { Write-Host "        check the type is LOW_CREDIT_NOTICE and the guardrails list 'DISCONNECT_NOTICE not proposed: R-03: protected customer' and 'DISCONNECT not proposed: R-01', then REJECT with a reason (e.g. ""T-35 E2E S2'"")." }
    Write-Host "        Write down the trace ID shown on the proposal for -Verify -Part Trace -TraceId."
    foreach ($id in $decide) {
      $decided = Measure-Wait { @(Find-Span 'ama17.proposal.decision' 'ama17.proposal_id' $id $injected) | Select-Object -First 1 } $DecisionTimeoutMinutes "decision on $id" 60
      Add-Check ([bool]$decided) "$($sc.Key)-decision" "decision on $id recorded$(if (-not $decided) { " (none in $DecisionTimeoutMinutes min: decide on the review screen, then run -Verify -Part Trace)" })"
      $p = if ($decided) { $decided.P | ConvertFrom-Json -ErrorAction SilentlyContinue } else { $null }
      if ($p -and [string]$p.'ama17.decision' -eq 'approve') {
        $acks = Measure-Wait { $a = @(Find-Span 'ama17.proposal.ack' 'ama17.proposal_id' $id $injected); if ($a.Count -ge 2) { , $a } } 20 "mock answers on $id" 60
        Add-Check (@($acks).Count -ge 2) "$($sc.Key)-ack" "mock answered received and the result on $id ($(@($acks).Count) answers)"
      }
    }
  }
  $raw = @{ scenario = $sc.Key; injected = (Format-E2EUtc $injected); recordName = $(if ($obs.ContainsKey('RecordName')) { $obs['RecordName'] })
    correlation = $correlation; launch = $launch; registered = $(if ($obs.ContainsKey('Registered')) { $obs['Registered'] })
    observation = (Get-ObservationTimes $obs $injected) }
  Save-Result $sc.Key "$($sc.Key) ($($sc.Mock))" $raw (Get-ObservationTimes $obs $injected)
  Complete "Run $($sc.Key)"
  return
}

# ---- Verify (read only) ----------------------------------------------------------------------------------------------------------
$from = if ($Since) { ConvertTo-E2EUtc $Since } else { (Get-Date -AsUTC).AddDays(-$Days) }

function Invoke-SubVerify([string]$Label, [string]$Path, [hashtable]$Arguments) {
  if ($SkipSubVerify) { Write-Host "SKIP    $Label"; return }
  try {
    $global:LASTEXITCODE = 0
    & $Path @context @Arguments *>&1 | ForEach-Object { Write-Host "        $_" }
    Add-Check ($LASTEXITCODE -eq 0) $Label "$(Split-Path $Path -Leaf) $(($Arguments.Keys | ForEach-Object { "-$_" }) -join ' ')"
  } catch { Add-Check $false $Label "$(Split-Path $Path -Leaf): $($_.Exception.Message)" }
}

switch ($Part) {
  'Ready' {
    Invoke-SubVerify 'R-power' (Join-Path $scripts 'ops\demo-power.ps1') @{ Verify = $true }
    Invoke-SubVerify 'R-certs' (Join-Path $scripts 'ops\demo-certs.ps1') @{ Verify = $true }
    Invoke-SubVerify 'R-reset' (Join-Path $scripts 'ops\demo-reset.ps1') @{ Verify = $true }
    Invoke-SubVerify 'R-alerts' (Join-Path $scripts 'postdeploy\3e-fabric-alerts.ps1') @{ Verify = $true }
    $screen = Invoke-Mock Get '/'
    Add-Check ($screen.Status -eq 200 -and $screen.Active -eq 'None' -and $screen.Mode -eq 'normal') 'R-mock' "mock screen HTTP $($screen.Status), active scenario $($screen.Active), mode $($screen.Mode)"
    # S2' option (a) of 2026-11-07 (balance 0): the deployed image must carry it (description shown on the screen).
    Add-Check ($screen.Content -match 'credit is used up') 'R-mock-s2p' "mock image carries the S2' definition with the credit used up (src/mock/scenarios/S2p_protected_low_credit.yaml)"
    $now = Get-E2ENow
    $hits = @(Test-E2EWindow $now $now.AddHours(6))
    Add-Check (-not $hits) 'R-window' "next 6 hours free of the daily jobs$(if ($hits) { ": $($hits[0].Name) at $(Format-E2EUtc $hits[0].From)" })"
    Complete 'Ready'
  }
  'Closed' {
    $res = { param($Id, $Query) $j = az resource show --ids $Id --query $Query -o json --only-show-errors 2>$null; if ($LASTEXITCODE -ne 0) { throw "Cannot read $(($Id -split '/')[-1])" }; ($j | Out-String) | ConvertFrom-Json }
    $sub = "/subscriptions/$SubscriptionId/resourceGroups/$rxGroup/providers"
    # AC-02: the closed receiving side (D-39, D-54, D-55, D-56).
    $foundry = & $res "$sub/Microsoft.CognitiveServices/accounts/$(Get-AmaValue $outputs 'rxFoundryName')" '{p:properties.publicNetworkAccess, ip:properties.networkAcls.ipRules}'
    Add-Check ($foundry.p -eq 'Disabled' -and @($foundry.ip | Where-Object { $_ }).Count -eq 0) 'C-foundry' "Foundry public network access $($foundry.p), IP rules $(@($foundry.ip | Where-Object { $_ }).Count) (D-54)"
    $appi = & $res (Get-AmaValue $outputs 'rxAppInsightsId') '{l:properties.DisableLocalAuth}'
    Add-Check ($appi.l -eq $true) 'C-appi' "Application Insights local auth disabled = $($appi.l) (D-39)"
    $nsName = Get-AmaValue $outputs 'rxEventHubsNamespace'; $hub = Get-AmaValue $outputs 'rxEventHubName'; $rule = Get-AmaValue $outputs 'rxEventHubListenRuleName'
    $ns = & $res "$sub/Microsoft.EventHub/namespaces/$nsName" '{p:properties.publicNetworkAccess, l:properties.disableLocalAuth}'
    Add-Check ($ns.p -eq 'Disabled') 'C-evh-public' "Event Hubs public network access $($ns.p)"
    Add-Check ($ns.l -eq $false) 'C-evh-localauth' "Event Hubs local auth enabled (D-55 option A; disableLocalAuth = $($ns.l))"
    $hubRules = @((az eventhubs eventhub authorization-rule list -g $rxGroup --namespace-name $nsName --eventhub-name $hub -o json --only-show-errors 2>$null | Out-String) | ConvertFrom-Json | Where-Object { $_ })
    $listen = @($hubRules | Where-Object { $_.name -eq $rule -and @($_.rights).Count -eq 1 -and @($_.rights)[0] -eq 'Listen' })
    Add-Check ($hubRules.Count -eq 1 -and $listen.Count -eq 1) 'C-evh-hub-rules' "rules of $hub`: $(@($hubRules | ForEach-Object { "$($_.name)=$(@($_.rights) -join '+')" }) -join ', ') (expected $rule=Listen only)"
    $nsRules = @((az eventhubs namespace authorization-rule list -g $rxGroup --namespace-name $nsName -o json --only-show-errors 2>$null | Out-String) | ConvertFrom-Json | Where-Object { $_ })
    $extra = @($nsRules | Where-Object { $_.name -ne 'RootManageSharedAccessKey' })
    Add-Check (-not $extra) 'C-evh-ns-rules' "namespace rules: $(if ($nsRules) { @($nsRules.name) -join ', ' } else { 'none' }) (only RootManageSharedAccessKey or none)"
    $caps = @((az resource list -g $rxGroup --resource-type Microsoft.Fabric/capacities --query '[].{n:name,l:location}' -o json --only-show-errors 2>$null | Out-String) | ConvertFrom-Json | Where-Object { $_ })
    $current = @($caps | Where-Object n -eq (Get-AmaValue $outputs 'rxFabricCapacityName'))
    Add-Check ($current.Count -eq 1 -and ($current[0].l -replace ' ', '').ToLower() -eq $ExpectedFabricLocation) 'C-fabric-capacity' "capacity $(Get-AmaValue $outputs 'rxFabricCapacityName') in $(if ($current) { $current[0].l }) (expected $ExpectedFabricLocation)"
    Add-Check (-not @($caps | Where-Object n -eq $LegacyCapacityName)) 'C-fabric-legacy-capacity' "legacy capacity $LegacyCapacityName absent (capacities: $(@($caps.n) -join ', '))"
    $workspaces = @((Invoke-FabricApi -Token (Get-FabricToken) -Method Get -Path 'workspaces').value)
    $mine = @($workspaces | Where-Object { $_.id -eq $ws })
    Add-Check ($mine.Count -eq 1 -and $mine[0].displayName -eq $WorkspaceName) 'C-fabric-workspace' "workspace $WorkspaceName is the one in fabric.json"
    Add-Check (-not @($workspaces | Where-Object displayName -eq $LegacyWorkspaceName)) 'C-fabric-legacy-workspace' "legacy workspace $LegacyWorkspaceName absent"
    $pe = @((az network private-endpoint-connection list -g $rxGroup -n $nsName --type Microsoft.EventHub/namespaces -o json --only-show-errors 2>$null | Out-String) | ConvertFrom-Json | Where-Object { $_ })
    $fabricPe = @($pe | Where-Object { $_.properties.privateEndpoint.id -match '/privateEndpoints/[0-9a-f-]{36}\.' })
    $own = @($fabricPe | Where-Object { $_.properties.privateEndpoint.id -match "/privateEndpoints/$ws\." -and $_.properties.privateLinkServiceConnectionState.status -eq 'Approved' })
    Add-Check ($fabricPe.Count -eq 1 -and $own.Count -eq 1) 'C-evh-fabric-pe' "Fabric managed private endpoint connections on Event Hubs: $($fabricPe.Count), of $WorkspaceName and Approved: $($own.Count) (all connections: $($pe.Count))"
    Invoke-SubVerify 'C-foundation' (Join-Path $scripts '3a-deploy.ps1') @{ Verify = $true }
    # AC-03: no connection from Azure to the mock side.
    $apps = @((az containerapp list -g $mockGroup -o json --only-show-errors 2>$null | Out-String) | ConvertFrom-Json | Where-Object { $_ })
    $ingress = @($apps | Where-Object { $_.properties.configuration.ingress })
    $allowed = @($ingress | ForEach-Object { @($_.properties.configuration.ingress.ipSecurityRestrictions) } | Where-Object { $_ -and $_.action -eq 'Allow' } | ForEach-Object { ($_.ipAddressRange -split '/')[0] })
    $denyAll = @($ingress | Where-Object { -not @($_.properties.configuration.ingress.ipSecurityRestrictions | Where-Object { $_ }) })
    Add-Check ($ingress.Count -le 1 -and -not $denyAll) 'D-mock-ingress' "mock side apps with ingress: $($ingress.Count) (the screen), allow-listed sources: $($allowed.Count), apps open to everyone: $($denyAll.Count)"
    $apimIps = @((az apim show -g $rxGroup -n (Get-AmaValue $outputs 'rxApimName') --query 'publicIpAddresses' -o json --only-show-errors 2>$null | Out-String) | ConvertFrom-Json | Where-Object { $_ })
    Add-Check (-not @($allowed | Where-Object { $_ -in $apimIps })) 'D-mock-allowlist' 'the mock screen does not allow the API Management addresses'
    $iso = Format-E2EUtc $from
    $http = @(Invoke-Logs -Mock "ContainerAppHTTPLogs | where TimeGenerated >= datetime($iso) | extend src = trim(' ', tostring(split(XForwardedFor, ',')[0])) | summarize n = count() by src, ContainerAppName")
    $foreign = @($http | Where-Object { $_.src -notin $allowed })
    $sum = { param($Rows) $t = 0; foreach ($r in @($Rows)) { if ($r) { $t += [int]$r.n } }; $t }
    Add-Check (-not $foreign) 'D-mock-http-log' "mock screen HTTP log since $iso`: $(& $sum $http) requests from $(@($http | ForEach-Object src | Select-Object -Unique).Count) source(s), outside the allow list: $(& $sum $foreign)"
    $names = @((Get-AmaValue $outputs 'mockScreenFqdn'), (Get-AmaValue $outputs 'mockStorageName'), (Get-AmaValue $outputs 'mockKeyVaultName'), (Get-AmaValue $outputs 'mockRegistryName'), 'azurecontainerapps.io')
    $filter = ($names | ForEach-Object { "Target has '$_' or Data has '$_'" }) -join ' or '
    $deps = @(Invoke-Logs "AppDependencies | where TimeGenerated >= datetime($iso) | where $filter | summarize n = count()")
    Add-Check ($deps.Count -eq 0 -or [int]$deps[0].n -eq 0) 'D-rx-dependencies' "dependencies from the receiving apps to the mock side since $iso`: $(if ($deps) { $deps[0].n } else { 0 })"
    $urls = @((az apim api list -g $rxGroup -n (Get-AmaValue $outputs 'rxApimName') --query '[].serviceUrl' -o json --only-show-errors 2>$null | Out-String) | ConvertFrom-Json | Where-Object { $_ })
    Add-Check (-not @($urls | Where-Object { $u = $_; @($names | Where-Object { $u -match [regex]::Escape($_) }) })) 'D-apim-backends' "APIM backends ($($urls.Count)) do not point to the mock side"
    $peerings = 0
    foreach ($v in @((Get-AmaValue $outputs 'rxVnetId'), (Get-AmaValue $outputs 'mockVnetId'))) {
      $peerings += @((az network vnet show --ids $v --query 'virtualNetworkPeerings' -o json --only-show-errors 2>$null | Out-String) | ConvertFrom-Json | Where-Object { $_ }).Count
    }
    Add-Check ($peerings -eq 0) 'D-peering' "VNet peerings between or out of the two sides: $peerings"
    $rxPrincipals = @('rxApimPrincipalId', 'rxFuncAgentrunPrincipalId', 'rxFuncPropapiPrincipalId', 'rxReviewAppPrincipalId' | ForEach-Object { Get-AmaValue $outputs $_ })
    $mockRoles = @((az role assignment list -g $mockGroup --query '[].principalId' -o json --only-show-errors 2>$null | Out-String) | ConvertFrom-Json | Where-Object { $_ })
    Add-Check (-not @($mockRoles | Where-Object { $_ -in $rxPrincipals })) 'D-roles' "receiving-side identities with roles in the mock group: $(@($mockRoles | Where-Object { $_ -in $rxPrincipals }).Count)"
    Save-Result 'closed' 'Closed network (AC-02, AC-03)' @{ since = $iso } ([ordered]@{ since = $iso })
    Complete 'Closed'
  }
  'Scenario' {
    if (-not $Scenario -or -not $Since) { throw '-Part Scenario needs -Scenario and -Since (the injection time, UTC).' }
    $sc = Get-E2EScenario $Scenario
    if ($sc.Route -eq 'daily' -and -not $CorrelationId) { throw "-Part Scenario -Scenario $Scenario needs -CorrelationId (the pl_daily correlation printed by -Run)." }
    $obs = Get-ScenarioObservation $sc $from -Correlation $CorrelationId
    foreach ($c in (Get-E2EScenarioChecks -Scenario $sc -Observed $obs)) { Add-Check $c.Ok $c.Id $c.Text }
    $raw = @{ scenario = $sc.Key; since = (Format-E2EUtc $from); recordName = $(if ($obs.ContainsKey('RecordName')) { $obs['RecordName'] })
      launch = $(if ($obs.ContainsKey('Launch')) { $obs['Launch'] }); observation = (Get-ObservationTimes $obs $from) }
    Save-Result "$($sc.Key)-verify" "$($sc.Key) ($($sc.Mock)), verify" $raw (Get-ObservationTimes $obs $from)
    Complete "Scenario $Scenario"
  }
  'Trace' {
    if (-not $ProposalId) { throw '-Part Trace needs -ProposalId.' }
    $found = Get-TraceFound $ProposalId $from $null
    foreach ($c in (Get-E2ETraceChecks -ProposalId $ProposalId -Found $found)) { Add-Check $c.Ok $c.Id $c.Text }
    Save-Result "trace-$ProposalId" "Trace of $ProposalId (AC-05)" @{ proposalId = $ProposalId; recordName = $found['RecordName']; launch = $found['Launch'] } $null
    Complete "Trace $ProposalId"
  }
  'Latency' {
    $iso = Format-E2EUtc $from; $end = Format-E2EUtc (Get-Date -AsUTC).AddMinutes(-3)
    $ingest = @(Invoke-Kql @"
let s = datetime($iso); let e = datetime($end);
let enq = RawIngest | where ingestion_time() between (s .. e) and dataType == 'readings' | summarize enq = max(EventEnqueuedUtcTime) by batchId;
Readings | where ingestion_time() between (s .. e) | summarize q = max(ingestion_time()), n = count() by batchId, intervalStart
| join kind=inner enq on batchId
| summarize lastEnqueued = max(enq), queryable = max(q), rows = sum(n) by intervalStart
| where rows >= 2000
| extend sec = datetime_diff('second', queryable, lastEnqueued)
| summarize intervals = count(), p50 = percentile(sec, 50), p95 = percentile(sec, 95), mx = max(sec)
"@)
    $i = $ingest | Select-Object -First 1
    $n = if ($i) { [int]$i.intervals } else { 0 }
    Add-Check ($n -gt 0 -and [double]$i.mx -le $script:E2ELimitSeconds) 'L-ingest' "15-minute batch (last request of the interval) to queryable in Readings since $iso`: $n intervals, p50 $(if ($i) { $i.p50 }) s, p95 $(if ($i) { $i.p95 }) s, max $(if ($i) { $i.mx }) s (limit $($script:E2ELimitSeconds) s)"
    $dir = Join-Path $outRoot "runs\$RunId"
    foreach ($k in 'S2', 'S2p', 'S3') {
      $file = Join-Path $dir "$k.json"
      if (-not (Test-Path -LiteralPath $file)) { Write-Host "INFO    no run record $k for run $RunId"; continue }
      $o = (Get-Content -Raw -LiteralPath $file | ConvertFrom-Json).observation
      if ($o -and $o.PSObject.Properties['EventEnqueued'] -and $o.PSObject.Properties['AlertStart']) {
        $sec = [math]::Round(((ConvertTo-E2EUtc $o.AlertStart) - (ConvertTo-E2EUtc $o.EventEnqueued)).TotalSeconds)
        Add-Check ($sec -le $script:E2ELimitSeconds) "L-alert-$k" "$k event to alert $sec s (limit $($script:E2ELimitSeconds) s)"
      } else { Add-Check $false "L-alert-$k" "$k run record has no event or alert time" }
    }
    $daily = @(Get-PipelineRuns 'pl_daily' (Get-Date -AsUTC).AddDays(-$Days) | Where-Object { $_.status -eq 'Completed' -and $_.endTimeUtc })
    $minutes = @($daily | ForEach-Object { [math]::Round(((ConvertTo-E2EUtc $_.endTimeUtc) - (ConvertTo-E2EUtc $_.startTimeUtc)).TotalMinutes, 1) })
    $max = if ($minutes) { ($minutes | Measure-Object -Maximum).Maximum } else { 0 }
    Add-Check ($minutes.Count -gt 0 -and $max -le $script:E2EDailyLimitMinutes) 'L-daily' "pl_daily completed in the last $Days days: $($minutes.Count) runs, minutes $($minutes -join ', ') (limit $($script:E2EDailyLimitMinutes))"
    Save-Result 'latency' 'Latency (NFR-01)' @{ since = $iso; ingest = $i; dailyMinutes = $minutes } ([ordered]@{ since = $iso })
    Complete 'Latency'
  }
}
