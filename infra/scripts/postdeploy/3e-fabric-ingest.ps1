<#
.SYNOPSIS
  Stage 3e (T-18, D-51/D-55): Fabric ingest path. Creates the Event Hubs cloud connection that uses the Listen-only
  SAS rule, and the Eventstream es_ingest whose Event Hubs source (feature level Basic) reads evh-ingest through the
  workspace managed private endpoint.

.DESCRIPTION
  (none)   Apply, idempotent: create the Eventstream (empty) if missing. If the connection is missing, print the manual
           portal step (the connection API cannot skip its public-path test, and Event Hubs has no public access).
           Once the connection exists, update the Eventstream definition from src/fabric/es_ingest/eventstream.json.
  -Plan    Show what Apply would change. No changes.
  -Verify  Read-only: connection uses Basic (SAS) credentials for the Listen-only rule, only the operator can use the
           connection, the Eventstream exists and its source reports no error. Data flow over the last -FlowMinutes
           (T-54): Event Hubs received messages and they were read out (Eventstream is the only reader), the
           connections were accepted through the private link with no Deny, and the ingress share of 1 TU.

  The SAS key is entered by the operator in the Fabric portal only. It never passes through this script, a file, or
  Key Vault (D-55 (a)). Fabric items are not Azure resources and carry no tags.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Plan')][switch]$Plan,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [string]$WorkspaceName = 'ws-ama17-dev-inc',
  [string]$EventstreamName = 'es_ingest',
  [string]$ConnectionName = 'conn-ama17-evh-ingest-sas',
  [string]$ConsumerGroup = 'evhcg-eventstream',
  [ValidateRange(10, 1440)][int]$FlowMinutes = 60,
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
& (Join-Path $PSScriptRoot '..\predeploy\3a-resource-groups.ps1') @context -Verify

$repo = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
$outputs = Get-Content -Raw -LiteralPath (Join-Path $repo ".azure\$Env\outputs.json") | ConvertFrom-Json
$definitionPath = Join-Path $repo 'src\fabric\es_ingest\eventstream.json'
$endpoint = "$($outputs.rxEventHubsNamespace).servicebus.windows.net"
$hubName = $outputs.rxEventHubName
$ruleName = $outputs.rxEventHubListenRuleName
$fabric = 'https://api.fabric.microsoft.com/v1'
$token = az account get-access-token --resource https://api.fabric.microsoft.com --query accessToken -o tsv --only-show-errors
if ($LASTEXITCODE -ne 0 -or -not $token) { throw 'Cannot get a Fabric token.' }

function Invoke-Fabric([string]$Method, [string]$Path, [object]$Body) {
  $request = @{ Uri = "$fabric/$Path"; Method = $Method; Headers = @{ Authorization = "Bearer $token" }; SkipHttpErrorCheck = $true; TimeoutSec = 120 }
  if ($null -ne $Body) { $request.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 30)); $request.ContentType = 'application/json' }
  $response = Invoke-WebRequest @request
  $status = [int]$response.StatusCode
  if ($status -eq 202) {
    $location = [string]$response.Headers['Location']
    for ($i = 0; $i -lt 60 -and $location; $i++) {
      Start-Sleep -Seconds 5
      $poll = Invoke-WebRequest -Uri $location -Headers @{ Authorization = "Bearer $token" } -SkipHttpErrorCheck
      $state = ([string]$poll.Content | ConvertFrom-Json -ErrorAction SilentlyContinue)
      if ($state -and $state.PSObject.Properties['status'] -and $state.status -in 'Succeeded', 'Failed') {
        if ($state.status -eq 'Failed') { throw "Fabric $Method $Path failed: $($poll.Content)" }
        return $state
      }
    }
    return $null
  }
  # The response never echoes request credentials; safe to include in errors.
  if ($status -ge 300) { throw "Fabric $Method $Path failed: HTTP $status $($response.Content)" }
  $text = [string]$response.Content
  if ($text) { return $text | ConvertFrom-Json -DateKind String }
}

function Get-All([string]$Path) {
  $result = Invoke-Fabric 'Get' $Path $null
  $items = @($result.value)
  while ($result.PSObject.Properties['continuationUri'] -and $result.continuationUri) {
    $result = Invoke-Fabric 'Get' ($result.continuationUri -replace [regex]::Escape("$fabric/"), '') $null
    $items += $result.value
  }
  return $items
}

