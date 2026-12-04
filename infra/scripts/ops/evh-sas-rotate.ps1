<#
.SYNOPSIS
  Operations (T-33; 04 D-55 (d)(e)): rotate the SAS keys of the Listen-only rule that the Eventstream uses to read
  Event Hubs, without stopping the reception, and never showing, printing or storing a key.

.DESCRIPTION
  The rule (outputs: rxEventHubListenRuleName on rxEventHubName) has two keys used alternately; the Fabric connection
  holds exactly one of them. -RenewKey names the key the connection does NOT use now (the 06-tasks record of the last
  rotation says which one is in use).
  (none)      Apply:
              ① regenerate -RenewKey (az ... keys renew --output none: the CLI prints nothing);
              ② read that key into a variable only and update the Fabric connection's credentials (PATCH
                 /v1/connections/{id}, Basic, skipTestConnection: Event Hubs has no public path to test); the variable
                 is cleared right after. If the API refuses, the script stops before ④ (the old key still works) and
                 prints the portal steps;
              ③ check the Eventstream keeps reading: its source is Running and Event Hubs OutgoingMessages > 0 after the
                 update (waits up to -CheckMinutes);
              ④ regenerate the other key (the one the connection used before), so the old key no longer works, and
                 check ③ again;
              ⑤ print the line for "SAS key rotation record" of 06-tasks.md (date, rule, keys, result; no key).
  -Emergency  Suspected leak (D-55 (e)): regenerate BOTH keys at once (reception stops), then put the new primary key
              into the connection and check ③. Fix it within the Event Hubs retention (1 day) and no data is lost.
  -Plan       Show the steps with the resolved names. Reads no key, changes nothing.
  -Verify     Read-only, reads no key: the rule has Listen only, the connection uses Basic credentials on this hub, the
              Eventstream source using it is Running, and Event Hubs messages were read out in the last -CheckMinutes.
  When: after the demo (required, T-56); at once on a suspected leak (-Emergency); when the connection's users or the
  operator change. Removal and the return to a closed configuration (D-55 (f), T-57): infra/scripts/ops/README.md.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Apply')][Parameter(ParameterSetName = 'Emergency')][switch]$Plan,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [Parameter(Mandatory, ParameterSetName = 'Apply')][ValidateSet('PrimaryKey', 'SecondaryKey')][string]$RenewKey,
  # The Fabric API refused ② (SkipTestConnectionNotSupported for EventHub, 2026-11-07) and the operator put -RenewKey into
  # the connection in the portal: skip ① and ②, check ③, then ④ and ⑤. Reads no key.
  [Parameter(ParameterSetName = 'Apply')][switch]$AfterPortalUpdate,
  [Parameter(Mandatory, ParameterSetName = 'Emergency')][switch]$Emergency,
  [string]$ConnectionId = '',
  [string]$ConnectionName = '',
  [ValidateRange(1, 120)][int]$CheckMinutes = 20,  # hespush sends each 15-minute interval once
  [ValidateRange(0, 60)][int]$SettleMinutes = 10,
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '..\lib\ops-common.ps1')

if (-not $ConnectionId -and -not $ConnectionName) { throw 'Pass -ConnectionId or -ConnectionName (display name of the Fabric connection, e.g. its prefix).' }
Assert-AmaContext -SubscriptionId $SubscriptionId -ExpectedTenantId $ExpectedTenantId -ExpectedAccount $ExpectedAccount
$outputs = Read-AmaJson -Env $Env -File 'outputs.json'
$fabricInfo = Read-AmaJson -Env $Env -File 'fabric.json'
$namespace = Get-AmaValue $outputs 'rxEventHubsNamespace'
$hub = Get-AmaValue $outputs 'rxEventHubName'
$rule = Get-AmaValue $outputs 'rxEventHubListenRuleName'
$namespaceId = az resource list --name $namespace --resource-type Microsoft.EventHub/namespaces --subscription $SubscriptionId --query '[0].id' -o tsv --only-show-errors
if ($LASTEXITCODE -ne 0 -or -not $namespaceId) { throw "Event Hubs namespace $namespace not found." }
$group = Get-ResourceGroupOf $namespaceId
$ruleArgs = @('--resource-group', $group, '--namespace-name', $namespace, '--eventhub-name', $hub, '--name', $rule, '--subscription', $SubscriptionId)
$token = Get-FabricToken
$ws = Get-AmaValue $fabricInfo 'workspaceId'

