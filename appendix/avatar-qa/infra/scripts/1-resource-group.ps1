<#
.SYNOPSIS
  Appendix avatar-qa, step 1: create the appendix resource group (AMA17_APPENDIX_RG, default AMA-17-Dev-appendix-rg; Central India) with the common and required tags.

.DESCRIPTION
  Bicep at resource-group scope cannot create its own group, so it is created here with the Azure CLI.
  Idempotent. Stops if the CLI context differs from the approved subscription, tenant and account.
  -Plan    Show what would be done. No changes.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)]
  [guid]$SubscriptionId,
  [Parameter(Mandatory)]
  [guid]$ExpectedTenantId,
  [Parameter(Mandatory)]
  [ValidateNotNullOrEmpty()]
  [string]$ExpectedAccount,
  [switch]$Plan
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$groupName = $env:AMA17_APPENDIX_RG ?? 'AMA-17-Dev-appendix-rg'
$location = 'centralindia'

$account = az account show --subscription $SubscriptionId --only-show-errors --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0) { throw 'az account show failed.' }
if ($account.id -ne $SubscriptionId.ToString() -or $account.tenantId -ne $ExpectedTenantId.ToString() -or
    $account.user.name -ne $ExpectedAccount) {
  throw 'Azure CLI context does not match the approved subscription, tenant and account. No changes made.'
}

$requiredTags = @{ SecurityControl = 'Ignore'; CostControl = 'Ignore' }
$commonTags = Get-Content -Raw -Path (Join-Path $PSScriptRoot '..\tags.json') | ConvertFrom-Json -AsHashtable
$tags = @{}
foreach ($k in $commonTags.Keys) { $tags[$k] = [string]$commonTags[$k] }
foreach ($k in $requiredTags.Keys) { $tags[$k] = $requiredTags[$k] }
$tagArgs = @($tags.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" })

$exists = az group exists --name $groupName --subscription $SubscriptionId --only-show-errors
if ($LASTEXITCODE -ne 0) { throw 'az group exists failed.' }
if ($exists -eq 'true') {
  $current = az group show --name $groupName --subscription $SubscriptionId --only-show-errors --output json | ConvertFrom-Json
  if ($current.location -ne $location) { throw "$groupName is in '$($current.location)', expected '$location'." }
  Write-Host "OK  $groupName already exists in $location"
  return
}

if ($Plan) { Write-Host "CREATE $groupName in $location tags: $($tagArgs -join ' ')"; return }

Write-Host "Creating $groupName in $location ..."
az group create --name $groupName --location $location --subscription $SubscriptionId `
  --tags @tagArgs --only-show-errors --output none
if ($LASTEXITCODE -ne 0) { throw "az group create failed for $groupName" }
Write-Host "Created $groupName"
