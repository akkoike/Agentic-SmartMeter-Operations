[CmdletBinding()]
param()
# T-37 / T-20: 3e-fabric-alerts.ps1 -Verify -Since reads the Fabric job times (startTimeUtc without a zone) as UTC, so
# the alert runs are counted on any PC time zone, and an empty run list does not stop the check with an index error.
# The job polls of -RunDaily / -Run survive an answer without a status.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repo = Join-Path $PSScriptRoot '..\..\..'
$script = Join-Path $repo 'infra\scripts\postdeploy\3e-fabric-alerts.ps1'
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $script), [ref]$null, [ref]$null)
$function = $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'ConvertTo-UtcTime' }, $true) | Select-Object -First 1
if (-not $function) { throw 'ConvertTo-UtcTime not found.' }
. ([scriptblock]::Create($function.Extent.Text))

$expected = [datetime]::new(2026, 11, 6, 13, 48, 29, [DateTimeKind]::Utc)
foreach ($text in '2026-11-06T13:48:29', '2026-11-06T13:48:29.5987753', '2026-11-06T13:48:29Z', '2026-11-06T22:48:29+09:00') {
  $value = ConvertTo-UtcTime $text
  if ($value.Kind -ne [DateTimeKind]::Utc) { throw "$text is not read as UTC (Kind $($value.Kind))." }
  if ([math]::Abs(($value - $expected).TotalSeconds) -ge 1) { throw "$text read as $($value.ToString('o')), expected $($expected.ToString('o'))." }
}
Write-Host 'PASS job times without a zone are UTC; zoned times are converted to UTC'

$text = Get-Content -Raw -LiteralPath $script
$verify = $text.Substring($text.IndexOf('# ---- Verify'))
if ($verify -match '\[datetime\]::Parse\(') { throw 'The Verify section still parses times with [datetime]::Parse (local time).' }
if ($verify -match "\}\)\[0\]") { throw 'The Verify section indexes a possibly empty list with [0] (StrictMode error).' }
Write-Host 'PASS -Verify uses ConvertTo-UtcTime and Select-Object -First 1'

# -RunDaily (3e-fabric-alerts.ps1) and -Run (3e-fabric-run-agent.ps1) keep waiting when a poll answers without a status
# (2026-11-06: one poll during pl_daily stopped -RunDaily with "property 'status' not found" while the run completed).
$guard = "if (-not `$state -or -not `$state.PSObject.Properties['status']) { `$state = [pscustomobject]@{ status = 'InProgress'"
foreach ($name in '3e-fabric-alerts.ps1', '3e-fabric-run-agent.ps1') {
  $body = Get-Content -Raw -LiteralPath (Join-Path $repo "infra\scripts\postdeploy\$name")
  if (-not $body.Contains($guard)) { throw "$name has no guard for a poll without a status." }
  if ($body -match "ConvertFrom-Json(?: -DateKind String)?\)\r?\n\s*\} while \(\`$state\.status") { throw "$name reads `$state.status right after an unguarded poll." }
}
Write-Host 'PASS the job polls of -RunDaily and -Run tolerate an answer without a status'
Write-Host 'PASS 3 tests'
