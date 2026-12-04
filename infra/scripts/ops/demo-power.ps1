<#
.SYNOPSIS
  Operations (T-33): start and stop the demo environment: the Fabric capacity and the mock HES/MDMS jobs.

.DESCRIPTION
  -Action Stop   suspend the mock jobs (metersim, hespush, hespull, custpush; Container Apps job suspend), wait for
                 running executions, then pause the Fabric capacity. Nothing is sent while stopped; the mock's data clock
                 follows real time, so after a start metersim generates the elapsed intervals (8 per run) and hespush
                 sends them (4 per run) until it catches up.
  -Action Start  resume the Fabric capacity and wait until it is Active, activate the eventstream sources and
                 destinations again (a capacity pause pauses them and its resume does not reactivate them; startType
                 WhenLastStopped, so the Eventstream reads on from where it stopped), resume the mock jobs, then wait (up to -CheckMinutes)
                 until reception resumed (Event Hubs messages read out by the Eventstream, new rows in the Eventhouse;
                 hespush sends each 15-minute interval once, so a quiet window of several minutes is normal).
  -Plan          With -Action: what would change, in order. No changes.
  -Verify        Read-only: the capacity and the jobs are all running (and data flowed in the last -CheckMinutes) or all
                 stopped. Exit code 1 on failure or a mixed state. While running, also the newest customer snapshot:
                 its data time must be less than 6 days behind the data clock (newest interval in the Eventhouse), or
                 the reminders it carries have expired and the next pl_daily reminds every customer with arrears (T-97).
                 Then, once the mock side has caught up, run custpush once (Send-CustomerSnapshot or demo-reset.ps1)
                 and the daily processing. -Action Start only warns about it (the mock side is still catching up).
  Idempotent: a running capacity is not resumed again, a suspended job is not suspended again. The capacity name comes
  from .azure/<env>/outputs.json (rxFabricCapacityName) unless -CapacityName is given; the jobs are those of the mock
  Container Apps environment (mockEnvironmentId). The pl_daily schedule fails while the capacity is paused.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(Mandatory, ParameterSetName = 'Apply')][ValidateSet('Start', 'Stop')][string]$Action,
  [Parameter(ParameterSetName = 'Apply')][switch]$Plan,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [string]$CapacityName = '',
  [ValidateRange(15, 120)][int]$CheckMinutes = 30,
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '..\lib\ops-common.ps1')

Assert-AmaContext -SubscriptionId $SubscriptionId -ExpectedTenantId $ExpectedTenantId -ExpectedAccount $ExpectedAccount
$outputs = Read-AmaJson -Env $Env -File 'outputs.json'
$capacity = Get-AmaValue $outputs 'rxFabricCapacityName' $CapacityName
$capacityId = az resource list --name $capacity --resource-type Microsoft.Fabric/capacities --subscription $SubscriptionId --query '[0].id' -o tsv --only-show-errors
if ($LASTEXITCODE -ne 0 -or -not $capacityId) { throw "Fabric capacity $capacity not found in the subscription." }
$jobs = Get-AmaMockJobs -SubscriptionId $SubscriptionId -EnvironmentId (Get-AmaValue $outputs 'mockEnvironmentId')
if (-not $jobs.Count) { throw 'No mock jobs in the mock Container Apps environment.' }
$namespace = Get-AmaValue $outputs 'rxEventHubsNamespace'
$hub = Get-AmaValue $outputs 'rxEventHubName'
$namespaceId = az resource list --name $namespace --resource-type Microsoft.EventHub/namespaces --subscription $SubscriptionId --query '[0].id' -o tsv --only-show-errors
if ($LASTEXITCODE -ne 0 -or -not $namespaceId) { throw "Event Hubs namespace $namespace not found." }

function Get-CapacityState { [string](Invoke-ArmJson get $capacityId $script:CapacityApi).properties.state }
$stoppedStates = @('Paused', 'Suspended')

function Get-LatestIngest {
  # Latest ingestion time in the Eventhouse (Readings), or $null when the capacity is not running.
  # Filter by ingestion time, not by intervalStart: after a long stop the mock side catches up with old intervals
  # (2026-12-01: two weeks behind, so nothing newer than 3 days was ingested for hours although reception had resumed).
  $fabricInfo = Read-AmaJson -Env $Env -File 'fabric.json'
  $kusto = az account get-access-token --resource https://kusto.kusto.windows.net --query accessToken -o tsv --only-show-errors
  $body = @{ db = $fabricInfo.eventhouseDatabase; csl = 'Readings | where ingestion_time() > ago(1d) | summarize t = max(ingestion_time())' } | ConvertTo-Json
  try {
    $rows = (Invoke-RestMethod -Method Post -Uri "$($fabricInfo.eventhouseUri)/v1/rest/query" -Headers @{ Authorization = 'Bearer ' + $kusto } -ContentType 'application/json' -Body $body -TimeoutSec 120).Tables[0].Rows
    if ($rows -and $rows[0][0]) { return ([datetime]$rows[0][0]).ToUniversalTime() }
  } catch { Write-Host "INFO  Eventhouse not readable: $($_.Exception.Message)" }
  return $null
}

