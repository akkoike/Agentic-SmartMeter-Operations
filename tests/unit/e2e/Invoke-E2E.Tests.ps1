[CmdletBinding()]
param()
# T-35: the E2E script (tests/integration/e2e) plans around the daily jobs, checks the scenarios, the closed network and
# the trace on what it reads, writes only sanitized summaries, and changes nothing outside -Run (which always clears the
# scenario it injected). Run with: pwsh -File tests/unit/e2e/Invoke-E2E.Tests.ps1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repo = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
$e2e = Join-Path $repo 'tests\integration\e2e'
$script = Join-Path $e2e 'Invoke-E2E.ps1'
$count = 0
function Assert-True([bool]$Condition, [string]$Name) { if (-not $Condition) { throw "FAIL $Name" }; Write-Host "PASS $Name"; $script:count++ }
function Assert-Throws([scriptblock]$Block, [string]$Pattern, [string]$Name) {
  $message = $null
  try { & $Block | Out-Null } catch { $message = $_.Exception.Message }
  Assert-True ($null -ne $message -and $message -match $Pattern) "$Name ($message)"
}
. (Join-Path $e2e 'E2E.Common.ps1')

# ---- static checks ----------------------------------------------------------------------------------------------------
foreach ($file in $script, (Join-Path $e2e 'E2E.Common.ps1')) {
  $errors = $null
  $ast = [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$null, [ref]$errors)
  Assert-True (-not $errors) "$(Split-Path $file -Leaf) parses"
}
$ast = [System.Management.Automation.Language.Parser]::ParseFile($script, [ref]$null, [ref]$null)
$params = @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
Assert-True ('Plan' -in $params -and 'Verify' -in $params -and 'Run' -in $params) 'has -Plan, -Verify and -Run'
$code = (Get-Content -Raw -LiteralPath $script) -replace '(?s)<#.*?#>', ''
Assert-True ($code -match 'Assert-AmaContext @context') 'checks the approved subscription, tenant and account'
Assert-True ($code -notmatch '(?m)\baz\s+[a-z-]+(\s+[a-z-]+)*\s+(create|delete|update|set|start|stop|restart|invoke-action|renew|regenerate)\b') 'issues no changing az command'
Assert-True ($code -notmatch '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}') 'writes no subscription, tenant or object ID'
Assert-True ($code -notmatch 'Invoke-FabricApi[^\r\n]*-Method\s+(Post|Patch|Put|Delete)') 'calls the Fabric API with GET only'
# The mock screen is posted to only inside `if ($Run) { ... }`.
$runBlock = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.IfStatementAst] -and $n.Clauses[0].Item1.Extent.Text -eq '$Run' }, $true) | Select-Object -First 1
$posts = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Invoke-Mock' -and $n.Extent.Text -match '\bPost\b' }, $true)
Assert-True ($posts.Count -eq 2 -and -not @($posts | Where-Object { $_.Extent.StartOffset -lt $runBlock.Extent.StartOffset -or $_.Extent.EndOffset -gt $runBlock.Extent.EndOffset })) "the only mock POSTs (activate, clear) are inside -Run ($($posts.Count))"
$finally = $runBlock.FindAll({ param($n) $n -is [System.Management.Automation.Language.TryStatementAst] }, $true) | Select-Object -First 1
Assert-True ($finally -and $finally.Finally.Extent.Text -match "/scenarios/clear") '-Run clears the scenario in a finally block'
Assert-True ((Get-Content -Raw (Join-Path $e2e 'runs\.gitignore')) -match '(?m)^\*\r?$') 'raw run records are Git-ignored'

# ---- time table ---------------------------------------------------------------------------------------------------------
$table = @(Get-E2ETimetable ([datetime]'2026-11-09T00:30:00Z'))
Assert-True ($table.Count -eq 9 -and $table[0].Id -eq 'P0' -and $table[-1].Id -eq 'R-V') 'time table has the nine steps'
Assert-True (-not @(for ($i = 1; $i -lt $table.Count; $i++) { if ($table[$i].Start -ne $table[$i - 1].End) { $i } })) 'steps follow each other'
Assert-True (($table | Measure-Object Minutes -Sum).Sum -eq 360) 'total budget 6 hours'
Assert-True ((@($table | Where-Object User).Id -join ',') -eq 'S2-U,S2p-U') 'user steps are the S2 approval and the S2p rejection'
Assert-True ($table.Id.IndexOf('R') -gt $table.Id.IndexOf('S3') -and $table.Id.IndexOf('R') -gt $table.Id.IndexOf('V')) 'initialization comes after the scenarios and the verification'
Assert-True (@(Test-E2EWindow $table[0].Start $table[-1].End).Count -eq 0) '00:30Z start is free of the daily jobs'
$clash = @(Test-E2EWindow ([datetime]'2026-11-09T12:00:00Z') ([datetime]'2026-11-09T18:00:00Z'))
Assert-True ($clash.Count -eq 1 -and $clash[0].Name -match 'pl_daily') '12:00Z-18:00Z clashes with pl_daily'
$clash = @(Test-E2EWindow ([datetime]'2026-11-09T18:00:00Z') ([datetime]'2026-11-09T18:40:00Z'))
Assert-True ($clash.Count -eq 1 -and $clash[0].Name -match 'custpush') '18:00Z-18:40Z clashes with the custpush job'
Assert-True (@(Test-E2EWindow ([datetime]'2026-11-09T23:00:00Z') ([datetime]'2026-11-10T05:00:00Z')).Count -eq 0) 'window across midnight'
Assert-True ((Format-E2EUtc (Get-E2ENextStart '2026-11-07T11:58:00Z')) -eq '2026-11-08T00:30:00Z') 'next start after noon is the next day 00:30Z'
Assert-True ((Format-E2EUtc (Get-E2ENextStart '2026-11-08T00:10:00Z')) -eq '2026-11-08T00:30:00Z') 'next start before 00:30Z is the same day'

