<#
.SYNOPSIS
  Stage 3c (T-80): the Microsoft Entra app registration that the mock HES/MDMS screen (ca-ama17-mockhes) signs users in
  with.

.DESCRIPTION
  Idempotent. The registration has only what browser sign-in needs:
    - sign-in audience: this tenant only (AzureADMyOrg),
    - one web redirect URI: https://<mock screen FQDN>/.auth/login/aad/callback, ID token issuance,
    - delegated Microsoft Graph User.Read (sign-in),
    - a service principal,
    - NO password or certificate: Container Apps authentication uses the ID-token flow when no client secret is set,
    - NO exposed API (no identifier URI, scope or pre-authorized client). Scripts do not call the screen; an exposure
      found on the registration is removed (the scope is disabled first, as Microsoft Graph requires).
  Who may sign in is limited in Bicep (allowedPrincipals). The client ID and the object IDs (-AllowedPrincipalIds;
  default: the IDs already saved, else the users allowed on the review screen (.azure/<env>/easyauth.json), else the
  signed-in user) are written to .azure/<env>/mock-easyauth.json (Git-ignored). infra/scripts/3a-deploy.ps1 reads them
  when AMA17_MOCK_AUTH_CLIENT_ID and AMA17_MOCK_PRINCIPALS are not set.
  -Plan    Show what Apply would create, change or remove. No changes.
  -Verify  Read-only: the registration as above. Exit code 1 on failure.
  Entra objects are not Azure resources and carry no tags.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Plan')][switch]$Plan,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')][string[]]$AllowedPrincipalIds,
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
& (Join-Path $PSScriptRoot '..\predeploy\3a-resource-groups.ps1') @context -Verify

$repo = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
$outputsPath = Join-Path $repo ".azure\$Env\outputs.json"
$statePath = Join-Path $repo ".azure\$Env\mock-easyauth.json"
$reviewStatePath = Join-Path $repo ".azure\$Env\easyauth.json"
if (-not (Test-Path -LiteralPath $outputsPath)) { throw 'Deployment outputs are missing (.azure/<env>/outputs.json).' }
$outputs = Get-Content -Raw -LiteralPath $outputsPath | ConvertFrom-Json
$fqdn = if ($outputs.PSObject.Properties['mockScreenFqdn']) { [string]$outputs.mockScreenFqdn } else { '' }
if (-not $fqdn) {
  # Before the first screen deployment (3a-deploy.ps1 needs this script's client ID to deploy the screen), the FQDN is
  # the app name on the default domain of the Container Apps environment.
  $environmentId = if ($outputs.PSObject.Properties['mockEnvironmentId']) { [string]$outputs.mockEnvironmentId } else { '' }
  if (-not $environmentId) { throw 'mockEnvironmentId is missing in the outputs: deploy the foundation (infra/scripts/3a-deploy.ps1) first.' }
  $domain = az containerapp env show --ids $environmentId --query properties.defaultDomain --output tsv --subscription $SubscriptionId --only-show-errors
  if ($LASTEXITCODE -ne 0 -or -not $domain) { throw 'Cannot read the default domain of the mock Container Apps environment.' }
  $fqdn = "ca-ama17-mockhes-$Env-inc-001.$($domain.Trim())"
}
$displayName = "ama17-mockhes-$Env"
$redirect = "https://$fqdn/.auth/login/aad/callback"
$graph = '00000003-0000-0000-c000-000000000000'    # Microsoft Graph
$userRead = 'e1fe6dd8-ba31-4d61-89e7-88639da4683d'  # User.Read (delegated)

function Invoke-Az([string[]]$Arguments) {
  $result = az @Arguments --only-show-errors
  if ($LASTEXITCODE -ne 0) { throw "Azure CLI failed: az $($Arguments[0..2] -join ' ') ..." }
  return $result
}

function Set-GraphApp([string]$ObjectId, [object]$Body) {
  $file = New-TemporaryFile
  try {
    Set-Content -LiteralPath $file -Encoding utf8 -Value (ConvertTo-Json -Compress -Depth 10 $Body)
    Invoke-Az @('rest', '--method', 'patch', '--url', "https://graph.microsoft.com/v1.0/applications/$ObjectId",
      '--headers', 'Content-Type=application/json', '--body', "@$file") | Out-Null
  } finally { Remove-Item -LiteralPath $file -Force }
}

function Get-App {
  @(Invoke-Az @('ad', 'app', 'list', '--display-name', $displayName, '--output', 'json') | ConvertFrom-Json) | Select-Object -First 1
}

function Test-Web($App) {
  (@($App.web.redirectUris) -join ',') -eq $redirect -and [bool]$App.web.implicitGrantSettings.enableIdTokenIssuance -and
    $App.signInAudience -eq 'AzureADMyOrg'
}

function Test-NoApi($App) {
  @($App.identifierUris).Count -eq 0 -and @($App.api.oauth2PermissionScopes).Count -eq 0 -and @($App.api.preAuthorizedApplications).Count -eq 0
}

$app = Get-App
$sp = if ($app) { @(Invoke-Az @('ad', 'sp', 'list', '--filter', "appId eq '$($app.appId)'", '--output', 'json') | ConvertFrom-Json) | Select-Object -First 1 } else { $null }