$state = Get-CapacityState

function Get-EventstreamNodes {
  # Sources and destinations of the workspace's eventstreams with their status. Pausing the capacity pauses them, and
  # resuming it does not activate them again (Learn: Capacity consumption for eventstreams; seen 2026-11-07).
  $ws = Get-AmaValue (Read-AmaJson -Env $Env -File 'fabric.json') 'workspaceId'
  $fabricToken = Get-FabricToken
  foreach ($es in @((Invoke-FabricApi -Token $fabricToken -Method Get -Path "workspaces/$ws/eventstreams").value)) {
    $topology = Invoke-FabricApi -Token $fabricToken -Method Get -Path "workspaces/$ws/eventstreams/$($es.id)/topology"
    foreach ($n in @($topology.sources) + @($topology.destinations) | Where-Object { $_ }) {
      [pscustomobject]@{ Workspace = $ws; Id = $es.id; Eventstream = $es.displayName; Node = $n.name; Status = [string]$n.status }
    }
  }
}

if ($Verify) {
  $jobStates = @($jobs.Values | ForEach-Object { "$($_.Key)=$($_.State)" })
  Write-Host "INFO  capacity $capacity $state; jobs $($jobStates -join ', ')"
  $running = $state -eq 'Active' -and -not @($jobs.Values | Where-Object State -ne 'Ready').Count
  $stopped = $state -in $stoppedStates -and -not @($jobs.Values | Where-Object State -ne 'Suspended').Count
  Write-Check ($running -or $stopped) "the capacity and the mock jobs are all $(if ($running) { 'running' } elseif ($stopped) { 'stopped' } else { 'in a mixed state (run -Action Start or Stop)' })"
  if ($running) {
    $nodes = @(Get-EventstreamNodes)
    Write-Check ($nodes.Count -and -not @($nodes | Where-Object Status -ne 'Running').Count) "eventstream sources and destinations: $(($nodes | ForEach-Object { "$($_.Eventstream)/$($_.Node) $($_.Status)" }) -join ', ')"
    $end = (Get-Date).ToUniversalTime().AddMinutes(-2)
    $out = Get-EventHubMessages -NamespaceId $namespaceId -Hub $hub -Metric 'OutgoingMessages' -Start $end.AddMinutes(-$CheckMinutes) -End $end -SubscriptionId $SubscriptionId
    Write-Check ($out -gt 0) "Event Hubs messages read out in the last $CheckMinutes min: $out"
    $latest = Get-LatestIngest
    Write-Check ($latest -and $latest -gt (Get-Date).ToUniversalTime().AddMinutes(-$CheckMinutes - 5)) "latest Eventhouse ingestion $(if ($latest) { $latest.ToString('yyyy-MM-ddTHH:mm:ssZ') } else { 'unknown' })"
    $snapshot = Test-CustomerSnapshotAge -FabricInfo (Read-AmaJson -Env $Env -File 'fabric.json')
    Write-Check $snapshot.Ok $snapshot.Message
  }
  if ($script:OpsFailed) { throw 'Start/stop verification failed. See NG results above.' }
  Write-Host 'OK  all checks passed'
  return
}

if ($Plan) {
  Write-Host "Fabric capacity $capacity ($state); mock jobs: $(($jobs.Values | ForEach-Object { "$($_.Name) [$($_.State)]" }) -join ', ')"
  if ($Action -eq 'Stop') {
    foreach ($j in $jobs.Values) { Write-Host "$(if ($j.State -eq 'Suspended') { 'NOCHANGE' } else { 'SUSPEND ' }) job $($j.Name)" }
    Write-Host 'WAIT     running executions end (at most 15 min)'
    Write-Host "$(if ($state -in $stoppedStates) { 'NOCHANGE' } else { 'PAUSE   ' }) Fabric capacity $capacity (Fabric items and data stay; pl_daily and alerts stop)"
  } else {
    Write-Host "$(if ($state -eq 'Active') { 'NOCHANGE' } else { 'RESUME  ' }) Fabric capacity $capacity, wait until Active (about 1-5 min)"
    Write-Host 'ACTIVATE eventstream sources and destinations that are not Running (POST .../eventstreams/{id}/resume, startType WhenLastStopped: reads on from where it stopped; Event Hubs keeps 1 day)'
    foreach ($j in $jobs.Values) { Write-Host "$(if ($j.State -eq 'Ready') { 'NOCHANGE' } else { 'RESUME  ' }) job $($j.Name) (cron $($j.Cron))" }
    Write-Host "CHECK    within $CheckMinutes min: Event Hubs messages read out and new Eventhouse rows (reception resumed)"
  }
  return
}

