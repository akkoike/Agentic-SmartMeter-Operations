[CmdletBinding()]
param()

# T-49 (04 D-46): the review screen's Easy Auth carries no secret, and no object ID, IP or secret is written into the
# parameters or app settings; they come from environment variables at deploy time.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$infra = Join-Path $PSScriptRoot '..\..\..\infra'
$guid = '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
$ipv4 = '\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b'

$param = Get-Content -Raw -LiteralPath (Join-Path $infra 'main.bicepparam')
if ($param -match $guid) { throw 'main.bicepparam contains an object ID or other GUID.' }
if ($param -match $ipv4) { throw 'main.bicepparam contains an IP address.' }
foreach ($name in 'reviewAuthClientId', 'reviewAllowedPrincipalIds') {
  if ($param -notmatch "(?m)^param $name = .*readEnvironmentVariable\('AMA17_REVIEW_") { throw "$name must come from an AMA17_REVIEW_* environment variable." }
}
Write-Host 'PASS main.bicepparam has no GUID or IP and reads the Easy Auth values from the environment'

$app = Get-Content -Raw -LiteralPath (Join-Path $infra 'modules\app-service.bicep')
$settings = [regex]::Match($app, '(?s)appSettings:\s*concat\(\[(.*?)\]\s*\)').Groups[1].Value
if (-not $settings) { throw 'appSettings block not found.' }
if ($settings -match $guid -or $settings -match $ipv4) { throw 'App settings contain a GUID or IP literal.' }
if ($settings -match "(?i)name:\s*'[^']*(secret|password|key)[^']*'") { throw 'App settings define a secret-like setting.' }
if ($app -match '(?i)clientSecret\s*:') { throw 'Easy Auth must not carry a clientSecret value.' }
if ($app -notmatch "clientSecretSettingName:\s*ficSetting" -or $app -notmatch "var ficSetting = 'OVERRIDE_USE_MI_FIC_ASSERTION_CLIENTID'") {
  throw 'Easy Auth must use the managed identity federated credential (OVERRIDE_USE_MI_FIC_ASSERTION_CLIENTID).'
}
if ($app -notmatch 'identities:\s*authAllowedPrincipalIds') { throw 'allowedPrincipals must come from the parameter.' }
if ($app -notmatch "requireAuthentication:\s*true" -or $app -notmatch "unauthenticatedClientAction:\s*'RedirectToLoginPage'") {
  throw 'Easy Auth must require authentication and redirect to the sign-in page.'
}
if ($app -notmatch "publicNetworkAccess:\s*'Enabled'" -or $app -notmatch "ipSecurityRestrictionsDefaultAction:\s*'Deny'" -or
    $app -notmatch 'scmIpSecurityRestrictionsUseMain:\s*true') {
  throw 'Public access must be explicit, deny by default, and the SCM site must share the restrictions (D-46 (a)).'
}
Write-Host 'PASS app settings and Easy Auth carry no secret, object ID or IP; access is denied by default'

# T-91 (04 D-86): roles come from the app roles in the token, not from object ID lists; the demo role switch is off by
# default in main.bicep and turned on only by the demo parameters.
$main = Get-Content -Raw -LiteralPath (Join-Path $infra 'main.bicep')
foreach ($retired in 'reviewApproverIds', 'reviewAdminIds', 'reviewViewerIds', 'AMA17_VIEWER_IDS', 'AMA17_APPROVER_IDS', 'AMA17_ADMIN_IDS', 'AMA17_REVIEW_APPROVERS', 'AMA17_REVIEW_ADMINS') {
  if ($main -match [regex]::Escape($retired) -or $param -match [regex]::Escape($retired)) { throw "$retired must be gone from main.bicep and main.bicepparam (04 D-86 (b))." }
}
if ($main -notmatch '(?m)^param reviewRoleSwitch bool = false\s*$') { throw 'main.bicep must default reviewRoleSwitch to false.' }
if ($main -notmatch "\{ name: 'AMA17_ROLE_SWITCH', value: reviewRoleSwitch \? 'true' : 'false' \}") { throw 'AMA17_ROLE_SWITCH must come from reviewRoleSwitch.' }
if ($param -notmatch '(?m)^param reviewRoleSwitch = true\s*$') { throw 'the demo main.bicepparam turns the role switch on.' }
$otherParams = @(Get-ChildItem -LiteralPath $infra -Recurse -Include '*.bicepparam', '*.parameters.json' |
  Where-Object { $_.Name -ne 'main.bicepparam' -and (Get-Content -Raw -LiteralPath $_.FullName) -match 'reviewRoleSwitch|AMA17_ROLE_SWITCH' })
if ($otherParams) { throw "only the demo main.bicepparam may set the role switch ($($otherParams.Name -join ', ')); 04 D-86 (h)." }
Write-Host 'PASS no object ID lists of roles; AMA17_ROLE_SWITCH off by default and on only in the demo parameters'
Write-Host 'PASS 3 tests'
