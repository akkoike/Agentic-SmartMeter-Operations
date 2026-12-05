<#
.SYNOPSIS
  Appendix avatar-qa, step 2 (run twice): deploy main.bicep to the appendix resource group (AMA17_APPENDIX_RG, default AMA-17-Dev-appendix-rg).

.DESCRIPTION
  First run: base resources (Voice Live, embeddings, AI Search, registry, identity, Container Apps environment).
  Second run, after 3-build-image.ps1 and 4-easyauth-app.ps1: the same plus the app with sign-in.
  The app is deployed only when both the image and the sign-in client ID are known, so it is never public without sign-in.
  -WhatIf  Build and show the what-if result only (run this first and get approval).
  Values (environment variable, else .azure/state.json):
    AMA17_AVATAR_USERS           operators/users (object IDs, comma-separated). Default: the signed-in user
    AMA17_AVATAR_IMAGE           app image (state: image, from 3-build-image.ps1)
    AMA17_AVATAR_AUTH_CLIENT_ID  sign-in app registration (state: authClientId, from 4-easyauth-app.ps1)
    AMA17_AVATAR_IPS             optional plain IPs for the Voice Live endpoint
    AMA17_AVATAR_APP_CIDRS       optional CIDR ranges allowed to reach the app
  After a deployment the outputs are saved to the state and app/.env gets the endpoints for local runs.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)]
  [guid]$SubscriptionId,
  [switch]$WhatIf
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot\common.ps1"

$state = Get-AvatarState
if (-not $env:AMA17_AVATAR_USERS) {
  $env:AMA17_AVATAR_USERS = if ($state.ContainsKey('users') -and $state['users']) { $state['users'] }
    else { Invoke-AzChecked @('ad', 'signed-in-user', 'show', '--query', 'id', '--output', 'tsv') }
}
if (-not $env:AMA17_AVATAR_IMAGE -and $state.ContainsKey('image')) { $env:AMA17_AVATAR_IMAGE = $state['image'] }
if (-not $env:AMA17_AVATAR_AUTH_CLIENT_ID -and $state.ContainsKey('authClientId')) { $env:AMA17_AVATAR_AUTH_CLIENT_ID = $state['authClientId'] }

Write-Host "Users (roles and sign-in): $env:AMA17_AVATAR_USERS"
Write-Host "App image: $(if ($env:AMA17_AVATAR_IMAGE) { $env:AMA17_AVATAR_IMAGE } else { '(none: app skipped)' })"
Write-Host "Sign-in client ID: $(if ($env:AMA17_AVATAR_AUTH_CLIENT_ID) { $env:AMA17_AVATAR_AUTH_CLIENT_ID } else { '(none: app skipped)' })"
Write-Host "App inbound CIDRs: $(if ($env:AMA17_AVATAR_APP_CIDRS) { $env:AMA17_AVATAR_APP_CIDRS } else { '(all, sign-in required)' })"

az bicep build --file "$PSScriptRoot\..\main.bicep" --stdout --only-show-errors | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Bicep build failed.' }

if ($WhatIf) {
  az deployment group what-if --resource-group $GroupName --subscription $SubscriptionId `
    --template-file "$PSScriptRoot\..\main.bicep" --parameters "$PSScriptRoot\..\main.bicepparam" --only-show-errors
  if ($LASTEXITCODE -ne 0) { throw 'what-if failed.' }
  return
}

$deploymentName = "ama17-avatar-$(Get-Date -Format 'yyyyMMdd-HHmm')"
$result = az deployment group create --name $deploymentName --resource-group $GroupName --subscription $SubscriptionId `
  --template-file "$PSScriptRoot\..\main.bicep" --parameters "$PSScriptRoot\..\main.bicepparam" `
  --only-show-errors --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0) { throw "Deployment $deploymentName failed." }

$outputs = @{}
foreach ($p in $result.properties.outputs.PSObject.Properties) { $outputs[$p.Name] = $p.Value.value }
$outputs['users'] = $env:AMA17_AVATAR_USERS
$outputs['lastDeployment'] = $deploymentName
Save-AvatarState $outputs

@(
  "AZURE_VOICELIVE_ENDPOINT=$($outputs.foundryEndpoint)"
  "AZURE_SEARCH_ENDPOINT=$($outputs.searchEndpoint)"
  "AZURE_SEARCH_INDEX=$($outputs.searchIndex)"
) | Set-Content -Path (Join-Path $AvatarDir 'app\.env') -Encoding utf8

Write-Host "Deployed $deploymentName."
if ($outputs.appDeployed) { Write-Host "App: https://$($outputs.appFqdn)" }
else { Write-Host "App not deployed yet. Next: 3-build-image.ps1, 4-easyauth-app.ps1, 5-index-docs.ps1, then run this script again." }