function Get-Definition([string]$ConnectionId) {
  # The Eventhouse destination (T-62) writes every message to kqldb_ama17.RawIngest; 3e-fabric-items.ps1 creates it.
  $database = @(Get-All "workspaces/$($state.Workspace.id)/kqlDatabases" | Where-Object displayName -eq 'kqldb_ama17') | Select-Object -First 1
  if (-not $database) { throw 'KQL database kqldb_ama17 not found; run 3e-fabric-items.ps1 first.' }
  $json = (Get-Content -Raw -LiteralPath $definitionPath).Replace('{{connectionId}}', $ConnectionId).Replace('{{consumerGroup}}', $ConsumerGroup).
    Replace('{{workspaceId}}', $state.Workspace.id).Replace('{{kqlDatabaseId}}', $database.id)
  $null = $json | ConvertFrom-Json
  return @{ parts = @(@{ path = 'eventstream.json'; payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json)); payloadType = 'InlineBase64' }) }
}

function Get-State {
  $workspace = @(Get-All 'workspaces' | Where-Object displayName -eq $WorkspaceName) | Select-Object -First 1
  if (-not $workspace) { throw "Workspace $WorkspaceName not found; run 3e-fabric-workspace.ps1 first." }
  # The portal may append the creator's name to the display name (e.g. "<name> admin"), so match by prefix.
  $connection = @(Get-All 'connections' | Where-Object { $_.displayName -like "$ConnectionName*" }) | Select-Object -First 1
  $eventstream = @(Get-All "workspaces/$($workspace.id)/eventstreams" | Where-Object displayName -eq $EventstreamName) | Select-Object -First 1
  return [ordered]@{ Workspace = $workspace; Connection = $connection; Eventstream = $eventstream }
}

$state = Get-State

if ($Plan) {
  Write-Host "Workspace $WorkspaceName ($($state.Workspace.id))"
  if ($state.Connection) { Write-Host "OK  connection $ConnectionName ($($state.Connection.id))" }
  else { Write-Host "MANUAL connection $ConnectionName in the Fabric portal (EventHub $endpoint / $hubName, Shared Access Key $ruleName, Test connection cleared)" }
  if ($state.Eventstream) { Write-Host "UPDATE eventstream $EventstreamName definition from src/fabric/es_ingest/eventstream.json (after the connection exists)" }
  else { Write-Host "CREATE empty eventstream $EventstreamName" }
  return
}

