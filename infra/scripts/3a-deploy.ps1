<#
.SYNOPSIS
  Stage 3a-2: deploy infra/main.bicep (both resource groups) and save the outputs to .azure/<env>/outputs.json.
  Resource groups are created beforehand by infra/scripts/predeploy/3a-resource-groups.ps1.

.DESCRIPTION
  Supply the approved subscription, tenant and account as runtime arguments; all Azure commands are scoped to it.
  -Plan    Run what-if only and print a summary. No changes.
  (none)   Deploy, then save outputs (no secrets) to .azure/<env>/outputs.json.
  -Verify  Read-only checks: every resource in both resource groups has the required tags and is in the expected
           region; services that must be closed have public network access disabled; private endpoints are
           approved; Event Hubs SAS is limited to the Listen-only hub rule (D-55); the role assignments of design doc
           5.2 exist; the review screen requires Entra sign-in, keeps the token store on (roles claim, 04 D-86), has none of
           the retired AMA17_VIEWER_IDS / AMA17_APPROVER_IDS / AMA17_ADMIN_IDS and shows AMA17_ROLE_SWITCH (T-91); the
           Azure Policy assignments and the four exemptions of T-34 exist and no resource is
           non-compliant (skipped while outputs.json predates the policy module). Exit code 1 on any failure.
  -PolicyOnly  Only the Azure Policy module (T-34) on both groups, with the values main.bicep passes (names from
           .azure/<env>/outputs.json). -PolicyOnly -Plan: what-if only, and the retired assignments to delete.
           -PolicyOnly: what-if, stop unless every change is a create (or no change), deploy ama17-policy-<rx|moc>-<time>,
           delete the retired assignments ($retiredPolicies only), add the assignment names to outputs.json.
           -PolicyOnly -Verify: the policy checks only.

  Values that must not be committed are read from environment variables (see infra/main.bicepparam):
    AMA17_FABRIC_ADMIN  (defaults to the signed-in user)
    AMA17_REVIEW_IPS    comma-separated CIDRs for the review screen
    AMA17_REVIEW_AUTH_CLIENT_ID / AMA17_REVIEW_PRINCIPALS   Easy Auth app registration and allowed object IDs (T-49);
                        read from .azure/<env>/easyauth.json (3c-easyauth-app.ps1) when not set
    AMA17_LAKEHOUSE_SQL_ENDPOINT, AMA17_EVENTHOUSE_URI,
    AMA17_EVENTHOUSE_DATABASE (from .azure/<env>/fabric.json), AMA17_APP_KEYS=true (function key into Key Vault, T-28),
    AMA17_FABRIC_RUNNERS (default: the allowed principals; may read the runner key from the Fabric notebook, D-33)
    AMA17_MOCK_AUTH_CLIENT_ID / AMA17_MOCK_PRINCIPALS   mock HES/MDMS screen sign-in (default principals: the review
                        screen's); read from .azure/<env>/mock-easyauth.json (3c-mock-easyauth-app.ps1) when not set.
                        Deploying the mock screen (AMA17_MOCK_IMAGE) without a client ID is refused.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)]
  [guid]$SubscriptionId,
  [Parameter(Mandatory)]
  [guid]$ExpectedTenantId,
  [Parameter(Mandatory)]
  [ValidateNotNullOrEmpty()]
  [string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Plan')]
  [switch]$Plan,
  [Parameter(ParameterSetName = 'Verify')]
  [switch]$Verify,
  # Policy module only (T-34, user decision 2026-11-06): deploy infra/modules/policy.bicep to both groups with the
  # values main.bicep passes, without redeploying the other resources. Combine with -Plan or -Verify.
  [switch]$PolicyOnly,
  [ValidatePattern('^[a-z0-9-]+$')]
  [string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$context = @{
  SubscriptionId = $SubscriptionId
  ExpectedTenantId = $ExpectedTenantId
  ExpectedAccount = $ExpectedAccount
}
& (Join-Path $PSScriptRoot 'predeploy\3a-resource-groups.ps1') @context -Verify

$infra = Resolve-Path (Join-Path $PSScriptRoot '..')
$template = Join-Path $infra 'main.bicep'
$parameters = Join-Path $infra 'main.bicepparam'
$rxGroup = $env:AMA17_RG ?? 'AMA-17-Dev-rg'
# main.bicepparam reads AMA17_MOCK_RG with the same default.
$mockGroup = $env:AMA17_MOCK_RG ?? 'AMA-17-Dev-Moc-rg'
$expected = @{ $rxGroup = 'southindia'; $mockGroup = 'centralindia' }
# Fabric runs in Central India although its capacity resource lives in the receiving group (D-56).
$fabricLocation = 'centralindia'
$outputsPath = Join-Path $infra "..\.azure\$Env\outputs.json"
# Easy Auth values saved by infra/scripts/postdeploy/3c-easyauth-app.ps1 (Git-ignored); environment variables win.
$easyAuthPath = Join-Path $infra "..\.azure\$Env\easyauth.json"
if (Test-Path -LiteralPath $easyAuthPath) {
  $easyAuth = Get-Content -Raw -LiteralPath $easyAuthPath | ConvertFrom-Json
  if (-not $env:AMA17_REVIEW_AUTH_CLIENT_ID -and $easyAuth.clientId) { $env:AMA17_REVIEW_AUTH_CLIENT_ID = $easyAuth.clientId }
  if (-not $env:AMA17_REVIEW_PRINCIPALS -and $easyAuth.PSObject.Properties['allowedPrincipalIds']) {
    $env:AMA17_REVIEW_PRINCIPALS = @($easyAuth.allowedPrincipalIds) -join ','
  }
}
# Mock HES/MDMS screen sign-in saved by infra/scripts/postdeploy/3c-mock-easyauth-app.ps1 (Git-ignored); environment variables win.
$mockEasyAuthPath = Join-Path $infra "..\.azure\$Env\mock-easyauth.json"
if (Test-Path -LiteralPath $mockEasyAuthPath) {
  $mockEasyAuth = Get-Content -Raw -LiteralPath $mockEasyAuthPath | ConvertFrom-Json
  if (-not $env:AMA17_MOCK_AUTH_CLIENT_ID -and $mockEasyAuth.clientId) { $env:AMA17_MOCK_AUTH_CLIENT_ID = $mockEasyAuth.clientId }
  if (-not $env:AMA17_MOCK_PRINCIPALS -and $mockEasyAuth.PSObject.Properties['allowedPrincipalIds']) {
    $env:AMA17_MOCK_PRINCIPALS = @($mockEasyAuth.allowedPrincipalIds) -join ','
  }
}
if (-not $env:AMA17_MOCK_PRINCIPALS -and $env:AMA17_REVIEW_PRINCIPALS) { $env:AMA17_MOCK_PRINCIPALS = $env:AMA17_REVIEW_PRINCIPALS }
# The demo operator also runs the Fabric notebooks that read the runner key (04 D-33).
if (-not $env:AMA17_FABRIC_RUNNERS -and $env:AMA17_REVIEW_PRINCIPALS) { $env:AMA17_FABRIC_RUNNERS = $env:AMA17_REVIEW_PRINCIPALS }
# Fabric endpoints for the app settings (infra/scripts/postdeploy/3e-fabric-endpoints.ps1); environment variables win.
$fabricPath = Join-Path $infra "..\.azure\$Env\fabric.json"
if (Test-Path -LiteralPath $fabricPath) {
  $fabricEndpoints = Get-Content -Raw -LiteralPath $fabricPath | ConvertFrom-Json
  if (-not $env:AMA17_LAKEHOUSE_SQL_ENDPOINT) { $env:AMA17_LAKEHOUSE_SQL_ENDPOINT = $fabricEndpoints.lakehouseSqlEndpoint }
  if (-not $env:AMA17_EVENTHOUSE_URI) { $env:AMA17_EVENTHOUSE_URI = $fabricEndpoints.eventhouseUri }
  if (-not $env:AMA17_EVENTHOUSE_DATABASE) { $env:AMA17_EVENTHOUSE_DATABASE = $fabricEndpoints.eventhouseDatabase }
}

function Invoke-DeploymentCli([string[]]$Arguments) {
  $result = az @Arguments --subscription $SubscriptionId --only-show-errors
  if ($LASTEXITCODE -ne 0) { throw "Azure CLI failed (exit $LASTEXITCODE): az $($Arguments -join ' ')" }
  if (-not $result) { throw "Azure CLI returned no result: az $($Arguments -join ' ')" }
  return $result
}

# Azure Policy of T-34 (infra/modules/policy.bicep): name -> built-in definition, effect parameter ('' when the
# definition has none) and enforcement mode. Every group gets region, tags and diagnostics; the receiving group also
# gets the closed-network and Event Hubs SAS policies.
$commonPolicies = [ordered]@{
  'ama17-allowed-locations' = @('e56962a6-4747-49cd-b67b-bf8b01975c4c', 'Deny', 'Default')
  'ama17-tagfix-res-securitycontrol' = @('5ffd78d9-436d-4b41-a421-5baa819e3008', '', 'Default')
  'ama17-tagfix-rg-securitycontrol' = @('d157c373-a6c4-483d-aaad-570756956268', '', 'Default')
  'ama17-tagfix-res-costcontrol' = @('5ffd78d9-436d-4b41-a421-5baa819e3008', '', 'Default')
  'ama17-tagfix-rg-costcontrol' = @('d157c373-a6c4-483d-aaad-570756956268', '', 'Default')
  'ama17-diag-keyvault' = @('cf820ca0-f99e-4f3e-84fb-66e913812d21', 'AuditIfNotExists', 'Default')
  'ama17-diag-eventhubs' = @('83a214f7-d01a-484b-91a9-ed54470c9a6a', 'AuditIfNotExists', 'Default')
  'ama17-diag-search' = @('b4330a05-a843-4bc8-bf9a-cacce50c67f4', 'AuditIfNotExists', 'Default')
  'ama17-diag-appservice' = @('91a78b24-f231-4a8a-8da9-02c35b2b6510', 'AuditIfNotExists', 'Default')
  'ama17-diag-functions' = @('a209d6bd-0ace-468c-9883-71a82870b46b', 'AuditIfNotExists', 'Default')
  'ama17-diag-aiservices' = @('1b4d1c4e-934c-4703-944c-27c82c06bebb', 'AuditIfNotExists', 'Default')
}
$closedPolicies = [ordered]@{
  'ama17-pna-storage' = @('b2982f36-99f2-4db5-8eff-283140c09693', 'Deny', 'Default')
  'ama17-pna-keyvault' = @('405c5871-3e91-4644-8a63-58e19d68ff5b', 'Deny', 'Default')
  'ama17-pna-eventhubs' = @('0602787f-9896-402a-a6e1-39ee63ee435e', 'Deny', 'Default')
  'ama17-pna-cosmosdb' = @('797b37f7-06b8-444c-b1ad-fc62867f335a', 'Deny', 'Default')
  'ama17-pna-search' = @('ee980b6d-0eca-4501-8d54-f6290fd512c3', 'Deny', 'Default')
  'ama17-pna-cognitive' = @('0725b4dd-7e76-479c-a735-68e7ee23d5ca', 'Audit', 'Default')
  'ama17-pna-appservice' = @('1b5ef780-c53c-4a64-87f3-bb9c8c8094ba', 'Audit', 'Default')
  'ama17-pna-loganalytics' = @('6c53d030-cc64-46f0-906d-2bc061cd1334', 'Audit', 'Default')
  'ama17-pna-appinsights' = @('1bc02227-0cb6-4e11-8f53-eb0b22eab7e8', 'Audit', 'Default')
  'ama17-eh-localauth' = @('5d4e3c65-4873-47be-94f3-6f8b953a3598', 'Audit', 'Default')
  'ama17-eh-namespace-rules' = @('b278e460-7cfc-4451-8294-cccc40a940d7', 'Audit', 'Default')
}

# Replaced in T-34 (user decision 2026-11-06): the generic diagnostic-settings built-in 7f89b1eb flagged every resource.
# Replaced on 2026-11-19 (user decision): the evaluate-only tag assignments, by the Modify tag assignments (ama17-tagfix-*).
$retiredPolicies = @('ama17-diagnostics', 'ama17-tag-securitycontrol', 'ama17-tag-costcontrol')

function Test-PolicyCompliance($Outputs) {
  $ok = $true
  $wanted = @{ $rxGroup = [ordered]@{}; $mockGroup = [ordered]@{} }
  foreach ($k in $commonPolicies.Keys) { $wanted[$rxGroup][$k] = $commonPolicies[$k]; $wanted[$mockGroup][$k] = $commonPolicies[$k] }
  foreach ($k in $closedPolicies.Keys) { $wanted[$rxGroup][$k] = $closedPolicies[$k] }
  $allowedLocations = @('centralindia', 'southindia')
  foreach ($group in @($rxGroup, $mockGroup)) {
    $assignments = @(Invoke-DeploymentCli @(
      'policy', 'assignment', 'list', '--resource-group', $group, '--query',
      '[].{n:name,d:policyDefinitionId,m:enforcementMode,e:parameters.effect.value,l:parameters.listOfAllowedLocations.value}',
      '--output', 'json'
    ) | ConvertFrom-Json | Where-Object { $_ })
    foreach ($name in $wanted[$group].Keys) {
      $definition, $effect, $mode = $wanted[$group][$name]
      $a = @($assignments | Where-Object { $_.n -eq $name })
      if ($a.Count -ne 1) { Write-Host "NG  policy assignment missing in ${group}: $name"; $ok = $false; continue }
      $a = $a[0]
      $problems = @()
      if (($a.d -split '/')[-1] -ne $definition) { $problems += "definition $($a.d)" }
      if ([string]$a.e -ne $effect) { $problems += "effect '$($a.e)' (expected '$effect')" }
      if ($a.m -ne $mode) { $problems += "enforcementMode $($a.m) (expected $mode)" }
      if ($name -eq 'ama17-allowed-locations' -and ((@($a.l) | Sort-Object) -join ',') -ne ($allowedLocations -join ',')) {
        $problems += "locations $(@($a.l) -join ',')"
      }
      if ($problems) { Write-Host "NG  policy assignment ${group}/${name}: $($problems -join '; ')"; $ok = $false }
    }
    $extra = @($assignments | Where-Object { $_.n -like 'ama17-*' -and -not $wanted[$group].Contains($_.n) })
    if ($extra) { Write-Host "NG  unexpected policy assignments in ${group}: $(($extra.n) -join ', ')"; $ok = $false }
  }
  # Exemptions of the accepted deviations (Waiver): D-46, D-39 (two), D-55. Nothing else is exempted.
  $site = "/subscriptions/$SubscriptionId/resourceGroups/$rxGroup/providers/Microsoft.Web/sites/$($Outputs.rxReviewAppName)"
  $namespace = "/subscriptions/$SubscriptionId/resourceGroups/$rxGroup/providers/Microsoft.EventHub/namespaces/$($Outputs.rxEventHubsNamespace)"
  $exemptions = @(
    @('ama17-d46-review-public', $site, 'ama17-pna-appservice'),
    @('ama17-d39-loganalytics-public', $Outputs.rxLogAnalyticsId, 'ama17-pna-loganalytics'),
    @('ama17-d39-appinsights-public', $Outputs.rxAppInsightsId, 'ama17-pna-appinsights'),
    @('ama17-d55-eventhubs-localauth', $namespace, 'ama17-eh-localauth')
  )
  foreach ($row in $exemptions) {
    $name, $scope, $assignment = $row
    $e = Invoke-DeploymentCli @('policy', 'exemption', 'show', '--name', $name, '--scope', $scope,
      '--query', '{a:policyAssignmentId,c:exemptionCategory}', '--output', 'json') | ConvertFrom-Json
    if (($e.a -split '/')[-1] -ne $assignment -or $e.c -ne 'Waiver') {
      Write-Host "NG  policy exemption ${name}: assignment $($e.a), category $($e.c)"; $ok = $false
    }
  }
  # Compliance of the ama17-* assignments. Exempt resources are reported as Exempt, not NonCompliant.
  foreach ($group in @($rxGroup, $mockGroup)) {
    $states = @(Invoke-DeploymentCli @(
      'policy', 'state', 'list', '--resource-group', $group, '--query',
      "[?starts_with(policyAssignmentName, 'ama17-')].{a:policyAssignmentName,c:complianceState,r:resourceId}",
      '--output', 'json'
    ) | ConvertFrom-Json | Where-Object { $_ })
    if ($states.Count -eq 0) {
      Write-Host "NG  policy compliance in ${group}: not evaluated yet (wait or run az policy state trigger-scan --resource-group $group)"
      $ok = $false
      continue
    }
    $bad = @($states | Where-Object { $_.c -eq 'NonCompliant' })
    $live = @()
    foreach ($s in $bad) {
      # A state can outlive its resource (e.g. a system topic Defender for Storage created and removed, T-34). Only a
      # ResourceNotFound answer makes it stale; any other error keeps it NG.
      $probe = az resource show --ids $s.r --query id --output tsv --subscription $SubscriptionId --only-show-errors 2>&1
      if ($LASTEXITCODE -ne 0 -and "$probe" -match 'ResourceNotFound') {
        Write-Host "STALE policy ${group}: $($s.a) state of a deleted resource (ignored until the next evaluation): $(($s.r -split '/providers/')[-1])"
        continue
      }
      Write-Host "NG  policy ${group}: $($s.a) non-compliant: $(($s.r -split '/providers/')[-1])"
      $live += $s
    }
    if ($live) { $ok = $false }
    $counts = ($states | Group-Object c | ForEach-Object { "$($_.Name) $($_.Count)" }) -join ', '
    Write-Host "Policy compliance ${group}: $counts"
  }
  return $ok
}

function Invoke-Verify {
  if (-not (Test-Path -LiteralPath $outputsPath)) { throw 'Deployment outputs are missing; cannot verify foundation.' }
  $outputs = Get-Content -Raw -LiteralPath $outputsPath | ConvertFrom-Json
  $deployment = Invoke-DeploymentCli @(
    'deployment', 'group', 'show', '--resource-group', $rxGroup, '--name', $outputs.deploymentName, '--output', 'json'
  ) | ConvertFrom-Json
  if ($deployment.properties.provisioningState -ne 'Succeeded') { throw 'Foundation deployment has not succeeded.' }
  $failed = $false
  $fabricFound = $false
  $commonTags = Get-Content -Raw -LiteralPath (Join-Path $infra 'tags.json') | ConvertFrom-Json -AsHashtable
  $commonTags.SecurityControl = 'Ignore'
  $commonTags.CostControl = 'Ignore'
  $requiredTypes = @{
    $rxGroup = @{
      'Microsoft.Network/virtualNetworks' = 1; 'Microsoft.OperationalInsights/workspaces' = 1
      'Microsoft.Insights/components' = 1; 'Microsoft.KeyVault/vaults' = 1
      'Microsoft.Storage/storageAccounts' = 3; 'Microsoft.EventHub/namespaces' = 1
      'Microsoft.CognitiveServices/accounts' = 2; 'Microsoft.Search/searchServices' = 1
      'Microsoft.DocumentDB/databaseAccounts' = 1; 'Microsoft.ApiManagement/service' = 1
      'Microsoft.Web/sites' = 3; 'Microsoft.Web/serverfarms' = 3; 'Microsoft.Fabric/capacities' = 1
    }
    $mockGroup = @{
      'Microsoft.Network/virtualNetworks' = 1; 'Microsoft.Network/natGateways' = 1
      'Microsoft.Network/publicIPAddresses' = 1; 'Microsoft.OperationalInsights/workspaces' = 1
      'Microsoft.KeyVault/vaults' = 1; 'Microsoft.Storage/storageAccounts' = 1
      'Microsoft.ContainerRegistry/registries' = 1; 'Microsoft.ManagedIdentity/userAssignedIdentities' = 1
      'Microsoft.App/managedEnvironments' = 1
    }
  }
  # Types that must not accept public traffic (receiving side). APIM is the public entry point; the review app is
  # IP-restricted (D-27); the mock side stands for the utility premises.
  $closedTypes = @(
    'Microsoft.KeyVault/vaults', 'Microsoft.Storage/storageAccounts', 'Microsoft.EventHub/namespaces',
    'Microsoft.CognitiveServices/accounts', 'Microsoft.Search/searchServices', 'Microsoft.DocumentDB/databaseAccounts'
  )
  foreach ($group in $expected.Keys) {
    $resources = @(Invoke-DeploymentCli @('resource', 'list', '--resource-group', $group, '--output', 'json') |
      ConvertFrom-Json -AsHashtable)
    foreach ($type in $requiredTypes[$group].Keys) {
      $count = @($resources | Where-Object { $_.type -eq $type }).Count
      if ($count -lt $requiredTypes[$group][$type]) {
        Write-Host "NG  $group missing resources: $type ($count/$($requiredTypes[$group][$type]))"
        $failed = $true
      }
    }
    Write-Host "== $group ($($resources.Count) resources)"
    foreach ($r in $resources) {
      $problems = @()
      $tags = if ($r.ContainsKey('tags')) { $r.tags } else { $null }
      foreach ($key in $commonTags.Keys) {
        if (-not $tags -or -not $tags.ContainsKey($key) -or $tags[$key] -ne $commonTags[$key]) {
          $problems += "tag $key differs"
        }
      }
      $wantedLocation = if ($r.type -eq 'Microsoft.Fabric/capacities') { $fabricLocation } else { $expected[$group] }
      if ($r.type -eq 'Microsoft.Fabric/capacities' -and $r.name -eq $outputs.rxFabricCapacityName) { $fabricFound = $true }
      if ($r.location -notin @($wantedLocation, 'global')) { $problems += "location $($r.location)" }
      if ($group -eq $rxGroup -and $r.type -in $closedTypes) {
        $access = Invoke-DeploymentCli @('resource', 'show', '--ids', $r.id, '--query', 'properties.publicNetworkAccess', '--output', 'tsv')
        if ($access -notin @('Disabled', 'disabled')) { $problems += "publicNetworkAccess=$access" }
      }
      if ($group -eq $rxGroup -and $r.type -eq 'Microsoft.Web/sites' -and $r.name -like 'func-*') {
        $access = Invoke-DeploymentCli @('resource', 'show', '--ids', $r.id, '--query', 'properties.publicNetworkAccess', '--output', 'tsv')
        if ($access -ne 'Disabled') { $problems += "publicNetworkAccess=$access" }
      }
      if ($problems -and $r.type -eq 'Microsoft.EventGrid/systemTopics') {
        # Microsoft Defender for Storage (malware scanning) creates these system topics on its own; they are not in Bicep.
        $problems += 'created by Defender for Storage: add the tags with az resource tag --is-incremental (06-tasks T-29)'
      }
      if ($problems) { Write-Host "NG  $($r.type)/$($r.name): $($problems -join '; ')"; $failed = $true }
    }
  }
  if (-not $fabricFound) { Write-Host "NG  Fabric capacity $($outputs.rxFabricCapacityName) not found in $rxGroup"; $failed = $true }
  $pe = @(Invoke-DeploymentCli @(
    'network', 'private-endpoint', 'list', '--resource-group', $rxGroup,
    '--query', '[].{n:name,s:privateLinkServiceConnections[0].privateLinkServiceConnectionState.status}', '--output', 'json'
  ) | ConvertFrom-Json)
  if ($pe.Count -ne 16) { Write-Host "NG  private endpoint count: $($pe.Count)/16"; $failed = $true }
  foreach ($p in $pe) { if ($p.s -ne 'Approved') { Write-Host "NG  private endpoint $($p.n): $($p.s)"; $failed = $true } }
  Write-Host "Private endpoints approved: $(@($pe | Where-Object { $_.s -eq 'Approved' }).Count)/$(@($pe).Count)"
  # Event Hubs SAS (D-55): local auth is enabled on purpose, but only the Listen-only hub rule may exist besides the
  # built-in namespace rule (removed or rotated right after enabling).
  $ehArgs = @('--resource-group', $rxGroup, '--namespace-name', $outputs.rxEventHubsNamespace)
  $localAuthDisabled = Invoke-DeploymentCli @(
    'eventhubs', 'namespace', 'show', '--resource-group', $rxGroup, '--name', $outputs.rxEventHubsNamespace,
    '--query', 'disableLocalAuth', '--output', 'tsv'
  )
  if ($localAuthDisabled -ne 'false') { Write-Host "NG  Event Hubs local auth must be enabled for D-55 (disableLocalAuth=$localAuthDisabled)"; $failed = $true }
  $hubRules = @(Invoke-DeploymentCli (@('eventhubs', 'eventhub', 'authorization-rule', 'list') + $ehArgs + @(
    '--eventhub-name', $outputs.rxEventHubName, '--output', 'json')) | ConvertFrom-Json)
  $listenOnly = @($hubRules | Where-Object {
    $_.name -eq $outputs.rxEventHubListenRuleName -and @($_.rights).Count -eq 1 -and @($_.rights)[0] -eq 'Listen'
  })
  if ($hubRules.Count -ne 1 -or $listenOnly.Count -ne 1) {
    Write-Host "NG  Event Hubs hub rules must be only $($outputs.rxEventHubListenRuleName) with Listen: $(($hubRules | ForEach-Object { "$($_.name)=$(@($_.rights) -join '+')" }) -join ', ')"
    $failed = $true
  }
  $namespaceRules = @(Invoke-DeploymentCli (@('eventhubs', 'namespace', 'authorization-rule', 'list') + $ehArgs + @(
    '--output', 'json')) | ConvertFrom-Json | Where-Object { $_ })
  $extraRules = @($namespaceRules | Where-Object { $_.name -ne 'RootManageSharedAccessKey' })
  if ($extraRules) { Write-Host "NG  unexpected Event Hubs namespace rules: $(($extraRules.name) -join ', ')"; $failed = $true }
  Write-Host "Event Hubs SAS: hub rules $($hubRules.Count), namespace rules $($namespaceRules.Count)"
  # Role assignments (design doc 5.2): principal -> target resource name -> role. Names come from the outputs.
  $appi = ($outputs.rxAppInsightsId -split '/')[-1]
  $expectedRoles = @(
    @('rxFuncAgentrunPrincipalId', $outputs.rxFuncStorageName, 'Storage Blob Data Owner'),
    @('rxFuncAgentrunPrincipalId', $outputs.rxFuncStorageName, 'Storage Queue Data Contributor'),
    @('rxFuncAgentrunPrincipalId', $outputs.rxFuncStorageName, 'Storage Table Data Contributor'),
    @('rxFuncAgentrunPrincipalId', $appi, 'Monitoring Metrics Publisher'),
    @('rxFuncAgentrunPrincipalId', $outputs.rxStorageName, 'Storage Queue Data Contributor'),
    @('rxFuncAgentrunPrincipalId', $outputs.rxStorageName, 'Storage Table Data Contributor'),
    @('rxFuncAgentrunPrincipalId', $outputs.rxStorageName, 'Storage Blob Data Contributor'),
    @('rxFuncAgentrunPrincipalId', $outputs.rxContentSafetyName, 'Cognitive Services User'),
    @('rxFuncAgentrunPrincipalId', $outputs.rxFoundryProjectName, 'Foundry User'),
    @('rxFuncPropapiPrincipalId', $outputs.rxFuncStorageName, 'Storage Blob Data Owner'),
    @('rxFuncPropapiPrincipalId', $outputs.rxFuncStorageName, 'Storage Queue Data Contributor'),
    @('rxFuncPropapiPrincipalId', $outputs.rxFuncStorageName, 'Storage Table Data Contributor'),
    @('rxFuncPropapiPrincipalId', $appi, 'Monitoring Metrics Publisher'),
    @('rxFuncPropapiPrincipalId', $outputs.rxStorageName, 'Storage Queue Data Contributor'),
    @('rxFuncPropapiPrincipalId', $outputs.rxStorageName, 'Storage Table Data Contributor'),
    @('rxFuncPropapiPrincipalId', $outputs.rxStorageName, 'Storage Blob Data Contributor'),
    @('rxReviewAppPrincipalId', $appi, 'Monitoring Metrics Publisher'),
    @('rxReviewAppPrincipalId', $outputs.rxStorageName, 'Storage Table Data Reader'),
    @('rxReviewAppPrincipalId', $outputs.rxStorageName, 'Storage Blob Data Reader'),
    @('rxReviewAppPrincipalId', $outputs.rxKeyVaultName, 'Key Vault Secrets User'),
    @('rxApimPrincipalId', $outputs.rxEventHubName, 'Azure Event Hubs Data Sender'),
    @('rxApimPrincipalId', $outputs.rxKeyVaultName, 'Key Vault Secrets User'),
    @('mockIdentityPrincipalId', $outputs.mockKeyVaultName, 'Key Vault Secrets User'),
    @('mockIdentityPrincipalId', $outputs.mockStorageName, 'Storage Table Data Contributor'),
    @('mockIdentityPrincipalId', $outputs.mockStorageName, 'Storage Blob Data Contributor'),
    @('mockIdentityPrincipalId', $outputs.mockRegistryName, 'AcrPull')
  )
  $assigned = @{}
  $found = 0
  foreach ($row in $expectedRoles) {
    $key, $target, $role = $row
    $principal = $outputs.$key
    if (-not $principal -or -not $target) { Write-Host "NG  role check: output missing for $key / $role"; $failed = $true; continue }
    if (-not $assigned.ContainsKey($principal)) {
      $assigned[$principal] = @(Invoke-DeploymentCli @(
        'role', 'assignment', 'list', '--all', '--assignee', $principal,
        '--query', '[].{r:roleDefinitionName,s:scope}', '--output', 'json'
      ) | ConvertFrom-Json)
    }
    $match = @($assigned[$principal] | Where-Object { $_.r -eq $role -and ($_.s -split '/')[-1] -eq $target })
    if ($match.Count -eq 0) { Write-Host "NG  role missing: $key -> $target : $role"; $failed = $true } else { $found++ }
  }
  Write-Host "Role assignments found: $found/$($expectedRoles.Count)"
  # Review screen Easy Auth (T-51, 04 D-46): required Entra sign-in of this tenant, the allow-list of object IDs, no
  # plain secret in the app settings, public access explicit with deny by default, the SCM site under the same rules.
  $site = "/subscriptions/$SubscriptionId/resourceGroups/$rxGroup/providers/Microsoft.Web/sites/$($outputs.rxReviewAppName)"
  $auth = Invoke-DeploymentCli @('rest', '--method', 'get', '--url', "https://management.azure.com$site/config/authsettingsV2?api-version=2024-04-01", '--output', 'json') |
    ConvertFrom-Json
  $aad = $auth.properties.identityProviders.azureActiveDirectory
  $problems = @()
  if (-not $auth.properties.platform.enabled) { $problems += 'Easy Auth disabled' }
  if (-not $auth.properties.globalValidation.requireAuthentication -or $auth.properties.globalValidation.unauthenticatedClientAction -ne 'RedirectToLoginPage') {
    $problems += 'authentication not required'
  }
  if (-not $aad.enabled -or $aad.registration.openIdIssuer -notlike "*/$ExpectedTenantId/v2.0") { $problems += "issuer $($aad.registration.openIdIssuer)" }
  if ($aad.registration.clientSecretSettingName -ne 'OVERRIDE_USE_MI_FIC_ASSERTION_CLIENTID') { $problems += "client secret setting $($aad.registration.clientSecretSettingName)" }
  $allowed = @($aad.validation.defaultAuthorizationPolicy.allowedPrincipals.identities | Where-Object { $_ })
  $wanted = if ($env:AMA17_REVIEW_PRINCIPALS) { @($env:AMA17_REVIEW_PRINCIPALS -split ',' | Where-Object { $_ }).Count } else { 0 }
  if ($allowed.Count -eq 0 -or ($wanted -and $allowed.Count -ne $wanted)) { $problems += "allowedPrincipals $($allowed.Count) (expected $(if ($wanted) { $wanted } else { 'at least 1' }))" }
  $settings = @(Invoke-DeploymentCli @('webapp', 'config', 'appsettings', 'list', '--resource-group', $rxGroup, '--name', $outputs.rxReviewAppName,
    '--query', '[].{n:name,v:value}', '--output', 'json') | ConvertFrom-Json)
  # Names that only point to a secret: the managed identity client ID (Easy Auth) and the Key Vault secret name.
  $secretName = '^[a-z0-9-]{1,64}$'
  $pointers = @{ 'OVERRIDE_USE_MI_FIC_ASSERTION_CLIENTID' = '^[0-9a-fA-F-]{36}$'; 'AMA17_PROPAPI_KEY_SECRET' = $secretName }
  $pointers['AMA17_AGENTRUN_KEY_SECRET'] = $secretName  # S7 launch from the review screen (T-68)
  $secretLike = @($settings | Where-Object { $_.n -match '(?i)secret|password|(^|_)key(_|$)' -and $_.n -notmatch '^APPLICATIONINSIGHTS_' -and
    -not ($pointers.ContainsKey($_.n) -and [string]$_.v -match $pointers[$_.n]) } | ForEach-Object n)
  if ($secretLike) { $problems += "secret-like app settings: $($secretLike -join ', ')" }
  $web = Invoke-DeploymentCli @('rest', '--method', 'get', '--url', "https://management.azure.com$site`?api-version=2024-04-01",
    '--query', '{p:properties.publicNetworkAccess}', '--output', 'json') | ConvertFrom-Json
  $config = Invoke-DeploymentCli @('webapp', 'config', 'show', '--resource-group', $rxGroup, '--name', $outputs.rxReviewAppName,
    '--query', '{d:ipSecurityRestrictionsDefaultAction,s:scmIpSecurityRestrictionsUseMain}', '--output', 'json') | ConvertFrom-Json
  if ($web.p -ne 'Enabled' -or $config.d -ne 'Deny' -or -not $config.s) { $problems += "access: public=$($web.p) default=$($config.d) scmUseMain=$($config.s)" }
  if ($problems) { Write-Host "NG  review screen Easy Auth: $($problems -join '; ')"; $failed = $true }
  else { Write-Host "OK  review screen Easy Auth: required, this tenant, $($allowed.Count) allowed principal(s), no secret, deny by default (SCM too)" }
  # Review screen roles (T-91, 04 D-86): the roles claim needs the token store (Learn: claims mapping relies on it); the
  # object ID lists of the old viewer/approver/admin model must be gone; the demo role switch value is shown.
  $problems = @()
  $login = if ($auth.properties.PSObject.Properties['login']) { $auth.properties.login } else { $null }
  $store = if ($login -and $login.PSObject.Properties['tokenStore']) { $login.tokenStore } else { $null }
  if (-not ($store -and $store.PSObject.Properties['enabled'] -and $store.enabled -eq $true)) { $problems += 'token store disabled' }
  $retired = @($settings | Where-Object { $_.n -in @('AMA17_VIEWER_IDS', 'AMA17_APPROVER_IDS', 'AMA17_ADMIN_IDS') } | ForEach-Object n)
  if ($retired) { $problems += "retired app settings present: $($retired -join ', ')" }
  if ($problems) { Write-Host "NG  review screen roles: $($problems -join '; ')"; $failed = $true }
  else { Write-Host 'OK  review screen roles: token store enabled; no AMA17_VIEWER_IDS, AMA17_APPROVER_IDS or AMA17_ADMIN_IDS' }
  $roleSwitch = @($settings | Where-Object { $_.n -eq 'AMA17_ROLE_SWITCH' } | ForEach-Object { [string]$_.v })
  $shown = if ($roleSwitch) { $roleSwitch[0] } else { '(not set: off)' }
  Write-Host "INFO review screen AMA17_ROLE_SWITCH = $shown (demo role switch, 04 D-86 (h); never set in production)"
  # Mock HES/MDMS screen sign-in: required Entra sign-in of this tenant for the listed users only, no client secret.
  $mockFqdn = if ($outputs.PSObject.Properties['mockScreenFqdn']) { [string]$outputs.mockScreenFqdn } else { '' }
  if ($mockFqdn) {
    $screenName = if ($outputs.PSObject.Properties['mockScreenName'] -and $outputs.mockScreenName) { [string]$outputs.mockScreenName } else { "ca-ama17-mockhes-$Env-inc-001" }
    $screenId = "/subscriptions/$SubscriptionId/resourceGroups/$mockGroup/providers/Microsoft.App/containerApps/$screenName"
    $mockAuth = Invoke-DeploymentCli @('rest', '--method', 'get', '--url', "https://management.azure.com$screenId/authConfigs/current?api-version=2024-03-01", '--output', 'json') |
      ConvertFrom-Json
    $props = $mockAuth.properties
    # Optional properties are absent from the response when unset; StrictMode throws on a missing property.
    function Get-Opt($Object, [string]$Path) {
      foreach ($p in $Path -split '\.') { if ($null -eq $Object -or -not $Object.PSObject.Properties[$p]) { return $null }; $Object = $Object.$p }
      return $Object
    }
    $problems = @()
    if (-not (Get-Opt $props 'platform.enabled')) { $problems += 'authentication disabled' }
    $action = Get-Opt $props 'globalValidation.unauthenticatedClientAction'
    if ($action -ne 'RedirectToLoginPage') { $problems += "unauthenticated action $action" }
    $excluded = @(Get-Opt $props 'globalValidation.excludedPaths' | Where-Object { $_ })
    if ($excluded.Count) { $problems += "excluded paths $($excluded -join ',')" }
    $issuer = Get-Opt $props 'identityProviders.azureActiveDirectory.registration.openIdIssuer'
    if (-not (Get-Opt $props 'identityProviders.azureActiveDirectory.enabled') -or $issuer -notlike "*/$ExpectedTenantId/v2.0") { $problems += "issuer $issuer" }
    if (Get-Opt $props 'identityProviders.azureActiveDirectory.registration.clientSecretSettingName') { $problems += 'client secret configured' }
    $mockAllowed = @(Get-Opt $props 'identityProviders.azureActiveDirectory.validation.defaultAuthorizationPolicy.allowedPrincipals.identities' | Where-Object { $_ })
    $mockWanted = if ($env:AMA17_MOCK_PRINCIPALS) { @($env:AMA17_MOCK_PRINCIPALS -split ',' | Where-Object { $_ }).Count } else { 0 }
    if ($mockAllowed.Count -eq 0 -or ($mockWanted -and $mockAllowed.Count -ne $mockWanted)) { $problems += "allowedPrincipals $($mockAllowed.Count) (expected $(if ($mockWanted) { $mockWanted } else { 'at least 1' }))" }
    if ($problems) { Write-Host "NG  mock screen sign-in: $($problems -join '; ')"; $failed = $true }
    else { Write-Host "OK  mock screen sign-in: required, this tenant, $($mockAllowed.Count) allowed principal(s), no secret" }
  }
  # Backups and log retention (T-82). Names fall back to the naming rule while outputs.json predates them.
  $vaultName = if ($outputs.PSObject.Properties['rxBackupVaultName'] -and $outputs.rxBackupVaultName) { [string]$outputs.rxBackupVaultName } else { "bvault-ama17-$Env-ins-001" }
  $vaultUrl = "https://management.azure.com/subscriptions/$SubscriptionId/resourceGroups/$rxGroup/providers/Microsoft.DataProtection/backupVaults/$vaultName"
  $instances = @((Invoke-DeploymentCli @('rest', '--method', 'get', '--url', "$vaultUrl/backupInstances?api-version=2024-04-01", '--output', 'json') | ConvertFrom-Json).value |
    Where-Object { $_.properties.dataSourceInfo.resourceName -eq $outputs.rxStorageName })
  $containersProtected = @($instances | ForEach-Object { $_.properties.policyInfo.policyParameters.backupDatasourceParametersList } | ForEach-Object { $_.containersList })
  if ($instances.Count -ne 1 -or $instances[0].properties.currentProtectionState -ne 'ProtectionConfigured' -or $containersProtected -notcontains 'audit') {
    Write-Host "NG  proposal store backup in ${vaultName}: $($instances.Count) instance(s), state $(@($instances | ForEach-Object { $_.properties.currentProtectionState }) -join ','), containers $($containersProtected -join ',')"
    $failed = $true
  } else { Write-Host "OK  proposal store backup: $vaultName protects $($containersProtected -join ', ')" }
  # Azure Backup puts a CanNotDelete lock on the protected account when it configures protection; the user decided
  # not to keep it (T-82). A redeployment of the backup instance may add it again: remove it with az lock delete.
  $locks = @(Invoke-DeploymentCli @('lock', 'list', '--resource-group', $rxGroup, '--resource-name', $outputs.rxStorageName,
    '--resource-type', 'Microsoft.Storage/storageAccounts', '--query', '[].name', '--output', 'json') | ConvertFrom-Json | Where-Object { $_ })
  if ($locks) { Write-Host "NG  locks on $($outputs.rxStorageName): $($locks -join ', ') (not wanted; remove with az lock delete, T-82)"; $failed = $true }
  else { Write-Host "OK  no lock on $($outputs.rxStorageName)" }
  $cosmosId = if ($outputs.PSObject.Properties['rxCosmosId']) { [string]$outputs.rxCosmosId } else { '' }
  if ($cosmosId) {
    $cosmosBackup = Invoke-DeploymentCli @('rest', '--method', 'get', '--url', "https://management.azure.com$cosmosId`?api-version=2024-11-15",
      '--query', 'properties.backupPolicy.type', '--output', 'tsv')
    if ("$cosmosBackup".Trim() -ne 'Continuous') { Write-Host "NG  Cosmos DB backup policy $cosmosBackup (expected Continuous)"; $failed = $true }
    else { Write-Host 'OK  Cosmos DB continuous backup' }
  }
  foreach ($key in 'rxLogAnalyticsId', 'mockLogAnalyticsId') {
    if (-not ($outputs.PSObject.Properties[$key] -and $outputs.$key)) { continue }
    $days = Invoke-DeploymentCli @('rest', '--method', 'get', '--url', "https://management.azure.com$($outputs.$key)?api-version=2023-09-01",
      '--query', 'properties.retentionInDays', '--output', 'tsv')
    if ("$days".Trim() -ne '365') { Write-Host "NG  $(($outputs.$key -split '/')[-1]) retention $days days (expected 365)"; $failed = $true }
    else { Write-Host "OK  $(($outputs.$key -split '/')[-1]) retention 365 days" }
  }
  # Azure Policy (T-34). Outputs written before the policy module existed have no assignment names: skip until then.
  if ($outputs.PSObject.Properties['rxPolicyAssignmentNames']) {
    if (-not (Test-PolicyCompliance $outputs)) { $failed = $true }
  } else { Write-Host 'SKIP Azure Policy: not deployed yet (T-34)' }
  if (-not $failed) { Write-Host 'OK  all checks passed' }
  return -not $failed
}

if ($PolicyOnly) {
  if (-not (Test-Path -LiteralPath $outputsPath)) { throw 'Deployment outputs are missing; deploy infra/main.bicep first.' }
  $outputs = Get-Content -Raw -LiteralPath $outputsPath | ConvertFrom-Json
  if ($Verify) {
    if (-not (Test-PolicyCompliance $outputs)) { throw 'Policy verification failed. See NG results above.' }
    Write-Host 'OK  policy checks passed'
    return
  }
  # Same values as the rxPolicy and mockPolicy modules of main.bicep.
  $policyTags = Get-Content -Raw -LiteralPath (Join-Path $infra 'tags.json') | ConvertFrom-Json -AsHashtable
  $policyTags.SecurityControl = 'Ignore'
  $policyTags.CostControl = 'Ignore'
  $common = [ordered]@{
    tags = $policyTags
    allowedLocations = @(@($expected[$rxGroup], $expected[$mockGroup], $fabricLocation) | Select-Object -Unique)
  }
  $rxParameters = [ordered]@{}; foreach ($k in $common.Keys) { $rxParameters[$k] = $common[$k] }
  $rxParameters.closedNetwork = $true
  $rxParameters.reviewAppName = $outputs.rxReviewAppName
  $rxParameters.logAnalyticsName = ($outputs.rxLogAnalyticsId -split '/')[-1]
  $rxParameters.appInsightsName = ($outputs.rxAppInsightsId -split '/')[-1]
  $rxParameters.eventHubsNamespaceName = $outputs.rxEventHubsNamespace
  foreach ($k in 'reviewAppName', 'logAnalyticsName', 'appInsightsName', 'eventHubsNamespaceName') {
    if (-not $rxParameters[$k]) { throw "outputs.json lacks the value for $k." }
  }
  $policyTemplate = Join-Path $infra 'modules\policy.bicep'
  $stamp = Get-Date -Format 'yyyyMMdd-HHmm'
  $targets = @(
    @{ Group = $rxGroup; Short = 'rx'; OutputKey = 'rxPolicyAssignmentNames'; Parameters = $rxParameters },
    @{ Group = $mockGroup; Short = 'moc'; OutputKey = 'mockPolicyAssignmentNames'; Parameters = $common }
  )
  $parameterFiles = @()
  try {
    foreach ($t in $targets) {
      $values = [ordered]@{}
      foreach ($k in $t.Parameters.Keys) { $values[$k] = @{ value = $t.Parameters[$k] } }
      $t.File = Join-Path ([IO.Path]::GetTempPath()) "ama17-policy-$($t.Short)-$PID.parameters.json"
      $parameterFiles += $t.File
      [ordered]@{
        '$schema' = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'
        contentVersion = '1.0.0.0'
        parameters = $values
      } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $t.File -Encoding utf8
    }
    # what-if first. Policy assignments and exemptions only: anything but a create (or no change) stops the run.
    $blocked = $false
    foreach ($t in $targets) {
      $whatIf = Invoke-DeploymentCli @(
        'deployment', 'group', 'what-if', '--resource-group', $t.Group, '--template-file', $policyTemplate,
        '--parameters', "@$($t.File)", '--no-pretty-print', '--output', 'json'
      ) | ConvertFrom-Json
      $changes = @($whatIf.changes)
      Write-Host "== what-if $($t.Group): $(($changes | Group-Object changeType | ForEach-Object { "$($_.Name) $($_.Count)" }) -join ', ')"
      foreach ($c in $changes) {
        $ok = $c.changeType -in @('Create', 'NoChange', 'Ignore')
        if (-not $ok) { $blocked = $true }
        Write-Host ('{0}  {1} {2}' -f $(if ($ok) { '  ' } else { 'NG' }), $c.changeType, $c.resourceId)
      }
    }
    if ($blocked) { throw 'Policy what-if shows changes other than create: not deploying.' }
    # Assignments replaced in the template are not removed by an incremental deployment; delete only the listed ones.
    $retire = @(foreach ($t in $targets) {
      $existing = @(Invoke-DeploymentCli @('policy', 'assignment', 'list', '--resource-group', $t.Group, '--query', '[].name',
        '--output', 'json') | ConvertFrom-Json | Where-Object { $_ })
      foreach ($n in $retiredPolicies) { if ($n -in $existing) { Write-Host "  Delete (retired) $($t.Group)/$n"; @{ Group = $t.Group; Name = $n } } }
    })
    if ($Plan) { return }
    $saved = Get-Content -Raw -LiteralPath $outputsPath | ConvertFrom-Json -AsHashtable
    foreach ($t in $targets) {
      $name = "ama17-policy-$($t.Short)-$stamp"
      Write-Host "Deploying $name to $($t.Group) ..."
      az deployment group create --resource-group $t.Group --name $name --template-file $policyTemplate `
        --parameters "@$($t.File)" --subscription $SubscriptionId --only-show-errors --output none
      if ($LASTEXITCODE -ne 0) { throw "deployment $name failed" }
      $names = Invoke-DeploymentCli @(
        'deployment', 'group', 'show', '--resource-group', $t.Group, '--name', $name,
        '--query', 'properties.outputs.assignmentNames.value', '--output', 'json'
      ) | ConvertFrom-Json
      $saved[$t.OutputKey] = @($names)
      $saved["$($t.Short)PolicyDeploymentName"] = $name
    }
    foreach ($r in $retire) {
      Write-Host "Deleting retired policy assignment $($r.Group)/$($r.Name) ..."
      az policy assignment delete --name $r.Name --resource-group $r.Group --subscription $SubscriptionId --only-show-errors
      if ($LASTEXITCODE -ne 0) { throw "deleting policy assignment $($r.Name) failed" }
    }
    $saved | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $outputsPath -Encoding utf8
    Write-Host "Saved the policy assignment names to $outputsPath"
  } finally {
    foreach ($f in $parameterFiles) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
  }
  return
}

if ($Verify) {
  if (-not (Invoke-Verify)) { throw 'Foundation verification failed. See NG results above.' }
  return
}

if (-not $env:AMA17_FABRIC_ADMIN) {
  $env:AMA17_FABRIC_ADMIN = $ExpectedAccount
}
if (-not $env:AMA17_FABRIC_ADMIN) { throw 'AMA17_FABRIC_ADMIN is empty: the Fabric capacity needs an administrator.' }
# Easy Auth with an empty allow-list would let every user of the tenant (and guests) sign in (04 D-46 (b)).
if ($env:AMA17_REVIEW_AUTH_CLIENT_ID -and -not $env:AMA17_REVIEW_PRINCIPALS) {
  throw 'AMA17_REVIEW_PRINCIPALS is empty: list the object IDs allowed to sign in to the review screen.'
}
# The mock HES/MDMS screen injects scenarios: never deploy it without sign-in, nor with an empty allow-list.
if ($env:AMA17_MOCK_IMAGE -and -not $env:AMA17_MOCK_AUTH_CLIENT_ID) {
  throw 'AMA17_MOCK_AUTH_CLIENT_ID is empty: run infra/scripts/postdeploy/3c-mock-easyauth-app.ps1 before deploying the mock screen.'
}
if ($env:AMA17_MOCK_AUTH_CLIENT_ID -and -not $env:AMA17_MOCK_PRINCIPALS) {
  throw 'AMA17_MOCK_PRINCIPALS is empty: list the object IDs allowed to sign in to the mock HES/MDMS screen.'
}

if ($Plan) {
  $json = Invoke-DeploymentCli @(
    'deployment', 'group', 'what-if', '--resource-group', $rxGroup, '--template-file', $template,
    '--parameters', $parameters, '--result-format', 'ResourceIdOnly', '--no-pretty-print', '--output', 'json'
  )
  $changes = ($json | ConvertFrom-Json).changes
  $changes | Group-Object changeType | ForEach-Object { Write-Host ('{0}: {1}' -f $_.Name, $_.Count) }
  $changes | Where-Object { $_.changeType -in @('Create', 'Delete', 'Modify') } | ForEach-Object { Write-Host "$($_.changeType) $($_.resourceId)" }
  return
}

$deploymentName = "ama17-foundation-$(Get-Date -Format 'yyyyMMdd-HHmm')"
Write-Host "Deploying $deploymentName ..."
az deployment group create --resource-group $rxGroup --name $deploymentName --template-file $template `
  --parameters $parameters --subscription $SubscriptionId --only-show-errors --output none
if ($LASTEXITCODE -ne 0) { throw "deployment $deploymentName failed" }

$outputs = Invoke-DeploymentCli @(
  'deployment', 'group', 'show', '--resource-group', $rxGroup, '--name', $deploymentName, '--query', 'properties.outputs', '--output', 'json'
) |
  ConvertFrom-Json -AsHashtable
$flat = [ordered]@{ deploymentName = $deploymentName }
foreach ($k in ($outputs.Keys | Sort-Object)) { $flat[$k] = $outputs[$k].value }
New-Item -ItemType Directory -Force -Path (Split-Path $outputsPath) | Out-Null
$flat | ConvertTo-Json -Depth 10 | Set-Content -Path $outputsPath -Encoding utf8
Write-Host "Saved outputs to $outputsPath"
