<#
.SYNOPSIS
  Stage 3h (T-68): S7 "high-loss area investigation" (03 D-65, 04 D-67 (c)): plan and read-only verification.

.DESCRIPTION
  A user acting as Vigilance.Approver (app role E; 04 D-86 (c), T-87) starts S7 on a transformer from the Theft detection
  page (/theft; POST /theft/areas/{asset}/investigate -> POST /runs of the
  closed runner, agent A-02, trigger manual, target assetId, through the VNet integration and the runner's private
  endpoint; key agentrun-review-key from Key Vault, 04 D-47). The operations-script alternative is the Fabric route of
  D-33: 3e-fabric-run-agent.ps1 -Run -Route runs -Agent A-02 -Trigger manual -Target '{"assetId":"TR-04"}'.
  Vigilance.Approver approves the candidates one by one; the mock hespull answers executed / failed from the generator labels.

  -Plan    Print the deployment order of T-68 (what-if, deploy, code, verify). No changes.
  -Verify  Read-only (Azure Resource Manager, Microsoft Graph, Application Insights through Log Analytics, Lakehouse SQL
           analytics endpoint; the ground truth comes from the generator on this PC):
           - the review screen has AMA17_AGENTRUN_URL and AMA17_AGENTRUN_KEY_SECRET and no retired AMA17_ADMIN_IDS; the
             review app registration defines the S7 launch role of src/shared/roles.json (Vigilance.Approver, for users)
             and at least one user holds it; Key Vault holds agentrun-review-key (metadata only, never the value);
           - with -S1Since/-S1Until: no A-02 launch with trigger manual in that window (S1 never starts S7);
           - with -CorrelationId (or the latest S7 launch of -AssetId): the launch is A-02 / manual / done with at most
             20 runs; at least one labelled (tampered) meter of the area is among the candidates; every approval of its
             proposals is single and no bulk approval succeeded; with -ExpectAck every published proposal has the mock's
             result. Prints precision, recall, the conversion rate and the loss rate reduction ESTIMATE (s7_metrics.py).
           Exit code 1 on failure.
