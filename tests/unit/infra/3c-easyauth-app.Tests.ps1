[CmdletBinding()]
param()

# T-91 (04 D-86 (b)(h)(j)): 3c-easyauth-app.ps1 adds the seven app roles (User) to the review app registration and
# assigns them to the signed-in user, idempotently, with -Plan / -Verify, and changes nothing when the signed-in user does
# not own the registration and the service principal. Microsoft Entra is replaced by an in-memory fake (no Azure call).
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
# The tests expect the default resource group names; ignore AMA17_RG / AMA17_MOCK_RG from environment.local.ps1.
Remove-Item Env:AMA17_RG, Env:AMA17_MOCK_RG -ErrorAction Ignore
$target = Join-Path $PSScriptRoot '..\..\..\infra\scripts\postdeploy\3c-easyauth-app.ps1'
$context = @{
  SubscriptionId = '00000000-0000-0000-0000-000000000001'
  ExpectedTenantId = '00000000-0000-0000-0000-000000000002'
  ExpectedAccount = 'operator@example.test'
  Env = 'unittest'
}
$me = '00000000-0000-0000-0000-0000000000aa'
# Expected values copied from 04 D-86 (b), not derived from src/shared/roles.json (the script reads that file).
$d86Roles = @('ControlRoom.Approver', 'HeadEnd.Operator', 'Field.Dispatcher', 'EnergyAudit.Approver', 'Vigilance.Approver',
  'Collections.Approver', 'ConsumerProtection.Admin')
$tags = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '..\..\..\infra\tags.json') | ConvertFrom-Json -AsHashtable
$tags.SecurityControl = 'Ignore'
$tags.CostControl = 'Ignore'

function Reset-State {
  $global:AMA17EasyAuthTestState = @{
    App = @{
      appId = '00000000-0000-0000-0000-0000000000a1'; id = 'obj-app'; signInAudience = 'AzureADMyOrg'
      web = @{ redirectUris = @('https://app-review.test/.auth/login/aad/callback'); implicitGrantSettings = @{ enableIdTokenIssuance = $true } }
      passwordCredentials = @(); keyCredentials = @(); appRoles = @()
    }
    Sp = @{ id = '00000000-0000-0000-0000-0000000000b1'; appId = '00000000-0000-0000-0000-0000000000a1' }
    Fics = @(@{ id = 'fic-1'; name = 'ama17-review-managed-identity'; subject = 'mi-review'; audiences = @('api://AzureADTokenExchange')
        issuer = 'https://login.microsoftonline.com/00000000-0000-0000-0000-000000000002/v2.0' })
    AppOwners = @($me)
    SpOwners = @($me)
    Assignments = [System.Collections.Generic.List[object]]::new()
    ExposeAfter = 0     # number of 'ad sp show' reads before the service principal lists new roles
    SpShows = 0
    Writes = [System.Collections.Generic.List[string]]::new()
    Saved = $null
  }
}

function Test-Path {
  param([string]$LiteralPath, [string]$Path)
  if ($LiteralPath.EndsWith('\outputs.json')) { return $true }
  if ($LiteralPath.EndsWith('\easyauth.json')) { return $false }
  return Microsoft.PowerShell.Management\Test-Path @PSBoundParameters
}

function Get-Content {
  param([switch]$Raw, [string]$LiteralPath, [string]$Path)
  if ($LiteralPath -and $LiteralPath.EndsWith('\outputs.json')) {
    return (@{ rxReviewAppHostName = 'app-review.test'; rxReviewAuthIdentityPrincipalId = 'mi-review' } | ConvertTo-Json)
  }
  return Microsoft.PowerShell.Management\Get-Content @PSBoundParameters
}

