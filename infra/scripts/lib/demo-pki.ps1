# Demo PKI for mutual TLS between the mock HES/MDMS and API Management (T-06, design doc D-Q01).
# The demo CA stands for the utility's own PKI: it and the client certificate are kept in the mock-side Key Vault;
# API Management only receives the CA public key. Dot-source this file; it has no Azure dependencies.

using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.X509Certificates

$script:DemoCaSubject = 'CN=AMA-17 Demo CA, O=AMA-17 demo'
$script:DemoClientSubject = 'CN=MOCK-HES-JW, O=AMA-17 demo'
$script:ClientAuthOid = '1.3.6.1.5.5.7.3.2'

function New-DemoCaCertificate {
  param(
    [string]$Subject = $script:DemoCaSubject,
    [DateTimeOffset]$NotAfter = [DateTimeOffset]::new(2027, 6, 30, 0, 0, 0, [TimeSpan]::Zero)
  )
  $key = [RSA]::Create(3072)
  $request = [CertificateRequest]::new($Subject, $key, [HashAlgorithmName]::SHA256, [RSASignaturePadding]::Pkcs1)
  $request.CertificateExtensions.Add([X509BasicConstraintsExtension]::new($true, $true, 0, $true))
  $request.CertificateExtensions.Add([X509KeyUsageExtension]::new(
      [X509KeyUsageFlags]::KeyCertSign -bor [X509KeyUsageFlags]::CrlSign, $true))
  $request.CertificateExtensions.Add([X509SubjectKeyIdentifierExtension]::new($request.PublicKey, $false))
  return $request.CreateSelfSigned([DateTimeOffset]::UtcNow.AddHours(-1), $NotAfter)
}

function New-DemoClientCertificate {
  param(
    [Parameter(Mandatory)][X509Certificate2]$Issuer,
    [string]$Subject = $script:DemoClientSubject,
    [int]$ValidDays = 365
  )
  if (-not $Issuer.HasPrivateKey) { throw 'The issuer certificate must include its private key.' }
  $key = [RSA]::Create(2048)
  $request = [CertificateRequest]::new($Subject, $key, [HashAlgorithmName]::SHA256, [RSASignaturePadding]::Pkcs1)
  $request.CertificateExtensions.Add([X509BasicConstraintsExtension]::new($false, $false, 0, $true))
  $request.CertificateExtensions.Add([X509KeyUsageExtension]::new(
      [X509KeyUsageFlags]::DigitalSignature -bor [X509KeyUsageFlags]::KeyEncipherment, $true))
  $usages = [OidCollection]::new()
  [void]$usages.Add([Oid]::new($script:ClientAuthOid))
  $request.CertificateExtensions.Add([X509EnhancedKeyUsageExtension]::new($usages, $false))
  $request.CertificateExtensions.Add([X509SubjectKeyIdentifierExtension]::new($request.PublicKey, $false))
  $request.CertificateExtensions.Add([X509AuthorityKeyIdentifierExtension]::CreateFromCertificate($Issuer, $true, $false))
  $notAfter = [DateTimeOffset]::UtcNow.AddDays($ValidDays)
  $issuerEnd = [DateTimeOffset]$Issuer.NotAfter.ToUniversalTime()
  if ($notAfter -gt $issuerEnd) { $notAfter = $issuerEnd }
  $serial = [byte[]]::new(16)
  [RandomNumberGenerator]::Fill($serial)
  $serial[0] = $serial[0] -band 0x7F
  $certificate = $request.Create($Issuer, [DateTimeOffset]::UtcNow.AddHours(-1), $notAfter, $serial)
  return [RSACertificateExtensions]::CopyWithPrivateKey($certificate, $key)
}

function ConvertTo-DemoPfxBytes {
  # PKCS#12 bytes. Without -IncludePrivateKey only the public certificate is exported (for API Management).
  param([Parameter(Mandatory)][X509Certificate2]$Certificate, [Parameter(Mandatory)][string]$Password, [switch]$IncludePrivateKey)
  if ($IncludePrivateKey) { return $Certificate.Export([X509ContentType]::Pkcs12, $Password) }
  $collection = [X509Certificate2Collection]::new()
  [void]$collection.Add([X509CertificateLoader]::LoadCertificate($Certificate.RawData))
  return $collection.Export([X509ContentType]::Pkcs12, $Password)
}

function Import-DemoPfx {
  # Loads PKCS#12 bytes with a private key usable by the Windows TLS stack (needed to present it as a client cert).
  param([Parameter(Mandatory)][byte[]]$Bytes, [string]$Password = $null)
  return [X509CertificateLoader]::LoadPkcs12($Bytes, $Password, [X509KeyStorageFlags]::Exportable)
}

function Test-DemoIssuedBy {
  # True when the certificate chains to exactly this CA (signature checked, CA trusted only for this call).
  param([Parameter(Mandatory)][X509Certificate2]$Certificate, [Parameter(Mandatory)][X509Certificate2]$Issuer)
  $chain = [X509Chain]::new()
  try {
    $chain.ChainPolicy.TrustMode = [X509ChainTrustMode]::CustomRootTrust
    [void]$chain.ChainPolicy.CustomTrustStore.Add([X509CertificateLoader]::LoadCertificate($Issuer.RawData))
    $chain.ChainPolicy.RevocationMode = [X509RevocationMode]::NoCheck
    $ok = $chain.Build([X509CertificateLoader]::LoadCertificate($Certificate.RawData))
    return $ok -and $chain.ChainElements.Count -eq 2 -and $chain.ChainElements[1].Certificate.Thumbprint -eq $Issuer.Thumbprint
  } finally {
    $chain.Dispose()
  }
}

function Test-DemoClientAuthUsage {
  param([Parameter(Mandatory)][X509Certificate2]$Certificate)
  $eku = $Certificate.Extensions | Where-Object { $_ -is [X509EnhancedKeyUsageExtension] }
  return [bool]($eku -and ($eku.EnhancedKeyUsages | Where-Object { $_.Value -eq $script:ClientAuthOid }))
}

function New-DemoPassword {
  $bytes = [byte[]]::new(24)
  [RandomNumberGenerator]::Fill($bytes)
  return [Convert]::ToBase64String($bytes)
}
