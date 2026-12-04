<#
.SYNOPSIS
  Stage 3c (T-06, design doc D-Q01): demo PKI and mutual TLS on API Management.

.DESCRIPTION
  The demo CA stands for the utility's PKI, so the CA and the client certificate of the mock HES/MDMS live in the
  mock-side Key Vault. API Management v2 cannot trust a custom root CA or match the issuer of a client certificate
  (issuer-certificate-id and issuer-thumbprint reject valid certificates; issuer-subject accepts a forged CA with the
  same name; tested in T-06). The client certificate is therefore pinned by thumbprint: API Management only receives
  the thumbprint, as named value mock-hes-client-thumbprint, used by validate-client-certificate.

  (none)        Apply, idempotent: Key Vault roles for the signed-in operator on the mock Key Vault, demo CA and client
                certificate (created only when missing, invalid or expiring), thumbprint named value, probe API
                ama17-mtls-probe. Removes the unused API Management certificate ama17-demo-ca if present.
  -Plan         Show what Apply would change. No changes.
  -Verify       Read-only checks, then requests through API Management: the pinned client certificate gets 200; no
                certificate, and a certificate from another CA with the same name, are rejected. Exit code 1 on failure.
                Once the probe API is removed (T-17), the request checks are skipped and its absence is reported.
  -RemoveProbe  Delete the probe API (after the mock HES/MDMS sends through the inbound API, T-17). Apply creates it
                again, so run -RemoveProbe after any later Apply.

  Renewing the client certificate (Apply when it expires within 30 days) updates the named value in the same run, so
  the mock side must reload the certificate from Key Vault afterwards.
  Private keys never leave Key Vault except in memory, and briefly as a PKCS#12 file in a private temp folder while
  importing (deleted in finally). Names come from .azure/<env>/outputs.json.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Plan')][switch]$Plan,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [Parameter(ParameterSetName = 'RemoveProbe')][switch]$RemoveProbe,
  # T-33: also renew the client certificate when it expires before this date (e.g. the presentation day).
  [Parameter(ParameterSetName = 'Apply')][Parameter(ParameterSetName = 'Plan')][datetime]$RenewBefore = [datetime]::MinValue,
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '..\lib\demo-pki.ps1')

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
& (Join-Path $PSScriptRoot '..\predeploy\3a-resource-groups.ps1') @context -Verify

$outputsPath = Join-Path $PSScriptRoot "..\..\..\.azure\$Env\outputs.json"
if (-not (Test-Path -LiteralPath $outputsPath)) { throw 'Deployment outputs are missing; run infra/scripts/3a-deploy.ps1 first.' }
$outputs = Get-Content -Raw -LiteralPath $outputsPath | ConvertFrom-Json
$vault = $outputs.mockKeyVaultName
$apim = $outputs.rxApimName
$gateway = $outputs.rxApimGatewayUrl.TrimEnd('/')
$caName = 'ama17-demo-ca'
$clientName = 'ama17-mock-hes-client'
$probeApi = 'ama17-mtls-probe'
$thumbprintValue = 'mock-hes-client-thumbprint'
$operatorRoles = @('Key Vault Certificates Officer', 'Key Vault Secrets User')
$rxGroup = $env:AMA17_RG ?? 'AMA-17-Dev-rg'
$apimBase = "https://management.azure.com/subscriptions/$SubscriptionId/resourceGroups/$rxGroup/providers/Microsoft.ApiManagement/service/$apim"
$apiVersion = 'api-version=2024-05-01'
$probePolicy = Join-Path $PSScriptRoot '..\..\apim\policies\mtls-probe.xml'

