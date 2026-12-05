<#
.SYNOPSIS
  Appendix avatar-qa, step 4: the Microsoft Entra app registration that the app's built-in authentication signs users in with.

.DESCRIPTION
  Idempotent. The registration has:
    - sign-in audience: this tenant only (AzureADMyOrg),
    - one web redirect URI: https://<app FQDN>/.auth/login/aad/callback, ID token issuance,
    - delegated Microsoft Graph User.Read (sign-in),
    - a service principal,
    - NO password or certificate: Container Apps authentication uses the ID-token flow when no client secret is set.
  Who may sign in is limited in Bicep (allowedPrincipals = AMA17_AVATAR_USERS).
  The client ID is saved to .azure/state.json and used by the next 2-deploy.ps1.
  -Plan  Show what would be created or changed. No changes.
  Entra objects are not Azure resources and carry no tags.
#>
[CmdletBinding()]
param(
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev',
  [switch]$Plan
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot\common.ps1"

$fqdn = Get-RequiredState 'appFqdn' 'Run 2-deploy.ps1 first.'
$displayName = "ama17-avatar-qa-$Env"
$redirect = "https://$fqdn/.auth/login/aad/callback"
$graph = '00000003-0000-0000-c000-000000000000'   # Microsoft Graph
$userRead = 'e1fe6dd8-ba31-4d61-89e7-88639da4683d' # User.Read (delegated)

$app = @(Invoke-AzChecked @('ad', 'app', 'list', '--display-name', $displayName, '--output', 'json') | ConvertFrom-Json) | Select-Object -First 1
$needsUpdate = $app -and ((@($app.web.redirectUris) -join ',') -ne $redirect -or
  -not $app.web.implicitGrantSettings.enableIdTokenIssuance -or $app.signInAudience -ne 'AzureADMyOrg')
$sp = if ($app) { @(Invoke-AzChecked @('ad', 'sp', 'list', '--filter', "appId eq '$($app.appId)'", '--output', 'json') | ConvertFrom-Json) | Select-Object -First 1 } else { $null }

if ($Plan) {
  if (-not $app) { Write-Host "CREATE app registration $displayName (single tenant, redirect $redirect, ID tokens, Graph User.Read)" }
  elseif ($needsUpdate) { Write-Host "UPDATE app registration $displayName (redirect $redirect, ID tokens, single tenant)" }
  if (-not $sp) { Write-Host "CREATE service principal for $displayName" }
  if ($app -and -not $needsUpdate -and $sp) { Write-Host 'No changes.' }
  return
}

if (-not $app) {
  Write-Host "Creating app registration $displayName ..."
  $app = Invoke-AzChecked @('ad', 'app', 'create', '--display-name', $displayName, '--sign-in-audience', 'AzureADMyOrg',
    '--web-redirect-uris', $redirect, '--enable-id-token-issuance', 'true', '--output', 'json') | ConvertFrom-Json
  $access = ConvertTo-Json -Compress -Depth 5 @(@{ resourceAppId = $graph; resourceAccess = @(@{ id = $userRead; type = 'Scope' }) })
  $file = New-TemporaryFile
  try {
    Set-Content -LiteralPath $file -Value $access -Encoding utf8
    Invoke-AzChecked @('ad', 'app', 'update', '--id', $app.appId, '--required-resource-accesses', "@$file") | Out-Null
  } finally { Remove-Item -LiteralPath $file -Force }
} elseif ($needsUpdate) {
  Write-Host "Updating app registration $displayName ..."
  Invoke-AzChecked @('ad', 'app', 'update', '--id', $app.appId, '--sign-in-audience', 'AzureADMyOrg',
    '--web-redirect-uris', $redirect, '--enable-id-token-issuance', 'true') | Out-Null
}
if (-not $sp) {
  Write-Host 'Creating service principal ...'
  Invoke-AzChecked @('ad', 'sp', 'create', '--id', $app.appId, '--output', 'none') | Out-Null
}
if (@($app.passwordCredentials).Count -gt 0 -or @($app.keyCredentials).Count -gt 0) {
  Write-Warning "$displayName has a password or certificate. It is not needed; remove it by hand."
}

Save-AvatarState @{ authClientId = $app.appId; authAppName = $displayName }
Write-Host "App registration $displayName ready (client ID saved to state). Redirect: $redirect"