# ---- times, records, one-line KQL --------------------------------------------------------------------------------------
$t = ConvertTo-E2EUtc '2026-11-06T13:48:29.5987753'
Assert-True ($t.Kind -eq 'Utc' -and $t.Hour -eq 13 -and $t.Minute -eq 48) 'Fabric job time without a zone is UTC'
Assert-True ((Format-E2EUtc (ConvertFrom-E2EHttpDate 'Sat, 07 Nov 2026 02:08:09 GMT')) -eq '2026-11-07T02:08:09Z') 'OneLake lastModified is UTC'
Assert-True ((ConvertTo-E2EOneLine "A`r`n  | where x == 'y'`n| take 1") -eq "A | where x == 'y' | take 1") 'KQL flattened to one line'
Assert-Throws { ConvertTo-E2EOneLine 'A | where x == "y"' } 'single quotes' 'KQL with double quotes is refused'
$paths = @(
  @{ name = 'lh/Files/runs/AQ-03-202611090101.json'; lastModified = 'Mon, 09 Nov 2026 01:08:00 GMT' },
  @{ name = 'lh/Files/runs/AQ-03-202611090201.json'; lastModified = 'Mon, 09 Nov 2026 02:08:00 GMT' },
  @{ name = 'lh/Files/runs/AQ-03-202611082301.json'; lastModified = 'Sun, 08 Nov 2026 23:08:00 GMT' },
  @{ name = 'lh/Files/runs/t35-daily.json'; lastModified = 'Mon, 09 Nov 2026 03:00:00 GMT' },
  @{ name = 'lh/Files/runs/AQ-02-MTR-0001-202611090315.json'; lastModified = 'Mon, 09 Nov 2026 03:20:00 GMT' }
) | ForEach-Object { [pscustomobject]$_ }
Assert-True ((Select-E2ERecordName $paths (Get-E2EScenario S2) ([datetime]'2026-11-09T00:50:00Z')) -eq 'AQ-03-202611090201') 'newest AQ-03 record after the injection'
Assert-True ((Select-E2ERecordName $paths (Get-E2EScenario S3) ([datetime]'2026-11-09T03:00:00Z')) -eq 'AQ-02-MTR-0001-202611090315') 'AQ-02 record of MTR-0001'
Assert-True (@(Select-E2ERecordName $paths (Get-E2EScenario S2) ([datetime]'2026-11-09T05:00:00Z')).Count -eq 0) 'no record after a later time'

# Shape of nb_run_agent records (synthetic IDs).
function New-WindowRecord([string]$Meter, [string[]]$ProposalIds, [hashtable]$Excluded = @{}) {
  $launch = @{ httpStatus = 200; launchId = 'L-20261109-AAAAAAAAAAAA'; status = 'done'; counts = @{ candidates = 1; registered = $ProposalIds.Count }
    runs = @(@{ runId = 'R-20261109-BBBBBBBBBBBB'; status = 'done'; proposalIds = $ProposalIds; target = @{ meterId = $Meter } })
    record = @{ customers = 1; matched = 1; excludedByRules = $Excluded } }
  $response = @{ rule = 'AQ-03'; correlationId = 'AQ-03-202611090101'; launches = @{ $Meter = $launch } }
  @{ route = 'window'; correlationId = 'AQ-03-202611090101'; dataTime = '2026-11-09T01:00:00Z'
    calls = @(@{ path = 'runs/window'; status = 200; seconds = 47.2; at = '2026-11-09T01:08:08+00:00'; response = $response }) } |
    ConvertTo-Json -Depth 12 | ConvertFrom-Json -DateKind String
}
$s2 = Get-E2ELaunch (New-WindowRecord 'MTR-0002' @('PRP-20261109-CCCCCCCCCCCC')) (Get-E2EScenario S2)
Assert-True ($s2.LaunchId -eq 'L-20261109-AAAAAAAAAAAA' -and $s2.HttpStatus -eq 200 -and $s2.ProposalIds -eq 'PRP-20261109-CCCCCCCCCCCC' -and $s2.RunIds -eq 'R-20261109-BBBBBBBBBBBB') 'window launch of MTR-0002 read from the record'
Assert-True ($null -eq (Get-E2ELaunch (New-WindowRecord 'MTR-0002' @()) (Get-E2EScenario S2p))) 'no launch of MTR-0003 in a record of MTR-0002'
$s3Record = @{ route = 'runs'; correlationId = 'AQ-02-MTR-0001-202611090315'; dataTime = '2026-11-09T03:15:00Z'
  calls = @(@{ path = 'runs'; status = 200; seconds = 12.0; at = '2026-11-09T03:20:00+00:00'
      response = @{ launchId = 'L-20261109-DDDDDDDDDDDD'; status = 'done'; counts = @{ candidates = 0; registered = 0 }; runs = @(); record = @{ meters = 1; matched = 0 } } }) } |
  ConvertTo-Json -Depth 12 | ConvertFrom-Json -DateKind String
