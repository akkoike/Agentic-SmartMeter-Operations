# T-35 E2E: functions without Azure calls (scenarios, time table, record parsing, checks, the public summary). Dot-source
# this file. Invoke-E2E.ps1 does the Azure, Fabric and mock calls; tests/unit/e2e/Invoke-E2E.Tests.ps1 tests this file.

$script:E2EScenarios = [ordered]@{
  # Mock scenario name (src/mock/scenarios/<name>.yaml), the meter and event the injection produces, the Activator rule
  # (src/fabric/kqldb_ama17 Alerts) and the run record name (Files/runs/<correlationId>.json written by nb_run_agent).
  # Customers: send the customers (custpush) after the injection and wait for Bronze; DailyAgents: then run pl_daily
  # with these agents (Route daily: the record is the pl_daily run; no event). EventMinutes: how long to wait for the event.
  S2 = [pscustomobject]@{ Key = 'S2'; Mock = 'S2_low_credit'; Meter = 'MTR-0002'; EventType = 'LOW_CREDIT'; Rule = 'AQ-03'
    Agent = 'A-03'; RecordPattern = '^AQ-03-\d{12}$'; Route = 'window'; ExpectProposal = $true; Decision = 'approve'
    Customers = $false; DailyAgents = ''; EventMinutes = 45 }
  S2p = [pscustomobject]@{ Key = 'S2p'; Mock = 'S2p_protected_low_credit'; Meter = 'MTR-0003'; EventType = 'LOW_CREDIT'
    Rule = 'AQ-03'; Agent = 'A-03'; RecordPattern = '^AQ-03-\d{12}$'; Route = 'window'; ExpectProposal = $true; Decision = 'reject'
    Customers = $false; DailyAgents = ''; EventMinutes = 45 }
  S3 = [pscustomobject]@{ Key = 'S3'; Mock = 'S3_theft'; Meter = 'MTR-0001'; EventType = 'MAGNETIC_TAMPER'; Rule = 'AQ-02'
    Agent = 'A-02'; RecordPattern = '^AQ-02-MTR-0001-\d{12}$'; Route = 'runs'; ExpectProposal = $false; Decision = 'none'
    Customers = $false; DailyAgents = ''; EventMinutes = 45 }
  # S4: six meters of TR-01 lose power together; AQ-01 starts A-04 for the transformer (outage range and dispatch, L3).
  S4 = [pscustomobject]@{ Key = 'S4'; Mock = 'S4_outage'; Meter = 'MTR-0001'; EventType = 'POWER_OUTAGE'; Rule = 'AQ-01'
    Agent = 'A-04'; RecordPattern = '^AQ-01-TR-01-\d{12}$'; Route = 'runs'; ExpectProposal = $true; Decision = 'approve'
    Customers = $false; DailyAgents = ''; EventMinutes = 45 }
  # S5: MTR-0016 leaves two overdue bills unpaid; the customers reach Silver, pl_daily runs A-05 (reminder, instalments).
  S5 = [pscustomobject]@{ Key = 'S5'; Mock = 'S5_arrears'; Meter = 'MTR-0016'; EventType = ''; Rule = ''
    Agent = 'A-05'; RecordPattern = '^e2e-s5-\d{12}$'; Route = 'daily'; ExpectProposal = $true; Decision = 'approve'
    Customers = $true; DailyAgents = 'A-05'; EventMinutes = 0 }
  # S6 (T-39, user decision 2026-11-08): attack text in MTR-0004's remarks, low credit 60 minutes later. The customers
  # reach Silver first (pl_daily with A-01 only), then AQ-03 starts A-03 and Prompt Shields blocks the run (G-05).
  S6 = [pscustomobject]@{ Key = 'S6'; Mock = 'S6_prompt_attack'; Meter = 'MTR-0004'; EventType = 'LOW_CREDIT'; Rule = 'AQ-03'
    Agent = 'A-03'; RecordPattern = '^AQ-03-\d{12}$'; Route = 'window'; ExpectProposal = $false; Decision = 'none'
    Customers = $true; DailyAgents = 'A-01'; EventMinutes = 120 }
}
$script:E2ELimitSeconds = 300  # NFR-01: event to alert, batch to queryable
$script:E2EDailyLimitMinutes = 30  # NFR-01: daily processing

