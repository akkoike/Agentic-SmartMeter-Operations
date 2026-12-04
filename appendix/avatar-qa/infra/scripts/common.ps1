# Shared helpers for the appendix avatar-qa scripts. Dot-source: . "$PSScriptRoot\common.ps1"
# State (deployment outputs, image, sign-in client ID; no secrets) lives in appendix/avatar-qa/.azure/state.json (Git-ignored).

$script:AvatarDir = Resolve-Path (Join-Path $PSScriptRoot '..\..')
$script:StatePath = Join-Path $script:AvatarDir '.azure\state.json'
$script:GroupName = $env:AMA17_APPENDIX_RG ?? 'AMA-17-Dev-appendix-rg'

function Get-AvatarState {
  if (Test-Path -LiteralPath $script:StatePath) { return Get-Content -Raw -LiteralPath $script:StatePath | ConvertFrom-Json -AsHashtable }
  return @{}
}

function Save-AvatarState([hashtable]$Values) {
  $state = Get-AvatarState
  foreach ($k in $Values.Keys) { $state[$k] = $Values[$k] }
  New-Item -ItemType Directory -Force -Path (Split-Path $script:StatePath) | Out-Null
  $state | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $script:StatePath -Encoding utf8
}

function Get-RequiredState([string]$Key, [string]$Hint) {
  $state = Get-AvatarState
  if (-not $state.ContainsKey($Key) -or -not $state[$Key]) { throw "$Key is not in $script:StatePath. $Hint" }
  return $state[$Key]
}

function Invoke-AzChecked([string[]]$Arguments) {
  $result = az @Arguments --only-show-errors
  if ($LASTEXITCODE -ne 0) { throw "Azure CLI failed: az $($Arguments -join ' ')" }
  return $result
}
