<#
.SYNOPSIS
  Appendix avatar-qa, step 3: build the app image in the container registry (az acr build; no local Docker needed).

.DESCRIPTION
  The tag is the build time (yyyyMMdd-HHmm). The image reference is saved to .azure/state.json and used by the
  next 2-deploy.ps1. Run 2-deploy.ps1 once before this script (it creates the registry).
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)]
  [guid]$SubscriptionId
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot\common.ps1"

$registry = Get-RequiredState 'registryName' 'Run 2-deploy.ps1 first.'
$server = Get-RequiredState 'registryServer' 'Run 2-deploy.ps1 first.'
$tag = Get-Date -Format 'yyyyMMdd-HHmm'
$image = "$server/avatar-qa:$tag"

Write-Host "Building $image ..."
az acr build --registry $registry --subscription $SubscriptionId --image "avatar-qa:$tag" `
  --file (Join-Path $AvatarDir 'app\Dockerfile') (Join-Path $AvatarDir 'app') --only-show-errors
if ($LASTEXITCODE -ne 0) { throw 'az acr build failed.' }

Save-AvatarState @{ image = $image }
Write-Host "Built $image (saved to state). Next: 2-deploy.ps1 to roll it out."