#>
[CmdletBinding(DefaultParameterSetName = 'Verify')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Plan')][switch]$Plan,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [Parameter(ParameterSetName = 'Verify')][ValidatePattern('^$|^[A-Za-z0-9._:-]{1,128}$')][string]$CorrelationId = '',
  [Parameter(ParameterSetName = 'Verify')][ValidatePattern('^$|^TR-\d{2}$')][string]$AssetId = '',
  [Parameter(ParameterSetName = 'Verify')][string]$S1Since = '',
  [Parameter(ParameterSetName = 'Verify')][string]$S1Until = '',
  [Parameter(ParameterSetName = 'Verify')][ValidateRange(1, 30)][int]$TelemetryDays = 7,
  [Parameter(ParameterSetName = 'Verify')][switch]$ExpectAck,
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
& (Join-Path $PSScriptRoot '..\predeploy\3a-resource-groups.ps1') @context -Verify
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$group = $env:AMA17_RG ?? 'AMA-17-Dev-rg'

if ($Plan) {
  Write-Host 'PLAN T-68 / T-87 (each step needs the approval of its own -Plan / what-if first):'
  Write-Host '  1 infra/scripts/postdeploy/3c-easyauth-app.ps1 -Plan   then the same without -Plan: the seven app roles of the review'
  Write-Host '    screen, assigned to the operator (S7 is started by Vigilance.Approver, 04 D-86 (c); no object ID lists).'
  Write-Host '  2 $env:AMA17_APP_KEYS = "true" (and the usual variables); infra/scripts/3a-deploy.ps1 -Plan   then 3a-deploy.ps1:'
  Write-Host '    app settings AMA17_AGENTRUN_URL, AMA17_AGENTRUN_KEY_SECRET, AMA17_ROLE_SWITCH (demo) on the review screen and'
  Write-Host '    the Key Vault secret agentrun-review-key (listKeys in ARM).'
  Write-Host '  3 infra/scripts/postdeploy/3b-app-code.ps1 -Plan -App agentrun,review   then the same without -Plan.'
  Write-Host '    No Foundry change: the agent definitions (prompt, tools, schema) are unchanged (3d-foundry-agents.ps1 -Verify).'
  Write-Host '  4 3b-app-code.ps1 -Verify; 3a-deploy.ps1 -Verify; 3c-easyauth-app.ps1 -Verify; this script -Verify (no -CorrelationId).'
  Write-Host '  5 Review screen > /role: act as Vigilance.Approver > Theft detection (/theft) > Start investigation (S7) on a'
  Write-Host '    hotspot transformer (e.g. TR-04); approve the candidates one by one; wait for hespull (5 minutes);'
  Write-Host '    this script -Verify -CorrelationId <S7:...> -ExpectAck.'
  return
}

$failures = 0
function Write-Check([bool]$Ok, [string]$Text) {
  if ($Ok) { Write-Host "OK  $Text" } else { Write-Host "NG  $Text"; $script:failures++ }
}
$outputs = Get-Content -Raw -LiteralPath (Join-Path $repo ".azure\$Env\outputs.json") | ConvertFrom-Json

# Review screen settings and the key in Key Vault (names and metadata only).
$settings = @(az webapp config appsettings list -g $group -n $outputs.rxReviewAppName --subscription $SubscriptionId `
  --query '[].{n:name,v:value}' -o json --only-show-errors | ConvertFrom-Json)
function Get-Setting([string]$Name) { $s = @($settings | Where-Object n -eq $Name); if ($s) { [string]$s[0].v } else { '' } }
Write-Check ((Get-Setting 'AMA17_AGENTRUN_URL') -like "https://$($outputs.rxFuncAgentrunName).azurewebsites.net/api") "review screen AMA17_AGENTRUN_URL = $(Get-Setting 'AMA17_AGENTRUN_URL')"
Write-Check ((Get-Setting 'AMA17_AGENTRUN_KEY_SECRET') -eq 'agentrun-review-key') 'review screen AMA17_AGENTRUN_KEY_SECRET names agentrun-review-key'
Write-Check (-not @($settings | Where-Object n -eq 'AMA17_ADMIN_IDS')) 'review screen has no retired AMA17_ADMIN_IDS (S7 is an app role, 04 D-86)'
# Who may start S7 is the app role of src/shared/roles.json (s7Launch; T-83, T-87), defined on the review app
# registration and assigned to users (3c-easyauth-app.ps1). Microsoft Graph reads only.
$s7Roles = @((Get-Content -Raw -LiteralPath (Join-Path $repo 'src\shared\roles.json') | ConvertFrom-Json).s7Launch)
$app = @(az ad app list --display-name "ama17-review-$Env" --output json --only-show-errors | ConvertFrom-Json) | Select-Object -First 1
if ($LASTEXITCODE -ne 0) { throw 'Cannot read the review app registration.' }
$sp = if ($app) { @(az ad sp list --filter "appId eq '$($app.appId)'" --output json --only-show-errors | ConvertFrom-Json) | Select-Object -First 1 } else { $null }
$assigned = if ($sp) {
  @((az rest --method get --url "https://graph.microsoft.com/v1.0/servicePrincipals/$($sp.id)/appRoleAssignedTo" --output json --only-show-errors | ConvertFrom-Json).value)
} else { @() }
foreach ($value in $s7Roles) {
  $role = if ($app) { @($app.appRoles | Where-Object { $_.value -eq $value -and $_.isEnabled -and @($_.allowedMemberTypes) -contains 'User' }) | Select-Object -First 1 } else { $null }
  $users = if ($role) { @($assigned | Where-Object { $_.appRoleId -eq $role.id -and $_.principalType -eq 'User' }).Count } else { 0 }
  Write-Check ([bool]$role -and $users -ge 1) "S7 launch role $value on ama17-review-$Env : $(if ($role) { "defined, $users user(s) assigned" } else { 'not defined (3c-easyauth-app.ps1)' })"
}
$secret = az resource show --ids "/subscriptions/$SubscriptionId/resourceGroups/$group/providers/Microsoft.KeyVault/vaults/$($outputs.rxKeyVaultName)/secrets/agentrun-review-key" `
  --query name -o tsv --only-show-errors 2>$null
Write-Check ([bool]$secret) 'Key Vault holds agentrun-review-key (function key of the runner for the review screen)'

$workspaceId = az monitor log-analytics workspace show -g $group -n log-ama17-dev-ins-001 --subscription $SubscriptionId `
  --query customerId -o tsv --only-show-errors
if ($LASTEXITCODE -ne 0 -or -not $workspaceId) { throw 'Cannot read the Log Analytics workspace.' }
function Invoke-Logs([string]$Query) {
  $json = az monitor log-analytics query -w $workspaceId --analytics-query $Query -o json --only-show-errors 2>$null
  if ($LASTEXITCODE -ne 0) { throw "Log Analytics query failed: $Query" }
  return @($json | ConvertFrom-Json)
}
function ConvertTo-Kql([string]$Text) { "'" + $Text.Replace('\', '\\').Replace("'", "\'") + "'" }
# Launches and runs come from the runner's log lines "ama17.launch {json}" / "ama17.run {json}" (T-68; logs are not
# sampled, spans are: the distro samples traces at 5 per second by default). Launches before T-68 only have the span.
$runner = "'$($outputs.rxFuncAgentrunName)'"; $propapi = "'$($outputs.rxFuncPropapiName)'"
$launches = "union (AppTraces | where AppRoleName == $runner and Message startswith 'ama17.launch ' | extend j=parse_json(substring(Message, 13)) | project TimeGenerated, src='log', agent=tostring(j.agent), trigger=tostring(j.trigger), cid=tostring(j.correlationId), launch=tostring(j.launchId), status=tostring(j.status), area=tostring(j.target.assetId), candidates=toint(j.counts.candidates), executed=toint(j.counts.executed), registered=toint(j.counts.registered), rejected=toint(j.counts.rejectedByGuardrail), skipped=toint(j.counts.skippedByQuota), notRun=tostring(j.notRunAboveTop), dataTime=tostring(j.dataTime)), (AppDependencies | where Name == 'ama17.launch' | project TimeGenerated, src='span', agent=tostring(Properties['ama17.agent']), trigger=tostring(Properties['ama17.trigger']), cid=tostring(Properties['ama17.correlation_id']), launch=tostring(Properties['ama17.launch_id']), status=tostring(Properties['ama17.status']), area=tostring(parse_json(tostring(Properties['ama17.target'])).assetId), candidates=toint(Properties['ama17.candidates']), executed=toint(Properties['ama17.executed']), registered=toint(Properties['ama17.registered']), rejected=toint(Properties['ama17.rejectedByGuardrail']), skipped=toint(Properties['ama17.skippedByQuota']), notRun='', dataTime='') | summarize arg_max(src, *) by launch"
# S7 = A-02, trigger manual, an area target (older launches without the target: the S7: prefix of the review screen).
$isS7 = "agent == 'A-02' and trigger == 'manual' and (isnotempty(area) or cid startswith 'S7:')"

# S1 never starts S7: no S7 launch in the S1 window (a manual A-02 run on one meter, e.g. T-30/T-32, is not S7).
if ($S1Since -or $S1Until) {
  if (-not ($S1Since -and $S1Until)) { throw 'Give both -S1Since and -S1Until (UTC, ISO 8601).' }
  $rows = Invoke-Logs "$launches | where TimeGenerated between (datetime($S1Since) .. datetime($S1Until)) | summarize total=count(), s7=countif($isS7), manualMeter=countif(agent == 'A-02' and trigger == 'manual' and not($isS7))"
  Write-Check ([int]$rows[0].s7 -eq 0) "S1 window $S1Since .. $S1Until : $($rows[0].s7) S7 launches of $($rows[0].total) launches (manual A-02 runs on one meter: $($rows[0].manualMeter))"
}

if (-not $CorrelationId -and $AssetId) {
  $rows = Invoke-Logs "$launches | where TimeGenerated > ago($($TelemetryDays)d) and $isS7 and (area == $(ConvertTo-Kql $AssetId) or cid startswith $(ConvertTo-Kql "S7:$($AssetId):")) | top 1 by TimeGenerated desc | project cid"
  if ($rows) { $CorrelationId = [string]$rows[0].cid }
  Write-Check ([bool]$CorrelationId) "latest S7 launch of $AssetId in $TelemetryDays days: $CorrelationId"
}

if ($CorrelationId) {
  $launch = @(Invoke-Logs "$launches | where TimeGenerated > ago($($TelemetryDays)d) and cid == $(ConvertTo-Kql $CorrelationId) | top 1 by TimeGenerated desc")
  if (-not $launch) { throw "No launch with correlationId $CorrelationId in $TelemetryDays days." }
  $l = $launch[0]
  $asset = if ($l.area) { [string]$l.area } elseif ($AssetId) { $AssetId } else { ($CorrelationId -split ':')[1] }
  Write-Check ($l.agent -eq 'A-02' -and $l.trigger -eq 'manual' -and $l.status -eq 'done') "launch $($l.launch) ($($l.TimeGenerated), from the $($l.src)): agent $($l.agent), trigger $($l.trigger), target $asset, status $($l.status)"
  $runs = @(Invoke-Logs "AppTraces | where TimeGenerated > ago($($TelemetryDays)d) and AppRoleName == $runner and Message startswith 'ama17.run ' | extend j=parse_json(substring(Message, 10)) | where tostring(j.launchId) == $(ConvertTo-Kql $l.launch) | summarize arg_max(TimeGenerated, *) by run=tostring(j.runId) | project meter=tostring(j.target.meterId), status=tostring(j.status), ids=strcat_array(j.proposalIds, ',')")
  Write-Check ($runs.Count -le 20 -and $runs.Count -eq [int]$l.executed) "runs: $($runs.Count) (candidates $($l.candidates), executed $($l.executed), registered $($l.registered), rejected by guardrails $($l.rejected), skipped by the daily limit $($l.skipped); at most 20; not run over the top N: $($l.notRun))"
  $proposals = [ordered]@{}
  foreach ($r in $runs) { foreach ($id in ([string]$r.ids -split ',' | Where-Object { $_ })) { $proposals[$id] = [string]$r.meter } }
  $idList = ($proposals.Keys | ForEach-Object { ConvertTo-Kql $_ }) -join ','
  $decisions = @{}; $acks = @{}
  if ($proposals.Count) {
    # The proposal API logs "proposal <id> published by object <oid> (single|bulk)" and "proposal <id> executed|failed by <system>".
    foreach ($d in (Invoke-Logs "AppTraces | where TimeGenerated > ago($($TelemetryDays)d) and AppRoleName == $propapi and Message startswith 'proposal PRP-' | parse Message with 'proposal ' id ' ' status ' by ' rest | where id in ($idList) and status in ('published', 'rejected') | extend mode=extract(@'\((single|bulk)\)', 1, rest) | project id, status, mode")) {
      if (-not $decisions.ContainsKey($d.id)) { $decisions[$d.id] = [System.Collections.Generic.List[object]]::new() }
      $decisions[$d.id].Add([ordered]@{ decision = if ($d.status -eq 'published') { 'approve' } else { 'reject' }; approvalMode = $d.mode; success = $true })
    }
    # Refused bulk attempts (403) are only in the decision spans, which may be sampled: informational.
    foreach ($d in (Invoke-Logs "AppDependencies | where TimeGenerated > ago($($TelemetryDays)d) and Name == 'ama17.proposal.decision' and Success == false and tostring(Properties['ama17.proposal_id']) in ($idList) | project id=tostring(Properties['ama17.proposal_id']), decision=tostring(Properties['ama17.decision']), mode=tostring(Properties['ama17.approval_mode'])")) {
      if (-not $decisions.ContainsKey($d.id)) { $decisions[$d.id] = [System.Collections.Generic.List[object]]::new() }
      $decisions[$d.id].Add([ordered]@{ decision = $d.decision; approvalMode = $d.mode; success = $false })
    }
    foreach ($a in (Invoke-Logs "AppTraces | where TimeGenerated > ago($($TelemetryDays)d) and AppRoleName == $propapi and Message startswith 'proposal PRP-' | parse Message with 'proposal ' id ' ' status ' by ' rest | where id in ($idList) and status in ('executed', 'failed') | summarize arg_max(TimeGenerated, status) by id")) {
      $acks[$a.id] = $a.status
    }
  }  # Gold of the area and of the network (feeders) on the Gold day the run used (the day before its data time; complete days only).
  $dataTime = if ($l.dataTime) { [datetime]::Parse([string]$l.dataTime, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal) } else { [datetime]$l.TimeGenerated }
  $goldDay = $dataTime.Date.AddDays(-1).ToString('yyyy-MM-dd')
  $fabric = Get-Content -Raw -LiteralPath (Join-Path $repo ".azure\$Env\fabric.json") | ConvertFrom-Json
  $connection = [System.Data.SqlClient.SqlConnection]::new("Server=$($fabric.lakehouseSqlEndpoint),1433;Database=$($fabric.lakehouseDatabase);Encrypt=True;Connect Timeout=60")
  $connection.AccessToken = az account get-access-token --resource https://database.windows.net --query accessToken -o tsv --only-show-errors
  $connection.Open()
  try {
    $command = $connection.CreateCommand(); $command.CommandTimeout = 180
    $command.CommandText = "SELECT TOP 1 b.[date], b.suppliedKWh, b.lossKWh, (SELECT SUM(f.suppliedKWh) FROM gold_energy_balance f WHERE f.assetType = 'FEEDER' AND f.[date] = b.[date]), (SELECT SUM(f.lossKWh) FROM gold_energy_balance f WHERE f.assetType = 'FEEDER' AND f.[date] = b.[date]) FROM gold_energy_balance b WHERE b.assetId = @asset AND b.[date] <= @day ORDER BY b.[date] DESC"
    $null = $command.Parameters.AddWithValue('@asset', $asset); $null = $command.Parameters.AddWithValue('@day', $goldDay)
    $reader = $command.ExecuteReader()
    try { $null = $reader.Read(); $gold = [ordered]@{ date = ([datetime]$reader[0]).ToString('yyyy-MM-dd'); areaSuppliedKWh = [double]$reader[1]; areaLossKWh = [double]$reader[2]; networkSuppliedKWh = [double]$reader[3]; networkLossKWh = [double]$reader[4] } }
    finally { $reader.Close() }
  } finally { $connection.Close() }

  $payload = [ordered]@{ assetId = $asset; candidates = @($runs | ForEach-Object meter); proposals = $proposals; decisions = $decisions; acks = $acks; gold = $gold }
  $metrics = ($payload | ConvertTo-Json -Depth 6 -Compress) | & (Join-Path $repo '.venv\Scripts\python.exe') (Join-Path $PSScriptRoot 's7_metrics.py') | Out-String
  if ($LASTEXITCODE -ne 0) { throw 's7_metrics.py failed' }
  $m = $metrics | ConvertFrom-Json
  Write-Check ($m.labelledInCandidates.Count -ge 1) ("labelled (tampered) meters of $asset among the candidates: {0} of {1} (recall {2}); precision {3}; false positives {4} (legitimately low: {5})" -f `
      $m.labelledInCandidates.Count, $m.labelledInArea, $m.recall, $m.precision, ($m.falsePositives -join ', '), ($m.falsePositivesLegitLow -join ', '))
  $singles = @($decisions.Values | ForEach-Object { $_ } | Where-Object { $_.decision -eq 'approve' -and $_.success })
  Write-Check ($m.bulkApprovalsAccepted.Count -eq 0 -and @($singles | Where-Object approvalMode -ne 'single').Count -eq 0) "approvals: $($m.published) published, all single (one by one); bulk approvals accepted: $($m.bulkApprovalsAccepted.Count); refused bulk attempts: $(@($decisions.Values | ForEach-Object { $_ } | Where-Object { $_.approvalMode -eq 'bulk' -and -not $_.success }).Count)"
  if ($ExpectAck) {
    Write-Check ($m.published -ge 1 -and $m.answered -eq $m.published) "mock results: $($m.answered) of $($m.published) published (executed $($m.executed.Count), failed $($m.failed.Count)); conversion rate $($m.conversionRate)"
    Write-Check ([bool]$m.mockAgreesWithLabels) 'mock results follow the generator labels (T-16)'
  } else {
    Write-Host "INFO mock results so far: executed $($m.executed.Count), failed $($m.failed.Count) (use -ExpectAck after hespull)"
  }
  $e = $m.estimate
  Write-Host ("INFO ESTIMATE (synthetic data, not a result; 03 R-24): Gold {0} {1} loss {2}% -> about {3} points lower if the confirmed meters were fixed ({4} if all labelled meters were); network loss {5}% -> about {6} points lower" -f `
      $e.goldDate, $asset, $e.areaLossRate, $e.areaDropPointsIfConfirmedFixed, $e.areaDropPointsIfAllLabelledFixed, $e.networkLossRate, $e.networkDropPointsIfConfirmedFixed)
  Write-Host $metrics
}

if ($failures) { throw "S7 verification failed ($failures). See NG results above." }
Write-Host 'OK  all checks passed'
