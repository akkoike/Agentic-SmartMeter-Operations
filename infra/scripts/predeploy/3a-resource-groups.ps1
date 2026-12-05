<#
.SYNOPSIS
  Stage 3a-1: create the two resource groups with the common and required tags (Bicep cannot create them).

.DESCRIPTION
  Requires the approved subscription, tenant and account as runtime arguments; stops if the CLI context differs.
  Idempotent. Existing groups retain additional tags while common and required tags are brought into line.
  -Plan    Show what would be done. No changes.
  -Verify  Read-only check of location and tags. Exit code 1 if anything differs.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)]
  [guid]$SubscriptionId,
  [Parameter(Mandatory)]
  [guid]$ExpectedTenantId,
  [Parameter(Mandatory)]
  [ValidateNotNullOrEmpty()]
  [string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Plan')]
  [switch]$Plan,
  [Parameter(ParameterSetName = 'Verify')]
  [switch]$Verify
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Invoke-AzureCli([string[]]$Arguments) {
  $result = az @Arguments --subscription $SubscriptionId --only-show-errors
  if ($LASTEXITCODE -ne 0) {
    throw "Azure CLI failed (exit $LASTEXITCODE): az $($Arguments -join ' ')"
  }
  if (-not $result) { throw "Azure CLI returned no result: az $($Arguments -join ' ')" }
  return $result | ConvertFrom-Json -AsHashtable
}

$account = Invoke-AzureCli @('account', 'show', '--output', 'json')
if ($account.id -ne $SubscriptionId.ToString() -or
    $account.tenantId -ne $ExpectedTenantId.ToString() -or
    $account.user.type -ne 'user' -or $account.user.name -ne $ExpectedAccount) {
  throw 'Azure CLI context does not match the approved subscription, tenant and user account. No changes made.'
}
Write-Host "CONTEXT subscription=$SubscriptionId tenant=$ExpectedTenantId account=$($account.user.name)"

# Group names come from AMA17_RG / AMA17_MOCK_RG (environment.example.ps1); the regions are fixed by the design.
$groups = @(
  @{ Name = $env:AMA17_RG ?? 'AMA-17-Dev-rg';          Location = 'southindia';   Role = 'receiving side (Azure)' },
  @{ Name = $env:AMA17_MOCK_RG ?? 'AMA-17-Dev-Moc-rg'; Location = 'centralindia'; Role = 'mock side (utility premises)' }
)

$requiredTags = @{ SecurityControl = 'Ignore'; CostControl = 'Ignore' }
$commonTagsPath = Join-Path $PSScriptRoot '..\..\tags.json'
$commonTags = Get-Content -Raw -Path $commonTagsPath | ConvertFrom-Json -AsHashtable
$tags = @{}
foreach ($k in $commonTags.Keys) { $tags[$k] = [string]$commonTags[$k] }
foreach ($k in $requiredTags.Keys) { $tags[$k] = $requiredTags[$k] }
$tagArgs = @($tags.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" })

function Get-Group([string]$name) {
  $exists = Invoke-AzureCli @('group', 'exists', '--name', $name, '--output', 'json')
  if ($exists -isnot [bool]) { throw "Unexpected existence response for $name" }
  if (-not $exists) { return $null }
  return Invoke-AzureCli @('group', 'show', '--name', $name, '--output', 'json')
}

function Get-TagDiff($actual) {
  $diff = @()
  foreach ($k in ($tags.Keys | Sort-Object)) {
    $have = if ($actual -and $actual.ContainsKey($k)) { $actual[$k] } else { $null }
    if ($have -ne $tags[$k]) { $diff += "$k (expected '$($tags[$k])', actual '$have')" }
  }
  return $diff
}

$currentGroups = @{}
foreach ($g in $groups) {
  $currentGroups[$g.Name] = Get-Group $g.Name
  $current = $currentGroups[$g.Name]
  if ($current -and $current.location -ne $g.Location) {
    throw "Resource group $($g.Name) is in '$($current.location)', expected '$($g.Location)'. No changes made."
  }
}

$failed = $false
foreach ($g in $groups) {
  $current = $currentGroups[$g.Name]
  if (-not $current) {
    if ($Verify) { Write-Host "NG  $($g.Name): not found"; $failed = $true; continue }
    if ($Plan) { Write-Host "CREATE $($g.Name) in $($g.Location) [$($g.Role)] tags: $($tagArgs -join ' ')"; continue }
    Write-Host "Creating $($g.Name) in $($g.Location) ..."
    az group create --name $g.Name --location $g.Location --subscription $SubscriptionId `
      --tags @tagArgs --only-show-errors --output none
    if ($LASTEXITCODE -ne 0) { throw "az group create failed for $($g.Name)" }
    continue
  }

  $actualTags = if ($current.ContainsKey('tags')) { $current.tags } else { $null }
  $diff = Get-TagDiff $actualTags
  if (-not $diff) { Write-Host "OK  $($g.Name): $($g.Location), tags match"; continue }
  if ($Verify) { Write-Host "NG  $($g.Name): tag differences: $($diff -join '; ')"; $failed = $true; continue }
  if ($Plan) { Write-Host "UPDATE-TAGS $($g.Name): $($diff -join '; ')"; continue }
  Write-Host "Updating tags on $($g.Name) ..."
  $mergedTags = @{}
  if ($actualTags) { foreach ($k in $actualTags.Keys) { $mergedTags[$k] = $actualTags[$k] } }
  foreach ($k in $tags.Keys) { $mergedTags[$k] = $tags[$k] }
  $mergedTagArgs = @($mergedTags.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" })
  az group update --name $g.Name --subscription $SubscriptionId `
    --tags @mergedTagArgs --only-show-errors --output none
  if ($LASTEXITCODE -ne 0) { throw "az group update failed for $($g.Name)" }
}

if ($failed) { throw 'Resource group verification failed. See NG results above.' }
