[CmdletBinding()]
param()
# T-33 (04 D-52): the certificate checks of demo-certs.ps1 -Verify find a pinned thumbprint that differs from the client
# certificate in Key Vault, certificates that expire before the presentation, and a client certificate of another CA.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repo = Join-Path $PSScriptRoot '..\..\..'
. (Join-Path $repo 'infra\scripts\lib\demo-pki.ps1')
. (Join-Path $repo 'infra\scripts\lib\demo-cert-check.ps1')

$count = 0
function Assert-True([bool]$Condition, [string]$Name) { if (-not $Condition) { throw "FAIL $Name" }; Write-Host "PASS $Name"; $script:count++ }
function Failed($Results) { @($Results | Where-Object { -not $_.Ok } | ForEach-Object Message) }

$deadline = [datetime]::new(2027, 1, 11, 0, 0, 0, [DateTimeKind]::Utc)  # end of the presentation day 2027-01-10
$ca = New-DemoCaCertificate  # until 2027-06-30
$client = New-DemoClientCertificate -Issuer $ca -ValidDays 365

$ok = Test-DemoCertificateState -Ca $ca -Client $client -PinnedThumbprint $client.Thumbprint -ValidAfter $deadline
Assert-True (-not (Failed $ok)) 'valid CA and client certificate with the pinned thumbprint pass every check'
$spaced = ($client.Thumbprint.ToLowerInvariant() -split '(..)' | Where-Object { $_ }) -join ' '
Assert-True (-not (@(Failed (Test-DemoCertificateState -Ca $ca -Client $client -PinnedThumbprint $spaced -ValidAfter $deadline)))) 'a pinned thumbprint in lower case with spaces is the same thumbprint'

$other = New-DemoClientCertificate -Issuer $ca
$mismatch = @(Failed (Test-DemoCertificateState -Ca $ca -Client $client -PinnedThumbprint $other.Thumbprint -ValidAfter $deadline))
Assert-True ($mismatch.Count -eq 1 -and $mismatch[0] -match 'mock-hes-client-thumbprint' -and $mismatch[0] -match $other.Thumbprint) 'a named value pinning another certificate is detected'
Assert-True ((@(Failed (Test-DemoCertificateState -Ca $ca -Client $client -PinnedThumbprint '' -ValidAfter $deadline))).Count -eq 1) 'an empty named value is detected'
$missing = @(Failed (Test-DemoCertificateState -Ca $ca -Client $null -PinnedThumbprint $client.Thumbprint -ValidAfter $deadline))
Assert-True (@($missing -match 'exists').Count -eq 1) 'a missing client certificate is detected'

$short = New-DemoClientCertificate -Issuer $ca -ValidDays 30
$expiring = @(Failed (Test-DemoCertificateState -Ca $ca -Client $short -PinnedThumbprint $short.Thumbprint -ValidAfter $deadline))
Assert-True ($expiring.Count -eq 1 -and $expiring[0] -match 'client certificate valid until') 'a client certificate that expires before the presentation is detected'

$shortCa = New-DemoCaCertificate -NotAfter ([DateTimeOffset]::new(2027, 1, 5, 0, 0, 0, [TimeSpan]::Zero))
$capped = New-DemoClientCertificate -Issuer $shortCa
$caFails = @(Failed (Test-DemoCertificateState -Ca $shortCa -Client $capped -PinnedThumbprint $capped.Thumbprint -ValidAfter $deadline))
Assert-True (($caFails -match 'demo CA valid until').Count -eq 1 -and ($caFails -match 'client certificate valid until').Count -eq 1) 'a CA that expires before the presentation (and the client it caps) are detected'

$rogueCa = New-DemoCaCertificate
$rogue = New-DemoClientCertificate -Issuer $rogueCa
$chain = @(Failed (Test-DemoCertificateState -Ca $ca -Client $rogue -PinnedThumbprint $rogue.Thumbprint -ValidAfter $deadline))
Assert-True ($chain.Count -eq 1 -and $chain[0] -match 'chains to the demo CA') 'a client certificate of another CA with the same name is detected'

# demo-certs.ps1 reads only public data: no private key download (secret show) and no key output.
$text = Get-Content -Raw -LiteralPath (Join-Path $repo 'infra\scripts\ops\demo-certs.ps1')
Assert-True ($text -match 'keyvault certificate show' -and $text -notmatch 'keyvault secret show' -and $text -match 'mock-hes-client-thumbprint') 'demo-certs.ps1 reads the public certificates and the named value only'
Assert-True ($text -match "\[datetime\]\`$PresentationDate = '2027-01-10'") 'the presentation date 2027-01-10 is the default (a parameter)'
Write-Host "PASS $count tests"
