[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
# The tests expect the default resource group names; ignore AMA17_RG / AMA17_MOCK_RG from environment.local.ps1.
Remove-Item Env:AMA17_RG, Env:AMA17_MOCK_RG -ErrorAction Ignore
$target = Join-Path $PSScriptRoot '..\..\..\infra\scripts\3a-deploy.ps1'
$context = @{
  SubscriptionId = '00000000-0000-0000-0000-000000000001'
  ExpectedTenantId = '00000000-0000-0000-0000-000000000002'
  ExpectedAccount = 'operator@example.test'
}
$tags = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '..\..\..\infra\tags.json') | ConvertFrom-Json -AsHashtable
$tags.SecurityControl = 'Ignore'
$tags.CostControl = 'Ignore'
$outputs = [ordered]@{
  deploymentName = 'test-foundation'
  rxAppInsightsId = '/subscriptions/x/resourceGroups/AMA-17-Dev-rg/providers/Microsoft.Insights/components/appi-test'
  rxFuncStorageName = 'stfunc'; rxStorageName = 'stdata'; rxContentSafetyName = 'cs-test'; rxKeyVaultName = 'kv-test'
  rxEventHubName = 'evh-test'; mockKeyVaultName = 'kv-mock'; mockStorageName = 'stmock'; mockRegistryName = 'crmock'
  rxEventHubsNamespace = 'evhns-test'; rxEventHubListenRuleName = 'sas-fabric-listen'; rxFabricCapacityName = 'fc-test'
  rxFuncAgentrunPrincipalId = 'p-agentrun'; rxFuncPropapiPrincipalId = 'p-propapi'; rxReviewAppPrincipalId = 'p-review'
  rxApimPrincipalId = 'p-apim'; mockIdentityPrincipalId = 'p-mock'; rxReviewAppName = 'app-review'; rxFoundryProjectName = 'proj-test'
  rxLogAnalyticsId = '/subscriptions/x/resourceGroups/AMA-17-Dev-rg/providers/Microsoft.OperationalInsights/workspaces/log-test'
  rxPolicyAssignmentNames = @('ama17-allowed-locations'); mockPolicyAssignmentNames = @('ama17-allowed-locations')
  mockScreenFqdn = 'mock.test'; mockScreenName = 'ca-mock'
  rxCosmosId = '/subscriptions/x/resourceGroups/AMA-17-Dev-rg/providers/Microsoft.DocumentDB/databaseAccounts/cosno-test'
  mockLogAnalyticsId = '/subscriptions/x/resourceGroups/AMA-17-Dev-Moc-rg/providers/Microsoft.OperationalInsights/workspaces/log-mock'
  rxBackupVaultName = 'bvault-test'
}
# The values a deployment would read from the operator's shell must not leak into the tests.
foreach ($name in 'AMA17_MOCK_IMAGE', 'AMA17_MOCK_AUTH_CLIENT_ID', 'AMA17_MOCK_PRINCIPALS', 'AMA17_REVIEW_AUTH_CLIENT_ID', 'AMA17_REVIEW_PRINCIPALS') {
  Remove-Item "Env:\$name" -ErrorAction SilentlyContinue
}
# Azure Policy of T-34 (must match infra/modules/policy.bicep and the table in 3a-deploy.ps1).
$commonPolicyRows = @(
  @('ama17-allowed-locations', 'e56962a6-4747-49cd-b67b-bf8b01975c4c', 'Deny', 'Default'),
  @('ama17-tagfix-res-securitycontrol', '5ffd78d9-436d-4b41-a421-5baa819e3008', $null, 'Default'),
  @('ama17-tagfix-rg-securitycontrol', 'd157c373-a6c4-483d-aaad-570756956268', $null, 'Default'),
  @('ama17-tagfix-res-costcontrol', '5ffd78d9-436d-4b41-a421-5baa819e3008', $null, 'Default'),
  @('ama17-tagfix-rg-costcontrol', 'd157c373-a6c4-483d-aaad-570756956268', $null, 'Default'),
  @('ama17-diag-keyvault', 'cf820ca0-f99e-4f3e-84fb-66e913812d21', 'AuditIfNotExists', 'Default'),
  @('ama17-diag-eventhubs', '83a214f7-d01a-484b-91a9-ed54470c9a6a', 'AuditIfNotExists', 'Default'),
  @('ama17-diag-search', 'b4330a05-a843-4bc8-bf9a-cacce50c67f4', 'AuditIfNotExists', 'Default'),
  @('ama17-diag-appservice', '91a78b24-f231-4a8a-8da9-02c35b2b6510', 'AuditIfNotExists', 'Default'),
  @('ama17-diag-functions', 'a209d6bd-0ace-468c-9883-71a82870b46b', 'AuditIfNotExists', 'Default'),
  @('ama17-diag-aiservices', '1b4d1c4e-934c-4703-944c-27c82c06bebb', 'AuditIfNotExists', 'Default')
)
$closedPolicyRows = @(
  @('ama17-pna-storage', 'b2982f36-99f2-4db5-8eff-283140c09693', 'Deny', 'Default'),
  @('ama17-pna-keyvault', '405c5871-3e91-4644-8a63-58e19d68ff5b', 'Deny', 'Default'),
  @('ama17-pna-eventhubs', '0602787f-9896-402a-a6e1-39ee63ee435e', 'Deny', 'Default'),
  @('ama17-pna-cosmosdb', '797b37f7-06b8-444c-b1ad-fc62867f335a', 'Deny', 'Default'),
  @('ama17-pna-search', 'ee980b6d-0eca-4501-8d54-f6290fd512c3', 'Deny', 'Default'),
  @('ama17-pna-cognitive', '0725b4dd-7e76-479c-a735-68e7ee23d5ca', 'Audit', 'Default'),
  @('ama17-pna-appservice', '1b5ef780-c53c-4a64-87f3-bb9c8c8094ba', 'Audit', 'Default'),
  @('ama17-pna-loganalytics', '6c53d030-cc64-46f0-906d-2bc061cd1334', 'Audit', 'Default'),
  @('ama17-pna-appinsights', '1bc02227-0cb6-4e11-8f53-eb0b22eab7e8', 'Audit', 'Default'),
  @('ama17-eh-localauth', '5d4e3c65-4873-47be-94f3-6f8b953a3598', 'Audit', 'Default'),
  @('ama17-eh-namespace-rules', 'b278e460-7cfc-4451-8294-cccc40a940d7', 'Audit', 'Default')
)
function New-PolicyAssignment([object[]]$Row) {
  $a = @{ n = $Row[0]; d = "/providers/Microsoft.Authorization/policyDefinitions/$($Row[1])"; e = $Row[2]; m = $Row[3]; l = $null }
  if ($Row[0] -eq 'ama17-allowed-locations') { $a.l = @('southindia', 'centralindia') }
  return $a
}
$roleSet = @{
  'p-agentrun' = @(
    @('stfunc', 'Storage Blob Data Owner'), @('stfunc', 'Storage Queue Data Contributor'),
    @('stfunc', 'Storage Table Data Contributor'), @('appi-test', 'Monitoring Metrics Publisher'),
    @('stdata', 'Storage Queue Data Contributor'), @('stdata', 'Storage Table Data Contributor'),
    @('stdata', 'Storage Blob Data Contributor'), @('cs-test', 'Cognitive Services User'), @('proj-test', 'Foundry User')
  )
  'p-propapi' = @(
    @('stfunc', 'Storage Blob Data Owner'), @('stfunc', 'Storage Queue Data Contributor'),
    @('stfunc', 'Storage Table Data Contributor'), @('appi-test', 'Monitoring Metrics Publisher'),
    @('stdata', 'Storage Queue Data Contributor'), @('stdata', 'Storage Table Data Contributor'),
    @('stdata', 'Storage Blob Data Contributor')
  )
  'p-review' = @(
    @('appi-test', 'Monitoring Metrics Publisher'), @('stdata', 'Storage Table Data Reader'),
    @('stdata', 'Storage Blob Data Reader'), @('kv-test', 'Key Vault Secrets User')
  )
  'p-apim' = @(@('evh-test', 'Azure Event Hubs Data Sender'), @('kv-test', 'Key Vault Secrets User'))
  'p-mock' = @(
    @('kv-mock', 'Key Vault Secrets User'), @('stmock', 'Storage Table Data Contributor'),
    @('stmock', 'Storage Blob Data Contributor'), @('crmock', 'AcrPull')
  )
}

