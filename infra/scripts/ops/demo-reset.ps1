<#
.SYNOPSIS
  Operations (T-33; 04 D-66 (c), T-31): initialize the demo data after a demo, in the order
  nb_reset -> nb_backfill (read again) -> switch time -> all parts of I-04 -> pl_daily.

.DESCRIPTION
  Builds on infra/scripts/postdeploy/3g-demo-data.ps1 (T-31) and adds the reset of what a demo leaves behind
  (06-tasks T-33, requirements ①-④):
   1. Suspend the mock jobs that generate and send data and pull proposals (metersim, hespush, hespull), wait for their
      running executions and -SettleMinutes more, so nothing is in flight through Event Hubs.
   2. ③ Mock side: one execution of the custpush job with the command "python -m ama17_mock.reset --resume-at <T>"
      (T = the current 15-minute interval): scenario cleared, rows from T on and unsent rows deleted, generator state
      recomputed for T in the normal state, data clock back to normal (real time), push cursor T.
   3. ①② nb_reset (3e-fabric-reset.ps1 -Run -Until T): open proposals end through the proposal API (expired / failed,
      WORM) and the runner's limit slots are freed; the live data from the first interval that is not the normal data
      is deleted from the Eventhouse, Bronze, Silver and the dated Gold tables and rebuilt in the normal state up to T.
   4. Resume the three mock jobs: live data continues from T.
   5. nb_backfill: reads the stored 30-day dataset again (ingests only missing days).
   6. Switch time: the mock jobs' AMA17_SWITCH_TIME (empty = generator end) equals the end of nb_backfill. It is a
      setting of infra/main.bicep (AMA17_MOCK_SWITCH_TIME); this script checks it and stops when they differ.
   7. ④ All parts of I-04: one execution of the custpush job (the scenario is already cleared, so the snapshot is the
      normal one), then wait -SyncMinutes (at least 20, T-37) and until the SQL analytics endpoint shows every part of
      the new snapshot in bronze_raw. Each read is preceded by refreshMetadata of the endpoint, and a transient read
      failure (SqlException; the endpoint can still point at the Bronze files nb_reset replaced) is retried within the
      same limit (T-99).
   8. pl_daily now (infra/scripts/ops/demo-daily.ps1, -Agents A-01 by default).
  -DryRun  Steps 2 and 3 in dry-run mode only (the mock and nb_reset report what they would change); the jobs are not
           suspended. Nothing changes except two job executions that write nothing.
  -Plan    Show the order with the resolved names and the current state. No changes.
  -Verify  Read-only: 3g-demo-data.ps1 -Verify (Bronze, Silver, Gold, customers, versions), the latest nb_reset report
           of an applied run is "ok", and the mock jobs are running.
  Irreversible: Eventhouse soft deletes and the closed proposals (WORM keeps them; they cannot be reopened).
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Apply')][switch]$Plan,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [Parameter(ParameterSetName = 'Apply')][switch]$DryRun,
  [Parameter(ParameterSetName = 'Apply')][ValidateRange(0, 30)][int]$SettleMinutes = 5,
  [Parameter(ParameterSetName = 'Apply')][ValidateRange(20, 120)][int]$SyncMinutes = 20,
  [Parameter(ParameterSetName = 'Apply')][ValidateRange(0.25, 90)][double]$ScanDays = 7,
  [Parameter(ParameterSetName = 'Apply')][ValidatePattern('^A-0[1-5](,A-0[1-5])*$')][string]$Agents = 'A-01',
  [Parameter(ParameterSetName = 'Apply')][ValidateLength(1, 500)][string]$Reason = 'demo initialization (T-33)',
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '..\lib\ops-common.ps1')

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
Assert-AmaContext @context
$repo = $script:AmaRepo
$postdeploy = Join-Path $PSScriptRoot '..\postdeploy'
$outputs = Read-AmaJson -Env $Env -File 'outputs.json'
$fabricInfo = Read-AmaJson -Env $Env -File 'fabric.json'
$jobs = Get-AmaMockJobs -SubscriptionId $SubscriptionId -EnvironmentId (Get-AmaValue $outputs 'mockEnvironmentId')
foreach ($k in 'metersim', 'hespush', 'hespull', 'custpush') { if (-not $jobs.Contains($k)) { throw "Mock job $k not found in the mock Container Apps environment." } }
$feeding = @($jobs['metersim'], $jobs['hespush'], $jobs['hespull'])
$custpush = $jobs['custpush']
$python = Join-Path $repo '.venv\Scripts\python.exe'
$generatorEnd = (& $python -c "import sys; sys.path.insert(0, r'$repo\src\data'); from ama17_data import GeneratorConfig; print(GeneratorConfig().end.strftime('%Y-%m-%dT%H:%M:%SZ'))").Trim()
$token = Get-FabricToken
$ws = Get-AmaValue $fabricInfo 'workspaceId'
$workspaceName = (Invoke-FabricApi -Token $token -Method Get -Path "workspaces/$ws").displayName

function Get-SwitchSetting {
  $setting = @($custpush.Container.env | Where-Object { $_.name -eq 'AMA17_SWITCH_TIME' } | ForEach-Object { [string]$_.value }) | Select-Object -First 1
  if ($setting) { return $setting } else { return $generatorEnd }
}

$resumeAt = (Get-FloorInterval (Get-Date).ToUniversalTime()).ToString('yyyy-MM-ddTHH:mm:ssZ')
$resetArgs = @('--resume-at', $resumeAt) + $(if ($DryRun) { @('--dry-run') } else { @() })