function Invoke-Cli([string[]]$Arguments, [switch]$AllowNotFound) {
  $output = az @Arguments --subscription $SubscriptionId --only-show-errors 2>&1
  if ($LASTEXITCODE -ne 0) {
    $text = ($output | Out-String)
    if ($AllowNotFound -and $text -match 'NotFound|not found|could not be found') { return $null }
    throw "Azure CLI failed (exit $LASTEXITCODE): az $($Arguments[0..2] -join ' ') ... $($text.Trim())"
  }
  return ($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
}

function Get-KeyVaultCertificate([string]$Name) {
  $json = Invoke-Cli @('keyvault', 'certificate', 'show', '--vault-name', $vault, '--name', $Name, '--output', 'json') -AllowNotFound
  if (-not $json) { return $null }
  $item = $json | ConvertFrom-Json
  return [X509CertificateLoader]::LoadCertificate([Convert]::FromBase64String($item.cer))
}

function Get-KeyVaultPfx([string]$Name) {
  $value = Invoke-Cli @('keyvault', 'secret', 'show', '--vault-name', $vault, '--name', $Name, '--query', 'value', '--output', 'tsv')
  return Import-DemoPfx -Bytes ([Convert]::FromBase64String(($value | Out-String).Trim()))
}

function Import-KeyVaultCertificate([string]$Name, [System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate) {
  $folder = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('n'))
  New-Item -ItemType Directory -Path $folder | Out-Null
  try {
    $password = New-DemoPassword
    $file = Join-Path $folder 'cert.pfx'
    [IO.File]::WriteAllBytes($file, (ConvertTo-DemoPfxBytes -Certificate $Certificate -Password $password -IncludePrivateKey))
    Invoke-Cli @('keyvault', 'certificate', 'import', '--vault-name', $vault, '--name', $Name, '--file', $file,
      '--password', $password, '--output', 'none') | Out-Null
  } finally {
    Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue
  }
}

$script:ArmToken = $null
function Invoke-Arm([string]$Method, [string]$Path, [object]$Body, [switch]$AllowNotFound) {
  # Invoke-WebRequest instead of az rest: API Management answers policy PUTs with a UTF-8 BOM that az rest cannot print.
  if (-not $script:ArmToken) {
    $script:ArmToken = (Invoke-Cli @('account', 'get-access-token', '--resource', 'https://management.azure.com',
        '--query', 'accessToken', '--output', 'tsv') | Out-String).Trim()
  }
  $target = if ($Path) { "$apimBase/$Path" } else { $apimBase }
  $request = @{
    Uri = "$target$(if ($Path.Contains('?')) { '&' } else { '?' })$apiVersion"; Method = $Method
    Headers = @{ Authorization = "Bearer $script:ArmToken" }; SkipHttpErrorCheck = $true; TimeoutSec = 120
  }
  if ($null -ne $Body) {
    $request.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 10))
    $request.ContentType = 'application/json'
  }
  $response = Invoke-WebRequest @request
  $status = [int]$response.StatusCode
  if ($status -eq 404 -and $AllowNotFound) { return $null }
  if ($status -ge 300) { throw "ARM $Method $Path failed: HTTP $status" }
  $text = ([string]$response.Content).TrimStart([char]0xFEFF)
  if ($text) { return ($text | ConvertFrom-Json) }
  return $null
}

function Get-State {
  $operatorId = (az ad signed-in-user show --query id --output tsv --only-show-errors)
  if ($LASTEXITCODE -ne 0 -or -not $operatorId) { throw 'Cannot read the signed-in user.' }
  $vaultId = (Invoke-Cli @('keyvault', 'show', '--name', $vault, '--query', 'id', '--output', 'tsv') | Out-String).Trim()
  $roles = @(Invoke-Cli @('role', 'assignment', 'list', '--assignee', $operatorId, '--scope', $vaultId,
      '--query', '[].roleDefinitionName', '--output', 'json') | Out-String | ConvertFrom-Json)
  $state = [ordered]@{
    OperatorId = $operatorId; VaultId = $vaultId
    MissingRoles = @($operatorRoles | Where-Object { $_ -notin $roles })
    Ca = $null; Client = $null; ClientProblem = ''; ApimCertificateExists = $false; PinnedThumbprint = ''
    ClientCertificateEnabled = $false; ProbeExists = $false
  }
  if ($state.MissingRoles.Count -eq 0) {
    $state.Ca = Get-KeyVaultCertificate $caName
    $state.Client = Get-KeyVaultCertificate $clientName
  }
  if (-not $state.Client) { $state.ClientProblem = 'missing' }
  elseif (-not $state.Ca -or -not (Test-DemoIssuedBy -Certificate $state.Client -Issuer $state.Ca)) { $state.ClientProblem = 'not issued by the current CA' }
  elseif (-not (Test-DemoClientAuthUsage -Certificate $state.Client)) { $state.ClientProblem = 'no client authentication usage' }
  elseif ($state.Client.NotAfter.ToUniversalTime() -lt [DateTime]::UtcNow.AddDays(30)) { $state.ClientProblem = 'expires within 30 days' }
  elseif ($state.Client.NotAfter.ToUniversalTime() -lt $RenewBefore.ToUniversalTime()) { $state.ClientProblem = "expires before $($RenewBefore.ToString('yyyy-MM-dd'))" }
  $state.ApimCertificateExists = [bool](Invoke-Arm 'get' "certificates/$caName" $null -AllowNotFound)
  $named = Invoke-Arm 'get' "namedValues/$thumbprintValue" $null -AllowNotFound
  if ($named) { $state.PinnedThumbprint = [string]$named.properties.value }
  $service = Invoke-Arm 'get' '' $null
  $state.ClientCertificateEnabled = [bool]($service.properties.PSObject.Properties['enableClientCertificate'] -and $service.properties.enableClientCertificate)
  $state.ProbeExists = [bool](Invoke-Arm 'get' "apis/$probeApi" $null -AllowNotFound)
  return $state
}

