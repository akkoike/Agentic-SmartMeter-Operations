<#
.SYNOPSIS
  Stage 3h (T-32): smoke test of the three paths, with the time of the three paths that cross regions (04 D-56, request 16).

.DESCRIPTION
  Path A  ingest:   mock HES (Central India) -> APIM ama17-ingest -> Event Hubs evh-ingest (South India)
                    -> Eventstream es_ingest -> Eventhouse RawIngest (Central India).
  Path B  agent:    pipeline / notebook (Central India) -> managed private endpoint -> runner POST /runs (South India)
                    -> read-only tools -> Lakehouse SQL analytics endpoint and Eventhouse (Central India) -> proposal.
  Path C  proposal: mock hespull (Central India) -> APIM ama17-proposals -> proposal API (South India), and the expiry
                    timer of the proposal API reading the data time from Eventhouse (Central India).
  -Plan    Show what -Run does. No changes.
  -Run     Run nb_probe_runner (3e-fabric-runner-path.ps1 -Run): no key -> 401, key from Key Vault -> 200 on the
           read-only tool get_policy. Starts no agent run and changes nothing in Azure (a Fabric notebook job only).
  -Verify  Read-only. Path A in the window -Since (default the last 60 minutes, the last 3 minutes are left out so that
           in-flight messages do not count): every APIM ingest request is 202, the RawIngest messages enqueued in the
           window equal the APIM 202 count, every 15-minute interval ingested in the window has 2,000 readings, and
           Event Hubs -> Eventhouse (cross-region 1) p95 within 300 s. Path B over -TelemetryDays (default 7): runner
           requests succeed, launches finish (status done) and at least one proposal was registered, the last probe is
           private / 401 / 200 (3e-fabric-runner-path.ps1 -Verify; cross-region 2), the read-only tools (cross-region 3,
           SQL analytics endpoint over TDS) and the Eventhouse calls of both Functions apps succeed. Path C in the window:
           hespull reads the proposals every 5 minutes with 200 and the expiry timer succeeds; with -ExpectAck the mock
           has also acknowledged (ack 200) a published proposal. Exit code 1 on failure.
#>
[CmdletBinding(DefaultParameterSetName = 'Verify')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Plan')][switch]$Plan,
  [Parameter(ParameterSetName = 'Run')][switch]$Run,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [Parameter(ParameterSetName = 'Verify')][string]$Since = '',
  [Parameter(ParameterSetName = 'Verify')][ValidateRange(1, 30)][int]$TelemetryDays = 7,
  [Parameter(ParameterSetName = 'Verify')][switch]$ExpectAck,
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
$runnerPath = Join-Path $PSScriptRoot '3e-fabric-runner-path.ps1'

if ($Plan) {
  & (Join-Path $PSScriptRoot '..\predeploy\3a-resource-groups.ps1') @context -Verify
  Write-Host 'PLAN -Run: 3e-fabric-runner-path.ps1 -Run (notebook nb_probe_runner in ws-ama17-dev-inc, about 4 minutes of Spark).'
  Write-Host '      POST /api/runs without a key (expect 401 through the private endpoint), GET /api/tools/get_policy with the'
  Write-Host '      key read from Key Vault (expect 200). No agent run, no proposal, no change to Azure resources.'
  Write-Host 'PLAN -Verify: read-only queries to Log Analytics, Eventhouse and the Fabric API.'
  return
}
if ($Run) {
  & $runnerPath @context -Run
  exit $LASTEXITCODE
}

& (Join-Path $PSScriptRoot '..\predeploy\3a-resource-groups.ps1') @context -Verify
$repo = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
$fabricFile = Join-Path $repo ".azure\$Env\fabric.json"
if (-not (Test-Path -LiteralPath $fabricFile)) { throw "$fabricFile is missing; run 3e-fabric-endpoints.ps1 first." }
$fabric = Get-Content -Raw -LiteralPath $fabricFile | ConvertFrom-Json
$outputsFile = Join-Path $repo ".azure\$Env\outputs.json"
if (-not (Test-Path -LiteralPath $outputsFile)) { throw "$outputsFile is missing; run 3a-deploy.ps1 first." }
$outputs = Get-Content -Raw -LiteralPath $outputsFile | ConvertFrom-Json
$failures = 0
function Write-Check([bool]$Ok, [string]$Text) {
  if ($Ok) { Write-Host "OK  $Text" } else { Write-Host "NG  $Text"; $script:failures++ }
}

$now = [datetime]::UtcNow
$end = $now.AddMinutes(-3)
$start = if ($Since) {
  [datetime]::Parse($Since, [Globalization.CultureInfo]::InvariantCulture,
    [Globalization.DateTimeStyles]::AdjustToUniversal -bor [Globalization.DateTimeStyles]::AssumeUniversal)
} else { $end.AddMinutes(-60) }
if ($start -ge $end) { throw "-Since must be at least 3 minutes before now (UTC $($now.ToString('s')))." }
$s = $start.ToString('yyyy-MM-ddTHH:mm:ssZ'); $e = $end.ToString('yyyy-MM-ddTHH:mm:ssZ')
Write-Host "WINDOW $s .. $e (UTC); telemetry $TelemetryDays days"

$workspaceId = az monitor log-analytics workspace show --ids $outputs.rxLogAnalyticsId `
  --query customerId -o tsv --only-show-errors
if ($LASTEXITCODE -ne 0 -or -not $workspaceId) { throw 'Cannot read the Log Analytics workspace.' }
function Invoke-Logs([string]$Query) {
  $json = az monitor log-analytics query -w $workspaceId --analytics-query $Query -o json --only-show-errors 2>$null
  if ($LASTEXITCODE -ne 0) { throw "Log Analytics query failed: $Query" }
  return @($json | ConvertFrom-Json)
}
$kustoToken = az account get-access-token --resource https://kusto.kusto.windows.net --query accessToken -o tsv --only-show-errors
if ($LASTEXITCODE -ne 0 -or -not $kustoToken) { throw 'Cannot get a Kusto token.' }
function Invoke-Kql([string]$Query) {
  $body = @{ db = $fabric.eventhouseDatabase; csl = $Query } | ConvertTo-Json
  $response = Invoke-WebRequest -Uri "$($fabric.eventhouseUri)/v1/rest/query" -Method Post -ContentType 'application/json' `
    -Body ([Text.Encoding]::UTF8.GetBytes($body)) -Headers @{ Authorization = 'Bearer ' + $kustoToken } -SkipHttpErrorCheck -TimeoutSec 120
  if ([int]$response.StatusCode -ge 300) { throw "Kusto query failed: HTTP $([int]$response.StatusCode) $($response.Content)" }
  $table = ([string]$response.Content | ConvertFrom-Json -DateKind String).Tables[0]
  $columns = @($table.Columns | ForEach-Object ColumnName)
  foreach ($row in $table.Rows) {
    $item = [ordered]@{}
    for ($i = 0; $i -lt $columns.Count; $i++) { $item[$columns[$i]] = $row[$i] }
    [pscustomobject]$item
  }
}
function Get-Number($Value) { if ($null -eq $Value -or "$Value" -eq '') { return 0 } [double]$Value }