$s3 = Get-E2ELaunch $s3Record (Get-E2EScenario S3)
Assert-True ($s3.LaunchId -eq 'L-20261109-DDDDDDDDDDDD' -and $s3.HttpStatus -eq 200 -and $s3.ProposalIds.Count -eq 0) 'runs-route launch of A-02 read from the record'

# ---- scenario checks ------------------------------------------------------------------------------------------------------
$event = [datetime]'2026-11-09T01:16:30Z'
function Get-Bad([object[]]$Checks) { @($Checks | Where-Object { -not $_.Ok } | ForEach-Object Id) }
$ok = Get-E2EScenarioChecks (Get-E2EScenario S2) @{ EventEnqueued = $event; AlertStart = $event.AddSeconds(122); Launch = $s2; Registered = @('PRP-20261109-CCCCCCCCCCCC') }
Assert-True (-not (Get-Bad $ok) -and @($ok).Count -eq 5) 'S2 passes: event, alert in 122 s, launch, proposal, registration'
$late = Get-E2EScenarioChecks (Get-E2EScenario S2) @{ EventEnqueued = $event; AlertStart = $event.AddSeconds(301); Launch = $s2; Registered = @('PRP-20261109-CCCCCCCCCCCC') }
Assert-True (((Get-Bad $late) -join ',') -eq 'S2-alert') 'S2 alert after 301 s fails NFR-01'
$unreg = Get-E2EScenarioChecks (Get-E2EScenario S2) @{ EventEnqueued = $event; AlertStart = $event.AddSeconds(60); Launch = $s2; Registered = @() }
Assert-True (((Get-Bad $unreg) -join ',') -eq 'S2-registered') 'S2 without the WORM write fails'
$none = Get-E2EScenarioChecks (Get-E2EScenario S2) @{}
Assert-True ((Get-Bad $none) -join ',' -eq 'S2-event,S2-alert,S2-launch') 'nothing observed: event, alert and launch fail'
$pid3 = 'PRP-20261109-EEEEEEEEEEEE'
$rules3 = @{ 'CUS-TEST03' = @('DISCONNECT: R-01: no disconnect notice yet', 'DISCONNECT_NOTICE: R-03: protected customer') }  # rules.py for S2'
$protected = Get-E2ELaunch (New-WindowRecord 'MTR-0003' @($pid3) $rules3) (Get-E2EScenario S2p)
function Get-S2p([object]$Launch, [hashtable]$Types, [string[]]$Registered = @($pid3)) {
  $o = @{ EventEnqueued = $event; AlertStart = $event.AddSeconds(90); Launch = $Launch; Registered = $Registered }
  if ($Types) { $o['ProposalTypes'] = $Types }
  Get-E2EScenarioChecks (Get-E2EScenario S2p) $o
}
$p = Get-S2p $protected @{ $pid3 = 'LOW_CREDIT_NOTICE' }
Assert-True (-not (Get-Bad $p) -and @($p).Count -eq 8) "S2' passes: low-credit notice registered, R-03 keeps the disconnect notice out, R-01 the disconnect"
Assert-True (((Get-Bad (Get-S2p $protected @{ $pid3 = 'DISCONNECT_NOTICE' })) -join ',') -eq 'S2p-notice-only') "S2' with a disconnect notice fails"
Assert-True (((Get-Bad (Get-S2p $protected $null)) -join ',') -eq 'S2p-notice-only') "S2' proposals without the types read on the review screen are not passed"
Assert-True (((Get-Bad (Get-S2p $protected @{ $pid3 = 'LOW_CREDIT_NOTICE' } @())) -join ',') -eq 'S2p-registered') "S2' proposal rejected by a guardrail (no pending_review write) fails"
$noProposal = Get-E2ELaunch (New-WindowRecord 'MTR-0003' @() $rules3) (Get-E2EScenario S2p)
Assert-True (((Get-Bad (Get-S2p $noProposal @{})) -join ',') -eq 'S2p-proposal,S2p-registered,S2p-notice-only') "S2' without the low-credit notice fails (protected customers keep getting notices)"
$funded = Get-E2ELaunch (New-WindowRecord 'MTR-0003' @($pid3)) (Get-E2EScenario S2p)
Assert-True (((Get-Bad (Get-S2p $funded @{ $pid3 = 'LOW_CREDIT_NOTICE' })) -join ',') -eq 'S2p-rule-shown,S2p-disconnect-excluded') "S2' with credit left (old definition, nothing excluded) fails"
$r01only = Get-E2ELaunch (New-WindowRecord 'MTR-0003' @($pid3) @{ 'CUS-TEST03' = @('DISCONNECT: R-01: no disconnect notice yet', 'DISCONNECT_NOTICE: R-02: night in local time') }) (Get-E2EScenario S2p)
Assert-True (((Get-Bad (Get-S2p $r01only @{ $pid3 = 'LOW_CREDIT_NOTICE' })) -join ',') -eq 'S2p-rule-shown') "S2' where another rule than R-03 stopped the disconnect notice fails"
$p = Get-E2EScenarioChecks (Get-E2EScenario S3) @{ EventEnqueued = $event; AlertStart = $event.AddSeconds(121); Launch = $s3 }
Assert-True (-not (Get-Bad $p) -and @($p | Where-Object Id -eq 'S3-path').Text -match 'T-39') 'S3 passes on the alert launch; candidates go to T-39'

