<#
.SYNOPSIS
  Stage 3c (T-29): verify the keys and connections that infra/main.bicep sets with deployAppKeys (AMA17_APP_KEYS=true).

.DESCRIPTION
  Read-only. Keys are written by ARM (listKeys) into Key Vault and the Foundry project connection and never pass
  through this PC; this script only checks their presence and the traffic:
    - Key Vault secrets propapi-review-key and propapi-apim-key exist (metadata only),
    - the APIM named value propapi-apim-key is a Key Vault reference whose last refresh succeeded,
    - the APIM API ama17-proposals (I-05, I-06) has its two operations and belongs to the mock HES product,
    - the Foundry project connection ama17-tools (CustomKeys, target the agent runner) exists,
    - the APIM gateway log shows GET /v1/proposals answered 200 for the mock HES (hespull runs every minute).
  Exit code 1 on failure.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [int]$LookbackMinutes = 30,
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
& (Join-Path $PSScriptRoot '..\predeploy\3a-resource-groups.ps1') @context -Verify

$outputs = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot "..\..\..\.azure\$Env\outputs.json") | ConvertFrom-Json
$group = $env:AMA17_RG ?? 'AMA-17-Dev-rg'
$rg = "/subscriptions/$SubscriptionId/resourceGroups/$group/providers"
$failed = $false
function Check([bool]$Ok, [string]$Message) { if ($Ok) { Write-Host "OK  $Message" } else { Write-Host "NG  $Message"; $script:failed = $true } }
function Get-Arm([string]$Path, [string]$Version) {
  $r = az rest --method get --url "https://management.azure.com$Path`?api-version=$Version" --only-show-errors 2>$null
  if ($LASTEXITCODE -ne 0 -or -not $r) { return $null }
  return $r | ConvertFrom-Json
}

foreach ($secret in 'propapi-review-key', 'propapi-apim-key') {
  Check ([bool](Get-Arm "$rg/Microsoft.KeyVault/vaults/$($outputs.rxKeyVaultName)/secrets/$secret" '2024-11-01')) "Key Vault secret $secret exists"
}
$apim = "$rg/Microsoft.ApiManagement/service/$($outputs.rxApimName)"
$nv = Get-Arm "$apim/namedValues/propapi-apim-key" '2024-05-01'
$kv = if ($nv -and $nv.properties.PSObject.Properties['keyVault']) { $nv.properties.keyVault } else { $null }
Check ($kv -and $kv.secretIdentifier -like '*/secrets/propapi-apim-key' -and $nv.properties.secret) "APIM named value propapi-apim-key is a Key Vault reference"
Check ($kv -and $kv.PSObject.Properties['lastStatus'] -and $kv.lastStatus.code -eq 'Success') "APIM read the key from Key Vault ($(if ($kv -and $kv.PSObject.Properties['lastStatus']) { $kv.lastStatus.code } else { 'no status' }))"
$api = Get-Arm "$apim/apis/ama17-proposals" '2024-05-01'
Check ($api -and $api.properties.path -eq 'v1/proposals' -and $api.properties.subscriptionRequired) 'APIM API ama17-proposals (path v1/proposals, subscription required)'
$ops = @((Get-Arm "$apim/apis/ama17-proposals/operations" '2024-05-01').value | ForEach-Object { "$($_.properties.method) $($_.properties.urlTemplate)" })
Check (('GET /' -in $ops) -and ('POST /{proposalId}/ack' -in $ops)) "operations: $($ops -join ', ')"
$productApis = @((Get-Arm "$apim/products/ama17-mock-hes/apis" '2024-05-01').value | ForEach-Object name)
Check ('ama17-proposals' -in $productApis) "APIs of the mock HES product: $($productApis -join ', ')"
$conn = Get-Arm "$rg/Microsoft.CognitiveServices/accounts/$($outputs.rxFoundryName)/projects/$($outputs.rxFoundryProjectName)/connections/ama17-tools" '2025-06-01'
Check ($conn -and $conn.properties.category -eq 'CustomKeys' -and $conn.properties.target -like "https://$($outputs.rxFuncAgentrunName).azurewebsites.net/*") 'Foundry project connection ama17-tools (CustomKeys, the agent runner)'

$workspace = az resource show --ids $outputs.rxLogAnalyticsId --query properties.customerId -o tsv --only-show-errors
$query = "ApiManagementGatewayLogs | where TimeGenerated > ago($($LookbackMinutes)m) and ApiId == 'ama17-proposals' | summarize n = count() by ResponseCode, Method | order by n desc"
$rows = @(az monitor log-analytics query -w $workspace --analytics-query $query -o json --only-show-errors 2>$null | ConvertFrom-Json)
$ok = @($rows | Where-Object { $_.Method -eq 'GET' -and [int]$_.ResponseCode -eq 200 })
Check ($ok.Count -gt 0) "gateway log, last $LookbackMinutes min: $(($rows | ForEach-Object { "$($_.Method) $($_.ResponseCode) x$($_.n)" }) -join ', ')"
if ($failed) { throw 'Key and connection verification failed. See NG results above.' }
Write-Host 'OK  all checks passed'
