[CmdletBinding()]
param()

# T-97: the collection efficiency check of 3g-demo-data.ps1 -Verify compares Gold with the local generator as of the
# latest snapshot (infra/scripts/lib/demo-billing.ps1) instead of the fixed summary 80.44 %. No Azure call: Gold is built
# here from the generator's own output. Needs the .venv Python (as the script).
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
. (Join-Path $repo 'infra\scripts\lib\demo-billing.ps1')

$count = 0
function Assert-True([bool]$Condition, [string]$Name) {
  if (-not $Condition) { throw "FAIL $Name" }
  Write-Host "PASS $Name"
  $script:count++
}
function Copy-Gold([object]$Expected) {
  return @($Expected.periods.PSObject.Properties | ForEach-Object {
      [pscustomobject]@{ billingPeriod = $_.Name; paidAmount = [double]$_.Value.paidAmount; billedAmount = [double]$_.Value.billedAmount } })
}

# ---- the snapshot ID carries the data time --------------------------------------------------------------------------
$at = ConvertFrom-AmaSnapshotId 'MDMS-JW-20261202-1015-SNAP'
Assert-True ($at -eq [datetime]::new(2026, 12, 2, 10, 15, 0, [DateTimeKind]::Utc) -and $at.Kind -eq 'Utc') 'snapshot ID -> data time (UTC)'
$threw = $false; try { ConvertFrom-AmaSnapshotId 'MDMS-JW-SNAP' | Out-Null } catch { $threw = $true }
Assert-True $threw 'a snapshot ID without a data time is refused'

# ---- the local generator as of December -------------------------------------------------------------------------------
$december = Get-AmaExpectedCollection -Repo $repo -DataTime $at -DueBefore ([datetime]'2026-12-02')
Assert-True ((@($december.window) -join ',') -eq '2026-06,2026-07,2026-08,2026-09,2026-10,2026-11') 'window of 2026-12-02 is 2026-06 .. 2026-11'
Assert-True ((@($december.windowDue) -join ',') -eq '2026-06,2026-07,2026-08,2026-09,2026-10') 'due before 2026-12-02: 2026-06 .. 2026-10'
Assert-True ([math]::Abs([double]$december.collectionEfficiency - 0.8044) -lt 0.01) ("about the summary's 80 % ({0:P2})" -f [double]$december.collectionEfficiency)

# Gold as the mock side sends it (the same generator): every check OK
$results = Test-AmaCollection -Gold (Copy-Gold $december) -Expected $december
Assert-True ($results.Count -eq 3 -and -not @($results | Where-Object { -not $_.Ok })) "Gold equal to the local generator: OK ($(@($results | ForEach-Object { $_.Message }) -join ' | '))"

# Silver keeps 2026-05 from the November snapshots: the local value is computed for the months Gold counts
$withMay = Get-AmaExpectedCollection -Repo $repo -DataTime $at -DueBefore ([datetime]'2026-12-02') -Periods @('2026-05', '2026-06', '2026-07', '2026-08', '2026-09', '2026-10')
$results = Test-AmaCollection -Gold (Copy-Gold $withMay) -Expected $withMay
Assert-True (-not @($results | Where-Object { -not $_.Ok })) 'a month that left the window (2026-05) still in Gold: OK'

# The failure of T-95: 2026-10 counted with no payment (bills as of 2026-11-02) -> NG
$broken = Copy-Gold $december
($broken | Where-Object billingPeriod -eq '2026-10').paidAmount = 0.0
$results = Test-AmaCollection -Gold $broken -Expected $december
Assert-True (-not $results[1].Ok -and -not $results[2].Ok) "a due month without payments: NG ($($results[1].Message))"

# A due month missing from Gold, or a month Gold counts that is not due locally -> NG
$results = Test-AmaCollection -Gold @(Copy-Gold $december | Where-Object billingPeriod -ne '2026-10') -Expected $december
Assert-True (-not $results[0].Ok) "a due month missing in Gold: NG ($($results[0].Message))"
$extra = @(Copy-Gold $december) + [pscustomobject]@{ billingPeriod = '2026-11'; paidAmount = 1.0; billedAmount = 2.0 }
Assert-True (-not (Test-AmaCollection -Gold $extra -Expected $december)[0].Ok) 'a month not yet due locally counted in Gold: NG'

# S5 (MTR-0016: two months unpaid, about INR 1,700 each) stays inside the tolerances
$s5 = Copy-Gold $december
foreach ($p in '2026-09', '2026-10') { ($s5 | Where-Object billingPeriod -eq $p).paidAmount -= 1700.0 }
$results = Test-AmaCollection -Gold $s5 -Expected $december
Assert-True (-not @($results | Where-Object { -not $_.Ok })) "S5 active: OK ($($results[1].Message))"

# ---- 3g-demo-data.ps1 uses it -----------------------------------------------------------------------------------------
$script = Get-Content -Raw -LiteralPath (Join-Path $repo 'infra\scripts\postdeploy\3g-demo-data.ps1')
$errors = $null
[System.Management.Automation.Language.Parser]::ParseInput($script, [ref]$null, [ref]$errors) | Out-Null
Assert-True (-not $errors) '3g-demo-data.ps1 parses'
Assert-True ($script -match 'lib\\demo-billing\.ps1' -and $script -match 'Test-AmaCollection' -and $script -match 'ConvertFrom-AmaSnapshotId') '3g-demo-data.ps1 checks with demo-billing.ps1'
Assert-True ($script -notmatch '0\.8044' -and $script -notmatch 'summaryEfficiency') '3g-demo-data.ps1 has no fixed collection efficiency'

Write-Host "All $count tests passed."