function Set-Content {
  param([string]$LiteralPath, [string]$Encoding, [Parameter(ValueFromPipeline)]$Value)
  begin { $lines = [System.Collections.Generic.List[object]]::new() }
  process { $lines.Add($Value) }
  end {
    if ($LiteralPath.EndsWith('\easyauth.json')) { $global:AMA17EasyAuthTestState.Saved = ($lines -join "`n") | ConvertFrom-Json; return }
    if ($Encoding) { $lines | Microsoft.PowerShell.Management\Set-Content -LiteralPath $LiteralPath -Encoding $Encoding }
    else { $lines | Microsoft.PowerShell.Management\Set-Content -LiteralPath $LiteralPath }
  }
}

function New-Item {
  param([string]$ItemType, [switch]$Force, [string]$Path)
  if ($ItemType -eq 'Directory' -and $Path -like '*\.azure\unittest') { return }
  return Microsoft.PowerShell.Management\New-Item @PSBoundParameters
}

function Start-Sleep { param([int]$Seconds) }

function Read-BodyFile([string[]]$Arguments, [string]$Name) {
  $file = $Arguments[[Array]::IndexOf($Arguments, $Name) + 1].TrimStart('@')
  return Microsoft.PowerShell.Management\Get-Content -Raw -LiteralPath $file | ConvertFrom-Json -AsHashtable
}

function az {
  $arguments = [string[]]$args
  $state = $global:AMA17EasyAuthTestState
  $global:LASTEXITCODE = 0
  $command = $arguments[0..1] -join ' '
  switch ($command) {
    'account show' {
      return @{ id = '00000000-0000-0000-0000-000000000001'; tenantId = '00000000-0000-0000-0000-000000000002'
        user = @{ type = 'user'; name = 'operator@example.test' } } | ConvertTo-Json
    }
    'group exists' { return 'true' }
    'group show' {
      $name = $arguments[[Array]::IndexOf($arguments, '--name') + 1]
      return @{ location = if ($name -eq 'AMA-17-Dev-rg') { 'southindia' } else { 'centralindia' }; tags = $tags } | ConvertTo-Json
    }
    'ad signed-in-user' { return $me }
    'ad app' {
      $sub = $arguments[2..3] -join ' '
      if ($arguments[2] -eq 'list') { return ConvertTo-Json -Depth 8 -InputObject @($state.App) }
      if ($sub -eq 'owner list') { return ConvertTo-Json -InputObject @($state.AppOwners) }
      if ($sub -eq 'federated-credential list') { return ConvertTo-Json -Depth 5 -InputObject @($state.Fics) }
      if ($arguments[2] -eq 'update' -and $arguments -contains '--app-roles') {
        $state.Writes.Add('app roles')
        $state.App.appRoles = @(Read-BodyFile $arguments '--app-roles')
        return
      }
      $state.Writes.Add("ad app $($arguments[2])")
      return
    }
    'ad sp' {
      $sub = $arguments[2..3] -join ' '
      if ($arguments[2] -eq 'list') { return ConvertTo-Json -InputObject @($state.Sp) }
      if ($sub -eq 'owner list') { return ConvertTo-Json -InputObject @($state.SpOwners) }
      if ($arguments[2] -eq 'show') {
        $state.SpShows++
        $ids = if ($state.SpShows -gt $state.ExposeAfter) { @($state.App.appRoles | ForEach-Object { $_.id }) } else { @() }
        return ConvertTo-Json -InputObject $ids
      }
      $state.Writes.Add("ad sp $($arguments[2])")
      return
    }
    'rest --method' {
      $url = $arguments[[Array]::IndexOf($arguments, '--url') + 1]
      if ($url -notlike "https://graph.microsoft.com/v1.0/servicePrincipals/$($state.Sp.id)/appRoleAssignedTo") { throw "Unexpected Graph URL $url" }
      if ($arguments[2] -eq 'get') { return @{ value = @($state.Assignments) } | ConvertTo-Json -Depth 5 }
      if ($arguments[2] -eq 'post') {
        $body = Read-BodyFile $arguments '--body'
        if ($body.resourceId -ne $state.Sp.id) { throw 'the assignment must be on the review service principal.' }
        $state.Writes.Add("assign $($body.appRoleId)")
        $state.Assignments.Add(@{ principalId = $body.principalId; appRoleId = $body.appRoleId; principalType = 'User' })
        return
      }
      throw 'Unexpected Graph method.'
    }
    default { throw "Unexpected CLI command: $($arguments -join ' ')" }
  }
}