$connections = @((Invoke-FabricApi -Token $token -Method Get -Path 'connections').value | Where-Object {
    ($ConnectionId -and $_.id -eq $ConnectionId) -or (-not $ConnectionId -and $_.displayName -like "$ConnectionName*") })
if ($connections.Count -ne 1) { throw "Expected exactly one Fabric connection for $(if ($ConnectionId) { $ConnectionId } else { "'$ConnectionName*'" }), found $($connections.Count)." }
$connection = $connections[0]
if (-not [string]$connection.id) { throw 'The Fabric connection has no ID.' }
$path = [string]$connection.connectionDetails.path
if ($connection.connectionDetails.type -ne 'EventHub' -or $path -notmatch [regex]::Escape($namespace) -or $path -notmatch [regex]::Escape($hub)) {
  throw "Connection $($connection.displayName) is not the Event Hubs connection of $namespace/$hub ($($connection.connectionDetails.type) $path)."
}

function Get-Source {
  # The Eventstream source that reads through this connection, with its status.
  foreach ($es in @((Invoke-FabricApi -Token $token -Method Get -Path "workspaces/$ws/eventstreams").value)) {
    $topology = Invoke-FabricApi -Token $token -Method Get -Path "workspaces/$ws/eventstreams/$($es.id)/topology"
    foreach ($s in @($topology.sources)) {
      if ($s.properties.PSObject.Properties['dataConnectionId'] -and $s.properties.dataConnectionId -eq $connection.id) {
        return [pscustomobject]@{ Eventstream = $es.displayName; Name = $s.name; Status = [string]$s.status }
      }
    }
  }
  return $null
}

function Test-Reading([datetime]$Since, [string]$Label) {
  # ③: the source is Running, Event Hubs messages are read out after the settle time and no client error (UserErrors,
  # e.g. "invalidsignature") occurs after $Since. A link opened before a key change can keep reading for a few minutes
  # (2026-11-07: reads went on after PrimaryKey was renewed, then stopped with about 700 UserErrors per 5 minutes),
  # so reads are only counted from $SettleMinutes after $Since and the check lasts at least that long.
  $settled = $Since.ToUniversalTime().AddMinutes($SettleMinutes)
  $deadline = (Get-Date).AddMinutes($CheckMinutes + $SettleMinutes)
  do {
    Start-Sleep -Seconds 60
    $now = (Get-Date).ToUniversalTime()
    $out = if ($now -gt $settled) { Get-EventHubMessages -NamespaceId $namespaceId -Hub $hub -Metric 'OutgoingMessages' -Start $settled -End $now.AddMinutes(1) -SubscriptionId $SubscriptionId } else { 0 }
    $errors = Get-EventHubMessages -NamespaceId $namespaceId -Hub $hub -Metric 'UserErrors' -Start $Since -End $now.AddMinutes(1) -SubscriptionId $SubscriptionId
    $source = Get-Source
  } while (($errors -gt 0 -or $out -le 0 -or -not $source -or $source.Status -ne 'Running') -and (Get-Date) -lt $deadline)
  $ok = $errors -le 0 -and $out -gt 0 -and $source -and $source.Status -eq 'Running'
  Write-Check $ok "$Label`: Eventstream source $(if ($source) { "$($source.Eventstream)/$($source.Name) $($source.Status)" } else { 'not found' }), Event Hubs messages read out since $($settled.ToString('HH:mm:ss'))Z: $out, UserErrors since $($Since.ToUniversalTime().ToString('HH:mm:ss'))Z: $errors"
  return $ok
}

