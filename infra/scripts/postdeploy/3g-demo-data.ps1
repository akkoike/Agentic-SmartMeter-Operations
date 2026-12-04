<#
.SYNOPSIS
  Stage 3g (T-31; 04 D-66 (c), D-67 (b)): initialize the demo data and verify it.

.DESCRIPTION
  Order (design doc 12.2; nb_reset is part of T-33): nb_backfill (reads the stored dataset again; ingests only missing
  days) -> nb_backfill_gap (live intervals the Eventhouse lost, 06 open item #21) -> wait until Bronze mirrors them ->
  all parts of I-04 (one run of the mock job caj-ama17-custpush) -> nb_silver -> nb_gold (pl_daily, until T-20).
  The scenario meters (S2 MTR-0002, S2' MTR-0003, S3 MTR-0001 / TR-01) stay in the normal state: no scenario is active,
  so the operator injects them from the mock screen during the demo.
  (none)   Apply: run the order above (Fabric jobs, one mock job run). Idempotent: MERGE and missing-only ingestion.
  -Plan    Show the order. No changes.
  -Verify  Read-only: nb_backfill and nb_backfill_gap checks (30 days, every interval since the switch time complete,
           Bronze mirrored), the latest customer snapshot complete with 2,000 customers, Gold continuous by day, the
           30-day loss rate within 1 point of the generator summary (T-13: 21.78 %), the collection efficiency equal to
           the local generator's as of the latest snapshot (T-97: the mock side sends the bills as of the data time of
           each snapshot; same due rule as Gold; infra/scripts/lib/demo-billing.ps1), the billing periods of the latest
           snapshot, the generator version equal to the mock image version (T-17). Exit code 1 on failure.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Plan')][switch]$Plan,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
$repo = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
$notebooks = Join-Path $PSScriptRoot '3e-fabric-notebooks.ps1'
$mockGroup = $env:AMA17_MOCK_RG ?? 'AMA-17-Dev-Moc-rg'
$custpush = 'caj-ama17-custpush-dev-inc-001'
# Generator summary of T-13 (2,000 meters, 30 days, version 0.2.0): loss rate. The collection efficiency follows the
# data time of the latest snapshot (T-97) and is recomputed by the local generator (demo-billing.ps1).
$summaryLossRate = 0.2178
. (Join-Path $PSScriptRoot '..\lib\demo-billing.ps1')

if ($Plan) {
  & (Join-Path $PSScriptRoot '..\predeploy\3a-resource-groups.ps1') @context -Verify
  Write-Host 'RUN  nb_backfill (re-read the stored dataset; ingest only missing days)'
  Write-Host 'RUN  nb_backfill_gap (only the 15-minute intervals with no reading since the switch time)'
  Write-Host 'WAIT Bronze bronze_raw mirrors the gap messages (OneLake mirror, target 5 minutes)'
  Write-Host "RUN  mock job $custpush once (all parts of I-04 through APIM)"
  Write-Host 'RUN  nb_silver, then nb_gold (pl_daily until T-20)'
  Write-Host 'THEN -Verify'
  return
}

if (-not $Verify) {
  & $notebooks @context -Notebook nb_backfill, nb_backfill_gap -Run
  for ($i = 0; $i -lt 20; $i++) {
    try { & $notebooks @context -Notebook nb_backfill_gap -Verify | Out-Null; break } catch { Write-Host 'Waiting for the Bronze mirror ...'; Start-Sleep -Seconds 60 }
  }
  $execution = az containerapp job start -g $mockGroup -n $custpush --subscription $SubscriptionId --query name -o tsv --only-show-errors
  if ($LASTEXITCODE -ne 0 -or -not $execution) { throw "Cannot start $custpush." }
  do {
    Start-Sleep -Seconds 20
    $status = az containerapp job execution show -g $mockGroup -n $custpush --job-execution-name $execution --subscription $SubscriptionId --query properties.status -o tsv --only-show-errors
  } while ($status -in 'Running', 'Processing')
  if ($status -ne 'Succeeded') { throw "$custpush ended $status." }
  Write-Host "$custpush $execution Succeeded"
  Start-Sleep -Seconds 120  # Eventstream -> Eventhouse -> Bronze for the snapshot
  & $notebooks @context -Notebook nb_silver, nb_gold -Run
  Write-Host 'Done. Next: -Verify.'
  return
}

$failed = $false
function Check([bool]$Ok, [string]$Message) { if ($Ok) { Write-Host "OK  $Message" } else { Write-Host "NG  $Message"; $script:failed = $true } }
try { & $notebooks @context -Notebook nb_backfill, nb_backfill_gap, nb_silver, nb_gold -Verify } catch { $failed = $true; Write-Host "NG  $($_.Exception.Message)" }

$fabricPath = Join-Path $repo ".azure\$Env\fabric.json"
$fabric = Get-Content -Raw -LiteralPath $fabricPath | ConvertFrom-Json
$kustoToken = az account get-access-token --resource https://kusto.kusto.windows.net --query accessToken -o tsv --only-show-errors
$body = @{ db = $fabric.eventhouseDatabase; csl = 'CustomerSnapshots | extend n = array_length(customers) | summarize customers = sum(n), parts = dcount(partNumber), partCount = max(partCount), ingested = max(ingestedAt) by snapshotId | top 1 by ingested desc' } | ConvertTo-Json
$snapshot = (Invoke-RestMethod -Method Post -Uri "$($fabric.eventhouseUri)/v1/rest/query" -Headers @{ Authorization = 'Bearer ' + $kustoToken } -ContentType 'application/json' -Body $body).Tables[0].Rows[0]
Check ($snapshot -and [long]$snapshot[1] -eq 2000 -and [long]$snapshot[2] -eq [long]$snapshot[3]) "latest customer snapshot $($snapshot[0]): $($snapshot[1]) customers, parts $($snapshot[2])/$($snapshot[3])"

$connection = [System.Data.SqlClient.SqlConnection]::new("Server=$($fabric.lakehouseSqlEndpoint),1433;Database=$($fabric.lakehouseDatabase);Encrypt=True;Connect Timeout=60")
$connection.AccessToken = az account get-access-token --resource https://database.windows.net --query accessToken -o tsv --only-show-errors
$connection.Open()
function Get-Row([string]$Sql) {
  $command = $connection.CreateCommand(); $command.CommandText = $Sql; $command.CommandTimeout = 180
  $reader = $command.ExecuteReader(); try { if ($reader.Read()) { $values = New-Object object[] $reader.FieldCount; $null = $reader.GetValues($values); return ,$values } } finally { $reader.Close() }
}
function Get-Rows([string]$Sql) {
  $command = $connection.CreateCommand(); $command.CommandText = $Sql; $command.CommandTimeout = 180
  $rows = [System.Collections.Generic.List[object]]::new()
  $reader = $command.ExecuteReader()
  try { while ($reader.Read()) { $row = [ordered]@{}; for ($i = 0; $i -lt $reader.FieldCount; $i++) { $row[$reader.GetName($i)] = $reader.GetValue($i) }; $rows.Add([pscustomobject]$row) } } finally { $reader.Close() }
  return ,$rows
}
try {
  $days = Get-Row "SELECT COUNT(DISTINCT [date]), DATEDIFF(day, MIN([date]), MAX([date])) + 1, MIN([date]), MAX([date]) FROM gold_energy_balance"
  Check ([long]$days[0] -eq [long]$days[1]) "Gold gold_energy_balance continuous by day: $($days[0]) of $($days[1]) days ($(([datetime]$days[2]).ToString('yyyy-MM-dd')) .. $(([datetime]$days[3]).ToString('yyyy-MM-dd')))"
  $loss = Get-Row "SELECT SUM(lossKWh) / SUM(suppliedKWh) FROM gold_energy_balance WHERE assetType = 'FEEDER' AND [date] < '$(& (Join-Path $repo '.venv\Scripts\python.exe') -c "import sys; sys.path.insert(0, r'$repo\src\data'); from ama17_data import GeneratorConfig; print(GeneratorConfig().end.date())")'"
  Check ([math]::Abs([double]$loss[0] - $summaryLossRate) -lt 0.01) ("30-day loss rate {0:P2} (generator summary {1:P2}; within 1 point: interpolation of missing readings)" -f [double]$loss[0], $summaryLossRate)
  # T-97: the latest snapshot's data time (in its ID) decides the bills the mock side sent; Gold counts the bills due
  # before the snapshot day (gold.collection_efficiency). Silver keeps months that have left the window, so the local
  # value is computed for the months Gold counts.
  $latest = Get-Row 'SELECT TOP 1 snapshotId, snapshotAt FROM silver_customers'
  $snapshotId = [string]$latest[0]
  if ($snapshotId -notmatch '^[A-Za-z0-9-]+$') { throw "Unexpected snapshot ID: $snapshotId" }
  $snapshotDay = ([datetime]$latest[1]).Date
  $gold = Get-Rows 'SELECT billingPeriod, paidAmount, billedAmount FROM gold_collection_efficiency'
  $expected = Get-AmaExpectedCollection -Repo $repo -DataTime (ConvertFrom-AmaSnapshotId $snapshotId) -DueBefore $snapshotDay -Periods @($gold | ForEach-Object { [string]$_.billingPeriod })
  foreach ($result in (Test-AmaCollection -Gold @($gold) -Expected $expected)) { Check $result.Ok $result.Message }
  $billing = Get-Row "SELECT COUNT(DISTINCT billingPeriod), COUNT(*), MIN(billingPeriod), MAX(billingPeriod) FROM silver_billing WHERE snapshotId = '$snapshotId'"
  $window = @($expected.window)
  Check ([long]$billing[0] -eq $window.Count -and [string]$billing[2] -eq $window[0] -and [string]$billing[3] -eq $window[-1] -and [long]$billing[1] -eq [long]$expected.windowBills) "silver_billing of $snapshotId`: $($billing[0]) billing periods ($($billing[2]) .. $($billing[3])), $($billing[1]) bills (local generator: $($window[0]) .. $($window[-1]), $($expected.windowBills) bills)"
} finally { $connection.Close() }

$version = (& (Join-Path $repo '.venv\Scripts\python.exe') -c "import sys; sys.path.insert(0, r'$repo\src\data'); import ama17_data; print(ama17_data.__version__)").Trim()
$image = az containerapp job show -g $mockGroup -n $custpush --subscription $SubscriptionId --query 'properties.template.containers[0].image' -o tsv --only-show-errors
Check ($image -match ":$([regex]::Escape($version))-") "generator version $version equals the mock image version ($image)"

if ($failed) { throw 'Demo data verification failed. See NG results above.' }
Write-Host 'OK  all checks passed'