function Reset-State {
  $global:AMA17DeploymentTestState = @{
    Tags = $tags.Clone()
    Calls = [System.Collections.Generic.List[string[]]]::new()
    HasOutputs = $true
    Status = 'Succeeded'
    Access = 'Disabled'
    FailCommand = ''
    Endpoints = @(1..16 | ForEach-Object { @{ n = "pe-$_"; s = 'Approved' } })
    Resources = @{}
    Roles = @{}
    LocalAuthDisabled = 'false'
    HubRules = @(@{ name = 'sas-fabric-listen'; rights = @('Listen') })
    NamespaceRules = @(@{ name = 'RootManageSharedAccessKey'; rights = @('Listen', 'Manage', 'Send') })
    Auth = @{ properties = @{
      platform = @{ enabled = $true }
      globalValidation = @{ requireAuthentication = $true; unauthenticatedClientAction = 'RedirectToLoginPage' }
      identityProviders = @{ azureActiveDirectory = @{ enabled = $true; registration = @{
        openIdIssuer = 'https://login.microsoftonline.com/00000000-0000-0000-0000-000000000002/v2.0'
        clientSecretSettingName = 'OVERRIDE_USE_MI_FIC_ASSERTION_CLIENTID' }
        validation = @{ defaultAuthorizationPolicy = @{ allowedPrincipals = @{ identities = @('00000000-0000-0000-0000-0000000000aa') } } } } }
      login = @{ tokenStore = @{ enabled = $true } }
    } }
    AppSettings = @(@{ n = 'APPLICATIONINSIGHTS_CONNECTION_STRING'; v = 'InstrumentationKey=x' }, @{ n = 'OVERRIDE_USE_MI_FIC_ASSERTION_CLIENTID'; v = '00000000-0000-0000-0000-0000000000bb' },
      @{ n = 'AMA17_PROPAPI_KEY_SECRET'; v = 'propapi-review-key' }, @{ n = 'AMA17_KEYVAULT_URL'; v = 'https://kv-test.vault.azure.net/' },
      @{ n = 'AMA17_AGENTRUN_KEY_SECRET'; v = 'agentrun-review-key' }, @{ n = 'AMA17_ROLE_SWITCH'; v = 'true' })
    Site = @{ p = 'Enabled' }
    BackupInstances = @{ value = @(@{ properties = @{ currentProtectionState = 'ProtectionConfigured'
      dataSourceInfo = @{ resourceName = 'stdata' }
      policyInfo = @{ policyParameters = @{ backupDatasourceParametersList = @(@{ containersList = @('audit', 'evidence', 'config') }) } } } }) }
    CosmosBackup = 'Continuous'
    Retention = '365'
    Locks = @()
    MockAuth = @{ properties = @{
      platform = @{ enabled = $true }
      globalValidation = @{ unauthenticatedClientAction = 'RedirectToLoginPage'; redirectToProvider = 'azureactivedirectory' }
      identityProviders = @{ azureActiveDirectory = @{ enabled = $true
        registration = @{ clientId = '00000000-0000-0000-0000-0000000000cc'; openIdIssuer = 'https://login.microsoftonline.com/00000000-0000-0000-0000-000000000002/v2.0' }
        validation = @{ defaultAuthorizationPolicy = @{ allowedPrincipals = @{ identities = @('00000000-0000-0000-0000-0000000000aa') } } } } }
    } }
    WebConfig = @{ d = 'Deny'; s = $true }
    Policies = @{
      'AMA-17-Dev-rg' = [System.Collections.Generic.List[object]]::new()
      'AMA-17-Dev-Moc-rg' = [System.Collections.Generic.List[object]]::new()
    }
    Exemptions = @{
      'ama17-d46-review-public' = @{ a = '/x/policyAssignments/ama17-pna-appservice'; c = 'Waiver' }
      'ama17-d39-loganalytics-public' = @{ a = '/x/policyAssignments/ama17-pna-loganalytics'; c = 'Waiver' }
      'ama17-d39-appinsights-public' = @{ a = '/x/policyAssignments/ama17-pna-appinsights'; c = 'Waiver' }
      'ama17-d55-eventhubs-localauth' = @{ a = '/x/policyAssignments/ama17-eh-localauth'; c = 'Waiver' }
    }
    PolicyStates = @{
      'AMA-17-Dev-rg' = [System.Collections.Generic.List[object]]::new()
      'AMA-17-Dev-Moc-rg' = [System.Collections.Generic.List[object]]::new()
    }
    Outputs = [ordered]@{}
    SavedOutputs = $null
    PolicyParameters = @{}
    PolicyDeployments = [System.Collections.Generic.List[string]]::new()
    DeletedPolicies = [System.Collections.Generic.List[string]]::new()
    MissingIds = @()
    PolicyWhatIf = @{
      'AMA-17-Dev-rg' = @(@{ changeType = 'Create'; resourceId = '/x/policyAssignments/ama17-pna-storage' })
      'AMA-17-Dev-Moc-rg' = @(@{ changeType = 'Create'; resourceId = '/x/policyAssignments/ama17-allowed-locations' })
    }
  }
  $state = $global:AMA17DeploymentTestState
  foreach ($k in $outputs.Keys) { $state.Outputs[$k] = $outputs[$k] }
  foreach ($row in $commonPolicyRows) {
    $state.Policies['AMA-17-Dev-rg'].Add((New-PolicyAssignment $row))
    $state.Policies['AMA-17-Dev-Moc-rg'].Add((New-PolicyAssignment $row))
  }
  foreach ($row in $closedPolicyRows) { $state.Policies['AMA-17-Dev-rg'].Add((New-PolicyAssignment $row)) }
  $state.PolicyStates['AMA-17-Dev-rg'].Add(@{ a = 'ama17-pna-storage'; c = 'Compliant'; r = '/s/x/providers/Microsoft.Storage/storageAccounts/stdata' })
  $state.PolicyStates['AMA-17-Dev-rg'].Add(@{ a = 'ama17-pna-appservice'; c = 'Exempt'; r = '/s/x/providers/Microsoft.Web/sites/app-review' })
  $state.PolicyStates['AMA-17-Dev-rg'].Add(@{ a = 'ama17-eh-localauth'; c = 'Exempt'; r = '/s/x/providers/Microsoft.EventHub/namespaces/evhns-test' })
  $state.PolicyStates['AMA-17-Dev-Moc-rg'].Add(@{ a = 'ama17-allowed-locations'; c = 'Compliant'; r = '/s/x/providers/Microsoft.KeyVault/vaults/kv-mock' })
  foreach ($p in $roleSet.Keys) {
    $state.Roles[$p] = [System.Collections.Generic.List[object]]::new()
    foreach ($r in $roleSet[$p]) { $state.Roles[$p].Add(@{ r = $r[1]; s = "/subscriptions/x/providers/any/$($r[0])" }) }
  }
  $counts = @{
    'AMA-17-Dev-rg' = @{
      'Microsoft.Network/virtualNetworks' = 1; 'Microsoft.OperationalInsights/workspaces' = 1
      'Microsoft.Insights/components' = 1; 'Microsoft.KeyVault/vaults' = 1
      'Microsoft.Storage/storageAccounts' = 3; 'Microsoft.EventHub/namespaces' = 1
      'Microsoft.CognitiveServices/accounts' = 2; 'Microsoft.Search/searchServices' = 1
      'Microsoft.DocumentDB/databaseAccounts' = 1; 'Microsoft.ApiManagement/service' = 1
      'Microsoft.Web/sites' = 3; 'Microsoft.Web/serverfarms' = 3; 'Microsoft.Fabric/capacities' = 1
    }
    'AMA-17-Dev-Moc-rg' = @{
      'Microsoft.Network/virtualNetworks' = 1; 'Microsoft.Network/natGateways' = 1
      'Microsoft.Network/publicIPAddresses' = 1; 'Microsoft.OperationalInsights/workspaces' = 1
      'Microsoft.KeyVault/vaults' = 1; 'Microsoft.Storage/storageAccounts' = 1
      'Microsoft.ContainerRegistry/registries' = 1; 'Microsoft.ManagedIdentity/userAssignedIdentities' = 1
      'Microsoft.App/managedEnvironments' = 1
    }
  }
  foreach ($group in $counts.Keys) {
    $location = if ($group -eq 'AMA-17-Dev-rg') { 'southindia' } else { 'centralindia' }
    $state.Resources[$group] = @(
      foreach ($type in $counts[$group].Keys) {
        foreach ($index in 1..$counts[$group][$type]) {
          @{
            type = $type; name = "resource-$index"; location = $location; tags = $tags.Clone()
            id = "/subscriptions/$($context.SubscriptionId)/resourceGroups/$group/providers/$type/resource-$index"
          }
        }
      }
    )
  }
  $fabric = @($state.Resources['AMA-17-Dev-rg'] | Where-Object { $_.type -eq 'Microsoft.Fabric/capacities' })[0]
  $fabric.name = 'fc-test'
  $fabric.location = 'centralindia'
}