function Invoke-Target([hashtable]$Extra = @{}) { & $target @context @Extra 6>&1 | Out-String }

function Assert-Fails([hashtable]$Extra, [string]$Pattern) {
  $caught = $null
  try { Invoke-Target $Extra | Out-Null } catch { $caught = $_ }
  if (-not $caught -or $caught.Exception.Message -notlike $Pattern) { throw "Expected $Pattern; got $caught" }
}

# The table the script reads holds the seven values of 04 D-86 (b).
$table = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '..\..\..\src\shared\roles.json') | ConvertFrom-Json
if ((@($table.roles.PSObject.Properties.Name | Sort-Object) -join ',') -ne (@($d86Roles | Sort-Object) -join ',')) {
  throw 'src/shared/roles.json does not hold the seven app roles of 04 D-86 (b).'
}
Write-Host 'PASS src/shared/roles.json holds the seven app role values of 04 D-86 (b)'

Reset-State
$plan = Invoke-Target @{ Plan = $true }
$s = $global:AMA17EasyAuthTestState
if ($s.Writes.Count) { throw "Plan wrote: $($s.Writes -join ', ')" }
foreach ($v in $d86Roles) {
  if ($plan -notmatch "ADD    app role $([regex]::Escape($v)) \(allowed member type User" -or $plan -notmatch "ASSIGN app role $([regex]::Escape($v)) to the signed-in user $me") {
    throw "Plan does not show the role and the assignment of $v"
  }
}
Write-Host 'PASS -Plan shows the 7 app roles and the 7 assignments and changes nothing'

Assert-Fails @{ Verify = $true } '*verification failed*'
Write-Host 'PASS -Verify fails before the roles exist'

Invoke-Target | Out-Null
$s = $global:AMA17EasyAuthTestState
$roles = @($s.App.appRoles)
if ((@($roles | ForEach-Object { $_.value } | Sort-Object) -join ',') -ne (@($d86Roles | Sort-Object) -join ',')) { throw "roles: $(@($roles.value) -join ',')" }
foreach ($r in $roles) {
  if ((@($r.allowedMemberTypes) -join ',') -ne 'User' -or $r.isEnabled -ne $true -or $r.id -notmatch '^[0-9a-f-]{36}$') { throw "role $($r.value) is not a User role" }
}
$mine = @($s.Assignments | Where-Object { $_.principalId -eq $me })
if ($mine.Count -ne 7 -or (@($mine.appRoleId | Sort-Object) -join ',') -ne (@($roles.id | Sort-Object) -join ',')) { throw 'the signed-in user must hold the seven roles.' }
if (@($s.Writes | Where-Object { $_ -notmatch '^(app roles|assign )' }).Count) { throw "unexpected writes: $($s.Writes -join ', ')" }
if (@($s.Writes | Where-Object { $_ -eq 'app roles' }).Count -ne 1) { throw 'the roles must be written once.' }
if ($s.Saved.clientId -ne $s.App.appId) { throw 'easyauth.json must keep the client ID.' }
Write-Host 'PASS apply adds the 7 User roles and assigns them to the signed-in user, touching nothing else'

$s.Writes.Clear()
$plan = Invoke-Target @{ Plan = $true }
if ($plan -notmatch 'No changes\.') { throw "second Plan: $plan" }
Invoke-Target | Out-Null
if ($global:AMA17EasyAuthTestState.Writes.Count) { throw "second apply wrote: $($global:AMA17EasyAuthTestState.Writes -join ', ')" }
Write-Host 'PASS idempotent: the second -Plan shows no changes and the second apply writes nothing'

$verify = Invoke-Target @{ Verify = $true }
if ($verify -notmatch 'OK  app roles: the seven' -or $verify -notmatch 'OK  signed-in user holds 7 of the 7 app roles' -or $verify -notmatch 'OK  signed-in user owns') {
  throw "Verify: $verify"
}
Write-Host 'PASS -Verify passes after apply'