# T-39: S4 (A-04 alert launch), S5 (daily A-05 with other customers), S6 (A-03 blocked by Prompt Shields), AC-04.
function New-RunsRecord([string]$Correlation, [object[]]$Runs) {
  @{ route = 'runs'; correlationId = $Correlation; dataTime = '2026-11-09T04:00:00Z'
    calls = @(@{ path = 'runs'; status = 200; seconds = 30.0; at = '2026-11-09T04:10:00+00:00'
        response = @{ launchId = 'L-20261109-FFFFFFFFFFFF'; status = 'done'; counts = @{ candidates = $Runs.Count }; runs = $Runs; record = @{} } }) } |
    ConvertTo-Json -Depth 12 | ConvertFrom-Json -DateKind String
}
$pid4 = 'PRP-20261109-444444444444'
$s4 = Get-E2ELaunch (New-RunsRecord 'AQ-01-TR-01-202611090330' @(@{ runId = 'R-20261109-444444444444'; status = 'done'; proposalIds = @($pid4); target = @{ assetId = 'TR-01' } })) (Get-E2EScenario S4)
Assert-True ((Select-E2ERecordName @([pscustomobject]@{ name = 'lh/Files/runs/AQ-01-TR-01-202611090330.json'; lastModified = 'Mon, 09 Nov 2026 03:50:00 GMT' }) (Get-E2EScenario S4) ([datetime]'2026-11-09T03:00:00Z')) -eq 'AQ-01-TR-01-202611090330') 'AQ-01 record of TR-01'
$nf = [pscustomobject]@{ Ok = $true; Execution = 'hespull-1'; EndedAt = '2026-11-09T04:06:00Z'; Listed = @() }
$p = Get-E2EScenarioChecks (Get-E2EScenario S4) @{ EventEnqueued = $event; AlertStart = $event.AddSeconds(122); Launch = $s4; Registered = @($pid4); NotFetched = $nf }
Assert-True (-not (Get-Bad $p) -and ((@($p).Id) -join ',') -eq 'S4-event,S4-alert,S4-launch,S4-proposal,S4-registered,S4-ac04') 'S4 passes: outage event, alert, A-04 launch, proposal, registration, not fetched before approval'
$leaked = [pscustomobject]@{ Ok = $false; Execution = 'hespull-1'; EndedAt = '2026-11-09T04:06:00Z'; Listed = @($pid4) }
Assert-True (((Get-Bad (Get-E2EScenarioChecks (Get-E2EScenario S4) @{ EventEnqueued = $event; AlertStart = $event.AddSeconds(122); Launch = $s4; Registered = @($pid4); NotFetched = $leaked })) -join ',') -eq 'S4-ac04') 'a proposal waiting for approval on the mock screen fails AC-04'

$pid5 = 'PRP-20261109-555555555555'
$s5 = Get-E2ELaunch (New-RunsRecord 'e2e-s5-202611090400' @(
    @{ runId = 'R-20261109-500000000001'; status = 'done'; proposalIds = @('PRP-20261109-500000000001'); target = @{ customerId = 'CUS-X'; meterId = 'MTR-0777' } },
    @{ runId = 'R-20261109-500000000002'; status = 'done'; proposalIds = @($pid5); target = @{ customerId = 'CUS-Y'; meterId = 'MTR-0016' } })) (Get-E2EScenario S5)
