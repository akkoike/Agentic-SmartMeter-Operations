<#
.SYNOPSIS
  Stage 3c (T-50): the Microsoft Entra app registration that the review screen's Easy Auth signs users in with
  (04 D-46, T-49).

.DESCRIPTION
  Idempotent. The registration has:
    - sign-in audience: this tenant only (AzureADMyOrg),
    - one web redirect URI: https://<review app host>/.auth/login/aad/callback, ID token issuance,
    - delegated Microsoft Graph User.Read (sign-in),
    - a service principal,
    - NO password or certificate: the client assertion is the token of the user-assigned managed identity of the review
      app (federated identity credential, issuer this tenant, subject the identity's object ID, audience
      api://AzureADTokenExchange). The credential is added once the identity exists (after the T-51 deployment): run
      this script again after deploying.
  The client ID and the object IDs allowed to sign in (-AllowedPrincipalIds; default: the IDs already saved, else the
  signed-in user) are written to .azure/<env>/easyauth.json (Git-ignored). infra/scripts/3a-deploy.ps1 reads them when
  AMA17_REVIEW_AUTH_CLIENT_ID and AMA17_REVIEW_PRINCIPALS are not set.
  App roles (T-91, 04 D-86 (b)(h)): the seven roles of src/shared/roles.json (ControlRoom.Approver, HeadEnd.Operator,
  Field.Dispatcher, EnergyAudit.Approver, Vigilance.Approver, Collections.Approver, ConsumerProtection.Admin; allowed
  member type User, enabled) are added to the registration, keeping the IDs of roles that already exist and any other
  role untouched (updating appRoles replaces the whole collection, so the existing ones are always sent back). The
  signed-in user (the demo operator) is assigned all seven on the service principal (Microsoft Graph appRoleAssignedTo).
  The review screen reads them from the roles claim; the demo role switch (AMA17_ROLE_SWITCH) picks one at a time.
  Ownership first: the operator has no directory role that can manage applications (Global Reader), so changes rely on
  owning the registration and its service principal. When they exist and the signed-in user does not own both, the
  script stops before changing anything (-Plan prints STOP); ask a tenant administrator to add the roles and the
  assignments instead (04 open item "D-86 stage 3").
  -Plan    Show what Apply would create or change. No changes.
  -Verify  Read-only: registration and service principal exist, single tenant, exactly one redirect URI, no password
           or key credential, the federated credential trusts the review identity, the signed-in user owns both, the
           seven app roles exist exactly (User, enabled; no other role) and the signed-in user holds all seven.
           Exit code 1 on failure.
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
$statePath = Join-Path $repo ".azure\$Env\easyauth.json"
if (-not (Test-Path -LiteralPath $outputsPath)) { throw 'Deployment outputs are missing (.azure/<env>/outputs.json).' }
$outputs = Get-Content -Raw -LiteralPath $outputsPath | ConvertFrom-Json
$displayName = "ama17-review-$Env"
$redirect = "https://$($outputs.rxReviewAppHostName)/.auth/login/aad/callback"
$identity = if ($outputs.PSObject.Properties['rxReviewAuthIdentityPrincipalId']) { [string]$outputs.rxReviewAuthIdentityPrincipalId } else { '' }
$issuer = "https://login.microsoftonline.com/$ExpectedTenantId/v2.0"
$ficName = 'ama17-review-managed-identity'
$graph = '00000003-0000-0000-c000-000000000000'   # Microsoft Graph
$userRead = 'e1fe6dd8-ba31-4d61-89e7-88639da4683d' # User.Read (delegated)
# The seven app roles (04 D-86 (b)) come from the permission table that the review screen and the proposal API read.
$roleTable = (Get-Content -Raw -LiteralPath (Join-Path $repo 'src\shared\roles.json') | ConvertFrom-Json).roles
$wantedRoles = @(foreach ($p in $roleTable.PSObject.Properties) {
    [pscustomobject]@{
      value = [string]$p.Name; displayName = "$($p.Value.letter) $($p.Value.label)"
      description = "AMA-17 review screen role $($p.Value.letter): $($p.Value.label) (04 D-86)"
    }
  })
if ($wantedRoles.Count -ne 7 -or @($wantedRoles | Where-Object { $_.value -notmatch '^[A-Za-z]+\.[A-Za-z]+$' }).Count) {
  throw 'src/shared/roles.json must define the seven app role values of 04 D-86 (b).'
}
$wantedValues = @($wantedRoles | ForEach-Object value)

function Invoke-Az([string[]]$Arguments) {
  $result = az @Arguments --only-show-errors
  if ($LASTEXITCODE -ne 0) { throw "Azure CLI failed: az $($Arguments -join ' ')" }
  return $result
}

function Get-App {
  @(Invoke-Az @('ad', 'app', 'list', '--display-name', $displayName, '--output', 'json') | ConvertFrom-Json) | Select-Object -First 1
}

function Get-Fic([string]$AppId) {
  @(Invoke-Az @('ad', 'app', 'federated-credential', 'list', '--id', $AppId, '--output', 'json') | ConvertFrom-Json)
}

function Get-OwnerIds([string]$Kind, [string]$Id) {
  @(Invoke-Az @('ad', $Kind, 'owner', 'list', '--id', $Id, '--query', '[].id', '--output', 'json') | ConvertFrom-Json)
}

function Get-Assignments([string]$SpId) {
  @((Invoke-Az @('rest', '--method', 'get', '--url', "https://graph.microsoft.com/v1.0/servicePrincipals/$SpId/appRoleAssignedTo", '--output', 'json') |
      ConvertFrom-Json).value)
}

# Compare the app roles of the registration with the seven: missing ones, ones to correct (same ID), and others.
function Get-RoleChanges($App) {
  $existing = if ($App) { @($App.appRoles) } else { @() }
  $add = @(); $update = @()
  foreach ($w in $wantedRoles) {
    $e = @($existing | Where-Object { $_.value -eq $w.value }) | Select-Object -First 1
    if (-not $e) { $add += $w.value }
    elseif ((@($e.allowedMemberTypes) -join ',') -ne 'User' -or $e.isEnabled -ne $true -or $e.displayName -ne $w.displayName -or
      $e.description -ne $w.description) { $update += $w.value }
  }
  $other = @($existing | Where-Object { $wantedValues -notcontains $_.value } | ForEach-Object { [string]$_.value })
  return [pscustomobject]@{ Add = $add; Update = $update; Other = $other }
}

# The seven roles the signed-in user does not hold yet (all seven while a role or the service principal is missing).
function Get-MissingAssignments($App, [object[]]$Mine) {
  @(foreach ($w in $wantedRoles) {
      $r = if ($App) { @($App.appRoles | Where-Object { $_.value -eq $w.value }) | Select-Object -First 1 } else { $null }
      if (-not $r -or -not @($Mine | Where-Object { $_ -and $_.appRoleId -eq $r.id })) { $w.value }
    })
}

$me = [string](Invoke-Az @('ad', 'signed-in-user', 'show', '--query', 'id', '--output', 'tsv'))
if ($me -notmatch '^[0-9a-fA-F-]{36}$') { throw 'Cannot read the object ID of the signed-in user.' }
$app = Get-App
$sp = if ($app) { @(Invoke-Az @('ad', 'sp', 'list', '--filter', "appId eq '$($app.appId)'", '--output', 'json') | ConvertFrom-Json) | Select-Object -First 1 } else { $null }
$fics = if ($app) { Get-Fic $app.appId } else { @() }
$fic = @($fics | Where-Object { $_.name -eq $ficName }) | Select-Object -First 1
# Ownership first (04 D-86 (j), open item of stage 3): without a directory role, only an owner may change the
# registration and assign its roles.
$notOwned = @()
if ($app -and (Get-OwnerIds 'app' $app.appId) -notcontains $me) { $notOwned += "app registration $displayName" }
if ($sp -and (Get-OwnerIds 'sp' $sp.id) -notcontains $me) { $notOwned += "service principal $displayName" }
$mine = @(if ($sp) { Get-Assignments $sp.id | Where-Object { $_.principalId -eq $me } })
$roleChanges = Get-RoleChanges $app
$missingAssignments = @(Get-MissingAssignments $app $mine)

if ($Verify) {
  $failed = $false
  function Check([bool]$Ok, [string]$Message) { if ($Ok) { Write-Host "OK  $Message" } else { Write-Host "NG  $Message"; $script:failed = $true } }
  Check ([bool]$app) "app registration $displayName exists"
  if ($app) {
    Check ($app.signInAudience -eq 'AzureADMyOrg') "sign-in audience $($app.signInAudience) (single tenant)"
    $uris = @($app.web.redirectUris)
    Check ($uris.Count -eq 1 -and $uris[0] -eq $redirect) "redirect URIs: $($uris -join ', ')"
    Check ([bool]$app.web.implicitGrantSettings.enableIdTokenIssuance) 'ID token issuance enabled'
    Check (@($app.passwordCredentials).Count -eq 0) "no password credential ($(@($app.passwordCredentials).Count))"
    Check (@($app.keyCredentials).Count -eq 0) "no certificate credential ($(@($app.keyCredentials).Count))"
    Check ([bool]$sp) 'service principal exists'
    Check ($fics.Count -eq 1 -and $fic -and $fic.issuer -eq $issuer -and $fic.subject -eq $identity -and
           @($fic.audiences) -contains 'api://AzureADTokenExchange') "federated credential trusts the review identity ($($fics.Count) credential(s))"
    Check ($notOwned.Count -eq 0) "signed-in user owns the registration and the service principal$(if ($notOwned) { " (not owner of: $($notOwned -join ', '))" })"
    $wrong = @($roleChanges.Add | ForEach-Object { "$_ missing" }) + @($roleChanges.Update | ForEach-Object { "$_ not User/enabled/named" }) +
      @($roleChanges.Other | ForEach-Object { "$_ not one of the seven" })
    Check ($wrong.Count -eq 0) "app roles: the seven of 04 D-86 (b), allowed member type User, enabled$(if ($wrong) { " ($($wrong -join '; '))" })"
    Check ([bool]$sp -and $missingAssignments.Count -eq 0) "signed-in user holds $(7 - $missingAssignments.Count) of the 7 app roles$(if ($missingAssignments) { " (missing: $($missingAssignments -join ', '))" })"
  }
  if ($failed) { throw 'Easy Auth app registration verification failed. See NG results above.' }
  Write-Host 'OK  all checks passed'
  return
}

if ($notOwned) {
  $message = "STOP  the signed-in user ($me) does not own: $($notOwned -join ', '). Nothing was changed. Ask a tenant " +
    'administrator (Cloud Application Administrator or Application Administrator) to add the seven app roles and assign ' +
    'them, or to make the operator an owner (04 D-86, open item "D-86 stage 3").'
  if ($Plan) { Write-Host $message; return }
  throw $message
}

$actions = @()
if (-not $app) { $actions += "CREATE app registration $displayName (single tenant, redirect $redirect, ID tokens, Graph User.Read)" }
elseif (@($app.web.redirectUris) -join ',' -ne $redirect -or -not $app.web.implicitGrantSettings.enableIdTokenIssuance -or $app.signInAudience -ne 'AzureADMyOrg') {
  $actions += "UPDATE app registration $displayName (single tenant, redirect $redirect, ID tokens)"
}
if (-not $sp) { $actions += "CREATE service principal for $displayName" }
if (-not $identity) { $actions += 'WAIT  federated credential: the review identity does not exist yet (deploy T-51, then run this script again)' }
elseif (-not $fic) { $actions += "CREATE federated credential $ficName (issuer $issuer, subject = review identity, audience api://AzureADTokenExchange)" }
elseif ($fic.subject -ne $identity -or $fic.issuer -ne $issuer) { $actions += "UPDATE federated credential $ficName (subject or issuer changed)" }
if ($app -and (@($app.passwordCredentials).Count -gt 0 -or @($app.keyCredentials).Count -gt 0)) {
  $actions += 'NOTE  the registration has a password or certificate; remove it by hand (this script never creates one)'
}
if (-not $sp) { $actions += 'CHECK the signed-in user owns the new service principal before the app roles (stop otherwise)' }
foreach ($v in $roleChanges.Add) { $actions += "ADD    app role $v (allowed member type User, enabled) to $displayName" }
foreach ($v in $roleChanges.Update) { $actions += "UPDATE app role $v (allowed member type User, enabled, display name; same ID)" }
foreach ($v in $roleChanges.Other) { $actions += "NOTE  app role $v is not one of the seven of 04 D-86 (b); this script leaves it (disable, then remove it by hand)" }
foreach ($v in $missingAssignments) { $actions += "ASSIGN app role $v to the signed-in user $me (service principal $displayName)" }
if ($Plan) {
  if ($actions) { $actions | ForEach-Object { Write-Host $_ } } else { Write-Host 'No changes.' }
  return
}

if (-not $app) {
  Write-Host "Creating app registration $displayName ..."
  $app = Invoke-Az @('ad', 'app', 'create', '--display-name', $displayName, '--sign-in-audience', 'AzureADMyOrg',
    '--web-redirect-uris', $redirect, '--enable-id-token-issuance', 'true', '--output', 'json') | ConvertFrom-Json
  $access = ConvertTo-Json -Compress -Depth 5 @(@{ resourceAppId = $graph; resourceAccess = @(@{ id = $userRead; type = 'Scope' }) })
  $file = New-TemporaryFile
  try {
    Set-Content -LiteralPath $file -Value $access -Encoding utf8
    Invoke-Az @('ad', 'app', 'update', '--id', $app.appId, '--required-resource-accesses', "@$file") | Out-Null
  } finally { Remove-Item -LiteralPath $file -Force }
} elseif (@($app.web.redirectUris) -join ',' -ne $redirect -or -not $app.web.implicitGrantSettings.enableIdTokenIssuance -or $app.signInAudience -ne 'AzureADMyOrg') {
  Write-Host "Updating app registration $displayName ..."
  Invoke-Az @('ad', 'app', 'update', '--id', $app.appId, '--sign-in-audience', 'AzureADMyOrg', '--web-redirect-uris', $redirect,
    '--enable-id-token-issuance', 'true') | Out-Null
}
if (-not $sp) {
  Write-Host 'Creating service principal ...'
  $sp = Invoke-Az @('ad', 'sp', 'create', '--id', $app.appId, '--output', 'json') | ConvertFrom-Json
  if ((Get-OwnerIds 'sp' $sp.id) -notcontains $me) {
    throw "STOP  the service principal of $displayName was created, but the signed-in user ($me) does not own it: no app role was added or assigned. Ask a tenant administrator (04 D-86, open item `"D-86 stage 3`")."
  }
}
if ($identity -and (-not $fic -or $fic.subject -ne $identity -or $fic.issuer -ne $issuer)) {
  if ($fic) { Invoke-Az @('ad', 'app', 'federated-credential', 'delete', '--id', $app.appId, '--federated-credential-id', $fic.id) | Out-Null }
  $file = New-TemporaryFile
  try {
    Set-Content -LiteralPath $file -Encoding utf8 -Value (ConvertTo-Json -Compress @{
      name = $ficName; issuer = $issuer; subject = $identity; audiences = @('api://AzureADTokenExchange')
      description = 'Easy Auth of the AMA-17 review screen: the review app user-assigned managed identity (T-49)'
    })
    Write-Host "Creating federated credential $ficName ..."
    Invoke-Az @('ad', 'app', 'federated-credential', 'create', '--id', $app.appId, '--parameters', "@$file", '--output', 'none') | Out-Null
  } finally { Remove-Item -LiteralPath $file -Force }
}
# App roles (04 D-86 (b)): the whole collection is sent back, existing roles keep their IDs (assignments refer to them).
$roleChanges = Get-RoleChanges $app
if ($roleChanges.Add.Count -or $roleChanges.Update.Count) {
  $collection = [System.Collections.Generic.List[object]]::new()
  foreach ($r in @($app.appRoles)) {
    $w = @($wantedRoles | Where-Object { $_.value -eq $r.value }) | Select-Object -First 1
    if ($w) {
      $collection.Add([ordered]@{ id = $r.id; value = $w.value; displayName = $w.displayName; description = $w.description; allowedMemberTypes = @('User'); isEnabled = $true })
    } else {
      $collection.Add([ordered]@{ id = $r.id; value = $r.value; displayName = $r.displayName; description = $r.description
          allowedMemberTypes = @($r.allowedMemberTypes); isEnabled = [bool]$r.isEnabled })
    }
  }
  foreach ($w in @($wantedRoles | Where-Object { $roleChanges.Add -contains $_.value })) {
    $collection.Add([ordered]@{ id = [guid]::NewGuid().ToString(); value = $w.value; displayName = $w.displayName; description = $w.description
        allowedMemberTypes = @('User'); isEnabled = $true })
  }
  $file = New-TemporaryFile
  try {
    Set-Content -LiteralPath $file -Encoding utf8 -Value (ConvertTo-Json -Depth 5 -InputObject @($collection))
    Write-Host "Adding $($roleChanges.Add.Count) and updating $($roleChanges.Update.Count) app role(s) ..."
    Invoke-Az @('ad', 'app', 'update', '--id', $app.appId, '--app-roles', "@$file") | Out-Null
  } finally { Remove-Item -LiteralPath $file -Force }
  $app = Get-App
}
# Assign the seven roles to the signed-in user (the demo operator; 04 D-86 (h)). The service principal exposes the roles
# of the registration a little later: wait until it lists them.
$mine = @(Get-Assignments $sp.id | Where-Object { $_.principalId -eq $me })
$missingAssignments = @(Get-MissingAssignments $app $mine)
if ($missingAssignments) {
  $ids = @($missingAssignments | ForEach-Object { $v = $_; @($app.appRoles | Where-Object { $_.value -eq $v })[0].id })
  for ($i = 0; $i -lt 12; $i++) {
    $exposed = @(Invoke-Az @('ad', 'sp', 'show', '--id', $sp.id, '--query', 'appRoles[].id', '--output', 'json') | ConvertFrom-Json)
    if (-not @($ids | Where-Object { $exposed -notcontains $_ })) { break }
    if ($i -eq 11) { throw 'The service principal does not list the new app roles yet. Run this script again in a minute.' }
    Start-Sleep -Seconds 5
  }
  foreach ($v in $missingAssignments) {
    $roleId = @($app.appRoles | Where-Object { $_.value -eq $v })[0].id
    $file = New-TemporaryFile
    try {
      Set-Content -LiteralPath $file -Encoding utf8 -Value (ConvertTo-Json -Compress @{ principalId = $me; resourceId = $sp.id; appRoleId = $roleId })
      Write-Host "Assigning app role $v to the signed-in user ..."
      Invoke-Az @('rest', '--method', 'post', '--url', "https://graph.microsoft.com/v1.0/servicePrincipals/$($sp.id)/appRoleAssignedTo",
        '--headers', 'Content-Type=application/json', '--body', "@$file", '--output', 'none') | Out-Null
    } finally { Remove-Item -LiteralPath $file -Force }
  }
}
New-Item -ItemType Directory -Force -Path (Split-Path $statePath) | Out-Null
$saved = if (Test-Path -LiteralPath $statePath) { Get-Content -Raw -LiteralPath $statePath | ConvertFrom-Json } else { $null }
$principals = if ($AllowedPrincipalIds) { @($AllowedPrincipalIds) }
  elseif ($saved -and $saved.PSObject.Properties['allowedPrincipalIds'] -and @($saved.allowedPrincipalIds).Count) { @($saved.allowedPrincipalIds) }
  else { @(Invoke-Az @('ad', 'signed-in-user', 'show', '--query', 'id', '--output', 'tsv')) }
[ordered]@{ appDisplayName = $displayName; clientId = $app.appId; redirectUri = $redirect; allowedPrincipalIds = @($principals) } |
  ConvertTo-Json | Set-Content -LiteralPath $statePath
Write-Host "Done. 7 app roles, held by the signed-in user. Client ID and $(@($principals).Count) allowed principal(s) saved to $statePath (read by 3a-deploy.ps1)."