$keep = @($global:AMA17EasyAuthTestState.App.appRoles)
$global:AMA17EasyAuthTestState.App.appRoles = @($keep | Where-Object { $_.value -ne 'Field.Dispatcher' })
Assert-Fails @{ Verify = $true } '*verification failed*'
$global:AMA17EasyAuthTestState.App.appRoles = $keep
$wrong = @($keep | Where-Object { $_.value -eq 'Vigilance.Approver' })[0]
$wrong.allowedMemberTypes = @('Application')
Assert-Fails @{ Verify = $true } '*verification failed*'
$wrong.allowedMemberTypes = @('User')
$global:AMA17EasyAuthTestState.Assignments.RemoveAt(0)
Assert-Fails @{ Verify = $true } '*verification failed*'
Write-Host 'PASS -Verify rejects a missing role, an Application-only role and a missing assignment'

Reset-State
$other = @{ id = '11111111-1111-1111-1111-111111111111'; value = 'Other.Role'; displayName = 'Other'; description = 'kept'; allowedMemberTypes = @('User'); isEnabled = $true }
$old = @{ id = '22222222-2222-2222-2222-222222222222'; value = 'Vigilance.Approver'; displayName = 'old'; description = 'old'; allowedMemberTypes = @('Application'); isEnabled = $true }
$global:AMA17EasyAuthTestState.App.appRoles = @($other, $old)
$plan = Invoke-Target @{ Plan = $true }
if ($plan -notmatch 'UPDATE app role Vigilance\.Approver' -or $plan -notmatch 'NOTE  app role Other\.Role' -or $plan -match 'ADD    app role Vigilance') { throw "Plan: $plan" }
Invoke-Target | Out-Null
$roles = @($global:AMA17EasyAuthTestState.App.appRoles)
$kept = @($roles | Where-Object { $_.value -eq 'Other.Role' })
$fixed = @($roles | Where-Object { $_.value -eq 'Vigilance.Approver' })
if ($roles.Count -ne 8 -or $kept.Count -ne 1 -or $kept[0].id -ne $other.id -or $fixed.Count -ne 1 -or $fixed[0].id -ne $old.id -or
  (@($fixed[0].allowedMemberTypes) -join ',') -ne 'User') { throw 'existing roles must keep their IDs; the other role must stay.' }
Assert-Fails @{ Verify = $true } '*verification failed*'
Write-Host 'PASS existing roles keep their IDs, a wrong one is corrected, another role is left and reported'

foreach ($case in @(@{ k = 'SpOwners'; t = 'service principal' }, @{ k = 'AppOwners'; t = 'app registration' })) {
  Reset-State
  $global:AMA17EasyAuthTestState[$case.k] = @('00000000-0000-0000-0000-0000000000ff')
  $plan = Invoke-Target @{ Plan = $true }
  if ($plan -notmatch "STOP  the signed-in user .* does not own: .*$($case.t)" -or $plan -match 'ADD    app role') { throw "Plan: $plan" }
  Assert-Fails @{} '*STOP*Nothing was changed*'
  if ($global:AMA17EasyAuthTestState.Writes.Count) { throw "not owner, but wrote: $($global:AMA17EasyAuthTestState.Writes -join ', ')" }
  Assert-Fails @{ Verify = $true } '*verification failed*'
}
Write-Host 'PASS not an owner of the registration or the service principal: STOP, nothing changed'

Reset-State
$global:AMA17EasyAuthTestState.ExposeAfter = 2
Invoke-Target | Out-Null
if (@($global:AMA17EasyAuthTestState.Assignments).Count -ne 7 -or $global:AMA17EasyAuthTestState.SpShows -lt 3) { throw 'must wait for the service principal to list the roles.' }
Write-Host 'PASS waits until the service principal lists the new roles before assigning'
Write-Host 'PASS 10 tests'