if ($Plan) {
  Write-Host "Workspace $workspaceName ($ws); mock jobs: $(($jobs.Values | ForEach-Object { "$($_.Name) [$($_.State)]" }) -join ', ')"
  Write-Host "Data time T = $resumeAt (recomputed when Apply runs: the current 15-minute interval)"
  if (-not $DryRun) {
    foreach ($j in $feeding) { Write-Host "SUSPEND  $($j.Name), wait for running executions, then $SettleMinutes min for messages in flight" }
  }
  Write-Host "RUN      $($custpush.Name) once with: python -m ama17_mock.reset $($resetArgs -join ' ') (③ mock state, clock, scenario)"
  & (Join-Path $postdeploy '3e-fabric-reset.ps1') @context -Run -Plan -Until $resumeAt -ScanDays $ScanDays -Reason $Reason -DryRun:$DryRun -Env $Env
  if ($DryRun) { return }
  foreach ($j in $feeding) { Write-Host "RESUME   $($j.Name)" }
  Write-Host 'RUN      nb_backfill (read the stored dataset again; ingest only missing days)'
  $switch = Get-SwitchSetting
  Write-Host "$(if ($switch -eq $generatorEnd) { 'OK      ' } else { 'STOP    ' }) switch time: mock $switch, nb_backfill end $generatorEnd$(if ($switch -ne $generatorEnd) { ' (fix AMA17_MOCK_SWITCH_TIME and redeploy first)' })"
  Write-Host "RUN      $($custpush.Name) once (all parts of I-04, the normal snapshot), wait at least $SyncMinutes min and until bronze_raw (SQL endpoint) shows every part (refreshMetadata before each read; transient read failures retried until $($SyncMinutes + 40) min)"
  & (Join-Path $PSScriptRoot 'demo-daily.ps1') @context -Plan -Agents $Agents -Env $Env
  Write-Host 'THEN     -Verify'
  Write-Host 'IRREVERSIBLE Eventhouse soft deletes; closed proposals (kept in WORM, cannot be reopened); deleted mock rows'
  return
}

if ($Verify) {
  try { & (Join-Path $postdeploy '3g-demo-data.ps1') @context -Verify -Env $Env } catch { Write-Check $false $_.Exception.Message }
  try { & (Join-Path $postdeploy '3e-fabric-reset.ps1') @context -Verify -RequireApplied -Env $Env } catch { Write-Check $false $_.Exception.Message }
  foreach ($j in $feeding) { Write-Check ($j.State -eq 'Ready') "mock job $($j.Name) is running ($($j.State))" }
  $switch = Get-SwitchSetting
  Write-Check ($switch -eq $generatorEnd) "switch time of the mock ($switch) equals the end of nb_backfill ($generatorEnd)"
  if ($script:OpsFailed) { throw 'Demo reset verification failed. See NG results above.' }
  Write-Host 'OK  all checks passed'
  return
}

$started = Get-Date
if (@(Get-RunningExecutions $custpush).Count) { throw "$($custpush.Name) is running (scheduled I-04); try again after it ends." }
if (-not $DryRun) {
  foreach ($j in $feeding | Where-Object State -ne 'Suspended') {
    Write-Host "Suspending $($j.Name) ..."
    Invoke-ArmJson post "$($j.Id)/suspend" $script:JobsApi | Out-Null
  }
  Wait-JobsIdle -Jobs $feeding
  if ($SettleMinutes) { Write-Host "Waiting $SettleMinutes min for messages in flight ..."; Start-Sleep -Seconds (60 * $SettleMinutes) }
  $resumeAt = (Get-FloorInterval (Get-Date).ToUniversalTime()).ToString('yyyy-MM-ddTHH:mm:ssZ')
  $resetArgs = @('--resume-at', $resumeAt)
}
Write-Host "③ mock reset to $resumeAt ($($custpush.Name), one execution) ..."
$execution = Start-JobCommand -Job $custpush -Command @('python', '-m', 'ama17_mock.reset') -Arguments $resetArgs
$status = Wait-JobExecution -Job $custpush -Execution $execution
if ($status -ne 'Succeeded') { throw "Mock reset execution $execution ended $status; the jobs stay suspended. Check its log, then run again." }
Write-Host "Mock reset $execution Succeeded"
Write-Host "①② nb_reset until $resumeAt ..."
& (Join-Path $postdeploy '3e-fabric-reset.ps1') @context -Run -Until $resumeAt -ScanDays $ScanDays -Reason $Reason -DryRun:$DryRun -Env $Env
if ($DryRun) { Write-Host "Dry run done in $([math]::Round(((Get-Date) - $started).TotalMinutes, 1)) min; nothing changed."; return }
foreach ($j in $feeding) {
  Write-Host "Resuming $($j.Name) ..."
  Invoke-ArmJson post "$($j.Id)/resume" $script:JobsApi | Out-Null
}
& (Join-Path $postdeploy '3e-fabric-notebooks.ps1') @context -Notebook nb_backfill -Run -WorkspaceName $workspaceName -LakehouseName $fabricInfo.lakehouseDatabase -Env $Env
$switch = Get-SwitchSetting
if ($switch -ne $generatorEnd) { throw "Switch time of the mock ($switch) differs from the end of nb_backfill ($generatorEnd): set AMA17_MOCK_SWITCH_TIME and redeploy (3a-deploy.ps1), then run the remaining steps." }
Write-Host "Switch time $switch (mock) = $generatorEnd (nb_backfill)"
Write-Host '④ all parts of I-04 ...'
$null = Send-CustomerSnapshot -Job $custpush -FabricInfo $fabricInfo -SyncMinutes $SyncMinutes
& (Join-Path $PSScriptRoot 'demo-daily.ps1') @context -Agents $Agents -Env $Env
Write-Host "Demo reset done in $([math]::Round(((Get-Date) - $started).TotalMinutes, 1)) min. Next: -Verify."
