[CmdletBinding()]
param()

# Keys and connection strings must never leave Azure through deployment outputs (D-55 (a), implementation rules).
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$infra = Join-Path $PSScriptRoot '..\..\..\infra'
$pattern = '(?i)\b(listKeys|listConnectionStrings|listAccountSas|listServiceSas|listSecrets)\s*\('

function Find-SecretOutputs([string[]]$Lines) {
  @($Lines | Where-Object { $_ -match '^\s*output\s' -and $_ -match $pattern })
}

$probe = @(Find-SecretOutputs @(
  "output key string = rule.listKeys().primaryKey",
  "output name string = rule.name"
))
if ($probe.Count -ne 1) { throw 'Detector does not flag a listKeys() output.' }
Write-Host 'PASS detector flags listKeys() outputs'

$files = @(Get-ChildItem -LiteralPath $infra -Recurse -Filter '*.bicep')
if ($files.Count -eq 0) { throw 'No Bicep files found.' }
$hits = foreach ($f in $files) {
  foreach ($line in Find-SecretOutputs (Get-Content -LiteralPath $f.FullName)) { "$($f.Name): $($line.Trim())" }
}
if ($hits) { throw "Bicep outputs expose keys:`n$($hits -join "`n")" }
Write-Host "PASS no key outputs in $($files.Count) Bicep files"

$eh = Get-Content -Raw -LiteralPath (Join-Path $infra 'modules\event-hubs.bicep')
if ($eh -notmatch "(?s)authorizationRules@[^']+'\s*=\s*\{.*?rights:\s*\[\s*'Listen'\s*\]") {
  throw 'event-hubs.bicep must define a Listen-only authorization rule.'
}
if ($eh -match "(?i)namespaces/authorizationRules@") { throw 'event-hubs.bicep must not add namespace-level rules.' }
Write-Host 'PASS Event Hubs defines only a Listen-only hub rule'

# Defender for Cloud "Key Vault secrets should have an expiration date": every secret written by Bicep carries one.
$secretBlocks = foreach ($f in $files) {
  $text = Get-Content -Raw -LiteralPath $f.FullName
  foreach ($m in [regex]::Matches($text, "(?s)resource\s+(\w+)\s+'Microsoft\.KeyVault/vaults/secrets@[^']+'\s*=.*?\n\}")) {
    [pscustomobject]@{ Name = "$($f.Name)/$($m.Groups[1].Value)"; HasExpiry = $m.Value -match 'attributes:\s*\{[^}]*\bexp:\s*\S' }
  }
}
if (@($secretBlocks).Count -eq 0) { throw 'No Key Vault secrets found in the Bicep files (detector broken?).' }
$noExpiry = @($secretBlocks | Where-Object { -not $_.HasExpiry } | ForEach-Object Name)
if ($noExpiry) { throw "Key Vault secrets without an expiry: $($noExpiry -join ', ')" }
Write-Host "PASS all $(@($secretBlocks).Count) Key Vault secrets in Bicep have an expiry"
Write-Host 'PASS 4 tests'
