<#
.SYNOPSIS
  Appendix avatar-qa: start or stop the app (Container Apps stop/start; the Azure CLI has no command for it).

.DESCRIPTION
  Stop: the app URL returns 404 (no sign-in page, no session). The other resources keep running
  (AI Search and the registry keep their fixed cost).
  Start: the app serves again (sign-in required). The first request takes tens of seconds while a replica starts.
  -Status  Show the running status only.
#>
[CmdletBinding(DefaultParameterSetName = 'Status')]
param(
  [Parameter(Mandatory)]
  [guid]$SubscriptionId,
  [Parameter(ParameterSetName = 'Start')][switch]$Start,
  [Parameter(ParameterSetName = 'Stop')][switch]$Stop,
  [Parameter(ParameterSetName = 'Status')][switch]$Status
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot\common.ps1"

$appName = Get-RequiredState 'appName' 'Run 2-deploy.ps1 first.'
$url = "https://management.azure.com/subscriptions/$SubscriptionId/resourceGroups/$GroupName/providers/Microsoft.App/containerApps/$appName"
$apiVersion = 'api-version=2025-01-01'

function Get-RunningStatus {
  Invoke-AzChecked @('rest', '--method', 'get', '--url', "$url`?$apiVersion", '--query', 'properties.runningStatus', '--output', 'tsv')
}

if ($Start -or $Stop) {
  $action = if ($Start) { 'start' } else { 'stop' }
  Write-Host "Requesting $action for $appName ..."
  Invoke-AzChecked @('rest', '--method', 'post', '--url', "$url/$action`?$apiVersion") | Out-Null
  $want = if ($Start) { 'Running' } else { 'Stopped' }
  for ($i = 0; $i -lt 30 -and (Get-RunningStatus) -ne $want; $i++) { Start-Sleep -Seconds 10 }
}

$current = Get-RunningStatus
Write-Host "$appName : $current"
if ($current -eq 'Running') { Write-Host "URL: https://$(Get-RequiredState 'appFqdn' 'Run 2-deploy.ps1 first.')" }