# Path A: ingest
$apim = Invoke-Logs "ApiManagementGatewayLogs | where TimeGenerated between (datetime($s) .. datetime($e)) and ApiId == 'ama17-ingest' | summarize n=count(), accepted=countif(ResponseCode == 202), p50=percentile(TotalTime, 50), p95=percentile(TotalTime, 95)"
$apimTotal = [int](Get-Number $apim[0].n); $apimAccepted = [int](Get-Number $apim[0].accepted)
Write-Check ($apimTotal -gt 0 -and $apimTotal -eq $apimAccepted) "A APIM ama17-ingest: $apimAccepted of $apimTotal requests 202 (mock -> APIM p50 $($apim[0].p50) ms, p95 $($apim[0].p95) ms)"
$raw = @(Invoke-Kql "RawIngest | where EventEnqueuedUtcTime between (datetime($s) .. datetime($e)) | summarize n=count(), p50=percentile(datetime_diff('millisecond', ingestion_time(), EventEnqueuedUtcTime), 50), p95=percentile(datetime_diff('millisecond', ingestion_time(), EventEnqueuedUtcTime), 95), mx=max(datetime_diff('millisecond', ingestion_time(), EventEnqueuedUtcTime))")
$rawCount = [int](Get-Number $raw[0].n)
Write-Check ($rawCount -eq $apimAccepted) "A Event Hubs -> Eventhouse RawIngest: $rawCount messages enqueued in the window (APIM 202: $apimAccepted)"
$p95 = (Get-Number $raw[0].p95) / 1000
Write-Check ($rawCount -gt 0 -and $p95 -le 300) ("A cross-region 1 Event Hubs (South India) -> Eventhouse (Central India): p50 {0:N1} s, p95 {1:N1} s, max {2:N1} s (limit 300 s)" -f ((Get-Number $raw[0].p50) / 1000), $p95, ((Get-Number $raw[0].mx) / 1000))
$intervals = @(Invoke-Kql "Readings | where ingestion_time() between (datetime($s) .. datetime($e)) | summarize n=count() by intervalStart | summarize intervals=count(), complete=countif(n == 2000), firstInterval=min(intervalStart), lastInterval=max(intervalStart)")
$ic = [int](Get-Number $intervals[0].intervals); $complete = [int](Get-Number $intervals[0].complete)
Write-Check ($ic -gt 0 -and $ic -eq $complete) "A Readings: $complete of $ic intervals with 2,000 readings ($($intervals[0].firstInterval) .. $($intervals[0].lastInterval))"