if ($Verify) {
  $failed = $false
  function Check([bool]$Ok, [string]$Message) { if ($Ok) { Write-Host "OK  $Message" } else { Write-Host "NG  $Message"; $script:failed = $true } }
  Check ([bool]$app) "app registration $displayName exists"
  if ($app) {
    Check (Test-Web $app) "single tenant, one redirect URI ($(@($app.web.redirectUris) -join ', ')), ID token issuance"
    Check (Test-NoApi $app) "no exposed API (identifier URIs $(@($app.identifierUris).Count), scopes $(@($app.api.oauth2PermissionScopes).Count), pre-authorized clients $(@($app.api.preAuthorizedApplications).Count))"
    Check (@($app.passwordCredentials).Count -eq 0 -and @($app.keyCredentials).Count -eq 0) "no password or certificate credential ($(@($app.passwordCredentials).Count)/$(@($app.keyCredentials).Count))"
    Check ([bool]$sp) 'service principal exists'
    $saved = if (Test-Path -LiteralPath $statePath) { Get-Content -Raw -LiteralPath $statePath | ConvertFrom-Json } else { $null }
    Check ($saved -and $saved.clientId -eq $app.appId -and @($saved.allowedPrincipalIds).Count -gt 0) "$statePath holds the client ID and at least one allowed principal"
  }
  if ($failed) { throw 'Mock screen app registration verification failed. See NG results above.' }
  Write-Host 'OK  all checks passed'
  return
}

$actions = @()
if (-not $app) { $actions += "CREATE app registration $displayName (single tenant, redirect $redirect, ID tokens, Graph User.Read)" }
elseif (-not (Test-Web $app)) { $actions += "UPDATE app registration $displayName (single tenant, redirect $redirect, ID tokens)" }
if ($app -and -not (Test-NoApi $app)) { $actions += 'REMOVE exposed API (pre-authorized clients, then the scopes after disabling them, and the identifier URIs)' }
if (-not $sp) { $actions += "CREATE service principal for $displayName" }
if ($app -and (@($app.passwordCredentials).Count -gt 0 -or @($app.keyCredentials).Count -gt 0)) {
  $actions += 'NOTE   the registration has a password or certificate; remove it by hand (this script never creates one)'
}
$actions += "SAVE   client ID and allowed principals to $statePath"
if ($Plan) {
  $actions | ForEach-Object { Write-Host $_ }
  return
}

if (-not $app) {
  Write-Host "Creating app registration $displayName ..."
  $app = Invoke-Az @('ad', 'app', 'create', '--display-name', $displayName, '--sign-in-audience', 'AzureADMyOrg',
    '--web-redirect-uris', $redirect, '--enable-id-token-issuance', 'true', '--output', 'json') | ConvertFrom-Json
  Set-GraphApp $app.id @{ requiredResourceAccess = @(@{ resourceAppId = $graph; resourceAccess = @(@{ id = $userRead; type = 'Scope' }) }) }
} elseif (-not (Test-Web $app)) {
  Write-Host "Updating app registration $displayName ..."
  Invoke-Az @('ad', 'app', 'update', '--id', $app.appId, '--sign-in-audience', 'AzureADMyOrg', '--web-redirect-uris', $redirect,
    '--enable-id-token-issuance', 'true') | Out-Null
}
if (-not (Test-NoApi $app)) {
  Write-Host 'Removing the exposed API ...'
  # Microsoft Graph removes a scope only once it is disabled and no pre-authorized client refers to it.
  $disabled = @($app.api.oauth2PermissionScopes | ForEach-Object { $s = $_ | ConvertTo-Json -Depth 5 | ConvertFrom-Json -AsHashtable; $s.isEnabled = $false; $s })
  Set-GraphApp $app.id @{ api = @{ preAuthorizedApplications = @(); oauth2PermissionScopes = $disabled } }
  Set-GraphApp $app.id @{ identifierUris = @(); api = @{ oauth2PermissionScopes = @() } }
}
if (-not $sp) {
  Write-Host 'Creating service principal ...'
  Invoke-Az @('ad', 'sp', 'create', '--id', $app.appId, '--output', 'none') | Out-Null
}
$app = Get-App
if (@($app.passwordCredentials).Count -gt 0 -or @($app.keyCredentials).Count -gt 0) {
  Write-Warning "$displayName has a password or certificate. It is not needed; remove it by hand."
}

New-Item -ItemType Directory -Force -Path (Split-Path $statePath) | Out-Null
$saved = if (Test-Path -LiteralPath $statePath) { Get-Content -Raw -LiteralPath $statePath | ConvertFrom-Json } else { $null }
$review = if (Test-Path -LiteralPath $reviewStatePath) { Get-Content -Raw -LiteralPath $reviewStatePath | ConvertFrom-Json } else { $null }
$principals = if ($AllowedPrincipalIds) { @($AllowedPrincipalIds) }
  elseif ($saved -and $saved.PSObject.Properties['allowedPrincipalIds'] -and @($saved.allowedPrincipalIds).Count) { @($saved.allowedPrincipalIds) }
  elseif ($review -and $review.PSObject.Properties['allowedPrincipalIds'] -and @($review.allowedPrincipalIds).Count) { @($review.allowedPrincipalIds) }
  else { @(Invoke-Az @('ad', 'signed-in-user', 'show', '--query', 'id', '--output', 'tsv')) }
[ordered]@{ appDisplayName = $displayName; clientId = $app.appId; redirectUri = $redirect; allowedPrincipalIds = @($principals) } |
  ConvertTo-Json | Set-Content -LiteralPath $statePath
Write-Host "Done. Client ID and $(@($principals).Count) allowed principal(s) saved to $statePath (read by 3a-deploy.ps1)."
