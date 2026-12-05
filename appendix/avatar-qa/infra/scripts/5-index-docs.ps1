<#
.SYNOPSIS
  Appendix avatar-qa, step 5: (re)build the AI Search index from the repository's publishable Markdown files.

.DESCRIPTION
  Runs indexing/build_index.py with the endpoints saved by 2-deploy.ps1. Uses the operator's Entra ID (az login):
  Search Index Data Contributor, Search Service Contributor and Cognitive Services OpenAI User (granted by Bicep).
  Run again whenever the documents listed in app/sources.json change.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot\common.ps1"

$python = Join-Path $AvatarDir '.venv\Scripts\python.exe'
if (-not (Test-Path -LiteralPath $python)) { throw "Python venv not found: $python (see README: python -m venv .venv; pip install -r indexing/requirements.txt)" }

$searchEndpoint = Get-RequiredState 'searchEndpoint' 'Run 2-deploy.ps1 first.'
$embeddingEndpoint = Get-RequiredState 'embeddingEndpoint' 'Run 2-deploy.ps1 first.'
$deployment = Get-RequiredState 'embeddingDeployment' 'Run 2-deploy.ps1 first.'
$index = Get-RequiredState 'searchIndex' 'Run 2-deploy.ps1 first.'

& $python (Join-Path $AvatarDir 'indexing\build_index.py') --search-endpoint $searchEndpoint `
  --embedding-endpoint $embeddingEndpoint --deployment $deployment --index $index
if ($LASTEXITCODE -ne 0) { throw 'Index build failed.' }
