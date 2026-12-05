<#
.SYNOPSIS
  Stage 3f (T-21): permissions that depend on IDs known only after deployment, on the Fabric side.

.DESCRIPTION
  Idempotent. Fabric workspace role Viewer (read Lakehouse through the SQL analytics endpoint, query the Eventhouse)
  for the managed identities of:
    - the agent runner (func-ama17-agentrun-...): pre-filtering and the read-only tools (T-22, T-23),
    - the proposal API (func-ama17-propapi-...): the data clock read from the Eventhouse (T-26).
  Nothing else: the workspace identity gets no Event Hubs role (Eventstream connects with the Listen-only SAS rule,
  04 D-55 option A), and no role of the deleted South India workspace identity may remain (T-61).
  The service principals also need the Fabric tenant setting "Service principals can use Fabric APIs" (Learn
  "Microsoft Entra authentication as an alternative to SQL authentication"); a Fabric administrator sets it.
  -Plan    Show the role assignments Apply would add or change. No changes.
  -Verify  Read-only: both principals are Viewer; no Azure Event Hubs Data Receiver assignment exists on the Event Hubs
           namespace or hub (none is needed). Exit code 1 on failure.
  Fabric role assignments are not Azure resources and carry no tags.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Plan')][switch]$Plan,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [string]$WorkspaceName = 'ws-ama17-dev-inc',
  [ValidateSet('Viewer', 'Contributor')][string]$Role = 'Viewer',
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
& (Join-Path $PSScriptRoot '..\predeploy\3a-resource-groups.ps1') @context -Verify

$outputs = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot "..\..\..\.azure\$Env\outputs.json") | ConvertFrom-Json
$principals = [ordered]@{
  'agent runner' = [string]$outputs.rxFuncAgentrunPrincipalId
  'proposal API' = [string]$outputs.rxFuncPropapiPrincipalId
}
foreach ($k in $principals.Keys) { if (-not $principals[$k]) { throw "Output for the $k principal is missing; deploy first." } }
$rxGroup = $env:AMA17_RG ?? 'AMA-17-Dev-rg'
$namespaceId = "/subscriptions/$SubscriptionId/resourceGroups/$rxGroup/providers/Microsoft.EventHub/namespaces/$($outputs.rxEventHubsNamespace)"
$fabric = 'https://api.fabric.microsoft.com/v1'
$token = az account get-access-token --resource https://api.fabric.microsoft.com --query accessToken -o tsv --only-show-errors
if ($LASTEXITCODE -ne 0 -or -not $token) { throw 'Cannot get a Fabric token.' }
$headers = @{ Authorization = 'Bearer ' + $token }

function Invoke-Fabric([string]$Method, [string]$Path, [object]$Body) {
  $request = @{ Uri = "$fabric/$Path"; Method = $Method; Headers = $headers; SkipHttpErrorCheck = $true; TimeoutSec = 120 }
  if ($null -ne $Body) { $request.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 10)); $request.ContentType = 'application/json' }
  $response = Invoke-WebRequest @request
  if ([int]$response.StatusCode -ge 300) { throw "Fabric $Method $Path failed: HTTP $([int]$response.StatusCode) $($response.Content)" }
  $text = [string]$response.Content
  if ($text) { return $text | ConvertFrom-Json }
}

$workspace = @((Invoke-Fabric 'Get' 'workspaces' $null).value | Where-Object displayName -eq $WorkspaceName) | Select-Object -First 1
if (-not $workspace) { throw "Workspace $WorkspaceName not found." }
$ws = $workspace.id
$assignments = @((Invoke-Fabric 'Get' "workspaces/$ws/roleAssignments" $null).value)

function Find-Assignment([string]$PrincipalId) {
  @($assignments | Where-Object { $_.principal.id -eq $PrincipalId }) | Select-Object -First 1
}

if ($Verify) {
  $failed = $false
  function Check([bool]$Ok, [string]$Message) { if ($Ok) { Write-Host "OK  $Message" } else { Write-Host "NG  $Message"; $script:failed = $true } }
  foreach ($k in $principals.Keys) {
    $a = Find-Assignment $principals[$k]
    Check ($a -and $a.role -eq $Role -and $a.principal.type -eq 'ServicePrincipal') "$k identity is $Role of $WorkspaceName$(if ($a) { " (now $($a.role))" } else { ' (no assignment)' })"
  }
  $receivers = foreach ($scope in @($namespaceId, "$namespaceId/eventhubs/$($outputs.rxEventHubName)")) {
    @(az role assignment list --scope $scope --include-inherited --subscription $SubscriptionId --only-show-errors `
      --query "[?roleDefinitionName=='Azure Event Hubs Data Receiver'].{p:principalId,s:scope}" -o json | ConvertFrom-Json)
    if ($LASTEXITCODE -ne 0) { throw 'Cannot list the Event Hubs role assignments.' }
  }
  $receivers = @($receivers | Where-Object { $_ })
  Check ($receivers.Count -eq 0) "no Azure Event Hubs Data Receiver on the Event Hubs namespace or hub ($($receivers.Count))"
  if ($failed) { throw 'Fabric permission verification failed. See NG results above.' }
  Write-Host 'OK  all checks passed'
  return
}

$actions = foreach ($k in $principals.Keys) {
  $a = Find-Assignment $principals[$k]
  if (-not $a) { [pscustomobject]@{ Name = $k; Id = $principals[$k]; Action = 'ADD' } }
  elseif ($a.role -ne $Role) { [pscustomobject]@{ Name = $k; Id = $principals[$k]; Action = "CHANGE from $($a.role)"; AssignmentId = $a.id } }
}
if ($Plan) {
  if (-not $actions) { Write-Host 'No changes.'; return }
  foreach ($x in $actions) { Write-Host "$($x.Action) $Role of workspace $WorkspaceName for the $($x.Name) managed identity" }
  return
}
foreach ($x in @($actions)) {
  if ($x.Action -eq 'ADD') {
    Write-Host "Adding $Role for the $($x.Name) identity ..."
    Invoke-Fabric 'Post' "workspaces/$ws/roleAssignments" @{ principal = @{ id = $x.Id; type = 'ServicePrincipal' }; role = $Role } | Out-Null
  } else {
    Write-Host "Changing the role of the $($x.Name) identity to $Role ..."
    Invoke-Fabric 'Patch' "workspaces/$ws/roleAssignments/$($x.AssignmentId)" @{ role = $Role } | Out-Null
  }
}
Write-Host 'Done. Next: -Verify.'