function Test-Path {
  param([string]$LiteralPath)
  if ($LiteralPath.EndsWith('\outputs.json')) { return $global:AMA17DeploymentTestState.HasOutputs }
  if ($LiteralPath.EndsWith('\easyauth.json') -or $LiteralPath.EndsWith('\mock-easyauth.json') -or $LiteralPath.EndsWith('\fabric.json')) { return $false }
  return Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath
}

function Get-Content {
  param([switch]$Raw, [string]$LiteralPath, [string]$Path)
  if ($LiteralPath -and $LiteralPath.EndsWith('\outputs.json')) { return ($global:AMA17DeploymentTestState.Outputs | ConvertTo-Json) }
  return Microsoft.PowerShell.Management\Get-Content @PSBoundParameters
}

function Set-Content {
  param([string]$LiteralPath, [string]$Path, [string]$Encoding, [Parameter(ValueFromPipeline)]$Value)
  begin { $lines = [System.Collections.Generic.List[object]]::new() }
  process { $lines.Add($Value) }
  end {
    if ($LiteralPath.EndsWith('\outputs.json') -or $Path.EndsWith('\outputs.json')) {
      $global:AMA17DeploymentTestState.SavedOutputs = ($lines -join "`n") | ConvertFrom-Json -AsHashtable
      return
    }
    $lines | Microsoft.PowerShell.Management\Set-Content -LiteralPath $LiteralPath -Encoding $Encoding
  }
}

