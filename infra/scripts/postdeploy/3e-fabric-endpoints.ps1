<#
.SYNOPSIS
  Stage 3e (T-28): write the Fabric endpoints the apps connect to into .azure/<env>/fabric.json (Git-ignored), so
  infra/scripts/3a-deploy.ps1 can pass them to the app settings.

.DESCRIPTION
  Read-only on Fabric. Values (not secrets): the SQL analytics endpoint of lh_ama17 and its database name, the query
  URI of the Eventhouse and the item ID of the KQL database kqldb_ama17 (the Kusto database name; 06 T-62).
  (none)   Read Fabric and write the file.
  -Verify  Read Fabric and compare with the file. Exit code 1 on a difference.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [string]$WorkspaceName = 'ws-ama17-dev-inc',
  [string]$LakehouseName = 'lh_ama17',
  [string]$DatabaseName = 'kqldb_ama17',
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
& (Join-Path $PSScriptRoot '..\predeploy\3a-resource-groups.ps1') @context -Verify

$path = Join-Path $PSScriptRoot "..\..\..\.azure\$Env\fabric.json"
$fabric = 'https://api.fabric.microsoft.com/v1'
$token = az account get-access-token --resource https://api.fabric.microsoft.com --query accessToken -o tsv --only-show-errors
if ($LASTEXITCODE -ne 0 -or -not $token) { throw 'Cannot get a Fabric token.' }
$headers = @{ Authorization = 'Bearer ' + $token }

function Get-Fabric([string]$Path) { Invoke-RestMethod -Uri "$fabric/$Path" -Headers $headers -TimeoutSec 120 }

$workspace = @((Get-Fabric 'workspaces').value | Where-Object displayName -eq $WorkspaceName) | Select-Object -First 1
if (-not $workspace) { throw "Workspace $WorkspaceName not found." }
$lakehouse = @((Get-Fabric "workspaces/$($workspace.id)/lakehouses").value | Where-Object displayName -eq $LakehouseName) | Select-Object -First 1
$database = @((Get-Fabric "workspaces/$($workspace.id)/kqlDatabases").value | Where-Object displayName -eq $DatabaseName) | Select-Object -First 1
if (-not $lakehouse -or -not $database) { throw "$LakehouseName or $DatabaseName not found in $WorkspaceName." }
$current = [ordered]@{
  workspaceId = $workspace.id
  lakehouseSqlEndpoint = $lakehouse.properties.sqlEndpointProperties.connectionString
  lakehouseDatabase = $LakehouseName
  eventhouseUri = $database.properties.queryServiceUri
  eventhouseDatabase = $database.id
}
if ($Verify) {
  $saved = if (Test-Path -LiteralPath $path) { Get-Content -Raw -LiteralPath $path | ConvertFrom-Json -AsHashtable } else { @{} }
  $diff = @($current.Keys | Where-Object { $saved[$_] -ne $current[$_] })
  if ($diff) { throw "fabric.json differs from Fabric: $($diff -join ', '). Run without -Verify." }
  Write-Host "OK  fabric.json matches Fabric ($($current.Keys.Count) values)"
  return
}
New-Item -ItemType Directory -Force -Path (Split-Path $path) | Out-Null
$current | ConvertTo-Json | Set-Content -LiteralPath $path
Write-Host "Saved the Fabric endpoints to $path (read by 3a-deploy.ps1)."