if ($Action -eq 'Stop') {
  foreach ($j in $jobs.Values | Where-Object State -ne 'Suspended') {
    Write-Host "Suspending job $($j.Name) ..."
    Invoke-ArmJson post "$($j.Id)/suspend" $script:JobsApi | Out-Null
  }
  Wait-JobsIdle -Jobs @($jobs.Values)
  if ($state -notin $stoppedStates) {
    Write-Host "Pausing Fabric capacity $capacity ..."
    Invoke-ArmJson post "$capacityId/suspend" $script:CapacityApi | Out-Null
    # The capacity reports Pausing for a while (2026-11-07: about 1 min); wait for Paused.
    for ($i = 0; $i -lt 40 -and (Get-CapacityState) -notin $stoppedStates; $i++) { Start-Sleep -Seconds 15 }
    if ((Get-CapacityState) -notin $stoppedStates) { throw "Capacity $capacity is not Paused after 10 min." }
  }
  Write-Host "Stopped at $((Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')). Next: -Verify."
  return
}

$started = (Get-Date).ToUniversalTime()
if ($state -ne 'Active') {
  Write-Host "Resuming Fabric capacity $capacity ..."
  Invoke-ArmJson post "$capacityId/resume" $script:CapacityApi | Out-Null
  for ($i = 0; $i -lt 40 -and (Get-CapacityState) -ne 'Active'; $i++) { Start-Sleep -Seconds 15 }
  if ((Get-CapacityState) -ne 'Active') { throw "Capacity $capacity is not Active after 10 min." }
}
foreach ($es in @(Get-EventstreamNodes | Where-Object Status -ne 'Running' | Group-Object Id)) {
  $first = $es.Group[0]
  Write-Host "Activating eventstream $($first.Eventstream) ($(($es.Group | ForEach-Object { "$($_.Node) $($_.Status)" }) -join ', ')) from where it stopped ..."
  Invoke-FabricApi -Token (Get-FabricToken) -Method Post -Path "workspaces/$($first.Workspace)/eventstreams/$($first.Id)/resume" -Body @{ startType = 'WhenLastStopped' } | Out-Null
}
foreach ($j in $jobs.Values | Where-Object State -ne 'Ready') {
  Write-Host "Resuming job $($j.Name) ..."
  Invoke-ArmJson post "$($j.Id)/resume" $script:JobsApi | Out-Null
}
Write-Host "Waiting (up to $CheckMinutes min) for the reception to resume ..."
$deadline = (Get-Date).AddMinutes($CheckMinutes)
do {
  Start-Sleep -Seconds 60
  $out = Get-EventHubMessages -NamespaceId $namespaceId -Hub $hub -Metric 'OutgoingMessages' -Start $started -End (Get-Date).ToUniversalTime().AddMinutes(1) -SubscriptionId $SubscriptionId
  $latest = Get-LatestIngest
} while (-not ($out -gt 0 -and $latest -and $latest -gt $started) -and (Get-Date) -lt $deadline)
Write-Check ($out -gt 0) "Event Hubs messages read out since the start: $out"
Write-Check ($latest -and $latest -gt $started) "Eventhouse rows ingested since the start (latest $(if ($latest) { $latest.ToString('yyyy-MM-ddTHH:mm:ssZ') } else { 'unknown' }))"
# T-97: the mock side may still be catching up, so an old customer snapshot is only a warning here (-Verify fails on it).
$snapshot = Test-CustomerSnapshotAge -FabricInfo (Read-AmaJson -Env $Env -File 'fabric.json')
Write-Host "$(if ($snapshot.Ok) { 'OK  ' } else { 'WARN' }) $($snapshot.Message)"
if ($script:OpsFailed) { throw 'Started, but the reception has not resumed yet. Run -Verify again in a few minutes.' }
Write-Host "Started; reception resumed after $([math]::Round(((Get-Date).ToUniversalTime() - $started).TotalMinutes, 1)) min."