# Path B: agent run -> proposal
$ago = "ago($($TelemetryDays)d)"
$runner = Invoke-Logs "AppRequests | where TimeGenerated > $ago and AppRoleName == '$($outputs.rxFuncAgentrunName)' | summarize n=count(), failed=countif(Success == false), p50=percentile(DurationMs, 50), p95=percentile(DurationMs, 95) by Name"
foreach ($name in 'runs_http', 'tools_http') {
  $row = @($runner | Where-Object Name -eq $name)
  if (-not $row) { Write-Check $false "B runner ${name}: no request in $TelemetryDays days"; continue }
  $label = if ($name -eq 'tools_http') { 'B cross-region 3 read-only tools (South India) -> SQL analytics endpoint (Central India, TDS)' } else { 'B runner POST /runs' }
  Write-Check ([int]$row[0].failed -eq 0) ("{0}: {1} requests, failed {2}, p50 {3:N0} ms, p95 {4:N0} ms" -f $label, $row[0].n, $row[0].failed, (Get-Number $row[0].p50), (Get-Number $row[0].p95))
}
$launch = Invoke-Logs "AppDependencies | where TimeGenerated > $ago and Name == 'ama17.launch' | extend status=tostring(Properties['ama17.status']), reg=toint(Properties['ama17.registered']) | summarize n=count(), done=countif(status == 'done'), registered=sum(reg), lastLaunch=max(TimeGenerated)"
Write-Check ([int](Get-Number $launch[0].n) -gt 0 -and [int](Get-Number $launch[0].registered) -gt 0) "B launches: $($launch[0].done) of $($launch[0].n) done, proposals registered $($launch[0].registered) (last $($launch[0].lastLaunch))"
$kusto = Invoke-Logs "AppDependencies | where TimeGenerated > $ago and DependencyType == 'HTTP' and Data has '$(([uri]$fabric.eventhouseUri).Host)' | summarize n=count(), failed=countif(Success == false), p50=percentile(DurationMs, 50), p95=percentile(DurationMs, 95)"
Write-Check ([int](Get-Number $kusto[0].n) -gt 0 -and [int]$kusto[0].failed -eq 0) ("B/C Functions (South India) -> Eventhouse (Central India): {0} calls, failed {1}, p50 {2:N0} ms, p95 {3:N0} ms" -f $kusto[0].n, $kusto[0].failed, (Get-Number $kusto[0].p50), (Get-Number $kusto[0].p95))
& $runnerPath @context -Verify
Write-Check ($LASTEXITCODE -eq 0) 'B cross-region 2 notebook (Central India) -> runner (South India): 3e-fabric-runner-path.ps1 -Verify'

# Path C: proposal API <-> mock
$prop = Invoke-Logs "ApiManagementGatewayLogs | where TimeGenerated between (datetime($s) .. datetime($e)) and ApiId == 'ama17-proposals' | summarize n=count(), ok=countif(ResponseCode < 300), p50=percentile(TotalTime, 50), p95=percentile(TotalTime, 95) by OperationId"
$list = @($prop | Where-Object OperationId -eq 'list-proposals')
$expected = [math]::Max(1, [math]::Floor(($end - $start).TotalMinutes / 5) - 1)
$listCount = if ($list) { [int]$list[0].n } else { 0 }
Write-Check ($list -and [int]$list[0].ok -eq $listCount -and $listCount -ge $expected) ("C hespull GET /v1/proposals: {0} requests (expected at least {1}), all 2xx: {2} (mock -> APIM -> proposal API p50 {3} ms)" -f $listCount, $expected, [bool]($list -and [int]$list[0].ok -eq $listCount), $(if ($list) { $list[0].p50 } else { '-' }))
$ack = @($prop | Where-Object OperationId -eq 'ack-proposal')
if ($ExpectAck) {
  Write-Check ($ack -and [int]$ack[0].ok -gt 0 -and [int]$ack[0].ok -eq [int]$ack[0].n) "C hespull POST /v1/proposals/{id}/ack: $(if ($ack) { "$($ack[0].ok) of $($ack[0].n) 2xx" } else { 'none' })"
} else {
  Write-Host "INFO C ack in the window: $(if ($ack) { "$($ack[0].ok) of $($ack[0].n) 2xx" } else { 'none (no published proposal; use -ExpectAck after approving one)' })"
}
$timer = Invoke-Logs "AppRequests | where TimeGenerated between (datetime($s) .. datetime($e)) and AppRoleName == '$($outputs.rxFuncPropapiName)' | summarize n=count(), failed=countif(Success == false) by Name"
$expire = @($timer | Where-Object Name -eq 'expire_timer')
Write-Check ($expire -and [int]$expire[0].failed -eq 0 -and [int]$expire[0].n -ge $expected) "C proposal API expiry timer: $(if ($expire) { "$($expire[0].n) runs, failed $($expire[0].failed)" } else { 'no run' })"

if ($failures) { Write-Host "NG  $failures check(s) failed"; exit 1 }
Write-Host 'OK  all checks passed'
