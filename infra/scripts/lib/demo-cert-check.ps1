# Certificate checks of the demo PKI (T-33; 04 D-52). Dot-source this file together with demo-pki.ps1. No Azure
# dependency, so the unit tests feed it certificates made on the spot.

using namespace System.Security.Cryptography.X509Certificates

function ConvertTo-NormalThumbprint {
  param([string]$Thumbprint)
  return (([string]$Thumbprint) -replace '[^0-9A-Fa-f]', '').ToUpperInvariant()
}

function Test-DemoCertificateState {
  # One result per check: the demo CA and the client certificate exist and stay valid after -ValidAfter (the end of the
  # presentation day, UTC), the client certificate chains to the CA and allows client authentication, and the APIM
  # named value mock-hes-client-thumbprint pins exactly the client certificate held in the mock Key Vault.
  param(
    [X509Certificate2]$Ca,
    [X509Certificate2]$Client,
    [string]$PinnedThumbprint,
    [Parameter(Mandatory)][datetime]$ValidAfter
  )
  $limit = $ValidAfter.ToUniversalTime()
  $results = [System.Collections.Generic.List[object]]::new()
  function Add([bool]$Ok, [string]$Message) { $results.Add([pscustomobject]@{ Ok = $Ok; Message = $Message }) }
  Add ([bool]$Ca) 'demo CA ama17-demo-ca exists in the mock Key Vault'
  if ($Ca) {
    Add ($Ca.NotAfter.ToUniversalTime() -gt $limit) ("demo CA valid until {0:yyyy-MM-dd HH:mm} UTC (needed after {1:yyyy-MM-dd HH:mm} UTC)" -f $Ca.NotAfter.ToUniversalTime(), $limit)
  }
  Add ([bool]$Client) 'client certificate ama17-mock-hes-client exists in the mock Key Vault'
  if ($Client) {
    Add ($Client.NotAfter.ToUniversalTime() -gt $limit) ("client certificate valid until {0:yyyy-MM-dd HH:mm} UTC (needed after {1:yyyy-MM-dd HH:mm} UTC)" -f $Client.NotAfter.ToUniversalTime(), $limit)
    Add ($Client.NotBefore.ToUniversalTime() -le [datetime]::UtcNow) ("client certificate valid from {0:yyyy-MM-dd HH:mm} UTC" -f $Client.NotBefore.ToUniversalTime())
    Add (Test-DemoClientAuthUsage -Certificate $Client) 'client certificate allows client authentication'
    if ($Ca) { Add (Test-DemoIssuedBy -Certificate $Client -Issuer $Ca) 'client certificate chains to the demo CA' }
  }
  $pinned = ConvertTo-NormalThumbprint $PinnedThumbprint
  $actual = if ($Client) { ConvertTo-NormalThumbprint $Client.Thumbprint } else { '' }
  Add ($pinned -and $actual -and $pinned -eq $actual) ("APIM named value mock-hes-client-thumbprint {0} equals the Key Vault client certificate thumbprint {1}" -f
    $(if ($pinned) { $pinned } else { '(empty)' }), $(if ($actual) { $actual } else { '(none)' }))
  return $results.ToArray()
}