function az {
  $arguments = [string[]]$args
  $state = $global:AMA17DeploymentTestState
  $state.Calls.Add($arguments)
  $global:LASTEXITCODE = 0
  $subscriptionIndex = [Array]::IndexOf($arguments, '--subscription')
  if ($subscriptionIndex -lt 0 -or $arguments[$subscriptionIndex + 1] -ne '00000000-0000-0000-0000-000000000001') {
    throw 'CLI command is not scoped to the test subscription.'
  }
  $command = $arguments[0..1] -join ' '
  if ($command -eq $state.FailCommand) { $global:LASTEXITCODE = 1; return }
  $groupIndex = [Array]::IndexOf($arguments, '--resource-group')
  $group = if ($groupIndex -ge 0) { $arguments[$groupIndex + 1] } else { '' }
  switch ($command) {
    'account show' {
      return @{
        id = '00000000-0000-0000-0000-000000000001'
        tenantId = '00000000-0000-0000-0000-000000000002'
        user = @{ type = 'user'; name = 'operator@example.test' }
      } | ConvertTo-Json
    }
    'group exists' { return 'true' }
    'group show' {
      $name = $arguments[[Array]::IndexOf($arguments, '--name') + 1]
      $location = if ($name -eq 'AMA-17-Dev-rg') { 'southindia' } else { 'centralindia' }
      return @{ location = $location; tags = $state.Tags } | ConvertTo-Json
    }
    'deployment group' {
      if ($arguments[2] -eq 'show') {
        if ($arguments -contains 'properties.outputs.assignmentNames.value') {
          return ConvertTo-Json -InputObject @("ama17-from-$group") 
        }
        return @{ properties = @{ provisioningState = $state.Status } } | ConvertTo-Json
      }
      $templateIndex = [Array]::IndexOf($arguments, '--template-file')
      $isPolicy = $templateIndex -ge 0 -and $arguments[$templateIndex + 1].EndsWith('policy.bicep')
      if ($arguments[2] -eq 'what-if') {
        if ($isPolicy) {
          $file = $arguments[[Array]::IndexOf($arguments, '--parameters') + 1].TrimStart('@')
          $state.PolicyParameters[$group] = Microsoft.PowerShell.Management\Get-Content -Raw -LiteralPath $file | ConvertFrom-Json
          return @{ changes = @($state.PolicyWhatIf[$group]) } | ConvertTo-Json -Depth 5
        }
        return @{ changes = @(@{ changeType = 'Create'; resourceId = 'test-resource' }) } | ConvertTo-Json -Depth 5
      }
      if ($arguments[2] -eq 'create' -and $isPolicy) {
        $state.PolicyDeployments.Add("$group/$($arguments[[Array]::IndexOf($arguments, '--name') + 1])")
        return
      }
      throw 'Unexpected deployment write.'
    }
    'resource list' { return ConvertTo-Json -InputObject $state.Resources[$group] -Depth 5 }
    'resource show' {
      $idsIndex = [Array]::IndexOf($arguments, '--ids')
      if ($idsIndex -ge 0 -and $state.MissingIds -contains $arguments[$idsIndex + 1]) {
        $global:LASTEXITCODE = 3
        return "ERROR: (ResourceNotFound) The Resource was not found."
      }
      if ($idsIndex -ge 0 -and $arguments -contains 'id') { return $arguments[$idsIndex + 1] }
      return $state.Access
    }
    'network private-endpoint' { return ConvertTo-Json -InputObject $state.Endpoints -Depth 5 }
    'eventhubs namespace' {
      if ($arguments[2] -eq 'show') { return $state.LocalAuthDisabled }
      if ($arguments[2..3] -join ' ' -eq 'authorization-rule list') { return ConvertTo-Json -InputObject @($state.NamespaceRules) -Depth 5 }
      throw 'Unexpected Event Hubs namespace command.'
    }
    'eventhubs eventhub' {
      if ($arguments[2..3] -join ' ' -eq 'authorization-rule list') { return ConvertTo-Json -InputObject @($state.HubRules) -Depth 5 }
      throw 'Unexpected Event Hubs hub command.'
    }
    'rest --method' {
      $url = $arguments[[Array]::IndexOf($arguments, '--url') + 1]
      if ($url -like '*/config/authsettingsV2*') { return $state.Auth | ConvertTo-Json -Depth 10 }
      if ($url -like '*/AMA-17-Dev-Moc-rg/providers/Microsoft.App/containerApps/ca-mock/authConfigs/current*') { return $state.MockAuth | ConvertTo-Json -Depth 10 }
      if ($url -like '*/backupVaults/bvault-test/backupInstances*') { return $state.BackupInstances | ConvertTo-Json -Depth 12 }
      if ($url -like '*/databaseAccounts/cosno-test*') { return $state.CosmosBackup }
      if ($url -like '*/Microsoft.OperationalInsights/workspaces/*') { return $state.Retention }
      return $state.Site | ConvertTo-Json
    }
    'webapp config' {
      if ($arguments[2..3] -join ' ' -eq 'appsettings list') { return ConvertTo-Json -InputObject @($state.AppSettings) }
      if ($arguments[2] -eq 'show') { return $state.WebConfig | ConvertTo-Json }
      throw 'Unexpected webapp config command.'
    }
    'role assignment' {
      $assignee = $arguments[[Array]::IndexOf($arguments, '--assignee') + 1]
      return ConvertTo-Json -InputObject @($state.Roles[$assignee]) -Depth 5
    }
    'policy assignment' {
      if ($arguments[2] -eq 'delete') {
        $name = $arguments[[Array]::IndexOf($arguments, '--name') + 1]
        $state.DeletedPolicies.Add("$group/$name")
        $items = @($state.Policies[$group] | Where-Object { $_.n -eq $name })
        foreach ($i in $items) { [void]$state.Policies[$group].Remove($i) }
        return
      }
      if ($arguments[2] -ne 'list') { throw 'Unexpected policy assignment write.' }
      if ($arguments -contains '[].name') { return ConvertTo-Json -InputObject @($state.Policies[$group] | ForEach-Object { $_.n }) }
      return ConvertTo-Json -InputObject @($state.Policies[$group]) -Depth 5
    }
    'policy exemption' {
      if ($arguments[2] -ne 'show') { throw 'Unexpected policy exemption write.' }
      $name = $arguments[[Array]::IndexOf($arguments, '--name') + 1]
      if (-not $state.Exemptions.ContainsKey($name)) { $global:LASTEXITCODE = 3; return }
      return $state.Exemptions[$name] | ConvertTo-Json
    }
    'policy state' {
      if ($arguments[2] -ne 'list') { throw 'Unexpected policy state command.' }
      return ConvertTo-Json -InputObject @($state.PolicyStates[$group]) -Depth 5
    }
    'lock list' { return ConvertTo-Json -InputObject @($state.Locks) }
    default { throw "Unexpected CLI command: $command" }
  }
}

