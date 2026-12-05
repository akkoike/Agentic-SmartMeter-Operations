<#
.SYNOPSIS
  Stage 3e (T-09, design doc D-Q02): Fabric workspace on the F8 capacity, workspace identity, and a managed private
  endpoint from the workspace to the closed Event Hubs namespace.

.DESCRIPTION
  (none)   Apply, idempotent: create workspace ws-ama17-dev-inc on the capacity (or reassign it), provision the workspace
           identity, create managed private endpoint mpe-evhns-ama17 (target subresource "namespace") and approve the
           pending private endpoint connection on the Event Hubs namespace.
  -Plan    Show what Apply would change. No changes.
  -Verify  Read-only: workspace on the capacity, workspace identity present, managed private endpoint succeeded and
           approved, and the workspace inbound protection (communication policy) as reported by Fabric.

  Workspace-level inbound protection needs the tenant setting "Configure workspace-level inbound network rules",
  which only a Fabric administrator can enable; this script only reads the policy. Fabric items are not Azure
  resources and carry no tags. Names come from .azure/<env>/outputs.json.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Plan')][switch]$Plan,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [string]$WorkspaceName = 'ws-ama17-dev-inc',
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
& (Join-Path $PSScriptRoot '..\predeploy\3a-resource-groups.ps1') @context -Verify

$outputs = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot "..\..\..\.azure\$Env\outputs.json") | ConvertFrom-Json
$rxGroup = $env:AMA17_RG ?? 'AMA-17-Dev-rg'
$namespaceId = "/subscriptions/$SubscriptionId/resourceGroups/$rxGroup/providers/Microsoft.EventHub/namespaces/$($outputs.rxEventHubsNamespace)"
$mpeName = 'mpe-evhns-ama17'
$fabric = 'https://api.fabric.microsoft.com/v1'
$token = az account get-access-token --resource https://api.fabric.microsoft.com --query accessToken -o tsv --only-show-errors
if ($LASTEXITCODE -ne 0 -or -not $token) { throw 'Cannot get a Fabric token.' }

function Invoke-Fabric([string]$Method, [string]$Path, [object]$Body, [switch]$AllowNotFound) {
  $request = @{ Uri = "$fabric/$Path"; Method = $Method; Headers = @{ Authorization = "Bearer $token" }; SkipHttpErrorCheck = $true; TimeoutSec = 120 }
  if ($null -ne $Body) { $request.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 10)); $request.ContentType = 'application/json' }
  $response = Invoke-WebRequest @request
  $status = [int]$response.StatusCode
  if ($status -eq 404 -and $AllowNotFound) { return $null }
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
  if ($status -ge 300) { throw "Fabric $Method $Path failed: HTTP $status $($response.Content)" }
  $text = [string]$response.Content
  if ($text) { return $text | ConvertFrom-Json }
}

function Get-State {
  $capacity = @((Invoke-Fabric 'Get' 'capacities' $null).value | Where-Object displayName -eq $outputs.rxFabricCapacityName)
  if ($capacity.Count -ne 1) { throw "Fabric capacity $($outputs.rxFabricCapacityName) is not visible to the operator." }
  $workspace = @((Invoke-Fabric 'Get' 'workspaces' $null).value | Where-Object displayName -eq $WorkspaceName) | Select-Object -First 1
  $state = [ordered]@{ Capacity = $capacity[0]; Workspace = $null; Identity = $null; Mpe = $null; Policy = $null; PolicyError = '' }
  if ($workspace) {
    $state.Workspace = Invoke-Fabric 'Get' "workspaces/$($workspace.id)" $null
    if ($state.Workspace.PSObject.Properties['workspaceIdentity']) { $state.Identity = $state.Workspace.workspaceIdentity }
    $state.Mpe = @((Invoke-Fabric 'Get' "workspaces/$($workspace.id)/managedPrivateEndpoints" $null).value | Where-Object name -eq $mpeName) | Select-Object -First 1
    try { $state.Policy = Invoke-Fabric 'Get' "workspaces/$($workspace.id)/networking/communicationPolicy" $null } catch { $state.PolicyError = $_.Exception.Message }
  }
  return $state
}

$state = Get-State
$capacityId = $state.Capacity.id