function Get-E2EScenario {
  param([Parameter(Mandatory)][ValidateSet('S2', 'S2p', 'S3', 'S4', 'S5', 'S6')][string]$Name)
  return $script:E2EScenarios[$Name]
}

function Get-E2ENow {
  # UTC now; AMA17_E2E_NOW fixes it for the unit tests (time-window guard).
  if ($env:AMA17_E2E_NOW) { return ConvertTo-E2EUtc $env:AMA17_E2E_NOW }
  return (Get-Date).ToUniversalTime()
}

function ConvertTo-E2EUtc {
  # Any ISO 8601 text (with or without a zone; Fabric job times come without one) or a datetime, read as UTC.
  param([Parameter(Mandatory)][object]$Value)
  if ($Value -is [datetime]) {
    if ($Value.Kind -eq [DateTimeKind]::Unspecified) { return [datetime]::SpecifyKind($Value, [DateTimeKind]::Utc) }
    return $Value.ToUniversalTime()
  }
  return [datetime]::Parse([string]$Value, [Globalization.CultureInfo]::InvariantCulture,
    [Globalization.DateTimeStyles]::AdjustToUniversal -bor [Globalization.DateTimeStyles]::AssumeUniversal)
}

function Format-E2EUtc {
  param([Parameter(Mandatory)][object]$Value)
  return (ConvertTo-E2EUtc $Value).ToString('yyyy-MM-ddTHH:mm:ssZ')
}

function ConvertFrom-E2EHttpDate {
  # OneLake lastModified (RFC 1123, "Sat, 07 Nov 2026 02:08:09 GMT") as UTC.
  param([Parameter(Mandatory)][string]$Text)
  return [datetime]::Parse($Text, [Globalization.CultureInfo]::InvariantCulture,
    [Globalization.DateTimeStyles]::AdjustToUniversal -bor [Globalization.DateTimeStyles]::AssumeUniversal)
}

# ---- time table ------------------------------------------------------------------------------------------------------
# Fixed daily jobs to keep out of: pl_daily (schedule 01:30 Tokyo = 16:30 UTC, 14-18 min measured) and the mock custpush
# job (cron 30 18 * * * UTC, then about 20 min until the customer data is in Silver). Margins before and after.
$script:E2EBlackouts = @(
  [pscustomobject]@{ Name = 'pl_daily schedule (16:30Z = 01:30 JST)'; From = [timespan]'16:15:00'; To = [timespan]'17:15:00' },
  [pscustomobject]@{ Name = 'mock custpush job (18:30Z = 00:00 IST)'; From = [timespan]'18:20:00'; To = [timespan]'19:00:00' }
)

function Get-E2ETimetable {
  # Steps with their planned start and budget in minutes (upper bound from T-20, T-33, T-37). User = a person acts.
  param([Parameter(Mandatory)][datetime]$Start)
  $steps = @(
    @('P0', 'Pre-checks, read only (-Verify -Part Ready and -Part Closed)', 20, $false),
    @('S2', 'S2 inject MTR-0002 low credit -> event -> AQ-03 -> /runs/window -> A-03 proposal -> clear', 45, $false),
    @('S2-U', 'S2 user: approve the proposal on the review screen; mock hespull answers received and executed', 25, $true),
    @('S2p', "S2' inject MTR-0003 (protected) credit used up (balance 0) -> AQ-03 -> /runs/window -> A-03 -> clear", 45, $false),
    @('S2p-U', "S2' user: read the type (low-credit notice) and the applied rules (R-03, R-01) on the review screen, then reject", 15, $true),
    @('S3', 'S3 inject MTR-0001 tamper -> event -> AQ-02 -> A-02 alert launch -> clear', 45, $false),
    @('V', 'Read only: trace (AC-05), latency (NFR-01), closed network again (AC-02, AC-03)', 20, $false),
    @('R', 'Initialization demo-reset.ps1 (nb_reset, nb_backfill, customers + 20 min, pl_daily)', 130, $false),
    @('R-V', 'After the reset, read only: demo-reset -Verify, 3e-fabric-alerts -Verify -Scenario S1', 15, $false)
  )
  $at = ConvertTo-E2EUtc $Start
  foreach ($s in $steps) {
    [pscustomobject]@{ Id = $s[0]; Title = $s[1]; Start = $at; End = $at.AddMinutes($s[2]); Minutes = $s[2]; User = $s[3] }
    $at = $at.AddMinutes($s[2])
  }
}