function Assert-VerificationFails([scriptblock]$Setup, [string]$Pattern) {
  Reset-State
  & $Setup
  $caught = $null
  try { & $target @context -Verify } catch { $caught = $_ }
  if (-not $caught -or $caught.Exception.Message -notlike $Pattern) { throw "Expected $Pattern; got $caught" }
}

Reset-State
& $target @context -Plan
Write-Host 'PASS scoped Plan is read-only'
Reset-State
& $target @context -Verify
Write-Host 'PASS complete foundation verification'
Assert-VerificationFails { $global:AMA17DeploymentTestState.HasOutputs = $false } '*outputs are missing*'
Write-Host 'PASS missing outputs rejected'
Assert-VerificationFails { $global:AMA17DeploymentTestState.Status = 'Failed' } '*has not succeeded*'
Write-Host 'PASS failed deployment rejected'
Assert-VerificationFails { $global:AMA17DeploymentTestState.Resources['AMA-17-Dev-rg'] = @() } '*verification failed*'
Write-Host 'PASS empty inventory rejected'
Assert-VerificationFails { $global:AMA17DeploymentTestState.Access = 'Enabled' } '*verification failed*'
Write-Host 'PASS public access rejected'
Assert-VerificationFails { $global:AMA17DeploymentTestState.Endpoints[0].s = 'Pending' } '*verification failed*'
Write-Host 'PASS unapproved private endpoint rejected'
Assert-VerificationFails { $global:AMA17DeploymentTestState.FailCommand = 'resource list' } '*Azure CLI failed*'
Write-Host 'PASS CLI read failures rejected'
Assert-VerificationFails { $global:AMA17DeploymentTestState.Roles['p-apim'].RemoveAt(0) } '*verification failed*'
Write-Host 'PASS missing role assignment rejected'
Assert-VerificationFails {
  $global:AMA17DeploymentTestState.Roles['p-review'][1] = @{ r = 'Storage Blob Data Contributor'; s = '/x/stdata' }
} '*verification failed*'
Write-Host 'PASS wrong role on the right target rejected'
Reset-State
$global:AMA17DeploymentTestState.NamespaceRules = @()
& $target @context -Verify
Write-Host 'PASS deleted RootManageSharedAccessKey accepted'
Assert-VerificationFails { $global:AMA17DeploymentTestState.LocalAuthDisabled = 'true' } '*verification failed*'
Write-Host 'PASS disabled Event Hubs local auth rejected'
Assert-VerificationFails {
  $global:AMA17DeploymentTestState.HubRules = @(@{ name = 'sas-fabric-listen'; rights = @('Listen', 'Send') })
} '*verification failed*'
Write-Host 'PASS hub rule with extra rights rejected'
Assert-VerificationFails {
  $global:AMA17DeploymentTestState.HubRules = @(@{ name = 'other-rule'; rights = @('Listen') })
} '*verification failed*'
Write-Host 'PASS wrong hub rule name rejected'
Assert-VerificationFails {
  $global:AMA17DeploymentTestState.HubRules += @{ name = 'second'; rights = @('Listen') }
} '*verification failed*'
Write-Host 'PASS extra hub rule rejected'
Assert-VerificationFails {
  $global:AMA17DeploymentTestState.NamespaceRules += @{ name = 'extra-ns-rule'; rights = @('Listen') }
} '*verification failed*'
Write-Host 'PASS extra namespace rule rejected'
Assert-VerificationFails {
  @($global:AMA17DeploymentTestState.Resources['AMA-17-Dev-rg'] | Where-Object { $_.name -eq 'fc-test' })[0].location = 'southindia'
} '*verification failed*'
Write-Host 'PASS Fabric capacity outside Central India rejected'
Assert-VerificationFails {
  @($global:AMA17DeploymentTestState.Resources['AMA-17-Dev-rg'] | Where-Object { $_.name -eq 'fc-test' })[0].name = 'fc-other'
} '*verification failed*'
Write-Host 'PASS missing Fabric capacity rejected'
Reset-State
Assert-VerificationFails { $global:AMA17DeploymentTestState.Auth.properties.globalValidation.requireAuthentication = $false } '*verification failed*'
Write-Host 'PASS review screen without required sign-in rejected (T-51)'
Assert-VerificationFails { $global:AMA17DeploymentTestState.AppSettings += @{ n = 'MICROSOFT_PROVIDER_AUTHENTICATION_SECRET'; v = 'abc~123' } } '*verification failed*'
Write-Host 'PASS review screen with a client secret setting rejected'
Assert-VerificationFails { $global:AMA17DeploymentTestState.AppSettings[2].v = 'a1B2c3D4e5F6g7H8i9J0k1L2m3N4o5P6q7R8==' } '*verification failed*'
Write-Host 'PASS a key value in the secret-name setting rejected'
Assert-VerificationFails {
  $global:AMA17DeploymentTestState.Auth.properties.identityProviders.azureActiveDirectory.validation.defaultAuthorizationPolicy.allowedPrincipals.identities = @()
} '*verification failed*'
Write-Host 'PASS review screen open to the whole tenant rejected'
Assert-VerificationFails { $global:AMA17DeploymentTestState.WebConfig.s = $false } '*verification failed*'
Write-Host 'PASS SCM site outside the access restrictions rejected'
foreach ($retired in 'AMA17_VIEWER_IDS', 'AMA17_APPROVER_IDS', 'AMA17_ADMIN_IDS') {
  Assert-VerificationFails { $global:AMA17DeploymentTestState.AppSettings += @{ n = $retired; v = '00000000-0000-0000-0000-0000000000aa' } } '*verification failed*'
}
Write-Host 'PASS retired object ID lists of the review screen rejected (T-91, 04 D-86)'
Assert-VerificationFails { $global:AMA17DeploymentTestState.Auth.properties.login.tokenStore.enabled = $false } '*verification failed*'
Assert-VerificationFails { $global:AMA17DeploymentTestState.Auth.properties.Remove('login') } '*verification failed*'
Write-Host 'PASS review screen without the token store rejected (roles claim)'
Reset-State
$shown = & $target @context -Verify 6>&1 | Out-String
if ($shown -notmatch 'INFO review screen AMA17_ROLE_SWITCH = true ') { throw 'the role switch value must be shown.' }
Reset-State
$global:AMA17DeploymentTestState.AppSettings = @($global:AMA17DeploymentTestState.AppSettings | Where-Object { $_.n -ne 'AMA17_ROLE_SWITCH' })
$shown = & $target @context -Verify 6>&1 | Out-String
if ($shown -notmatch 'AMA17_ROLE_SWITCH = \(not set: off\)') { throw 'a missing role switch must be shown as off.' }
Write-Host 'PASS -Verify shows the AMA17_ROLE_SWITCH value (on, and off when unset)'
Assert-VerificationFails { $global:AMA17DeploymentTestState.MockAuth.properties.platform.enabled = $false } '*verification failed*'
Write-Host 'PASS mock screen without sign-in rejected'
Assert-VerificationFails { $global:AMA17DeploymentTestState.MockAuth.properties.globalValidation.unauthenticatedClientAction = 'AllowAnonymous' } '*verification failed*'
Write-Host 'PASS mock screen allowing anonymous requests rejected'
Assert-VerificationFails { $global:AMA17DeploymentTestState.MockAuth.properties.globalValidation.excludedPaths = @('/scenarios') } '*verification failed*'
Write-Host 'PASS mock screen with anonymous paths rejected'
Assert-VerificationFails {
  $global:AMA17DeploymentTestState.MockAuth.properties.identityProviders.azureActiveDirectory.registration.clientSecretSettingName = 'microsoft-provider-authentication-secret'
} '*verification failed*'
Write-Host 'PASS mock screen with a client secret rejected'
Assert-VerificationFails {
  $global:AMA17DeploymentTestState.MockAuth.properties.identityProviders.azureActiveDirectory.validation.defaultAuthorizationPolicy.allowedPrincipals.identities = @()
} '*verification failed*'
Write-Host 'PASS mock screen open to the whole tenant rejected'
Reset-State
$global:AMA17DeploymentTestState.Outputs.mockScreenFqdn = ''
& $target @context -Verify
Write-Host 'PASS mock screen sign-in not checked while the screen is not deployed'
Assert-VerificationFails { $global:AMA17DeploymentTestState.BackupInstances = @{ value = @() } } '*verification failed*'
Write-Host 'PASS proposal store without a vaulted backup rejected (T-82)'
Assert-VerificationFails { $global:AMA17DeploymentTestState.BackupInstances.value[0].properties.currentProtectionState = 'ConfiguringProtectionFailed' } '*verification failed*'
Write-Host 'PASS failed backup configuration rejected'
Assert-VerificationFails { $global:AMA17DeploymentTestState.Locks = @('AzureBackupLock-DoNotDelete') } '*verification failed*'
Write-Host 'PASS delete lock added by Azure Backup reported'
Assert-VerificationFails { $global:AMA17DeploymentTestState.CosmosBackup = 'Periodic' } '*verification failed*'
Write-Host 'PASS Cosmos DB periodic backup rejected'
Assert-VerificationFails { $global:AMA17DeploymentTestState.Retention = '30' } '*verification failed*'
Write-Host 'PASS 30-day log retention rejected'
Reset-State
$env:AMA17_MOCK_IMAGE = 'cr.test/ama17-mock:1'
try {
  $caught = $null
  try { & $target @context -Plan } catch { $caught = $_ }
  if (-not $caught -or $caught.Exception.Message -notlike '*AMA17_MOCK_AUTH_CLIENT_ID is empty*') { throw "Expected the mock screen without sign-in to be refused; got $caught" }
  $env:AMA17_MOCK_AUTH_CLIENT_ID = '00000000-0000-0000-0000-0000000000cc'
  $caught = $null
  try { & $target @context -Plan } catch { $caught = $_ }
  if (-not $caught -or $caught.Exception.Message -notlike '*AMA17_MOCK_PRINCIPALS is empty*') { throw "Expected an empty mock allow-list to be refused; got $caught" }
  $env:AMA17_REVIEW_PRINCIPALS = '00000000-0000-0000-0000-0000000000aa'
  & $target @context -Plan
} finally {
  foreach ($name in 'AMA17_MOCK_IMAGE', 'AMA17_MOCK_AUTH_CLIENT_ID', 'AMA17_MOCK_PRINCIPALS', 'AMA17_REVIEW_PRINCIPALS') { Remove-Item "Env:\$name" -ErrorAction SilentlyContinue }
}
Write-Host 'PASS mock screen deployment refused without sign-in or allow-list; the review allow-list is the default'
Reset-State
$global:AMA17DeploymentTestState.Outputs.Remove('rxPolicyAssignmentNames')
& $target @context -Verify
Write-Host 'PASS policy checks skipped before the policy module was deployed (T-34)'
Assert-VerificationFails { $global:AMA17DeploymentTestState.Policies['AMA-17-Dev-rg'].RemoveAt(4) } '*verification failed*'
Write-Host 'PASS missing public access assignment rejected'
Assert-VerificationFails { $global:AMA17DeploymentTestState.Policies['AMA-17-Dev-Moc-rg'].RemoveAt(0) } '*verification failed*'
Write-Host 'PASS missing allowed locations on the mock group rejected'
Assert-VerificationFails {
  @($global:AMA17DeploymentTestState.Policies['AMA-17-Dev-rg'] | Where-Object { $_.n -eq 'ama17-allowed-locations' })[0].l = @('southindia')
} '*verification failed*'
Write-Host 'PASS allowed locations without Central India rejected (D-56)'
Assert-VerificationFails {
  @($global:AMA17DeploymentTestState.Policies['AMA-17-Dev-rg'] | Where-Object { $_.n -eq 'ama17-pna-cognitive' })[0].e = 'Deny'
} '*verification failed*'
Write-Host 'PASS Deny on Cognitive Services rejected (D-54 window must deploy)'
Assert-VerificationFails {
  @($global:AMA17DeploymentTestState.Policies['AMA-17-Dev-rg'] | Where-Object { $_.n -eq 'ama17-tagfix-res-costcontrol' })[0].m = 'DoNotEnforce'
} '*verification failed*'
Write-Host 'PASS tag Modify assignment that does not enforce rejected'
Assert-VerificationFails {
  $global:AMA17DeploymentTestState.Policies['AMA-17-Dev-Moc-rg'].Add((New-PolicyAssignment $closedPolicyRows[0]))
} '*verification failed*'
Write-Host 'PASS closed-network policy on the mock group rejected'
Assert-VerificationFails { $global:AMA17DeploymentTestState.Exemptions.Remove('ama17-d55-eventhubs-localauth') } '*Azure CLI failed*'
Write-Host 'PASS missing D-55 exemption rejected'
Assert-VerificationFails {
  $global:AMA17DeploymentTestState.Exemptions['ama17-d55-eventhubs-localauth'].a = '/x/policyAssignments/ama17-eh-namespace-rules'
} '*verification failed*'
Write-Host 'PASS D-55 exemption on the namespace rule policy rejected'
Assert-VerificationFails {
  $global:AMA17DeploymentTestState.PolicyStates['AMA-17-Dev-rg'].Add(@{
    a = 'ama17-pna-cognitive'; c = 'NonCompliant'; r = '/s/x/providers/Microsoft.CognitiveServices/accounts/aif-test' })
} '*verification failed*'
Write-Host 'PASS Foundry left open (D-54) reported as non-compliant'
Assert-VerificationFails { $global:AMA17DeploymentTestState.PolicyStates['AMA-17-Dev-Moc-rg'].Clear() } '*verification failed*'
Write-Host 'PASS not yet evaluated compliance rejected'
# -PolicyOnly (T-34, user decision 2026-11-06): the policy module alone, create-only what-if gate.
Reset-State
& $target @context -PolicyOnly -Plan
$state = $global:AMA17DeploymentTestState
if ($state.PolicyDeployments.Count -ne 0 -or $state.SavedOutputs) { throw 'PolicyOnly -Plan must not deploy or write.' }
$rxp = $state.PolicyParameters['AMA-17-Dev-rg'].parameters
$mkp = $state.PolicyParameters['AMA-17-Dev-Moc-rg'].parameters
if (-not $rxp.closedNetwork.value -or $rxp.reviewAppName.value -ne 'app-review' -or $rxp.logAnalyticsName.value -ne 'log-test' -or
  $rxp.appInsightsName.value -ne 'appi-test' -or $rxp.eventHubsNamespaceName.value -ne 'evhns-test') { throw 'rx policy parameters differ.' }