if ($Plan) {
  Write-Host "Capacity $($state.Capacity.displayName) ($($state.Capacity.sku), $($state.Capacity.region), $($state.Capacity.state))"
  if (-not $state.Workspace) { Write-Host "CREATE workspace $WorkspaceName on the capacity" }
  elseif ($state.Workspace.capacityId -ne $capacityId) { Write-Host "ASSIGN workspace $WorkspaceName to the capacity" }
  else { Write-Host "OK  workspace $WorkspaceName on the capacity" }
  if (-not $state.Identity) { Write-Host 'PROVISION workspace identity' } else { Write-Host "OK  workspace identity $($state.Identity.applicationId)" }
  if (-not $state.Mpe) { Write-Host "CREATE managed private endpoint $mpeName to $($outputs.rxEventHubsNamespace) (namespace) and APPROVE it on the Event Hubs side" }
  else { Write-Host "OK  managed private endpoint $mpeName ($($state.Mpe.provisioningState), $($state.Mpe.connectionState.status))" }
  Write-Host 'READ   workspace communication policy (inbound protection)'
  return
}

if ($Verify) {
  $failed = $false
  function Check([bool]$Ok, [string]$Message) { if ($Ok) { Write-Host "OK  $Message" } else { Write-Host "NG  $Message"; $script:failed = $true } }
  Check ([bool]$state.Workspace) "workspace $WorkspaceName exists"
  Check ($state.Workspace -and $state.Workspace.capacityId -eq $capacityId) "workspace is on capacity $($state.Capacity.displayName)"
  Check ([bool]$state.Identity) "workspace identity provisioned$(if ($state.Identity) { " ($($state.Identity.applicationId))" })"
  Check ($state.Mpe -and $state.Mpe.provisioningState -eq 'Succeeded') "managed private endpoint $mpeName succeeded$(if ($state.Mpe) { " ($($state.Mpe.provisioningState))" })"
  Check ($state.Mpe -and $state.Mpe.connectionState.status -eq 'Approved') "managed private endpoint approved$(if ($state.Mpe) { " ($($state.Mpe.connectionState.status))" })"
  $policy = if ($state.Policy) { $state.Policy | ConvertTo-Json -Depth 6 -Compress } else { "unavailable: $($state.PolicyError)" }
  Write-Host "INFO workspace communication policy: $policy"
  if ($failed) { throw 'Fabric workspace verification failed. See NG results above.' }
  Write-Host 'OK  all checks passed'
  return
}

# ---------- Apply ----------
if (-not $state.Workspace) {
  Write-Host "Creating workspace $WorkspaceName ..."
  Invoke-Fabric 'Post' 'workspaces' @{ displayName = $WorkspaceName; capacityId = $capacityId; description = 'AMA-17 demo (synthetic data only)' } | Out-Null
  $state = Get-State
} elseif ($state.Workspace.capacityId -ne $capacityId) {
  Write-Host "Assigning $WorkspaceName to the capacity ..."
  Invoke-Fabric 'Post' "workspaces/$($state.Workspace.id)/assignToCapacity" @{ capacityId = $capacityId } | Out-Null
}
$workspaceId = $state.Workspace.id
if (-not $state.Identity) {
  Write-Host 'Provisioning the workspace identity ...'
  Invoke-Fabric 'Post' "workspaces/$workspaceId/provisionIdentity" $null | Out-Null
}
if (-not $state.Mpe) {
  Write-Host "Creating managed private endpoint $mpeName ..."
  Invoke-Fabric 'Post' "workspaces/$workspaceId/managedPrivateEndpoints" @{
    name = $mpeName; targetPrivateLinkResourceId = $namespaceId; targetSubresourceType = 'namespace'
    requestMessage = 'AMA-17 Eventstream to Event Hubs (T-09)'
  } | Out-Null
}
$pending = @()
for ($i = 0; $i -lt 40; $i++) {
  $pending = @(az network private-endpoint-connection list --id $namespaceId --subscription $SubscriptionId --only-show-errors -o json |
    ConvertFrom-Json | Where-Object { $_.properties.privateLinkServiceConnectionState.status -eq 'Pending' })
  if ($pending.Count) { break }
  $mpe = @((Invoke-Fabric 'Get' "workspaces/$workspaceId/managedPrivateEndpoints" $null).value | Where-Object name -eq $mpeName) | Select-Object -First 1
  if ($mpe -and $mpe.connectionState.status -eq 'Approved') { break }
  Start-Sleep -Seconds 15
}
foreach ($connection in $pending) {
  Write-Host "Approving private endpoint connection $($connection.name) on $($outputs.rxEventHubsNamespace) ..."
  az network private-endpoint-connection approve --id $connection.id --description 'Approved for AMA-17 Fabric workspace (T-09)' `
    --subscription $SubscriptionId --only-show-errors --output none
  if ($LASTEXITCODE -ne 0) { throw 'Approving the private endpoint connection failed.' }
}
Write-Host 'Done. Run with -Verify.'