function Invoke-Renew([string]$Key) {
  # --output none: the renew command returns both keys otherwise.
  $output = az eventhubs eventhub authorization-rule keys renew @ruleArgs --key $Key --output none --only-show-errors 2>&1
  if ($LASTEXITCODE -ne 0) { throw "Regenerating $Key of $rule failed (exit $LASTEXITCODE)." }
  $null = $output
  Write-Host "Regenerated $Key of $rule"
}

function Update-ConnectionKey([string]$Key) {
  # ②: the key goes from the CLI into a variable and from there into the request body only; nothing is printed.
  $query = if ($Key -eq 'PrimaryKey') { 'primaryKey' } else { 'secondaryKey' }
  $secret = az eventhubs eventhub authorization-rule keys list @ruleArgs --query $query --output tsv --only-show-errors 2>$null
  if ($LASTEXITCODE -ne 0 -or -not $secret) { throw "Reading $Key of $rule failed." }
  $body = @{ connectivityType = 'ShareableCloud'; credentialDetails = @{
      credentials = @{ credentialType = 'Basic'; username = $rule; password = ([string]$secret).Trim() }
      singleSignOnType = 'None'; connectionEncryption = 'NotEncrypted'; skipTestConnection = $true } }
  try {
    $payload = [Text.Encoding]::UTF8.GetBytes(($body | ConvertTo-Json -Depth 6))
    $response = Invoke-WebRequest -Uri "https://api.fabric.microsoft.com/v1/connections/$($connection.id)" -Method Patch `
      -Headers @{ Authorization = 'Bearer ' + $token } -Body $payload -ContentType 'application/json' -SkipHttpErrorCheck -TimeoutSec 120
  } finally {
    $secret = $null; $body = $null; $payload = $null
  }
  $status = [int]$response.StatusCode
  if ($status -ge 300) {
    $code = try { ([string]$response.Content | ConvertFrom-Json).errorCode } catch { '' }
    Write-Host @"
MANUAL STEP (the API refused the update: HTTP $status $code). The old key still works; nothing else was changed.
  1. Azure portal > $namespace > Event Hubs > $hub > Shared access policies > $rule : copy the $Key.
  2. Fabric > Settings > Manage connections and gateways > $($connection.displayName) > Edit credentials:
     Shared Access Key, key name $rule, key = the copied key, clear "Test connection" (no public path), Save.
  3. Clear the clipboard, then finish ③ ④ ⑤ with this script (reads no key):
     evh-sas-rotate.ps1 <context> -ConnectionName '<name>' -RenewKey $Key -AfterPortalUpdate
"@
    throw "Updating the connection failed (HTTP $status $code)."
  }
  Write-Host "Updated the credentials of connection $($connection.displayName) with $Key (test connection skipped)"
}

$other = if ($RenewKey -eq 'PrimaryKey') { 'SecondaryKey' } else { 'PrimaryKey' }
if ($Plan) {
  Write-Host "Rule $rule on $namespace/$hub; Fabric connection $($connection.displayName) ($($connection.id), $($connection.credentialDetails.credentialType))"
  if ($Emergency) {
    Write-Host 'RENEW    PrimaryKey and SecondaryKey (reception stops until the connection is updated)'
    Write-Host 'UPDATE   connection credentials with the new PrimaryKey (skipTestConnection)'
    Write-Host "CHECK    Eventstream source Running and Event Hubs OutgoingMessages within $CheckMinutes min"
  } else {
    if ($AfterPortalUpdate) { Write-Host "SKIP     ① ② (the operator put $RenewKey into the connection in the portal)" }
    else {
      Write-Host "RENEW    $RenewKey (must be the key the connection does NOT use now)"
      Write-Host "UPDATE   connection credentials with the new $RenewKey (skipTestConnection)"
    }
    Write-Host "CHECK    Eventstream source Running and Event Hubs OutgoingMessages within $CheckMinutes min"
    Write-Host "RENEW    $other (the key used until now stops working), CHECK again"
  }
  Write-Host 'RECORD   the line for 06-tasks.md "SAS key rotation record" (no key)'
  return
}

if ($Verify) {
  $rights = @(az eventhubs eventhub authorization-rule show @ruleArgs --query rights -o json --only-show-errors | ConvertFrom-Json)
  Write-Check ($rights.Count -eq 1 -and $rights[0] -eq 'Listen') "rule $rule rights: $($rights -join ', ')"
  Write-Check ($connection.credentialDetails.credentialType -eq 'Basic') "connection $($connection.displayName) uses $($connection.credentialDetails.credentialType) credentials on $path"
  $since = (Get-Date).ToUniversalTime().AddMinutes(-$CheckMinutes - 2)
  $out = Get-EventHubMessages -NamespaceId $namespaceId -Hub $hub -Metric 'OutgoingMessages' -Start $since -End (Get-Date).ToUniversalTime() -SubscriptionId $SubscriptionId
  $source = Get-Source
  Write-Check ($source -and $source.Status -eq 'Running') "Eventstream source $(if ($source) { "$($source.Eventstream)/$($source.Name) $($source.Status)" } else { 'using the connection not found' })"
  Write-Check ($out -gt 0) "Event Hubs messages read out in the last $($CheckMinutes + 2) min: $out"
  if ($script:OpsFailed) { throw 'SAS verification failed. See NG results above.' }
  Write-Host 'OK  all checks passed'
  return
}

$day = (Get-Date).ToUniversalTime().ToString('yyyy-MM-dd')
if ($Emergency) {
  Invoke-Renew 'PrimaryKey'
  Invoke-Renew 'SecondaryKey'
  $updated = (Get-Date).ToUniversalTime()
  Update-ConnectionKey 'PrimaryKey'
  $ok = Test-Reading $updated '③ after the update'
  Write-Host "RECORD   | $day | $rule | Suspected leak: regenerated both keys, connection uses PrimaryKey | ③ $(if ($ok) { 'reception resumed' } else { 'reception not confirmed' }) | $(if ($ok) { 'success' } else { 'check needed' }) |"
  if (-not $ok) { throw 'The Eventstream is not reading yet; check the connection (-Verify) and the Eventstream.' }
  return
}

$updated = (Get-Date).ToUniversalTime()
if ($AfterPortalUpdate) {
  Write-Host "① ② done by the operator in the portal: the connection holds $RenewKey"
} else {
  Invoke-Renew $RenewKey                   # ①
  $updated = (Get-Date).ToUniversalTime()
  Update-ConnectionKey $RenewKey           # ②
}
if (-not (Test-Reading $updated '③ after the update')) {
  throw "The Eventstream is not reading with the new $RenewKey; $other was NOT regenerated, so the previous key still works. Check the connection, then run again."
}
$renewed = (Get-Date).ToUniversalTime()
Invoke-Renew $other                        # ④
$ok = Test-Reading $renewed "③ after regenerating $other"
Write-Host "RECORD   | $day | $rule | ① regenerated $RenewKey → ② updated the connection to $RenewKey$(if ($AfterPortalUpdate) { ' (portal; the API returns SkipTestConnectionNotSupported)' }) → ④ regenerated $other | ③ reception confirmed after the update and after ④$(if (-not $ok) { ' (not confirmed after ④)' }) | $(if ($ok) { 'success' } else { 'check needed' }) |"
if (-not $ok) { throw "Reception after regenerating $other is not confirmed; run -Verify." }
Write-Host "Done. The connection now uses $RenewKey; next time pass -RenewKey $other."
