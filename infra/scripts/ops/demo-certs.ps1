<#
.SYNOPSIS
  Operations (T-33; 04 D-52): check the demo certificates before the presentation.

.DESCRIPTION
  The demo CA (ama17-demo-ca) and the client certificate of the mock HES/MDMS (ama17-mock-hes-client) live in the mock
  Key Vault; API Management pins the client certificate by thumbprint in the named value mock-hes-client-thumbprint
  (3c-mtls.ps1). Reads only public certificate data (no private key, no secret value).
  -Verify  Both certificates stay valid after -PresentationDate (end of that day, UTC; default 2027-01-10), the client
           certificate chains to the CA, and the named value equals the client certificate thumbprint. Then the mock
           HES jobs' latest hespush executions succeeded (mTLS through APIM works). Exit code 1 on failure.
  -Plan    Show what is checked and, when a check would fail, the steps to renew (README: infra/scripts/ops/README.md).
  The renewal itself is 3c-mtls.ps1 (-RenewBefore <date>), then restarting the mock screen app; see the README.
#>
[CmdletBinding(DefaultParameterSetName = 'Verify')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Plan')][switch]$Plan,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [datetime]$PresentationDate = '2027-01-10',
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '..\lib\ops-common.ps1')
. (Join-Path $PSScriptRoot '..\lib\demo-pki.ps1')
. (Join-Path $PSScriptRoot '..\lib\demo-cert-check.ps1')

Assert-AmaContext -SubscriptionId $SubscriptionId -ExpectedTenantId $ExpectedTenantId -ExpectedAccount $ExpectedAccount
$outputs = Read-AmaJson -Env $Env -File 'outputs.json'
$vault = Get-AmaValue $outputs 'mockKeyVaultName'
$apim = Get-AmaValue $outputs 'rxApimName'
$rxGroup = Get-ResourceGroupOf (Get-AmaValue $outputs 'rxAppInsightsId')
$validAfter = [datetime]::SpecifyKind($PresentationDate.Date.AddDays(1), [DateTimeKind]::Utc)

function Get-PublicCertificate([string]$Name) {
  $cer = az keyvault certificate show --vault-name $vault --name $Name --subscription $SubscriptionId --query cer -o tsv --only-show-errors 2>$null
  if ($LASTEXITCODE -ne 0 -or -not $cer) { return $null }
  return [System.Security.Cryptography.X509Certificates.X509CertificateLoader]::LoadCertificate([Convert]::FromBase64String($cer.Trim()))
}

$named = Invoke-ArmJson get "/subscriptions/$SubscriptionId/resourceGroups/$rxGroup/providers/Microsoft.ApiManagement/service/$apim/namedValues/mock-hes-client-thumbprint" '2024-05-01' -AllowNotFound
$pinned = if ($named) { [string]$named.properties.value } else { '' }
$results = Test-DemoCertificateState -Ca (Get-PublicCertificate 'ama17-demo-ca') -Client (Get-PublicCertificate 'ama17-mock-hes-client') -PinnedThumbprint $pinned -ValidAfter $validAfter

if ($Plan) {
  Write-Host "CHECK    certificates in $vault valid after $($validAfter.ToString('yyyy-MM-dd HH:mm')) UTC; APIM $apim named value mock-hes-client-thumbprint"
  foreach ($r in $results) { Write-Host "$(if ($r.Ok) { 'OK      ' } else { 'RENEW   ' }) $($r.Message)" }
  if (@($results | Where-Object { -not $_.Ok }).Count) {
    Write-Host "STEPS    3c-mtls.ps1 -Plan -RenewBefore $($validAfter.ToString('yyyy-MM-dd')) -> 3c-mtls.ps1 -RenewBefore $($validAfter.ToString('yyyy-MM-dd')) (renews, pins the new thumbprint) -> restart the mock screen app -> 3c-mtls.ps1 -Verify -> this script -Verify (infra/scripts/ops/README.md)"
  }
  return
}

foreach ($r in $results) { Write-Check $r.Ok $r.Message }
$jobs = Get-AmaMockJobs -SubscriptionId $SubscriptionId -EnvironmentId (Get-AmaValue $outputs 'mockEnvironmentId')
if ($jobs.Contains('hespush')) {
  $list = Invoke-ArmJson get "$($jobs['hespush'].Id)/executions" $script:JobsApi -AllowNotFound
  $last = @(@($list.value) | Where-Object { $_ -and $_.properties.status -notin 'Running', 'Processing' } | Sort-Object { [string]$_.properties.startTime } -Descending) | Select-Object -First 1
  Write-Check ($last -and $last.properties.status -eq 'Succeeded') "latest finished hespush execution (sends through APIM with the client certificate): $(if ($last) { "$($last.properties.status) at $($last.properties.startTime)" } else { 'none' })"
}
if ($script:OpsFailed) { throw 'Certificate verification failed. See NG results above and the renewal steps in infra/scripts/ops/README.md.' }
Write-Host 'OK  all checks passed'