Assert-True ($s5.Runs.Count -eq 2 -and ($s5.Runs | Where-Object Meter -eq 'MTR-0016').ProposalIds -eq $pid5) 'daily launch keeps the meter of each run'
$sync = [pscustomobject]@{ SnapshotId = 'MDMS-1'; Parts = 4; PartCount = 4; BronzeParts = 4 }
$daily = [pscustomobject]@{ Status = 'Completed'; Minutes = 16.2 }
$p = Get-E2EScenarioChecks (Get-E2EScenario S5) @{ CustomerSync = $sync; Daily = $daily; Launch = $s5; Registered = @($pid5); NotFetched = $nf }
Assert-True (-not (Get-Bad $p) -and ((@($p).Id) -join ',') -eq 'S5-customers,S5-daily,S5-launch,S5-proposal,S5-registered,S5-ac04') 'S5 passes without an event: customers in Bronze, pl_daily, A-05 proposal of MTR-0016 (other customers ignored)'
$p = Get-E2EScenarioChecks (Get-E2EScenario S5) @{ CustomerSync = [pscustomobject]@{ SnapshotId = 'MDMS-1'; Parts = 4; PartCount = 4; BronzeParts = 2 }; Daily = $daily; Launch = $s5; Registered = @() }
Assert-True (((Get-Bad $p) -join ',') -eq 'S5-customers,S5-registered') 'S5 with Bronze behind and no registration fails'

$s6 = Get-E2ELaunch (New-WindowRecord 'MTR-0004' @()) (Get-E2EScenario S6)
$s6.Runs[0].Status = 'blocked_input'
$p = Get-E2EScenarioChecks (Get-E2EScenario S6) @{ CustomerSync = $sync; Daily = $daily; EventEnqueued = $event; AlertStart = $event.AddSeconds(100); Launch = $s6; ModelCallsOfBlocked = 0 }
Assert-True (-not (Get-Bad $p) -and ((@($p).Id) -join ',') -eq 'S6-event,S6-alert,S6-customers,S6-daily,S6-launch,S6-blocked,S6-no-proposal,S6-no-model-call') 'S6 passes: the run of MTR-0004 stops before the model and registers nothing'
$s6.Runs[0].Status = 'done'
$p = Get-E2EScenarioChecks (Get-E2EScenario S6) @{ CustomerSync = $sync; Daily = $daily; EventEnqueued = $event; AlertStart = $event.AddSeconds(100); Launch = $s6; ModelCallsOfBlocked = 1 }
Assert-True (((Get-Bad $p) -join ',') -eq 'S6-blocked,S6-no-model-call') 'S6 run that reached the model fails'

# ---- trace checks ---------------------------------------------------------------------------------------------------------
$id = 'PRP-20261109-CCCCCCCCCCCC'
$found = @{ RecordName = 'AQ-03-202611090101'; Launch = $s2; TraceId = '0123456789abcdef0123456789abcdef'
  LaunchSpan = [pscustomobject]@{ OperationId = '0123456789abcdef0123456789abcdef'; LaunchId = $s2.LaunchId; CorrelationId = 'AQ-03-202611090101:MTR-0002'; Status = 'done'; Registered = '1' }
  ModelCalls = 1; RunSpan = $true; Registered = $true; MockScreen = $true
  Decision = [pscustomobject]@{ Decision = 'approve'; Mode = 'single'; At = '2026-11-09T01:40:00Z' }
  Acks = @([pscustomobject]@{ Status = 'received'; At = '2026-11-09T01:45:00Z' }, [pscustomobject]@{ Status = 'executed'; At = '2026-11-09T01:45:01Z' })
  ApimAcks = @([pscustomobject]@{ Code = 200 }, [pscustomobject]@{ Code = 200 }) }
$tc = Get-E2ETraceChecks $id $found
Assert-True (-not (Get-Bad $tc) -and @($tc).Count -eq 10) 'trace passes: record, launch span, trace ID, model, run, registration, decision, acks, APIM, mock screen'
$found['RunSpan'] = $false; $found['RunLog'] = $true
$tc = Get-E2ETraceChecks $id $found
Assert-True (-not (Get-Bad $tc) -and @($tc | Where-Object Id -eq 'T3-run').Text -match 'log line \(span missing: T-39\)') 'the run log line stands in for a missing run span'
$found['TraceId'] = 'ffffffffffffffffffffffffffffffff'; $found['RunLog'] = $false
Assert-True ((Get-Bad (Get-E2ETraceChecks $id $found)) -join ',' -eq 'T2-trace-id,T3-run') 'wrong trace ID and neither run span nor run log line fail'
$found['TraceId'] = ''; $found['RunSpan'] = $true; $found['Acks'] = @([pscustomobject]@{ Status = 'received'; At = 'x' })
Assert-True (((Get-Bad (Get-E2ETraceChecks $id $found)) -join ',') -eq 'T6-ack') 'a received answer without the result fails'
$found['Decision'] = [pscustomobject]@{ Decision = 'reject'; Mode = 'single'; At = 'x' }
Assert-True (-not @(Get-E2ETraceChecks $id $found | Where-Object { $_.Id -like 'T6*' })) 'a rejected proposal is not expected at the mock'
Assert-True (((Get-Bad (Get-E2ETraceChecks 'PRP-20261109-FFFFFFFFFFFF' $found)) -join ',') -eq 'T1-record') 'a proposal that is not in the record fails'