if ($Verify) {
  $failed = $false
  function Check([bool]$Ok, [string]$Message) { if ($Ok) { Write-Host "OK  $Message" } else { Write-Host "NG  $Message"; $script:failed = $true } }
  $c = $state.Connection
  Check ([bool]$c) "connection $ConnectionName exists"
  if ($c) {
    $path = [string]$c.connectionDetails.path
    Check ($c.connectionDetails.type -eq 'EventHub') "connection type EventHub ($($c.connectionDetails.type))"
    Check ($path -match [regex]::Escape($outputs.rxEventHubsNamespace) -and $path -match [regex]::Escape($hubName)) "connection targets $endpoint/$hubName ($path)"
    Check ($c.credentialDetails.credentialType -eq 'Basic') "connection uses Basic (SAS) credentials ($($c.credentialDetails.credentialType))"
    $roles = @(Get-All "connections/$($c.id)/roleAssignments")
    $operatorId = az ad signed-in-user show --query id -o tsv --only-show-errors 2>$null
    $others = @($roles | Where-Object { $_.principal.id -ne $operatorId })
    Check ($roles.Count -ge 1 -and $others.Count -eq 0) "only the operator can use the connection ($($roles.Count) role assignment(s))"
  }
  $es = $state.Eventstream
  Check ([bool]$es) "eventstream $EventstreamName exists"
  if ($es) {
    $topology = Invoke-Fabric 'Get' "workspaces/$($state.Workspace.id)/eventstreams/$($es.id)/topology" $null
    foreach ($s in @($topology.sources)) {
      $err = if ($s.PSObject.Properties['error'] -and $s.error) { $s.error | ConvertTo-Json -Depth 6 -Compress } else { '' }
      Check ($s.status -eq 'Running' -and -not $err) "source $($s.name) status $($s.status) $err"
      if ($c) { Check ($s.properties.dataConnectionId -eq $c.id) "source $($s.name) uses connection $($c.displayName)" }
    }
    if (-not @($topology.sources).Count) { Check $false 'eventstream has a source' }
  }
  # Data flow (T-54, gate 2): Event Hubs messages are read out at the rate they arrive, the read-out goes through the
  # managed private endpoint (no Deny), and the ingress stays a small share of 1 TU (1 MB/s).
  $end = (Get-Date).ToUniversalTime().AddMinutes(-5)
  $start = $end.AddMinutes(-$FlowMinutes)
  $rxGroup = $env:AMA17_RG ?? 'AMA-17-Dev-rg'
  $ehId = (az eventhubs namespace show -g $rxGroup -n $outputs.rxEventHubsNamespace --subscription $SubscriptionId --query id -o tsv --only-show-errors).Trim()
  $metric = {
    param([string]$Name)
    $data = (az monitor metrics list --resource $ehId --metric $Name --interval PT1M --aggregation Total --filter "EntityName eq '$hubName'" `
        --start-time $start.ToString('yyyy-MM-ddTHH:mm:00Z') --end-time $end.ToString('yyyy-MM-ddTHH:mm:00Z') --subscription $SubscriptionId `
        --output json --only-show-errors 2>$null | ConvertFrom-Json).value.timeseries.data
    [pscustomobject]@{ Sum = [double](($data | Measure-Object total -Sum).Sum); Max = [double](($data | Measure-Object total -Maximum).Maximum) }
  }
  $in = & $metric 'IncomingMessages'
  $out = & $metric 'OutgoingMessages'
  $bytes = & $metric 'IncomingBytes'
  Check ($in.Sum -gt 0) "Event Hubs received $($in.Sum) messages in the last $FlowMinutes minutes"
  Check ($in.Sum -gt 0 -and $out.Sum -ge 0.95 * $in.Sum) "Event Hubs read out $($out.Sum) messages (Eventstream is the only reader)"
  Write-Host ("INFO  ingress peak {0:N0} bytes per minute = {1:P1} of 1 TU (1 MB/s)" -f $bytes.Max, ($bytes.Max / 60 / 1MB))
  $workspaceId = (az monitor log-analytics workspace show --ids $outputs.rxLogAnalyticsId --query customerId -o tsv --only-show-errors).Trim()
  $query = "AzureDiagnostics | where TimeGenerated > ago($($FlowMinutes)m) | where Category == 'VNetAndIPFilteringLogs' | summarize n=sum(count_d) by action_s"
  $actions = az monitor log-analytics query -w $workspaceId --analytics-query $query --output json --only-show-errors 2>$null | ConvertFrom-Json
  $deny = 0.0; $accept = 0.0
  foreach ($row in @($actions)) {
    if ($row.action_s -like 'Deny*') { $deny += [double]$row.n } elseif ($row.action_s -like 'Accept*') { $accept += [double]$row.n }
  }
  Check ($accept -gt 0 -and $deny -eq 0) "Event Hubs connections: $accept accepted through the private link, $deny denied"
  Write-Host 'INFO  body fields (dataType, requestId) are checked in the Eventstream data preview (portal; no API)'
  if ($failed) { throw 'Fabric ingest verification failed. See NG results above.' }
  Write-Host 'OK  all checks passed'
  return
}

# ---------- Apply ----------
$workspaceId = $state.Workspace.id
if (-not $state.Eventstream) {
  Write-Host "Creating empty eventstream $EventstreamName ..."
  Invoke-Fabric 'Post' "workspaces/$workspaceId/eventstreams" @{ displayName = $EventstreamName; description = 'AMA-17 ingest (synthetic data only)' } | Out-Null
}
if (-not $state.Connection) {
  # The connection API always tests the connection over the public path (SkipTestConnectionNotSupported for EventHub
  # + ShareableCloud), and Event Hubs has no public access. Only the portal lets the operator clear "Test connection".
  Write-Host @"
MANUAL STEP (operator, Fabric portal) - the key never passes through this script:
  1. Azure portal > $($outputs.rxEventHubsNamespace) > Event Hubs > $hubName > Shared access policies > $ruleName : copy the primary key.
  2. Fabric > $WorkspaceName > $EventstreamName > Add source > Azure Event Hubs, feature level Basic > New connection:
     connection name $ConnectionName, namespace $($outputs.rxEventHubsNamespace), event hub $hubName,
     authentication Shared Access Key, key name $ruleName, key = the copied key, clear "Test connection".
  3. Consumer group $ConsumerGroup (type it), data format JSON, source name src-evh-ingest. Add, then Publish.
  4. Clear the clipboard, then run this script with -Verify.
"@
  return
}
$definition = Get-Definition $state.Connection.id
Write-Host "Updating eventstream $EventstreamName definition ..."
$eventstreamId = if ($state.Eventstream) { $state.Eventstream.id } else { (Get-State).Eventstream.id }
Invoke-Fabric 'Post' "workspaces/$workspaceId/eventstreams/$eventstreamId/updateDefinition" @{ definition = $definition } | Out-Null
Write-Host 'Done. Run with -Verify.'