if ($mkp.PSObject.Properties['closedNetwork'] -or $mkp.PSObject.Properties['reviewAppName']) { throw 'mock policy must not get closed-network values.' }
if ((@($rxp.allowedLocations.value) -join ',') -ne 'southindia,centralindia' -or (@($mkp.allowedLocations.value) -join ',') -ne 'southindia,centralindia') {
  throw 'allowed locations differ from main.bicep.'
}
if ($rxp.tags.value.SecurityControl -ne 'Ignore' -or $rxp.tags.value.CostControl -ne 'Ignore') { throw 'required tags missing.' }
Write-Host 'PASS PolicyOnly -Plan passes the main.bicep values and stays read-only'
Reset-State
& $target @context -PolicyOnly
$state = $global:AMA17DeploymentTestState
if ($state.PolicyDeployments.Count -ne 2 -or $state.PolicyDeployments[0] -notmatch '^AMA-17-Dev-rg/ama17-policy-rx-\d{8}-\d{4}$' -or
  $state.PolicyDeployments[1] -notmatch '^AMA-17-Dev-Moc-rg/ama17-policy-moc-\d{8}-\d{4}$') { throw "unexpected deployments: $($state.PolicyDeployments -join ', ')" }
if (-not $state.SavedOutputs -or @($state.SavedOutputs.rxPolicyAssignmentNames)[0] -ne 'ama17-from-AMA-17-Dev-rg' -or
  @($state.SavedOutputs.mockPolicyAssignmentNames)[0] -ne 'ama17-from-AMA-17-Dev-Moc-rg' -or $state.SavedOutputs.deploymentName -ne 'test-foundation') {
  throw 'outputs.json not updated with the assignment names (foundation deployment name must stay).'
}
Write-Host 'PASS PolicyOnly deploys both groups and records the assignment names'
if ($state.DeletedPolicies.Count -ne 0) { throw 'nothing to retire, nothing may be deleted.' }
function Add-RetiredPolicies {
  $retired = @{ n = 'ama17-diagnostics'; d = '/providers/Microsoft.Authorization/policyDefinitions/7f89b1eb-583c-429a-8828-af049802c1d9'; e = $null; m = 'Default'; l = $null }
  $global:AMA17DeploymentTestState.Policies['AMA-17-Dev-rg'].Add($retired.Clone())
  $global:AMA17DeploymentTestState.Policies['AMA-17-Dev-Moc-rg'].Add($retired.Clone())
  $global:AMA17DeploymentTestState.Policies['AMA-17-Dev-rg'].Add(@{ n = 'ama17-other'; d = 'x'; e = $null; m = 'Default'; l = $null })
}
Assert-VerificationFails { Add-RetiredPolicies } '*verification failed*'
Reset-State
Add-RetiredPolicies
Write-Host 'PASS the retired diagnostics assignment fails -Verify while it exists'
& $target @context -PolicyOnly -Plan
if ($global:AMA17DeploymentTestState.DeletedPolicies.Count -ne 0) { throw 'PolicyOnly -Plan must not delete.' }
& $target @context -PolicyOnly
$deleted = @($global:AMA17DeploymentTestState.DeletedPolicies)
if (($deleted -join ',') -ne 'AMA-17-Dev-rg/ama17-diagnostics,AMA-17-Dev-Moc-rg/ama17-diagnostics') { throw "unexpected deletions: $($deleted -join ', ')" }
Write-Host 'PASS PolicyOnly deletes only the listed retired assignment, after deploying'
foreach ($kind in 'Modify', 'Delete', 'Unsupported') {
  Reset-State
  $global:AMA17DeploymentTestState.PolicyWhatIf['AMA-17-Dev-Moc-rg'] += @{ changeType = $kind; resourceId = '/x/existing' }
  $caught = $null
  try { & $target @context -PolicyOnly } catch { $caught = $_ }
  if (-not $caught -or $caught.Exception.Message -notlike '*not deploying*' -or $global:AMA17DeploymentTestState.PolicyDeployments.Count -ne 0) {
    throw "PolicyOnly must stop on $kind before any deployment."
  }
}
Write-Host 'PASS PolicyOnly stops before deploying on Modify, Delete or Unsupported'
Reset-State
$global:AMA17DeploymentTestState.Status = 'Failed'
& $target @context -PolicyOnly -Verify
Write-Host 'PASS PolicyOnly -Verify runs the policy checks only'
Reset-State
$global:AMA17DeploymentTestState.PolicyStates['AMA-17-Dev-rg'].Add(@{ a = 'ama17-diagnostics'; c = 'NonCompliant'; r = '/s/x/providers/Microsoft.Web/sites/f' })
$caught = $null
try { & $target @context -PolicyOnly -Verify } catch { $caught = $_ }
if (-not $caught -or $caught.Exception.Message -notlike '*Policy verification failed*') { throw 'PolicyOnly -Verify must fail on non-compliance.' }
Write-Host 'PASS PolicyOnly -Verify rejects non-compliance'
Reset-State
$ghost = '/s/x/providers/Microsoft.EventGrid/systemTopics/st-ghost'
$global:AMA17DeploymentTestState.MissingIds = @($ghost)
$global:AMA17DeploymentTestState.PolicyStates['AMA-17-Dev-rg'].Add(@{ a = 'ama17-tag-costcontrol'; c = 'NonCompliant'; r = $ghost })
& $target @context -PolicyOnly -Verify
Write-Host 'PASS stale state of a deleted resource is reported, not failed'
Reset-State
$global:AMA17DeploymentTestState.PolicyStates['AMA-17-Dev-rg'].Add(@{ a = 'ama17-tag-costcontrol'; c = 'NonCompliant'; r = '/s/x/providers/Microsoft.EventGrid/systemTopics/st-live' })
$caught = $null
try { & $target @context -PolicyOnly -Verify } catch { $caught = $_ }
if (-not $caught) { throw 'a non-compliant existing resource must fail.' }
Write-Host 'PASS non-compliant existing resource still fails'
Write-Host 'PASS 46 tests'
