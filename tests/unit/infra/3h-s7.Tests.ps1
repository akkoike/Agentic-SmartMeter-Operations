[CmdletBinding()]
param()

# T-91 (T-87, 04 D-86 (c)): 3h-s7.ps1 checks who may start S7 by the app role (Vigilance.Approver from
# src/shared/roles.json) instead of the retired AMA17_ADMIN_IDS. Azure and Microsoft Graph are faked (no Azure call).
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
# The tests expect the default resource group names; ignore AMA17_RG / AMA17_MOCK_RG from environment.local.ps1.
Remove-Item Env:AMA17_RG, Env:AMA17_MOCK_RG -ErrorAction Ignore
$target = Join-Path $PSScriptRoot '..\..\..\infra\scripts\postdeploy\3h-s7.ps1'
$context = @{
  SubscriptionId = '00000000-0000-0000-0000-000000000001'
  ExpectedTenantId = '00000000-0000-0000-0000-000000000002'
  ExpectedAccount = 'operator@example.test'
  Env = 'unittest'
}
$tags = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '..\..\..\infra\tags.json') | ConvertFrom-Json -AsHashtable
$tags.SecurityControl = 'Ignore'
$tags.CostControl = 'Ignore'
$roleId = '33333333-3333-3333-3333-333333333333'

function Reset-State {
  $global:AMA17S7TestState = @{
    Settings = @(@{ n = 'AMA17_AGENTRUN_URL'; v = 'https://func-agentrun.azurewebsites.net/api' }, @{ n = 'AMA17_AGENTRUN_KEY_SECRET'; v = 'agentrun-review-key' },
      @{ n = 'AMA17_ROLE_SWITCH'; v = 'true' })
    AppRoles = @(@{ id = $roleId; value = 'Vigilance.Approver'; isEnabled = $true; allowedMemberTypes = @('User') })
    Assignments = @(@{ appRoleId = $roleId; principalType = 'User'; principalId = '00000000-0000-0000-0000-0000000000aa' })
  }
}

function Get-Content {
  param([switch]$Raw, [string]$LiteralPath, [string]$Path)
  if ($LiteralPath -and $LiteralPath.EndsWith('\outputs.json')) {
    return (@{ rxReviewAppName = 'app-review'; rxFuncAgentrunName = 'func-agentrun'; rxKeyVaultName = 'kv-test'; rxFuncPropapiName = 'func-propapi' } | ConvertTo-Json)
  }
  return Microsoft.PowerShell.Management\Get-Content @PSBoundParameters
}

function az {
  $arguments = [string[]]$args
  $state = $global:AMA17S7TestState
  $global:LASTEXITCODE = 0
  switch ($arguments[0..1] -join ' ') {
    'account show' {
      return @{ id = '00000000-0000-0000-0000-000000000001'; tenantId = '00000000-0000-0000-0000-000000000002'
        user = @{ type = 'user'; name = 'operator@example.test' } } | ConvertTo-Json
    }
    'group exists' { return 'true' }
    'group show' {
      $name = $arguments[[Array]::IndexOf($arguments, '--name') + 1]
      return @{ location = if ($name -eq 'AMA-17-Dev-rg') { 'southindia' } else { 'centralindia' }; tags = $tags } | ConvertTo-Json
    }
    'webapp config' { return ConvertTo-Json -InputObject @($state.Settings) }
    'resource show' { return 'agentrun-review-key' }
    'ad app' { return ConvertTo-Json -Depth 5 -InputObject @(@{ appId = 'app-1'; appRoles = @($state.AppRoles) }) }
    'ad sp' { return ConvertTo-Json -InputObject @(@{ id = 'sp-1'; appId = 'app-1' }) }
    'rest --method' {
      if ($arguments[2] -ne 'get') { throw '3h-s7.ps1 -Verify must only read.' }
      return @{ value = @($state.Assignments) } | ConvertTo-Json -Depth 5
    }
    'monitor log-analytics' { return 'workspace-id' }
    default { throw "Unexpected CLI command: $($arguments -join ' ')" }
  }
}

function Assert-Fails([scriptblock]$Setup) {
  Reset-State
  & $Setup
  $caught = $null
  try { & $target @context -Verify 6>&1 | Out-Null } catch { $caught = $_ }
  if (-not $caught -or $caught.Exception.Message -notlike '*S7 verification failed*') { throw "Expected the S7 check to fail; got $caught" }
}

Reset-State
$shown = & $target @context -Verify 6>&1 | Out-String
if ($shown -notmatch 'OK  S7 launch role Vigilance\.Approver on ama17-review-unittest : defined, 1 user\(s\) assigned' -or
  $shown -notmatch 'OK  review screen has no retired AMA17_ADMIN_IDS') { throw "Verify: $shown" }
Write-Host 'PASS -Verify accepts the Vigilance.Approver app role held by a user, without object ID lists'
Assert-Fails { $global:AMA17S7TestState.Settings += @{ n = 'AMA17_ADMIN_IDS'; v = '00000000-0000-0000-0000-0000000000aa' } }
Write-Host 'PASS retired AMA17_ADMIN_IDS rejected'
Assert-Fails { $global:AMA17S7TestState.AppRoles = @() }
Assert-Fails { $global:AMA17S7TestState.AppRoles[0].allowedMemberTypes = @('Application') }
Write-Host 'PASS missing or non-user S7 launch role rejected'
Assert-Fails { $global:AMA17S7TestState.Assignments = @() }
Write-Host 'PASS S7 launch role held by nobody rejected'
$plan = & $target @context -Plan 6>&1 | Out-String
if ($plan -match 'AMA17_REVIEW_ADMINS|AMA17_ADMIN_IDS|High-loss areas' -or $plan -notmatch 'Vigilance\.Approver' -or $plan -notmatch '3c-easyauth-app\.ps1') {
  throw "Plan: $plan"
}
Write-Host 'PASS -Plan names the app role and 3c-easyauth-app.ps1, not the object ID lists'
Write-Host 'PASS 5 tests'