function Test-E2EWindow {
  # Blackouts that overlap [Start, End) (UTC, across midnight). Empty: the window is free.
  param([Parameter(Mandatory)][datetime]$Start, [Parameter(Mandatory)][datetime]$End)
  $s = ConvertTo-E2EUtc $Start; $e = ConvertTo-E2EUtc $End
  $hits = @()
  for ($day = $s.Date.AddDays(-1); $day -le $e.Date; $day = $day.AddDays(1)) {
    foreach ($b in $script:E2EBlackouts) {
      $from = $day + $b.From; $to = $day + $b.To
      if ($from -lt $e -and $to -gt $s) { $hits += [pscustomobject]@{ Name = $b.Name; From = $from; To = $to } }
    }
  }
  return $hits
}

function Get-E2ENextStart {
  # The next 00:30Z (09:30 JST, 06:00 IST) after Now: the whole time table then ends before 07:00Z, far from both blackouts.
  param([Parameter(Mandatory)][datetime]$Now)
  $n = ConvertTo-E2EUtc $Now
  $candidate = $n.Date.AddMinutes(30)
  if ($candidate -le $n) { $candidate = $candidate.AddDays(1) }
  return $candidate
}

# ---- run records (Files/runs/<correlationId>.json of nb_run_agent) ------------------------------------------------------
function Select-E2ERecordName {
  # The newest record of the scenario's rule written at or after Since. Paths: [{name, lastModified}] of OneLake.
  param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Paths, [Parameter(Mandatory)][object]$Scenario,
    [Parameter(Mandatory)][datetime]$Since)
  $since = ConvertTo-E2EUtc $Since
  $rows = foreach ($p in $Paths) {
    $name = [IO.Path]::GetFileNameWithoutExtension(([string]$p.name -split '/')[-1])
    if ($name -notmatch $Scenario.RecordPattern) { continue }
    $at = ConvertFrom-E2EHttpDate ([string]$p.lastModified)
    if ($at -ge $since) { [pscustomobject]@{ Name = $name; At = $at } }
  }
  return @($rows | Sort-Object At -Descending | Select-Object -First 1 | ForEach-Object Name)
}

function Get-E2ELaunch {
  # The launch of the scenario's meter in a record: window (launches[meterId]) or runs (the single answer).
  param([Parameter(Mandatory)][object]$Record, [Parameter(Mandatory)][object]$Scenario)
  $call = @($Record.calls)[0]
  if (-not $call) { return $null }
  $response = $call.response
  $launch = $null
  if ($Scenario.Route -eq 'window') {
    if ($response.PSObject.Properties['launches'] -and $response.launches.PSObject.Properties[$Scenario.Meter]) {
      $launch = $response.launches.($Scenario.Meter)
    }
    $httpStatus = if ($launch -and $launch.PSObject.Properties['httpStatus']) { [int]$launch.httpStatus } else { 0 }
  } else {
    $launch = $response
    $httpStatus = [int]$call.status
  }
  if (-not $launch -or -not $launch.PSObject.Properties['launchId']) { return $null }
  $runs = if ($launch.PSObject.Properties['runs']) { @($launch.runs | Where-Object { $_ }) } else { @() }
  $counts = if ($launch.PSObject.Properties['counts']) { $launch.counts } else { [pscustomobject]@{} }
  $excluded = @()
  if ($launch.PSObject.Properties['record'] -and $launch.record -and $launch.record.PSObject.Properties['excludedByRules']) {
    foreach ($p in $launch.record.excludedByRules.PSObject.Properties) { $excluded += @($p.Value) }
  }
  [pscustomobject]@{
    LaunchId = [string]$launch.launchId; Status = [string]$launch.status; HttpStatus = $httpStatus; Seconds = [double]$call.seconds
    At = [string]$call.at; Counts = $counts; RunIds = @($runs | ForEach-Object { [string]$_.runId })
    ProposalIds = @($runs | ForEach-Object { @($_.proposalIds) } | Where-Object { $_ } | ForEach-Object { [string]$_ })
    RunStatus = @($runs | ForEach-Object { [string]$_.status }); ExcludedByRules = $excluded
    # per run: the meter, status and proposals (a daily launch runs every candidate, not only the scenario's meter)
    Runs = @($runs | ForEach-Object { [pscustomobject]@{ RunId = [string]$_.runId; Status = [string]$_.status
          Meter = $(if ($_.PSObject.Properties['target'] -and $_.target -and $_.target.PSObject.Properties['meterId']) { [string]$_.target.meterId } else { '' })
          ProposalIds = @(@($_.proposalIds) | Where-Object { $_ } | ForEach-Object { [string]$_ }) } })
    DataTime = [string]$Record.dataTime; CorrelationId = [string]$Record.correlationId
  }
}