function Wait-VaultAccess {
  for ($i = 1; $i -le 12; $i++) {
    az keyvault certificate list --vault-name $vault --subscription $SubscriptionId --only-show-errors --output none 2>$null
    if ($LASTEXITCODE -eq 0) { return }
    Write-Host "Waiting for Key Vault role propagation ($i/12) ..."
    Start-Sleep -Seconds 20
  }
  throw 'Key Vault data access is still denied after the role assignment.'
}

function Invoke-Probe([System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate) {
  $request = @{ Uri = "$gateway/mtls-probe/"; Method = 'Get'; SkipHttpErrorCheck = $true; TimeoutSec = 60 }
  if ($Certificate) { $request.Certificate = $Certificate }
  try {
    $response = Invoke-WebRequest @request
    return @{ Status = [int]$response.StatusCode; Body = [string]$response.Content }
  } catch {
    return @{ Status = 0; Body = $_.Exception.Message }
  }
}

if ($RemoveProbe) {
  Invoke-Arm 'delete' "apis/${probeApi}?deleteRevisions=true" $null -AllowNotFound | Out-Null
  Write-Host "Removed probe API $probeApi"
  return
}

$state = Get-State
$caThumbprint = if ($state.Ca) { $state.Ca.Thumbprint } else { '' }

if ($Plan) {
  Write-Host "Key Vault $vault, API Management $apim"
  if ($state.MissingRoles) { Write-Host "ASSIGN operator roles on ${vault}: $($state.MissingRoles -join ', ')" } else { Write-Host 'OK  operator roles' }
  if (-not $state.Ca) { Write-Host "CREATE demo CA $caName (RSA 3072, until 2027-06-30) in $vault" } else { Write-Host "OK  demo CA $caThumbprint (until $($state.Ca.NotAfter.ToString('yyyy-MM-dd')))" }
  if (-not $state.Ca -or $state.ClientProblem) { Write-Host "CREATE client certificate $clientName (RSA 2048, 1 year) in ${vault}: $(if ($state.Ca) { $state.ClientProblem } else { 'new CA' })" } else { Write-Host "OK  client certificate $($state.Client.Thumbprint)" }
  $clientThumbprint = if ($state.Client -and -not $state.ClientProblem) { $state.Client.Thumbprint } else { '' }
  if (-not $clientThumbprint -or $state.PinnedThumbprint -ne $clientThumbprint) { Write-Host "SET  named value $thumbprintValue to the client certificate thumbprint" } else { Write-Host "OK  named value $thumbprintValue pins the client certificate" }
  if ($state.ApimCertificateExists) { Write-Host "DELETE unused API Management certificate $caName" }
  if (-not $state.ProbeExists) { Write-Host "CREATE probe API $probeApi (GET /mtls-probe/, no subscription key)" } else { Write-Host "UPDATE probe API policy $probeApi" }
  if (-not $state.ClientCertificateEnabled) { Write-Host 'NOTE enableClientCertificate is off: redeploy infra/main.bicep first (3a-deploy.ps1)' }
  return
}

if ($Verify) {
  $failed = $false
  function Check([bool]$Ok, [string]$Message) {
    if ($Ok) { Write-Host "OK  $Message" } else { Write-Host "NG  $Message"; $script:failed = $true }
  }
  Check ($state.MissingRoles.Count -eq 0) 'operator can read certificates in the mock Key Vault'
  Check ($state.ClientCertificateEnabled) 'API Management requests client certificates (enableClientCertificate)'
  Check ([bool]$state.Ca) "demo CA $caName exists in $vault"
  Check (-not $state.ClientProblem) "client certificate $clientName is valid ($(if ($state.ClientProblem) { $state.ClientProblem } else { 'issued by the CA, client auth, >30 days left' }))"
  Check ($state.Client -and $state.PinnedThumbprint -eq $state.Client.Thumbprint) "named value $thumbprintValue pins the client certificate"
  Check (-not $state.ApimCertificateExists) "no unused API Management certificate $caName"
  if (-not $state.ProbeExists) {
    # After T-17 the probe API is removed (-RemoveProbe); the mock HES jobs exercise mTLS on the real inbound API.
    Check $true "probe API $probeApi removed (mTLS is checked by the mock HES jobs through ama17-ingest)"
  }
  if (-not $failed -and $state.ProbeExists) {
    $client = Get-KeyVaultPfx $clientName
    $withCert = Invoke-Probe $client
    $reported = if ($withCert.Status -eq 200) { ($withCert.Body | ConvertFrom-Json).thumbprint } else { '' }
    Check ($withCert.Status -eq 200 -and $reported -eq $client.Thumbprint) "pinned client certificate accepted (HTTP $($withCert.Status))"
    if ($withCert.Status -ne 200) { Write-Host "    gateway said: $($withCert.Body)" }
    $withoutCert = Invoke-Probe $null
    Check ($withoutCert.Status -ne 200) "request without a client certificate rejected (HTTP $($withoutCert.Status))"
    Write-Host "    gateway said: $($withoutCert.Body)"
    $rogueCa = New-DemoCaCertificate
    $rogue = New-DemoClientCertificate -Issuer $rogueCa
    $roguePassword = New-DemoPassword
    $rogue = Import-DemoPfx -Bytes (ConvertTo-DemoPfxBytes -Certificate $rogue -Password $roguePassword -IncludePrivateKey) -Password $roguePassword
    $withRogue = Invoke-Probe $rogue
    Check ($withRogue.Status -ne 200) "certificate from another CA with the same name rejected (HTTP $($withRogue.Status))"
    Write-Host "    gateway said: $($withRogue.Body)"
  }
  if ($failed) { throw 'mTLS verification failed. See NG results above.' }
  Write-Host 'OK  all checks passed'
  return
}

# ---------- Apply ----------
foreach ($role in $state.MissingRoles) {
  Write-Host "Assigning $role on $vault to the signed-in operator ..."
  Invoke-Cli @('role', 'assignment', 'create', '--assignee-object-id', $state.OperatorId, '--assignee-principal-type', 'User',
    '--role', $role, '--scope', $state.VaultId, '--output', 'none') | Out-Null
}
if ($state.MissingRoles) {
  Wait-VaultAccess
  $state = Get-State
}

$ca = $state.Ca
if (-not $ca) {
  Write-Host "Creating demo CA $caName ..."
  $ca = New-DemoCaCertificate
  Import-KeyVaultCertificate $caName $ca
  $state.ClientProblem = 'new CA'
}
if ($state.ClientProblem) {
  Write-Host "Issuing client certificate $clientName ($($state.ClientProblem)) ..."
  $issuer = if ($ca.HasPrivateKey) { $ca } else { Get-KeyVaultPfx $caName }
  Import-KeyVaultCertificate $clientName (New-DemoClientCertificate -Issuer $issuer)
}
$client = Get-KeyVaultCertificate $clientName
if ($state.PinnedThumbprint -ne $client.Thumbprint) {
  Write-Host "Pinning the client certificate in named value $thumbprintValue ..."
  Invoke-Arm 'put' "namedValues/$thumbprintValue" @{ properties = @{
      displayName = $thumbprintValue; value = $client.Thumbprint; secret = $false
    } } | Out-Null
  for ($i = 1; $i -le 20; $i++) {
    $named = Invoke-Arm 'get' "namedValues/$thumbprintValue" $null -AllowNotFound
    if ($named -and $named.properties.value -eq $client.Thumbprint) { break }
    if ($i -eq 20) { throw "Named value $thumbprintValue was not updated." }
    Start-Sleep -Seconds 6
  }
}
if ($state.ApimCertificateExists) {
  Write-Host "Deleting unused API Management certificate $caName ..."
  Invoke-Arm 'delete' "certificates/$caName" $null -AllowNotFound | Out-Null
}
Write-Host "Ensuring probe API $probeApi ..."
Invoke-Arm 'put' "apis/$probeApi" @{ properties = @{
    displayName = 'AMA-17 mTLS probe (T-06)'; path = 'mtls-probe'; protocols = @('https'); subscriptionRequired = $false
  } } | Out-Null
Invoke-Arm 'put' "apis/$probeApi/operations/get-root" @{ properties = @{ displayName = 'Probe'; method = 'GET'; urlTemplate = '/' } } | Out-Null
Invoke-Arm 'put' "apis/$probeApi/policies/policy" @{ properties = @{ format = 'rawxml'; value = (Get-Content -Raw -LiteralPath $probePolicy) } } | Out-Null
Write-Host 'Done. Run with -Verify to test mutual TLS.'
