# T-97: the collection efficiency check of infra/scripts/postdeploy/3g-demo-data.ps1 -Verify.
# The mock side sends the bills as of the data time of each customer snapshot (the six months before its month, paid as
# of its day), so the expected value is no longer the fixed generator summary (80.44 % as of 2026-11-02): the local
# generator (src/data, the same version as the mock image) recomputes it for the latest snapshot, with the rule of
# gold_collection_efficiency (bills due before the snapshot day). Read-only; no Azure call.

# Tolerances (absolute, as fractions):
# - The values are the same generator's, so Gold and the local value differ only by float sums (below 1e-9) unless a
#   scenario changed bills. S5 (MTR-0016, two months unpaid) moves one month by at most about 1/825 per bill (0.0013) and
#   the total by about 2/4,950 (0.0004).
# - The failure this check is for (a due month without payments, T-97) moves the month by about 0.8 and the total by
#   more than 0.1; a missing or extra month is reported by the period check.
$script:AmaCollectionTotalTolerance = 0.001
$script:AmaCollectionPeriodTolerance = 0.003

function ConvertFrom-AmaSnapshotId {
  <# The data time of a customer snapshot: MDMS-JW-yyyyMMdd-HHmm-SNAP (src/mock/ama17_mock/push.py), UTC. #>
  param([Parameter(Mandatory)][string]$SnapshotId)
  if ($SnapshotId -notmatch '-(\d{8})-(\d{4})-SNAP$') { throw "Snapshot ID without a data time: $SnapshotId" }
  return [datetime]::ParseExact("$($Matches[1])$($Matches[2])", 'yyyyMMddHHmm', [cultureinfo]::InvariantCulture,
    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal)
}

function Get-AmaExpectedCollection {
  <# Runs `python -m ama17_data collection` of src/data with the .venv Python and returns its JSON. #>
  param([Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][datetime]$DataTime, [Parameter(Mandatory)][datetime]$DueBefore,
    [string[]]$Periods = @())
  $python = Join-Path $Repo '.venv\Scripts\python.exe'
  $arguments = @('collection', '--as-of', $DataTime.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:00'Z'", [cultureinfo]::InvariantCulture), '--due-before', $DueBefore.ToString('yyyy-MM-dd'))
  $selected = @($Periods | Where-Object { $_ })
  foreach ($p in $selected) { if ($p -notmatch '^\d{4}-\d{2}$') { throw "Not a billing period: $p" } }
  if ($selected) { $arguments += @('--periods', ($selected -join ',')) }
  $code = "import sys; sys.path.insert(0, r'$Repo\src\data'); from ama17_data.cli import main; sys.exit(main(sys.argv[1:]))"
  $output = & $python -c $code @arguments
  if ($LASTEXITCODE -ne 0) { throw "ama17_data collection failed ($LASTEXITCODE)." }
  return ($output -join "`n") | ConvertFrom-Json
}

function Test-AmaCollection {
  <# Compares gold_collection_efficiency (rows with billingPeriod, paidAmount, billedAmount) with the local value.
     Returns one result per check: @{ Ok; Message }. #>
  param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Gold, [Parameter(Mandatory)][object]$Expected)
  $results = [System.Collections.Generic.List[object]]::new()
  $goldPeriods = @($Gold | ForEach-Object { [string]$_.billingPeriod } | Sort-Object)
  $expectedPeriods = @($Expected.periods.PSObject.Properties.Name | Sort-Object)
  $missing = @($Expected.windowDue | Where-Object { $_ -notin $goldPeriods })
  $extra = @($goldPeriods | Where-Object { $_ -notin $expectedPeriods })
  $results.Add(@{ Ok = (-not $missing -and -not $extra -and $goldPeriods.Count -gt 0)
      Message = "Gold due periods $($goldPeriods -join ', ') (data time $($Expected.asOf), due before $($Expected.dueBefore); missing: $(if ($missing) { $missing -join ', ' } else { 'none' }); not due locally: $(if ($extra) { $extra -join ', ' } else { 'none' }))" })
  $paid = 0.0; $billed = 0.0; $worst = 0.0; $worstPeriod = ''
  foreach ($row in $Gold) {
    $paid += [double]$row.paidAmount; $billed += [double]$row.billedAmount
    $local = $Expected.periods.PSObject.Properties[[string]$row.billingPeriod]
    if (-not $local) { continue }
    $diff = [math]::Abs([double]$row.paidAmount / [double]$row.billedAmount - [double]$local.Value.collectionEfficiency)
    if ($diff -ge $worst) { $worst = $diff; $worstPeriod = [string]$row.billingPeriod }
  }
  $goldValue = if ($billed) { $paid / $billed } else { [double]::NaN }
  $localPaid = 0.0; $localBilled = 0.0
  foreach ($p in $goldPeriods) {
    $local = $Expected.periods.PSObject.Properties[$p]
    if ($local) { $localPaid += [double]$local.Value.paidAmount; $localBilled += [double]$local.Value.billedAmount }
  }
  $localValue = if ($localBilled) { $localPaid / $localBilled } else { [double]::NaN }
  $results.Add(@{ Ok = ([math]::Abs($goldValue - $localValue) -lt $script:AmaCollectionTotalTolerance)
      Message = ("collection efficiency {0:P2} over {1} due periods (local generator as of the snapshot {2:P2}; within {3:P1})" -f $goldValue, $goldPeriods.Count, $localValue, $script:AmaCollectionTotalTolerance) })
  $results.Add(@{ Ok = ($worst -lt $script:AmaCollectionPeriodTolerance)
      Message = ("collection efficiency per period: largest difference {0:P2} ({1}; within {2:P1})" -f $worst, $worstPeriod, $script:AmaCollectionPeriodTolerance) })
  return , $results
}