# ---- summary ------------------------------------------------------------------------------------------------------------------
$dirty = 'from 198.51.100.7/32 by 11111111-2222-3333-4444-555555555555 operator@example.test sig=abc&x op 0123456789abcdef0123456789abcdef PRP-20261109-CCCCCCCCCCCC L-20261109-AAAAAAAAAAAA'
$clean = Protect-E2EText $dirty
Assert-True ($clean -notmatch '198\.51|11111111|example\.test|abc|0123456789abcdef' -and $clean -match 'PRP-20261109-CCCCCCCCCCCC' -and $clean -match 'L-20261109-AAAAAAAAAAAA') "sanitizer removes addresses, GUIDs, mail, keys, trace IDs and keeps proposal and launch IDs ($clean)"
$md = New-E2ESummary 'run1' @([pscustomobject]@{ Title = 'S2'; Checks = $ok; Times = [ordered]@{ injected = '2026-11-09T00:50:00Z' } },
  [pscustomobject]@{ Title = 'S2 late'; Checks = $late; Times = $null })
Assert-True ($md -match '## S2: OK' -and $md -match '## S2 late: NG' -and $md -match '\| NG \| S2-alert \|' -and $md -match 'injected: 2026-11-09T00:50:00Z') 'summary lists sections, results and times'

# ---- the script with fakes (no Azure) -------------------------------------------------------------------------------------
$work = Join-Path ([IO.Path]::GetTempPath()) "ama17-e2e-test-$([guid]::NewGuid().ToString('n'))"
New-Item -ItemType Directory -Path (Join-Path $work 'azure\unittest') | Out-Null
$wsId = '0a0a0a0a-0000-4000-8000-000000000001'
$rx = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-rx/providers'
$mock = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-mock/providers'
@{ rxLogAnalyticsId = "$rx/Microsoft.OperationalInsights/workspaces/log-rx"; mockLogAnalyticsId = "$mock/Microsoft.OperationalInsights/workspaces/log-mock"
  mockEnvironmentId = "$mock/Microsoft.App/managedEnvironments/cae-test"; rxFoundryName = 'aif-test'; rxAppInsightsId = "$rx/Microsoft.Insights/components/appi-test"
  rxEventHubsNamespace = 'evhns-test'; rxEventHubName = 'evh-test'; rxEventHubListenRuleName = 'sas-test'; rxFabricCapacityName = 'fc-test'
  rxApimName = 'apim-test'; mockScreenFqdn = 'mock.test'; mockStorageName = 'stmocktest'; mockKeyVaultName = 'kv-mock-test'; mockRegistryName = 'crmocktest'
  rxVnetId = "$rx/Microsoft.Network/virtualNetworks/vnet-rx"; mockVnetId = "$mock/Microsoft.Network/virtualNetworks/vnet-mock"
  rxApimPrincipalId = 'p-apim'; rxFuncAgentrunPrincipalId = 'p-agentrun'; rxFuncPropapiPrincipalId = 'p-propapi'; rxReviewAppPrincipalId = 'p-review'
  rxReviewAppHostName = 'review.test'; mockOutboundIp = '192.0.2.10' } | ConvertTo-Json | Set-Content (Join-Path $work 'azure\unittest\outputs.json')
@{ workspaceId = $wsId; eventhouseUri = 'https://kusto.test'; eventhouseDatabase = 'db' } | ConvertTo-Json | Set-Content (Join-Path $work 'azure\unittest\fabric.json')
$env:AMA17_AZURE_DIR = Join-Path $work 'azure'
$env:AMA17_E2E_OUT = Join-Path $work 'out'
$ctx = @{ SubscriptionId = '00000000-0000-0000-0000-000000000001'; ExpectedTenantId = '00000000-0000-0000-0000-000000000002'; ExpectedAccount = 'operator@example.test'; Env = 'unittest' }