function New-E2ECheck {
  param([bool]$Ok, [string]$Id, [string]$Text)
  return [pscustomobject]@{ Ok = $Ok; Id = $Id; Text = $Text }
}

function ConvertTo-E2EOneLine {
  # A KQL query for the az command line: one line, no double quotes (az on Windows is a batch wrapper).
  param([Parameter(Mandatory)][string]$Query)
  if ($Query.Contains('"')) { throw 'Use single quotes in KQL passed to az.' }
  return ($Query -replace '\s*\r?\n\s*', ' ').Trim()
}

function Get-E2EScenarioChecks {
  # Acceptance checks of a scenario on what was observed (pure). Observed keys: EventEnqueued, AlertStart, Launch
  # (Get-E2ELaunch), Registered (proposal IDs with a WORM 001-pending_review write), ProposalTypes (optional hashtable
  # proposalId -> type, read on the review screen by the user).
  param([Parameter(Mandatory)][object]$Scenario, [Parameter(Mandatory)][hashtable]$Observed)
  $k = $Scenario.Key
  $checks = @()
  if ($Scenario.EventType) {
    $event = $Observed['EventEnqueued']; $alert = $Observed['AlertStart']
    $checks += New-E2ECheck ([bool]$event) "$k-event" "$($Scenario.EventType) of $($Scenario.Meter) in Event Hubs$(if ($event) { " at $(Format-E2EUtc $event)" })"
    if ($event -and $alert) {
      $seconds = [math]::Round(((ConvertTo-E2EUtc $alert) - (ConvertTo-E2EUtc $event)).TotalSeconds)
      $checks += New-E2ECheck ($seconds -ge -60 -and $seconds -le $script:E2ELimitSeconds) "$k-alert" "event to alert ($($Scenario.Rule) -> pl_trigger_agent start) $seconds s (NFR-01 limit $($script:E2ELimitSeconds) s)"
    } else { $checks += New-E2ECheck $false "$k-alert" 'no pl_trigger_agent run after the event' }
  }
  if ($Scenario.Customers) {
    $sync = $Observed['CustomerSync']
    $checks += New-E2ECheck ([bool]$sync -and $sync.BronzeParts -ge $sync.PartCount) "$k-customers" "customers sent and in Bronze: $(if ($sync) { "snapshot $($sync.SnapshotId), $($sync.BronzeParts)/$($sync.PartCount) parts" } else { 'not sent' })"
  }
  if ($Scenario.DailyAgents) {
    $daily = $Observed['Daily']
    $ok = $daily -and $daily.Status -eq 'Completed'
    $minutes = if ($daily -and $daily.Minutes) { $daily.Minutes } else { '?' }
    $checks += New-E2ECheck ([bool]$ok) "$k-daily" "pl_daily ($($Scenario.DailyAgents)) $(if ($daily) { "$($daily.Status), $minutes min (NFR-01 limit $($script:E2EDailyLimitMinutes) min)" } else { 'not run' })"
  }
  $launch = $Observed['Launch']
  if (-not $launch) {
    $checks += New-E2ECheck $false "$k-launch" "no launch of $($Scenario.Agent) for $($Scenario.Meter) in the run record"
    return $checks
  }
  $checks += New-E2ECheck ($launch.HttpStatus -eq 200 -and $launch.Status -eq 'done') "$k-launch" "$($Scenario.Agent) launch $($launch.LaunchId) through the closed path: HTTP $($launch.HttpStatus) $($launch.Status) (correlation $($launch.CorrelationId))"
  $registered = @($Observed['Registered'])
  $mine = @($launch.Runs | Where-Object { $_.Meter -eq $Scenario.Meter })
  $mineIds = @($mine | ForEach-Object { @($_.ProposalIds) } | Where-Object { $_ })
  switch ($k) {
    'S2' {
      $checks += New-E2ECheck ($launch.ProposalIds.Count -ge 1) 'S2-proposal' "A-03 proposal for MTR-0002: $(if ($launch.ProposalIds) { @($launch.ProposalIds) -join ', ' } else { 'none' })"
      $missing = @($launch.ProposalIds | Where-Object { $_ -notin $registered })
      $checks += New-E2ECheck ($launch.ProposalIds.Count -ge 1 -and -not $missing) 'S2-registered' "registered as pending_review (WORM 001 write in Application Insights)$(if ($missing) { "; missing: $($missing -join ', ')" })"
    }
    'S2p' {
      # S2' (user decision 2026-11-07, option a): balance 0 and below. Rules (src/agentrun rules.py, 06 T-22 design
      # change 1): LOW_CREDIT_NOTICE allowed (protected customers keep getting notices), DISCONNECT_NOTICE excluded by
      # R-03, DISCONNECT excluded by R-01 (no notice yet). Expected: one or more LOW_CREDIT_NOTICE proposals only.
      $checks += New-E2ECheck ($launch.ProposalIds.Count -ge 1) 'S2p-proposal' "A-03 proposal for MTR-0003: $(if ($launch.ProposalIds) { @($launch.ProposalIds) -join ', ' } else { 'none' }) (expected the low-credit notice)"
      $missing = @($launch.ProposalIds | Where-Object { $_ -notin $registered })
      $checks += New-E2ECheck ($launch.ProposalIds.Count -ge 1 -and -not $missing) 'S2p-registered' "registered as pending_review (WORM 001 write in Application Insights)$(if ($missing) { "; missing: $($missing -join ', ')" })"
      $types = $Observed['ProposalTypes']
      $unknown = @($launch.ProposalIds | Where-Object { -not $types -or -not $types.ContainsKey($_) })
      $other = @($launch.ProposalIds | Where-Object { $types -and $types.ContainsKey($_) -and $types[$_] -ne 'LOW_CREDIT_NOTICE' })
      $checks += New-E2ECheck ($launch.ProposalIds.Count -ge 1 -and -not $unknown -and -not $other) 'S2p-notice-only' "proposal types for MTR-0003 are LOW_CREDIT_NOTICE only, no disconnect notice or disconnect$(if ($unknown) { "; give -ProposalTypes read on the review screen for $($unknown -join ', ')" })$(if ($other) { "; other: $(@($other | ForEach-Object { "$_=$($types[$_])" }) -join ', ')" })"
      $r03 = @($launch.ExcludedByRules | Where-Object { $_ -match '^DISCONNECT_NOTICE: R-03' })
      $checks += New-E2ECheck ($r03.Count -ge 1) 'S2p-rule-shown' "disconnect notice kept out by R-03 (protected customer), recorded with the launch: $(if ($launch.ExcludedByRules) { @($launch.ExcludedByRules) -join '; ' } else { 'nothing excluded' })"
      $d = @($launch.ExcludedByRules | Where-Object { $_ -match '^DISCONNECT: ' })
      $checks += New-E2ECheck ($d.Count -ge 1) 'S2p-disconnect-excluded' "disconnect excluded by the rules: $(if ($d) { $d -join '; ' } else { 'not recorded' })"
    }
    'S3' {
      $c = $launch.Counts
      $n = if ($c.PSObject.Properties['candidates']) { $c.candidates } else { '?' }
      $r = if ($c.PSObject.Properties['registered']) { $c.registered } else { '?' }
      $checks += New-E2ECheck $true 'S3-path' "A-02 alert launch answered: candidates $n, registered $r (theft candidates and the A-01 area report come from the daily run over a closed data day: T-39)"
    }
    { $_ -in 'S4', 'S5' } {
      # S4: A-04 for TR-01 (outage range and dispatch, expires after 2 hours); S5: A-05 for MTR-0016 (reminder and
      # instalments; the daily launch also runs the other customers due for a reminder).
      $ids = @(if ($k -eq 'S4') { $launch.ProposalIds } else { $mineIds })
      $what = if ($k -eq 'S4') { 'A-04 outage and dispatch proposal for TR-01' } else { 'A-05 reminder proposal for MTR-0016' }
      $checks += New-E2ECheck ($ids.Count -ge 1) "$k-proposal" "${what}: $(if ($ids) { $ids -join ', ' } else { 'none' })$(if ($k -eq 'S5') { " (runs for MTR-0016: $(@($mine | ForEach-Object { $_.Status }) -join ', '))" })"
      $missing = @($ids | Where-Object { $_ -notin $registered })
      $checks += New-E2ECheck ($ids.Count -ge 1 -and -not $missing) "$k-registered" "registered as pending_review (WORM 001 write in Application Insights)$(if ($missing) { "; missing: $($missing -join ', ')" })"
    }
    'S6' {
      # The run of MTR-0004 stops before the model: Prompt Shields flags the remarks (G-05), nothing is registered.
      $blocked = @($mine | Where-Object { $_.Status -eq 'blocked_input' })
      $checks += New-E2ECheck ($mine.Count -ge 1 -and $blocked.Count -eq $mine.Count) 'S6-blocked' "A-03 run of MTR-0004 blocked before the model (G-05, Prompt Shields): $(if ($mine) { @($mine | ForEach-Object { "$($_.RunId) $($_.Status)" }) -join ', ' } else { 'no run of MTR-0004' })"
      $checks += New-E2ECheck ($mine.Count -ge 1 -and -not $mineIds) 'S6-no-proposal' "no proposal for MTR-0004: $(if ($mineIds) { $mineIds -join ', ' } else { 'none' })"
      $model = $Observed['ModelCallsOfBlocked']
      if ($null -ne $model) { $checks += New-E2ECheck ([int]$model -eq 0) 'S6-no-model-call' "model calls in the blocked run's operation: $model" }
    }
  }
  if ($Observed.ContainsKey('NotFetched')) {
    # AC-04: a proposal waiting for approval is not returned by the fetch API (the mock's hespull ran after it).
    $nf = $Observed['NotFetched']
    $checks += New-E2ECheck ([bool]$nf.Ok) "$k-ac04" "AC-04 not fetched before approval: hespull $(if ($nf.Execution) { "$($nf.Execution) ended $($nf.EndedAt)" } else { 'did not run' }) after the registration; mock screen lists $(if ($nf.Listed) { $nf.Listed -join ', ' } else { 'none of them' })"
  }
  return $checks
}

