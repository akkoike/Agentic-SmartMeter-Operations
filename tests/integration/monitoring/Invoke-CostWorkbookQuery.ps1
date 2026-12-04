<#
.SYNOPSIS
  T-38 (FR-19, FR-20): run the queries of the cost workbook (infra/modules/workbook.bicep) against the deployed
  workspace and Azure Resource Graph, with the same text and the same substitutions as the workbook. Read-only.

.DESCRIPTION
  The cost queries are infra/workbooks/agent-cost/cost-base.kql followed by cost-by-agent.kql, cost-daily.kql and
  cost-by-launch.kql. The placeholders are filled as the module does: model prices from the defaults
  of infra/main.bicep (compiled with az bicep build), the agent-to-deployment map from src/agentrun/config/agents.json.
  The security queries (security-*.kql) run in Azure Resource Graph for the two resource groups.
  Exit code 1 when no agent has a cost (no launch with tokens in the period) or a query fails.

.EXAMPLE
  ./tests/integration/monitoring/Invoke-CostWorkbookQuery.ps1 -SubscriptionId <id> -Timespan P7D
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)]
  [guid]$SubscriptionId,
  [ValidatePattern('^P')]
  [string]$Timespan = 'P7D',
  [string]$ResourceGroup = ($env:AMA17_RG ?? 'AMA-17-Dev-rg'),
  [string]$MockResourceGroup = ($env:AMA17_MOCK_RG ?? 'AMA-17-Dev-Moc-rg'),
  [string]$WorkspaceName = 'log-ama17-dev-ins-001'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
# The Azure CLI (Python) writes UTF-8; the column values hold Japanese text. Windows consoles may still show the Japanese
# labels (businessUnit) garbled; the query text itself reaches the service intact, so the workbook is not affected.
$env:PYTHONIOENCODING = 'utf-8'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$root = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
$queries = Join-Path $root 'infra\workbooks\agent-cost'

function Invoke-Az([string[]]$Arguments) {
  $out = az @Arguments --subscription $SubscriptionId --only-show-errors 2>$null
  if ($LASTEXITCODE -ne 0) { throw "Azure CLI failed (exit $LASTEXITCODE): az $($Arguments -join ' ')" }
  return $out
}

# Same substitutions as infra/modules/workbook.bicep.
$compiled = New-TemporaryFile
try {
  az bicep build --file (Join-Path $root 'infra\main.bicep') --outfile $compiled --only-show-errors
  if ($LASTEXITCODE -ne 0) { throw 'az bicep build failed' }
  $template = Get-Content -Raw -Encoding utf8 -LiteralPath $compiled | ConvertFrom-Json
} finally {
  Remove-Item -LiteralPath $compiled -ErrorAction SilentlyContinue
}
$prices = $template.parameters.modelPrices.defaultValue
$agents = Get-Content -Raw (Join-Path $root 'src\agentrun\config\agents.json') | ConvertFrom-Json
$agentRows = foreach ($a in $agents.agents.PSObject.Properties) {
  $model = if ($a.Value.PSObject.Properties['model'] -and $a.Value.model) { $a.Value.model } else { $agents.defaults.model }
  "`"$($a.Name)`", `"$model`""
}
$priceRows = foreach ($p in $prices) { "`"$($p.deployment)`", $($p.inputUsdPer1M), $($p.outputUsdPer1M)" }
$base = (Get-Content -Raw -Encoding utf8 (Join-Path $queries 'cost-base.kql')).
  Replace('{{PRICES}}', ($priceRows -join ",`n")).
  Replace('{{AGENT_MODELS}}', ($agentRows -join ",`n"))
$groups = (@($ResourceGroup, $MockResourceGroup) | ForEach-Object { "`"$($_.ToLowerInvariant())`"" }) -join ', '

$workspace = Invoke-Az @('monitor', 'log-analytics', 'workspace', 'show', '-g', $ResourceGroup, '-n', $WorkspaceName, '--query', 'customerId', '-o', 'tsv')
$temp = New-TemporaryFile
try {
  $results = @{}
  foreach ($name in 'cost-by-agent', 'cost-daily', 'cost-by-launch') {
    $text = "$base`n$(Get-Content -Raw -Encoding utf8 (Join-Path $queries "$name.kql"))"
    Set-Content -LiteralPath $temp -Value $text -Encoding utf8NoBOM
    $rows = Invoke-Az @('monitor', 'log-analytics', 'query', '-w', $workspace, '--analytics-query', "@$temp", '--timespan', $Timespan, '-o', 'json') |
      ConvertFrom-Json
    $results[$name] = @($rows)
    Write-Host "== $name ($Timespan): $(@($rows).Count) rows"
    $shown = @($rows) | Select-Object -Property * -ExcludeProperty TableName, businessUnit, tokensPerCall, units
    $shown | Format-Table -AutoSize | Out-String -Width 400 | Write-Host
  }
  foreach ($name in 'security-summary', 'security-recommendations') {
    $text = (Get-Content -Raw -Encoding utf8 (Join-Path $queries "$name.kql")).Replace('{{RESOURCE_GROUPS}}', $groups)
    Set-Content -LiteralPath $temp -Value $text -Encoding utf8NoBOM
    $rows = (Invoke-Az @('graph', 'query', '-q', "@$temp", '--subscriptions', "$SubscriptionId", '--first', '1000', '-o', 'json') | ConvertFrom-Json).data
    Write-Host "== $name : $(@($rows).Count) rows"
    @($rows) | Select-Object -First 30 -Property * -ExcludeProperty portalLink | Format-Table -AutoSize | Out-String -Width 400 | Write-Host
  }
} finally {
  Remove-Item -LiteralPath $temp -ErrorAction SilentlyContinue
}

$priced = @($results['cost-by-agent'] | Where-Object { [double]$_.costUsd -gt 0 })
if (-not $priced) { Write-Host 'NG: no agent has a cost in the period (no launch with tokens, or the price map misses the deployment).'; exit 1 }
$unpriced = @($results['cost-by-agent'] | Where-Object { [long]$_.inputTokens -gt 0 -and ($null -eq $_.costUsd -or -not $_.deployment) })
if ($unpriced) { Write-Host "NG: tokens without a price: $($unpriced.agent -join ', ')"; exit 1 }
Write-Host "OK: cost per agent for $($priced.agent -join ', ')"
