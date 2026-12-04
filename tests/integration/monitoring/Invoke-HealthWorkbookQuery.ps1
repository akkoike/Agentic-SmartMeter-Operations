<#
.SYNOPSIS
  T-74 (NFR-07, R-13): run the queries of the health workbook (infra/modules/health-workbook.bicep) against the deployed
  workspace, Azure Resource Graph and the Resource Health API, with the same text and substitutions as the workbook.
  Read-only.

.DESCRIPTION
  Log Analytics: infra/workbooks/health/pipeline-stages.kql, ingest-timeline.kql, errors-apim.kql, errors-app.kql,
  errors-azure.kql and proposals-flow.kql. Azure Resource Graph: fabric-capacity.kql and service-health.kql. Resource
  Health: the same REST call as the workbook's Azure Resource Manager query (availabilityStatuses of each resource group,
  $top=100 so that one page holds every resource).
  Exit code 1 when a query fails, when Resource Health returns no resource, or when stage 1 of the data path has no row.

.EXAMPLE
  ./tests/integration/monitoring/Invoke-HealthWorkbookQuery.ps1 -SubscriptionId <id> -Timespan P1D
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)]
  [guid]$SubscriptionId,
  [ValidatePattern('^P')]
  [string]$Timespan = 'P1D',
  [string]$ResourceGroup = ($env:AMA17_RG ?? 'AMA-17-Dev-rg'),
  [string]$MockResourceGroup = ($env:AMA17_MOCK_RG ?? 'AMA-17-Dev-Moc-rg'),
  [string]$WorkspaceName = 'log-ama17-dev-ins-001',
  [string[]]$Regions = @('South India', 'Central India')
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$env:PYTHONIOENCODING = 'utf-8'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$root = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
$queries = Join-Path $root 'infra\workbooks\health'
$failed = [System.Collections.Generic.List[string]]::new()

function Invoke-Az([string[]]$Arguments) {
  $out = az @Arguments --subscription $SubscriptionId --only-show-errors 2>$null
  if ($LASTEXITCODE -ne 0) { throw "Azure CLI failed (exit $LASTEXITCODE): az $($Arguments -join ' ')" }
  return $out
}

function Show([string]$Name, $Rows) {
  Write-Host "== $Name ($Timespan): $(@($Rows).Count) rows"
  @($Rows) | Select-Object -First 30 -Property * -ExcludeProperty TableName | Format-Table -AutoSize | Out-String -Width 400 |
    Write-Host
}

# Same substitutions as infra/modules/health-workbook.bicep.
$groups = (@($ResourceGroup, $MockResourceGroup) | ForEach-Object { "`"$($_.ToLowerInvariant())`"" }) -join ', '
$regionList = ($Regions | ForEach-Object { "`"$_`"" }) -join ', '
function Read-Query([string]$Name) {
  (Get-Content -Raw -Encoding utf8 (Join-Path $queries "$Name.kql")).Replace('{{RESOURCE_GROUPS}}', $groups).Replace('{{REGIONS}}', $regionList)
}

$workspace = Invoke-Az @('monitor', 'log-analytics', 'workspace', 'show', '-g', $ResourceGroup, '-n', $WorkspaceName, '--query', 'customerId', '-o', 'tsv')
$temp = New-TemporaryFile
$results = @{}
try {
  foreach ($name in 'pipeline-stages', 'ingest-timeline', 'errors-apim', 'errors-app', 'errors-azure', 'proposals-flow') {
    Set-Content -LiteralPath $temp -Value (Read-Query $name) -Encoding utf8NoBOM
    try {
      $rows = @(Invoke-Az @('monitor', 'log-analytics', 'query', '-w', $workspace, '--analytics-query', "@$temp", '--timespan', $Timespan, '-o', 'json') |
        ConvertFrom-Json)
      $results[$name] = $rows
      if ($name -eq 'ingest-timeline') { Show $name ($rows | Group-Object series | ForEach-Object { [pscustomobject]@{ series = $_.Name; bins = $_.Count } }) }
      else { Show $name $rows }
    } catch { $failed.Add("$name ($($_.Exception.Message))") }
  }
  foreach ($name in 'fabric-capacity', 'service-health') {
    Set-Content -LiteralPath $temp -Value (Read-Query $name) -Encoding utf8NoBOM
    try {
      $rows = @((Invoke-Az @('graph', 'query', '-q', "@$temp", '--first', '100', '-o', 'json') | ConvertFrom-Json).data)
      $results[$name] = $rows
      Show $name $rows
    } catch { $failed.Add("$name ($($_.Exception.Message))") }
  }
} finally {
  Remove-Item -LiteralPath $temp -ErrorAction SilentlyContinue
}

# Resource Health: the workbook calls this path through its Azure Resource Manager query type.
$health = foreach ($group in $ResourceGroup, $MockResourceGroup) {
  $path = "/subscriptions/$SubscriptionId/resourceGroups/$group/providers/Microsoft.ResourceHealth/availabilityStatuses"
  $answer = Invoke-Az @('rest', '--method', 'get', '--url', "https://management.azure.com$path", '--url-parameters', 'api-version=2025-05-01', '$top=100', '-o', 'json') |
    ConvertFrom-Json
  if ($answer.PSObject.Properties['nextLink'] -and $answer.nextLink) { $failed.Add("resource-health $group (more than one page)") }
  foreach ($v in $answer.value) {
    $parts = $v.id -split '/'
    [pscustomobject]@{ resourceGroup = $group; type = "$($parts[6])/$($parts[7])"; name = $parts[8]; state = $v.properties.availabilityState }
  }
}
Show 'resource-health' ($health | Sort-Object state, resourceGroup, name)

if (-not @($health).Count) { $failed.Add('resource-health (no resource)') }
$stage1 = @($results['pipeline-stages'] | Where-Object { $_ -and $_.stage -like '1 *' -and $_.lastSeen })
if (-not $stage1.Count) { $failed.Add('pipeline-stages (stage 1 has no activity in the period)') }
if ($failed.Count) {
  Write-Host "FAILED: $($failed -join '; ')"
  exit 1
}
Write-Host 'OK: every query of the health workbook ran.'