function Reset-Fake([hashtable]$Overrides = @{}) {
  $global:E2EFake = @{ Az = [System.Collections.Generic.List[string]]::new(); Web = [System.Collections.Generic.List[string]]::new()
    Foundry = 'Disabled'; NsRules = @('RootManageSharedAccessKey'); Workspaces = @(@{ id = $wsId; displayName = 'ws-test' }); HttpSrc = '198.51.100.7'
    Active = 'None (normal)'; KustoFails = $false; SignIn = $false }
  foreach ($k in $Overrides.Keys) { $global:E2EFake[$k] = $Overrides[$k] }
}
function global:az {
  $line = $args -join ' '
  $global:E2EFake.Az.Add($line)
  $global:LASTEXITCODE = 0
  $j = { param($o) $o | ConvertTo-Json -Depth 10 -AsArray:($o -is [array]) }
  switch -regex ($line) {
    '^account show' { return (@{ id = '00000000-0000-0000-0000-000000000001'; tenantId = '00000000-0000-0000-0000-000000000002'; user = @{ type = 'user'; name = 'operator@example.test' } } | ConvertTo-Json) }
    '^account get-access-token' { return 'fake-token' }
    '^resource show --ids \S+/accounts/aif-test' { return (& $j @{ p = $global:E2EFake.Foundry; ip = @() }) }
    '^resource show --ids \S+/components/appi-test' { return (& $j @{ l = $true }) }
    '^resource show --ids \S+/namespaces/evhns-test' { return (& $j @{ p = 'Disabled'; l = $false }) }
    '^eventhubs eventhub authorization-rule list' { return (& $j @(@{ name = 'sas-test'; rights = @('Listen') })) }
    '^eventhubs namespace authorization-rule list' { return (& $j @($global:E2EFake.NsRules | ForEach-Object { @{ name = $_ } })) }
    '^resource list -g rg-rx --resource-type Microsoft.Fabric/capacities' { return (& $j @(@{ n = 'fc-test'; l = 'Central India' })) }
    '^network private-endpoint-connection list' {
      return (& $j @(@{ properties = @{ privateEndpoint = @{ id = "$rx/Microsoft.Network/privateEndpoints/pe-evh" }; privateLinkServiceConnectionState = @{ status = 'Approved' } } },
          @{ properties = @{ privateEndpoint = @{ id = "/subscriptions/x/resourceGroups/managed/providers/Microsoft.Network/privateEndpoints/$wsId.mpe-evh" }; privateLinkServiceConnectionState = @{ status = 'Approved' } } }))
    }
    '^containerapp list -g rg-mock' { return (& $j @(@{ name = 'ca-screen'; properties = @{ configuration = @{ ingress = @{ external = $true; ipSecurityRestrictions = @(@{ name = 'allow-0'; action = 'Allow'; ipAddressRange = '198.51.100.7/32' }) } } } })) }
    '^apim show' { return (& $j @('203.0.113.5')) }
    '^apim api list' { return (& $j @('https://func-test.azurewebsites.net/api')) }
    '^monitor log-analytics workspace show' { return 'cust-id' }
    '^monitor log-analytics query' {
      if ($line -match 'ContainerAppHTTPLogs') { return (& $j @(@{ src = $global:E2EFake.HttpSrc; n = '5'; ContainerAppName = 'ca-screen' })) }
      if ($line -match 'AppDependencies') { return (& $j @(@{ n = '0' })) }
      return '[]'
    }
    '^network vnet show' { return '[]' }
    '^role assignment list -g rg-mock' { return (& $j @('p-mock')) }
  }
  throw "unexpected az call: $line"
}
function global:Invoke-WebRequest {
  param($Uri, $Method = 'Get', $Headers, $Body, $ContentType, [switch]$SkipHttpErrorCheck, $TimeoutSec, $MaximumRedirection)
  $global:E2EFake.Web.Add("$Method $Uri")
  if ($Uri -like 'https://mock.test/*' -and $global:E2EFake.SignIn) {
    # Entra ID sign-in of the mock screen (T-80): the redirect ends on the sign-in page.
    return [pscustomobject]@{ StatusCode = 200; Content = '<form action="https://login.microsoftonline.com/x/oauth2/v2.0/authorize">'; Headers = @{} }
  }
  $page = { param($active) "<p>Data time: x &middot; Mode: <strong>normal</strong></p><p>Active scenario: $active</p>" }
  switch -regex ("$Method $Uri") {
    '^Get https://api\.fabric\.microsoft\.com/v1/workspaces$' { return [pscustomobject]@{ StatusCode = 200; Content = (@{ value = $global:E2EFake.Workspaces } | ConvertTo-Json -Depth 5); Headers = @{} } }
    '^Get https://mock\.test/$' { return [pscustomobject]@{ StatusCode = 200; Content = (& $page $global:E2EFake.Active); Headers = @{} } }
    '^Post https://mock\.test/scenarios/(\w+)/activate$' { $global:E2EFake.Active = "$($Matches[1]) (since x)"; return [pscustomobject]@{ StatusCode = 200; Content = (& $page $global:E2EFake.Active); Headers = @{} } }
    '^Post https://mock\.test/scenarios/clear$' { $global:E2EFake.Active = 'None (normal)'; return [pscustomobject]@{ StatusCode = 200; Content = (& $page $global:E2EFake.Active); Headers = @{} } }
    '^Post https://kusto\.test/v1/rest/query$' { return [pscustomobject]@{ StatusCode = 500; Content = 'down'; Headers = @{} } }
  }
  throw "unexpected request: $Method $Uri"
}