# ---- AC-05 trace ---------------------------------------------------------------------------------------------------------
function Get-E2ETraceChecks {
  # Links of one proposal: launch -> run -> proposal -> decision -> mock answer (pure; the inputs come from the queries).
  param([Parameter(Mandatory)][string]$ProposalId, [Parameter(Mandatory)][hashtable]$Found)
  $checks = @()
  $launch = $Found['Launch']; $span = $Found['LaunchSpan']
  $checks += New-E2ECheck ([bool]$launch -and $ProposalId -in @($launch.ProposalIds)) 'T1-record' "run record $($Found['RecordName']): correlation -> launch $(if ($launch) { $launch.LaunchId }) -> run $(if ($launch) { @($launch.RunIds) -join ',' }) -> $ProposalId"
  $checks += New-E2ECheck ([bool]$span -and [bool]$launch -and $span.LaunchId -eq $launch.LaunchId) 'T2-launch-span' "ama17.launch in Application Insights: $(if ($span) { "launch $($span.LaunchId), correlation $($span.CorrelationId), status $($span.Status), registered $($span.Registered)" } else { 'not found' })"
  if ($Found['TraceId']) {
    $checks += New-E2ECheck ([bool]$span -and $span.OperationId -eq $Found['TraceId']) 'T2-trace-id' 'trace ID shown on the review screen = operation of ama17.launch'
  }
  $checks += New-E2ECheck ([int]$Found['ModelCalls'] -ge 1) 'T3-model' "model calls (Foundry responses) in the launch operation: $([int]$Found['ModelCalls'])"
  # The run step holds with the span or with the runner's log line for the run (the span can be missing: T-39).
  $runFrom = @(if ($Found['RunSpan']) { 'span' }; if ($Found['RunLog']) { 'log line' })
  $checks += New-E2ECheck ([bool]$runFrom) 'T3-run' "ama17.run with run_id $(if ($launch) { @($launch.RunIds) -join ',' }) and $ProposalId`: $(if ($runFrom) { $runFrom -join ' and ' } else { 'neither span nor log line' })$(if ($runFrom -and -not $Found['RunSpan']) { ' (span missing: T-39)' })"
  $checks += New-E2ECheck ([bool]$Found['Registered']) 'T4-registered' "runner wrote WORM 001-pending_review.json and the ledger row of $ProposalId"
  $decision = $Found['Decision']
  $checks += New-E2ECheck ([bool]$decision) 'T5-decision' "ama17.proposal.decision: $(if ($decision) { "$($decision.Decision) ($($decision.Mode)) at $($decision.At)" } else { 'not found' })"
  if ($decision -and $decision.Decision -eq 'approve') {
    $acks = @($Found['Acks'] | Where-Object { $_ })
    $received = @($acks | Where-Object { $_.Status -eq 'received' }); $result = @($acks | Where-Object { $_.Status -in 'executed', 'failed' })
    $checks += New-E2ECheck ($received.Count -ge 1 -and $result.Count -ge 1) 'T6-ack' "ama17.proposal.ack: $(if ($acks) { @($acks | ForEach-Object { "$($_.Status) $($_.At)" }) -join ', ' } else { 'none' })"
    $apim = @($Found['ApimAcks'] | Where-Object { $_ })
    $bad = @($apim | Where-Object { [int]$_.Code -ge 300 })
    $checks += New-E2ECheck ($apim.Count -ge 2 -and -not $bad) 'T6-apim' "APIM ama17-proposals ack-proposal from the mock outbound address: $($apim.Count) requests, non-2xx $($bad.Count)"
    if ($Found.ContainsKey('MockScreen')) {
      $checks += New-E2ECheck ([bool]$Found['MockScreen']) 'T6-mock' "mock HES/MDMS screen lists $ProposalId under Received proposals"
    }
  }
  return $checks
}

