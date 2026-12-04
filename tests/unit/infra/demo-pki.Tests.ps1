[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '..\..\..\infra\scripts\lib\demo-pki.ps1')

$count = 0
function Assert-True([bool]$Condition, [string]$Name) {
  if (-not $Condition) { throw "FAIL $Name" }
  Write-Host "PASS $Name"
  $script:count++
}

$ca = New-DemoCaCertificate
$basic = $ca.Extensions | Where-Object { $_ -is [System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension] }
Assert-True ($ca.HasPrivateKey -and $basic.CertificateAuthority -and $ca.Subject -eq $ca.Issuer) 'CA is self-signed with CA basic constraints'

$client = New-DemoClientCertificate -Issuer $ca
Assert-True ($client.HasPrivateKey -and $client.Issuer -eq $ca.Subject) 'client certificate is issued by the CA and keeps its key'
Assert-True (Test-DemoClientAuthUsage -Certificate $client) 'client certificate allows client authentication'
Assert-True ($client.NotAfter -le $ca.NotAfter) 'client certificate does not outlive the CA'
Assert-True (Test-DemoIssuedBy -Certificate $client -Issuer $ca) 'client certificate chains to the CA'

$rogueCa = New-DemoCaCertificate
$rogueClient = New-DemoClientCertificate -Issuer $rogueCa
Assert-True ($rogueClient.Issuer -eq $ca.Subject) 'rogue CA reuses the same subject name'
Assert-True (-not (Test-DemoIssuedBy -Certificate $rogueClient -Issuer $ca)) 'same issuer name but another key is rejected'

$password = New-DemoPassword
$publicOnly = Import-DemoPfx -Bytes (ConvertTo-DemoPfxBytes -Certificate $ca -Password $password) -Password $password
Assert-True ((-not $publicOnly.HasPrivateKey) -and $publicOnly.Thumbprint -eq $ca.Thumbprint) 'public export for API Management has no private key'
$withKey = Import-DemoPfx -Bytes (ConvertTo-DemoPfxBytes -Certificate $client -Password $password -IncludePrivateKey) -Password $password
Assert-True ($withKey.HasPrivateKey -and $withKey.Thumbprint -eq $client.Thumbprint) 'client export round-trips with its private key'

$caWithoutKey = Import-DemoPfx -Bytes (ConvertTo-DemoPfxBytes -Certificate $ca -Password $password) -Password $password
$caught = $null
try { New-DemoClientCertificate -Issuer $caWithoutKey | Out-Null } catch { $caught = $_ }
Assert-True ($null -ne $caught) 'issuing without the CA private key is refused'
Write-Host "PASS $count tests"