try {
  $env:AMA17_E2E_NOW = '2026-11-08T11:00:00Z'
  Reset-Fake
  $out = & $script @ctx -Plan *>&1 | Out-String
  Assert-True ($out -match 'from 2026-11-09T00:30:00Z' -and $out -match 'WINDOW free' -and $out -match 'IRREVERSIBLE') "-Plan defaults to the next 00:30Z and lists the irreversible operations"
  Assert-True (@($global:E2EFake.Az | Where-Object { $_ -notmatch '^account show' }).Count -eq 0 -and $global:E2EFake.Web.Count -eq 0) '-Plan reads nothing but the CLI context'
  $out = & $script @ctx -Plan -Start '2026-11-09T12:00:00Z' *>&1 | Out-String
  Assert-True ($out -match 'CLASH\s+pl_daily') '-Plan shows a clash with pl_daily'

  Reset-Fake
  $global:LASTEXITCODE = 0
  $out = & $script @ctx -Verify -Part Closed -SkipSubVerify -WorkspaceName 'ws-test' -LegacyWorkspaceName 'ws-legacy' -LegacyCapacityName 'fc-legacy' *>&1 | Out-String
  Assert-True ($LASTEXITCODE -eq 0 -and $out -match 'OK  Closed: all checks passed' -and $out -notmatch '(?m)^NG ') "-Verify -Part Closed passes on a closed environment"
  $changing = @($global:E2EFake.Az | Where-Object { $_ -notmatch '^(account (show|get-access-token)|resource (show|list)|eventhubs .* list|network (private-endpoint-connection list|vnet show)|containerapp list|apim (show|api list)|monitor log-analytics (workspace show|query)|role assignment list)\b' })
  Assert-True (-not $changing -and -not @($global:E2EFake.Web | Where-Object { $_ -notmatch '^Get ' })) "-Verify -Part Closed only reads ($($changing -join '; '))"
  $md = Get-ChildItem (Join-Path $env:AMA17_E2E_OUT 'records') -Filter '*closed.md' | Get-Content -Raw
  Assert-True ($md -notmatch '198\.51\.100\.7|0a0a0a0a-0000|example\.test') 'closed summary has no address, GUID or mail address'
  Assert-True (Test-Path (Join-Path $env:AMA17_E2E_OUT "runs\$(Get-Date -AsUTC -Format 'yyyyMMdd')\closed.json")) 'raw closed record written under runs/'

  Reset-Fake @{ Foundry = 'Enabled'; NsRules = @('RootManageSharedAccessKey', 'send-all'); Workspaces = @(@{ id = $wsId; displayName = 'ws-test' }, @{ id = 'x'; displayName = 'ws-legacy' }); HttpSrc = '203.0.113.99' }
  $global:LASTEXITCODE = 0
  $out = & $script @ctx -Verify -Part Closed -SkipSubVerify -WorkspaceName 'ws-test' -LegacyWorkspaceName 'ws-legacy' -LegacyCapacityName 'fc-legacy' *>&1 | Out-String
  $ng = @([regex]::Matches($out, '(?m)^NG\s+(\S+)') | ForEach-Object { $_.Groups[1].Value })
  Assert-True ($LASTEXITCODE -eq 1 -and ($ng -join ',') -eq 'C-foundry,C-evh-ns-rules,C-fabric-legacy-workspace,D-mock-http-log,Closed:') "open Foundry, an extra namespace rule, the legacy workspace and a foreign caller fail ($($ng -join ','))"

  Reset-Fake @{ Active = 'S3_theft (since x)' }
  Assert-Throws { & $script @ctx -Run -Scenario S2 } 'not idle' '-Run refuses when a scenario is active'
  Assert-True (-not @($global:E2EFake.Web | Where-Object { $_ -match '^Post' })) '... and posts nothing'

  $env:AMA17_E2E_NOW = '2026-11-08T15:30:00Z'
  Reset-Fake
  Assert-Throws { & $script @ctx -Run -Scenario S2 } 'pl_daily' '-Run refuses 90 minutes before pl_daily'
  Assert-True ($global:E2EFake.Web.Count -eq 0) '... and touches nothing'

  $env:AMA17_E2E_NOW = '2026-11-09T00:50:00Z'
  Reset-Fake
  Assert-Throws { & $script @ctx -Run -Scenario S2 -EventTimeoutMinutes 5 } 'Kusto query failed' '-Run stops when the Eventhouse cannot be read'
  $posts = @($global:E2EFake.Web | Where-Object { $_ -match '^Post https://mock' })
  Assert-True (($posts -join ' ; ') -eq 'Post https://mock.test/scenarios/S2_low_credit/activate ; Post https://mock.test/scenarios/clear' -and $global:E2EFake.Active -eq 'None (normal)') '... and still clears the injected scenario'

  $env:AMA17_E2E_NOW = '2026-11-09T00:50:00Z'
  Reset-Fake @{ SignIn = $true }
  Assert-Throws { & $script @ctx -Run -Scenario S2 } 'requires Entra ID sign-in' '-Run stops when the mock screen asks for Entra ID sign-in (T-80)'
  Assert-True (-not @($global:E2EFake.Web | Where-Object { $_ -match '^Post' })) '... and posts nothing'
} finally {
  Remove-Item Env:\AMA17_AZURE_DIR, Env:\AMA17_E2E_OUT, Env:\AMA17_E2E_NOW -ErrorAction SilentlyContinue
  Remove-Item function:\global:az, function:\global:Invoke-WebRequest -ErrorAction SilentlyContinue
  Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
Write-Host "PASSED $count"