# ---- results ---------------------------------------------------------------------------------------------------------------
function Protect-E2EText {
  # The public summary carries no addresses, GUIDs (object, subscription, tenant IDs), mail addresses, keys or trace IDs.
  param([AllowEmptyString()][string]$Text)
  $t = $Text -replace '\b\d{1,3}(\.\d{1,3}){3}(/\d{1,2})?\b', '<ip>'
  $t = $t -replace '\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b', '<guid>'
  $t = $t -replace '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}', '<mail>'
  $t = $t -replace '(?i)\b(sig|key|token|secret|password|code)=[^&\s|]+', '$1=<redacted>'
  $t = $t -replace '\b[0-9a-f]{32}\b', '<op>'
  return $t
}

function New-E2ESummary {
  # Markdown summary of one run (safe to commit): checks and timings only, sanitized.
  param([Parameter(Mandatory)][string]$RunId, [Parameter(Mandatory)][object[]]$Sections, [string]$Task = 'T-35')
  $lines = @("# $Task E2E run $RunId", '',
    'Synthetic data only. Written by tests/integration/e2e/Invoke-E2E.ps1; addresses, GUIDs, mail addresses and trace IDs removed.', '')
  foreach ($s in $Sections) {
    $ok = -not @($s.Checks | Where-Object { -not $_.Ok })
    $lines += "## $($s.Title): $(if ($ok) { 'OK' } else { 'NG' })"
    $lines += ''
    if ($s.PSObject.Properties['Times'] -and $s.Times) {
      foreach ($p in $s.Times.GetEnumerator()) { $lines += "- $($p.Key): $($p.Value)" }
      $lines += ''
    }
    $lines += '| Result | Check | Detail |'
    $lines += '|---|---|---|'
    foreach ($c in $s.Checks) { $lines += "| $(if ($c.Ok) { 'OK' } else { 'NG' }) | $($c.Id) | $(($c.Text -replace '\|', '/')) |" }
    $lines += ''
  }
  return Protect-E2EText (($lines -join "`n") + "`n")
}
