[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
# The tests expect the default resource group names; ignore AMA17_RG / AMA17_MOCK_RG from environment.local.ps1.
Remove-Item Env:AMA17_RG, Env:AMA17_MOCK_RG -ErrorAction Ignore
$target = Join-Path $PSScriptRoot '..\..\..\infra\scripts\predeploy\3a-resource-groups.ps1'
$context = @{
  SubscriptionId = '00000000-0000-0000-0000-000000000001'
  ExpectedTenantId = '00000000-0000-0000-0000-000000000002'
  ExpectedAccount = 'operator@example.test'
}
$tagsPath = Join-Path $PSScriptRoot '..\..\..\infra\tags.json'
$expectedTags = Get-Content -Raw -LiteralPath $tagsPath | ConvertFrom-Json -AsHashtable
$expectedTags.SecurityControl = 'Ignore'
$expectedTags.CostControl = 'Ignore'

function Assert-True([bool]$Condition, [string]$Message) {
  if (-not $Condition) { throw $Message }
}

function Reset-State {
  $global:AMA17ResourceGroupTestState = @{
    Account = @{
    id = $context.SubscriptionId
    tenantId = $context.ExpectedTenantId
    user = @{ type = 'user'; name = $context.ExpectedAccount }
    }
    Groups = @{}
    Calls = [System.Collections.Generic.List[string[]]]::new()
    FailCommand = ''
  }
}

function az {
  $arguments = [string[]]$args
  $state = $global:AMA17ResourceGroupTestState
  $state.Calls.Add($arguments)
  $global:LASTEXITCODE = 0
  $subscriptionIndex = [Array]::IndexOf($arguments, '--subscription')
  Assert-True ($subscriptionIndex -ge 0) 'CLI command has no subscription.'
  Assert-True ($arguments[$subscriptionIndex + 1] -eq '00000000-0000-0000-0000-000000000001') 'Unexpected subscription.'
  $command = $arguments[0..1] -join ' '
  if ($command -eq $state.FailCommand) {
    $global:LASTEXITCODE = 1
    return
  }
  if ($command -eq 'account show') { return $state.Account | ConvertTo-Json -Depth 5 }
  $name = $arguments[[Array]::IndexOf($arguments, '--name') + 1]
  switch ($command) {
    'group exists' { return $state.Groups.ContainsKey($name).ToString().ToLowerInvariant() }
    'group show' { return $state.Groups[$name] | ConvertTo-Json -Depth 5 }
    { $_ -in 'group create', 'group update' } {
      $tags = @{}
      $index = [Array]::IndexOf($arguments, '--tags') + 1
      while ($index -lt $arguments.Length -and -not $arguments[$index].StartsWith('--')) {
        $pair = $arguments[$index].Split('=', 2)
        $tags[$pair[0]] = $pair[1]
        $index++
      }
      if ($command -eq 'group create') {
        $location = $arguments[[Array]::IndexOf($arguments, '--location') + 1]
        $state.Groups[$name] = @{ location = $location; tags = $tags }
      } else {
        $state.Groups[$name].tags = $tags
      }
    }
    default { throw "Unexpected command: $command" }
  }
}

function Assert-NoWrites {
  $writes = @($global:AMA17ResourceGroupTestState.Calls | Where-Object { $_[1] -in 'create', 'update' })
  Assert-True ($writes.Count -eq 0) 'Unexpected Azure write.'
}

function Assert-Fails([scriptblock]$Action, [string]$Pattern, [string]$ErrorId = '') {
  $caught = $null
  try { & $Action } catch { $caught = $_ }
  Assert-True ($null -ne $caught) 'Expected failure.'
  Assert-True ($caught.Exception.Message -like $Pattern) "Unexpected error: $caught"
  if ($ErrorId) { Assert-True ($caught.FullyQualifiedErrorId -like $ErrorId) "Unexpected error ID: $caught" }
}

$tests = [ordered]@{
  'Plan is read-only and lists both groups with all tags' = {
    Reset-State
    $messages = @(& $target @context -Plan 6>&1) -join "`n"
    Assert-NoWrites
    foreach ($name in 'AMA-17-Dev-rg', 'AMA-17-Dev-Moc-rg') {
      Assert-True ($messages.Contains("CREATE $name")) "Missing plan for $name."
    }
    foreach ($key in $expectedTags.Keys) {
      Assert-True ($messages.Contains("$key=$($expectedTags[$key])")) "Missing planned tag: $key."
    }
  }
  'Apply creates both groups; Verify and repeated Apply do not write' = {
    Reset-State
    & $target @context
    Assert-True ($global:AMA17ResourceGroupTestState.Groups.Count -eq 2) 'Expected two groups.'
    Assert-True ($global:AMA17ResourceGroupTestState.Groups['AMA-17-Dev-rg'].location -eq 'southindia') 'Wrong receiving region.'
    Assert-True ($global:AMA17ResourceGroupTestState.Groups['AMA-17-Dev-Moc-rg'].location -eq 'centralindia') 'Wrong mock region.'
    $global:AMA17ResourceGroupTestState.Calls.Clear()
    & $target @context -Verify
    & $target @context
    Assert-NoWrites
  }
  'AMA17_RG and AMA17_MOCK_RG override the group names' = {
    Reset-State
    $env:AMA17_RG = 'rg-custom-rx'
    $env:AMA17_MOCK_RG = 'rg-custom-mock'
    try {
      & $target @context
      $groups = $global:AMA17ResourceGroupTestState.Groups
      Assert-True ($groups.Count -eq 2) 'Expected two groups.'
      Assert-True ($groups['rg-custom-rx'].location -eq 'southindia') 'Custom receiving group missing or in the wrong region.'
      Assert-True ($groups['rg-custom-mock'].location -eq 'centralindia') 'Custom mock group missing or in the wrong region.'
    } finally {
      Remove-Item Env:AMA17_RG, Env:AMA17_MOCK_RG -ErrorAction Ignore
    }
  }
  'Context mismatches stop before any resource lookup' = {
    foreach ($field in 'subscription', 'tenant', 'account', 'type') {
      Reset-State
      switch ($field) {
        'subscription' { $global:AMA17ResourceGroupTestState.Account.id = '00000000-0000-0000-0000-000000000003' }
        'tenant' { $global:AMA17ResourceGroupTestState.Account.tenantId = '00000000-0000-0000-0000-000000000003' }
        'account' { $global:AMA17ResourceGroupTestState.Account.user.name = 'other@example.test' }
        'type' { $global:AMA17ResourceGroupTestState.Account.user.type = 'servicePrincipal' }
      }
      Assert-Fails { & $target @context -Plan } '*context does not match*'
      Assert-True ($global:AMA17ResourceGroupTestState.Calls.Count -eq 1) 'Resource lookup occurred despite context mismatch.'
      Assert-NoWrites
    }
  }
  'Read errors never become missing groups' = {
    foreach ($command in 'account show', 'group exists', 'group show') {
      Reset-State
      $global:AMA17ResourceGroupTestState.Groups['AMA-17-Dev-rg'] = @{ location = 'southindia'; tags = $expectedTags.Clone() }
      $global:AMA17ResourceGroupTestState.FailCommand = $command
      Assert-Fails { & $target @context -Plan } '*Azure CLI failed*'
      Assert-NoWrites
    }
  }
  'Second group region mismatch stops before first group creation' = {
    Reset-State
    $global:AMA17ResourceGroupTestState.Groups['AMA-17-Dev-Moc-rg'] = @{ location = 'southindia'; tags = $expectedTags.Clone() }
    Assert-Fails { & $target @context } '*expected*centralindia*'
    Assert-NoWrites
  }
  'Verify rejects absent groups and mismatched tags without writes' = {
    Reset-State
    Assert-Fails { & $target @context -Verify } '*verification failed*'
    Assert-NoWrites
    $global:AMA17ResourceGroupTestState.Groups['AMA-17-Dev-rg'] = @{ location = 'southindia'; tags = @{ project = 'different' } }
    $global:AMA17ResourceGroupTestState.Groups['AMA-17-Dev-Moc-rg'] = @{ location = 'centralindia'; tags = $expectedTags.Clone() }
    Assert-Fails { & $target @context -Verify } '*verification failed*'
    Assert-NoWrites
  }
  'Tag updates preserve unrelated tags and are shown in Plan' = {
    Reset-State
    $global:AMA17ResourceGroupTestState.Groups['AMA-17-Dev-rg'] = @{ location = 'southindia'; tags = @{ additional = 'keep'; project = 'old' } }
    $global:AMA17ResourceGroupTestState.Groups['AMA-17-Dev-Moc-rg'] = @{ location = 'centralindia'; tags = $expectedTags.Clone() }
    $messages = @(& $target @context -Plan 6>&1) -join "`n"
    Assert-True ($messages.Contains('UPDATE-TAGS AMA-17-Dev-rg')) 'Tag update missing from plan.'
    Assert-NoWrites
    & $target @context
    Assert-True ($global:AMA17ResourceGroupTestState.Groups['AMA-17-Dev-rg'].tags.additional -eq 'keep') 'Additional tag was lost.'
    & $target @context -Verify
  }
  'CLI write failures stop execution' = {
    foreach ($command in 'group create', 'group update') {
      Reset-State
      if ($command -eq 'group update') {
        $global:AMA17ResourceGroupTestState.Groups['AMA-17-Dev-rg'] = @{ location = 'southindia'; tags = @{} }
      }
      $global:AMA17ResourceGroupTestState.FailCommand = $command
      Assert-Fails { & $target @context } '*failed for AMA-17-Dev-rg*'
    }
  }
  'Plan and Verify cannot be combined' = {
    Reset-State
    Assert-Fails { & $target @context -Plan -Verify } '*' 'AmbiguousParameterSet,*'
    Assert-True ($global:AMA17ResourceGroupTestState.Calls.Count -eq 0) 'CLI called with conflicting modes.'
  }
}

foreach ($test in $tests.GetEnumerator()) {
  & $test.Value
  Write-Host "PASS $($test.Key)"
}
Write-Host "PASS $($tests.Count) tests"
