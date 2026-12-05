// Entry point. Deploy to the receiving-side resource group (AMA17_RG, default AMA-17-Dev-rg). Mock-side modules are scoped to AMA17_MOCK_RG (default AMA-17-Dev-Moc-rg).
// Resource groups themselves are created beforehand by infra/scripts/predeploy/3a-resource-groups.ps1.
targetScope = 'resourceGroup'

@description('Environment short name used in resource names.')
param env string = 'dev'

@description('Region of the receiving side (Azure).')
param rxLocation string = 'southindia'

@description('Region of the mock side (utility premises).')
param mockLocation string = 'centralindia'

@description('Region of the Fabric capacity (D-56: Eventstream managed private endpoints need a supported region).')
param fabricLocation string = 'centralindia'

@description('Resource group of the mock side.')
param mockResourceGroupName string = 'AMA-17-Dev-Moc-rg'

@description('APIM publisher e-mail. Non-personal address because the repository is public.')
param apimPublisherEmail string

@description('APIM publisher name.')
param apimPublisherName string = 'AMA-17 demo'

@description('Model deployments (Data Zone Standard, D-24). Capacity is in thousands of tokens per minute.')
param modelDeployments array = [
  { name: 'gpt-54-mini', model: 'gpt-5.4-mini', version: '2026-03-17', sku: 'DataZoneStandard', capacity: 200 }
  { name: 'gpt-54', model: 'gpt-5.4', version: '2026-03-05', sku: 'DataZoneStandard', capacity: 20 }
]

@description('Fabric capacity administrators (UPNs). Read from an environment variable at deploy time; not stored in the repository. infra/scripts/3a-deploy.ps1 refuses to deploy when it is empty.')
param fabricAdminMembers array

@description('Public IP ranges (CIDR) allowed to reach the review screen (D-27). Empty denies all public access.')
param reviewAllowedIpRanges array = []

@description('Client ID of the review screen app registration for Easy Auth (infra/scripts/postdeploy/3c-easyauth-app.ps1, T-50). Empty: no Easy Auth.')
param reviewAuthClientId string = ''

@description('Object IDs of the users allowed to sign in to the review screen (04 D-46 (b)). Read from an environment variable at deploy time; not stored in the repository.')
param reviewAllowedPrincipalIds array = []

@description('Demo-only role switch of the review screen (04 D-86 (h), app setting AMA17_ROLE_SWITCH): one account holding several of the seven app roles picks the one it acts as. Who may see, approve and start S7 comes from the app roles in the token (infra/scripts/postdeploy/3c-easyauth-app.ps1), not from object ID lists. Off by default; only the demo main.bicepparam turns it on. Never set it in production parameters.')
param reviewRoleSwitch bool = false

@description('Fabric endpoints the apps read (infra/scripts/postdeploy/3e-fabric-endpoints.ps1, T-28): SQL analytics endpoint of the Lakehouse, Eventhouse query URI and KQL database ID. Not secrets.')
param lakehouseSqlEndpoint string = ''
param lakehouseDatabase string = 'lh_ama17'
param eventhouseUri string = ''
param eventhouseDatabase string = ''

@description('Put the function key of the proposal API for the review screen into Key Vault (listKeys at deployment; the key never leaves Azure). Needs the deployed code (T-28).')
param deployAppKeys bool = false

@description('Expiry (Unix seconds) of the Key Vault secrets created here: 365 days after the deployment (Defender for Cloud "Key Vault secrets should have an expiration date"). Each redeployment moves it 365 days ahead.')
param secretExpiresOn int = dateTimeToEpoch(dateTimeAdd(utcNow(), 'P365D'))

@description('Retention of both Log Analytics workspaces and the workspace-based Application Insights, in days (T-82).')
param logRetentionDays int = 365

@description('Days to keep the daily vaulted backups of the proposal store (T-82).')
param proposalBackupRetentionDays int = 90

@description('Object IDs of the users whose Fabric notebook runs read the agent runner key from Key Vault (04 D-33; T-30, T-20). Key Vault Secrets User on that one secret only.')
param fabricRunnerPrincipalIds array = []

@description('Demo reset of the proposal store (T-33, nb_reset): turns on POST /api/demo/reset of the proposal API (ends open proposals as expired/failed and frees the runner limit slots; never approves) and, with deployAppKeys, puts its function key into Key Vault as propapi-fabric-key readable by fabricRunnerPrincipalIds only. Off outside the demo environment.')
param enableDemoReset bool = false

@description('Create the inbound API (I-01 to I-04) in API Management. Requires the named value created by infra/scripts/postdeploy/3c-mtls.ps1 (T-06); enabled in T-08.')
param deployIngestApi bool = false

@description('Public IPs allowed to reach the Foundry account temporarily for operator tests (T-10). Empty keeps it closed.')
param foundryTestIps array = []

@description('The mock side NAT public IP already exists: reference it instead of deploying it again (subscriptions governed by a policy that requires a feature registration to PUT a public IP; 06-tasks T-65).')
param mockNatPublicIpExists bool = false

@description('Mock HES/MDMS image (<registry>/ama17-mock:<tag>) built by infra/scripts/postdeploy/3b-mock-image.ps1. Empty: the jobs and the screen app are not deployed (T-17).')
param mockImage string = ''

@description('End of the backfill (ISO 8601 UTC) where the live mock data starts (04 D-66 (c)). Empty: the generator end.')
param mockSwitchTime string = ''

@description('Client ID of the mock HES/MDMS screen app registration (infra/scripts/postdeploy/3c-mock-easyauth-app.ps1). Empty: the screen has no sign-in.')
param mockScreenAuthClientId string = ''

@description('Object IDs of the users allowed to sign in to the mock HES/MDMS screen.')
param mockScreenAllowedPrincipalIds array = []

@description('Model unit prices of the cost workbook (T-38, FR-20), USD per 1M tokens as strings (Bicep has no decimals). Assumption: list prices of the Azure retail prices API (https://prices.azure.com), South India, Data Zone Standard, retrieved 2026-11-07 (meters "5.4 mini Inp Dz"/"5.4 mini Opt Dz" and "5.4 inp Dz"/"5.4 opt Dz"; same as 04 model selection). Cached input is not priced separately.')
param modelPrices array = [
  { deployment: 'gpt-54-mini', inputUsdPer1M: '0.90', outputUsdPer1M: '5.40' }
  { deployment: 'gpt-54', inputUsdPer1M: '3.00', outputUsdPer1M: '18.00' }
]

// ---------- Tags (single definition; common tags are shared with the resource group script) ----------
var commonTags = loadJsonContent('tags.json')
var requiredTags = { SecurityControl: 'Ignore', CostControl: 'Ignore' }
var tags = union(commonTags, requiredTags)

// ---------- App settings shared by the Functions apps (T-28; endpoints only, no secrets) ----------
var storageSettings = [
  { name: 'AMA17_STORAGE_BLOB', value: 'https://${names.rxSt}.blob.${environment().suffixes.storage}' }
  { name: 'AMA17_STORAGE_TABLE', value: 'https://${names.rxSt}.table.${environment().suffixes.storage}' }
]
var fabricSettings = [
  { name: 'AMA17_LAKEHOUSE_SQL_ENDPOINT', value: lakehouseSqlEndpoint }
  { name: 'AMA17_LAKEHOUSE_DATABASE', value: lakehouseDatabase }
  { name: 'AMA17_EVENTHOUSE_URI', value: eventhouseUri }
  { name: 'AMA17_EVENTHOUSE_DATABASE', value: eventhouseDatabase }
]

// ---------- Names (CAF: <abbr>-<workload>[-<part>]-<env>-<region>-<seq>) ----------
var workload = 'ama17'
var rx = 'ins' // South India
var mk = 'inc' // Central India
var foundryProjectName = 'proj-${workload}-agents-${env}'
var names = {
  rxVnet: 'vnet-${workload}-${env}-${rx}-001'
  rxLog: 'log-${workload}-${env}-${rx}-001'
  rxAppi: 'appi-${workload}-${env}-${rx}-001'
  rxWbCost: 'wb-${workload}-cost-${env}-${rx}-001'
  rxWbHealth: 'wb-${workload}-health-${env}-${rx}-001'
  rxKv: 'kv-${workload}-${env}-${rx}-001'
  rxSt: 'st${workload}${env}${rx}002'
  rxEvhns: 'evhns-${workload}-${env}-${rx}-001'
  rxApim: 'apim-${workload}-${env}-${rx}-002'
  rxAif: 'aif-${workload}-${env}-${rx}-001'
  rxCs: 'cs-${workload}-${env}-${rx}-001'
  rxSrch: 'srch-${workload}-${env}-${rx}-002'
  rxCosno: 'cosno-${workload}-${env}-${rx}-001'
  rxBvault: 'bvault-${workload}-${env}-${rx}-001'
  rxStAgent: 'st${workload}agt${env}${rx}002'
  rxStFunc: 'st${workload}fn${env}${rx}002'
  rxFuncAgentrun: 'func-${workload}-agentrun-${env}-${rx}-002'
  rxFuncPropapi: 'func-${workload}-propapi-${env}-${rx}-002'
  rxAspAgentrun: 'asp-${workload}-agentrun-${env}-${rx}-001'
  rxAspPropapi: 'asp-${workload}-propapi-${env}-${rx}-001'
  rxApp: 'app-${workload}-review-${env}-${rx}-002'
  rxAsp: 'asp-${workload}-${env}-${rx}-001'
  rxAppAuthId: 'id-${workload}-review-${env}-${rx}-001'
  rxFabric: 'fc${workload}${env}${mk}001' // Fabric runs in Central India (D-56); the resource stays in the receiving group
  mockCae: 'cae-${workload}-${env}-${mk}-001'
  mockCr: 'cr${workload}${env}${mk}002'
  mockSt: 'st${workload}mock${env}${mk}002'
  mockId: 'id-${workload}-mock-${env}-${mk}-001'
  mockVnet: 'vnet-${workload}-${env}-${mk}-001'
  mockNat: 'ng-${workload}-${env}-${mk}-001'
  mockPip: 'pip-${workload}-ng-${env}-${mk}-001'
  mockLog: 'log-${workload}-${env}-${mk}-001'
  mockKv: 'kv-${workload}mock-${env}-${mk}-001'
  mockApps: {
    metersim: 'caj-${workload}-metersim-${env}-${mk}-001'
    hespush: 'caj-${workload}-hespush-${env}-${mk}-001'
    hespull: 'caj-${workload}-hespull-${env}-${mk}-001'
    custpush: 'caj-${workload}-custpush-${env}-${mk}-001'
    mockhes: 'ca-${workload}-mockhes-${env}-${mk}-001'
  }
}

var privateDnsZones = [
  'privatelink.servicebus.windows.net'
  'privatelink.blob.${environment().suffixes.storage}'
  'privatelink.queue.${environment().suffixes.storage}'
  'privatelink.table.${environment().suffixes.storage}'
  'privatelink.vaultcore.azure.net'
  'privatelink.azurewebsites.net'
  'privatelink.cognitiveservices.azure.com'
  'privatelink.openai.azure.com'
  'privatelink.services.ai.azure.com'
  'privatelink.search.windows.net'
  'privatelink.documents.azure.com'
]

// ---------- Stage 1: network, DNS, monitoring, Key Vault ----------
module rxNetwork 'modules/network.bicep' = {
  name: 'rx-network'
  params: {
    location: rxLocation
    tags: tags
    name: names.rxVnet
    addressPrefix: '10.17.0.0/22'
    subnets: [
      { name: 'snet-apim', prefix: '10.17.0.0/27', delegation: 'Microsoft.Web/serverFarms', nsgRules: [] }
      { name: 'snet-app', prefix: '10.17.0.32/27', delegation: 'Microsoft.Web/serverFarms' }
      // Two Flex Consumption apps share this subnet: /26 is the recommended size (Microsoft Learn).
      { name: 'snet-func', prefix: '10.17.0.64/26', delegation: 'Microsoft.App/environments' }
      {
        name: 'snet-pe'
        prefix: '10.17.1.0/26'
        nsgRules: [
          {
            name: 'allow-vnet-443'
            properties: {
              priority: 100
              direction: 'Inbound'
              access: 'Allow'
              protocol: 'Tcp'
              sourceAddressPrefix: 'VirtualNetwork'
              sourcePortRange: '*'
              destinationAddressPrefix: '*'
              destinationPortRange: '443'
            }
          }
          {
            name: 'deny-all-inbound'
            properties: {
              priority: 4000
              direction: 'Inbound'
              access: 'Deny'
              protocol: '*'
              sourceAddressPrefix: '*'
              sourcePortRange: '*'
              destinationAddressPrefix: '*'
              destinationPortRange: '*'
            }
          }
        ]
      }
      { name: 'snet-agent', prefix: '10.17.2.0/24', delegation: 'Microsoft.App/environments' }
    ]
  }
}

module rxDns 'modules/private-dns.bicep' = {
  name: 'rx-private-dns'
  params: {
    tags: tags
    zoneNames: privateDnsZones
    vnetId: rxNetwork.outputs.id
  }
}

module rxMonitoring 'modules/monitoring.bicep' = {
  name: 'rx-monitoring'
  params: {
    location: rxLocation
    tags: tags
    workspaceName: names.rxLog
    dailyQuotaGb: '0.5'
    retentionInDays: logRetentionDays
    appInsightsName: names.rxAppi
  }
}

// Cost per business unit of the agents (T-38, FR-20) and the lineage and security checks (FR-19).
module rxCostWorkbook 'modules/workbook.bicep' = {
  name: 'rx-cost-workbook'
  params: {
    location: rxLocation
    tags: tags
    displayName: names.rxWbCost
    workspaceId: rxMonitoring.outputs.workspaceId
    resourceGroupNames: [
      resourceGroup().name
      mockResourceGroupName
    ]
    modelPrices: modelPrices
  }
}

// Health of the demo environment: where to look when something breaks (T-74, NFR-07, R-13). Shows only; no notification.
module rxHealthWorkbook 'modules/health-workbook.bicep' = {
  name: 'rx-health-workbook'
  params: {
    location: rxLocation
    tags: tags
    displayName: names.rxWbHealth
    workspaceId: rxMonitoring.outputs.workspaceId
    resourceGroupNames: [
      resourceGroup().name
      mockResourceGroupName
    ]
    regionNames: [
      'South India'
      'Central India'
    ]
  }
}

module rxKeyVault 'modules/key-vault.bicep' = {
  name: 'rx-key-vault'
  params: {
    location: rxLocation
    tags: tags
    name: names.rxKv
    workspaceId: rxMonitoring.outputs.workspaceId
    privateEndpointSubnetId: rxNetwork.outputs.subnetIds['snet-pe']
    privateDnsZoneId: rxDns.outputs.zoneIds['privatelink.vaultcore.azure.net']
  }
}

// ---------- Stage 2: data, AI (applications are added in T-04) ----------
var peSubnetId = rxNetwork.outputs.subnetIds['snet-pe']
var zones = rxDns.outputs.zoneIds
var workspaceId = rxMonitoring.outputs.workspaceId

module rxStorage 'modules/storage.bicep' = {
  name: 'rx-storage'
  params: {
    location: rxLocation
    tags: tags
    name: names.rxSt
    workspaceId: workspaceId
    containers: [
      'evidence'
      'config'
    ]
    wormContainerName: 'audit'
    wormRetentionDays: 7
    softDeleteDays: 7
    enableChangeFeed: true
    queues: [
      'q-proposals-new'
    ]
    tables: [
      'proposals'
      'runs'
    ]
    privateEndpointSubnetId: peSubnetId
    privateDnsZoneIds: {
      blob: zones['privatelink.blob.${environment().suffixes.storage}']
      queue: zones['privatelink.queue.${environment().suffixes.storage}']
      table: zones['privatelink.table.${environment().suffixes.storage}']
    }
  }
}

// Off-site (vaulted) daily backup of the proposal store's evidence and audit trail (T-82). The ledger tables are not
// covered by Azure Backup; every state change is also appended to the audit container (contract C8).
module rxBackup 'modules/backup-vault.bicep' = {
  name: 'rx-backup-vault'
  params: {
    location: rxLocation
    tags: tags
    name: names.rxBvault
    storageAccountName: rxStorage.outputs.name
    containers: [
      'audit'
      'evidence'
      'config'
    ]
    retentionDays: proposalBackupRetentionDays
    workspaceId: workspaceId
  }
}

module rxEventHubs 'modules/event-hubs.bicep' = {
  name: 'rx-event-hubs'
  params: {
    location: rxLocation
    tags: tags
    name: names.rxEvhns
    workspaceId: workspaceId
    privateEndpointSubnetId: peSubnetId
    privateDnsZoneId: zones['privatelink.servicebus.windows.net']
  }
}

module rxFoundry 'modules/foundry.bicep' = {
  name: 'rx-foundry'
  params: {
    location: rxLocation
    tags: tags
    name: names.rxAif
    agentSubnetId: rxNetwork.outputs.subnetIds['snet-agent']
    deployments: modelDeployments
    workspaceId: workspaceId
    privateEndpointSubnetId: peSubnetId
    privateDnsZoneIds: [
      zones['privatelink.cognitiveservices.azure.com']
      zones['privatelink.openai.azure.com']
      zones['privatelink.services.ai.azure.com']
    ]
    testAllowedIps: foundryTestIps
  }
}

module rxContentSafety 'modules/content-safety.bicep' = {
  name: 'rx-content-safety'
  params: {
    location: rxLocation
    tags: tags
    name: names.rxCs
    workspaceId: workspaceId
    privateEndpointSubnetId: peSubnetId
    privateDnsZoneId: zones['privatelink.cognitiveservices.azure.com']
  }
}

module rxSearch 'modules/ai-search.bicep' = {
  name: 'rx-ai-search'
  params: {
    location: rxLocation
    tags: tags
    name: names.rxSrch
    workspaceId: workspaceId
    privateEndpointSubnetId: peSubnetId
    privateDnsZoneId: zones['privatelink.search.windows.net']
  }
}

module rxCosmos 'modules/cosmos-db.bicep' = {
  name: 'rx-cosmos-db'
  params: {
    location: rxLocation
    tags: tags
    name: names.rxCosno
    workspaceId: workspaceId
    privateEndpointSubnetId: peSubnetId
    privateDnsZoneId: zones['privatelink.documents.azure.com']
  }
}

module rxAgentStorage 'modules/storage.bicep' = {
  name: 'rx-agent-storage'
  params: {
    location: rxLocation
    tags: tags
    name: names.rxStAgent
    workspaceId: workspaceId
    privateEndpointSubnetId: peSubnetId
    privateDnsZoneIds: {
      blob: zones['privatelink.blob.${environment().suffixes.storage}']
    }
  }
}

// ---------- Stage 2 (applications without code) ----------
// Foundry project, connections and capability host for Agent Service standard setup (T-10). Depends on the account,
// its private endpoint and the three BYO dependencies through the module outputs.
module rxFoundryProject 'modules/foundry-project.bicep' = {
  name: 'rx-foundry-project'
  params: {
    location: rxLocation
    tags: tags
    accountName: rxFoundry.outputs.name
    projectName: foundryProjectName
    cosmosName: rxCosmos.outputs.name
    storageName: rxAgentStorage.outputs.name
    searchName: rxSearch.outputs.name
    appInsightsName: last(split(rxMonitoring.outputs.appInsightsId, '/'))
    agentCallerPrincipalIds: [
      rxFuncAgentrun.outputs.principalId
    ]
  }
}

module rxFuncStorage 'modules/storage.bicep' = {
  name: 'rx-func-storage'
  params: {
    location: rxLocation
    tags: tags
    name: names.rxStFunc
    workspaceId: workspaceId
    containers: [
      'deploy-agentrun'
      'deploy-propapi'
    ]
    privateEndpointSubnetId: peSubnetId
    privateDnsZoneIds: {
      blob: zones['privatelink.blob.${environment().suffixes.storage}']
      queue: zones['privatelink.queue.${environment().suffixes.storage}']
      table: zones['privatelink.table.${environment().suffixes.storage}']
    }
  }
}

module rxFuncAgentrun 'modules/function-app.bicep' = {
  name: 'rx-func-agentrun'
  params: {
    location: rxLocation
    tags: tags
    name: names.rxFuncAgentrun
    planName: names.rxAspAgentrun
    hostStorageName: rxFuncStorage.outputs.name
    deploymentContainerName: 'deploy-agentrun'
    appInsightsName: names.rxAppi
    dataStorageName: rxStorage.outputs.name
    contentSafetyName: rxContentSafety.outputs.name
    extraAppSettings: concat(storageSettings, fabricSettings, [
      { name: 'AMA17_STORAGE_QUEUE', value: 'https://${names.rxSt}.queue.${environment().suffixes.storage}' }
      { name: 'AMA17_CONTENT_SAFETY_ENDPOINT', value: rxContentSafety.outputs.endpoint }
      // Built from names: the project depends on this app's identity (Foundry User, T-48), so its output would be a cycle.
      { name: 'AMA17_FOUNDRY_PROJECT_ENDPOINT', value: 'https://${names.rxAif}.services.ai.azure.com/api/projects/${foundryProjectName}' }
    ])
    integrationSubnetId: rxNetwork.outputs.subnetIds['snet-func']
    privateEndpointSubnetId: peSubnetId
    privateDnsZoneId: zones['privatelink.azurewebsites.net']
    workspaceId: workspaceId
  }
}

module rxFuncPropapi 'modules/function-app.bicep' = {
  name: 'rx-func-propapi'
  params: {
    location: rxLocation
    tags: tags
    name: names.rxFuncPropapi
    planName: names.rxAspPropapi
    hostStorageName: rxFuncStorage.outputs.name
    deploymentContainerName: 'deploy-propapi'
    appInsightsName: names.rxAppi
    dataStorageName: rxStorage.outputs.name
    extraAppSettings: concat(storageSettings, fabricSettings, [
      { name: 'AMA17_DEMO_RESET_ENABLED', value: enableDemoReset ? 'true' : 'false' }
    ])
    integrationSubnetId: rxNetwork.outputs.subnetIds['snet-func']
    privateEndpointSubnetId: peSubnetId
    privateDnsZoneId: zones['privatelink.azurewebsites.net']
    workspaceId: workspaceId
  }
  dependsOn: [
    rxFuncAgentrun // two Flex apps joining the same subnet are deployed one after the other
  ]
}

module rxReviewApp 'modules/app-service.bicep' = {
  name: 'rx-app-review'
  params: {
    location: rxLocation
    tags: tags
    name: names.rxApp
    planName: names.rxAsp
    appInsightsName: names.rxAppi
    integrationSubnetId: rxNetwork.outputs.subnetIds['snet-app']
    privateEndpointSubnetId: peSubnetId
    privateDnsZoneId: zones['privatelink.azurewebsites.net']
    workspaceId: workspaceId
    allowedIpRanges: reviewAllowedIpRanges
    dataStorageName: rxStorage.outputs.name
    keyVaultName: rxKeyVault.outputs.name
    appCommandLine: 'python -m gunicorn -k uvicorn.workers.UvicornWorker -w 2 -b 0.0.0.0:8000 --timeout 120 ama17_review.main:app'
    extraAppSettings: [
      { name: 'AMA17_STORAGE_TABLE', value: 'https://${names.rxSt}.table.${environment().suffixes.storage}' }
      { name: 'AMA17_PROPAPI_URL', value: 'https://${names.rxFuncPropapi}.azurewebsites.net/api' }
      { name: 'AMA17_KEYVAULT_URL', value: rxKeyVault.outputs.uri }
      { name: 'AMA17_PROPAPI_KEY_SECRET', value: 'propapi-review-key' }
      // Roles come from the app roles in the token (04 D-86 (b)); the demo role switch is off unless the parameters set it.
      { name: 'AMA17_ROLE_SWITCH', value: reviewRoleSwitch ? 'true' : 'false' }
      // S7 (T-68, T-87): Vigilance.Approver starts POST /runs of the closed runner directly through the VNet integration
      // and the runner's private endpoint (04 D-33, D-67 (c), D-86 (c)); the function key is read from Key Vault (D-47).
      { name: 'AMA17_AGENTRUN_URL', value: 'https://${names.rxFuncAgentrun}.azurewebsites.net/api' }
      { name: 'AMA17_AGENTRUN_KEY_SECRET', value: 'agentrun-review-key' }
      // Packages are vendored into the zip (infra/scripts/postdeploy/3b-app-code.ps1): no build on the SCM site.
      { name: 'PYTHONPATH', value: '/home/site/wwwroot/packages:/home/site/wwwroot' }
      { name: 'SCM_DO_BUILD_DURING_DEPLOYMENT', value: 'false' }
    ]
    authIdentityName: names.rxAppAuthId
    authClientId: reviewAuthClientId
    authAllowedPrincipalIds: reviewAllowedPrincipalIds
  }
}

// The review screen calls the proposal API with this function key (04 D-47). listKeys runs inside ARM, so the key is
// never shown or stored outside Key Vault. Off until the proposal API code is deployed (its host keys exist then).
resource rxKeyVaultRef 'Microsoft.KeyVault/vaults@2024-11-01' existing = {
  name: names.rxKv
}

resource propapiReviewKey 'Microsoft.KeyVault/vaults/secrets@2024-11-01' = if (deployAppKeys) {
  parent: rxKeyVaultRef
  name: 'propapi-review-key'
  properties: {
    value: listKeys('${resourceId('Microsoft.Web/sites', names.rxFuncPropapi)}/host/default', '2024-04-01').functionKeys.default
    contentType: 'function key of ${names.rxFuncPropapi} for the review screen'
    attributes: {
      exp: secretExpiresOn
    }
  }
  dependsOn: [
    rxKeyVault
    rxFuncPropapi
  ]
}

// The same function key for APIM (I-05, I-06), referenced by the APIM named value propapi-apim-key (T-29).
resource propapiApimKey 'Microsoft.KeyVault/vaults/secrets@2024-11-01' = if (deployAppKeys) {
  parent: rxKeyVaultRef
  name: 'propapi-apim-key'
  properties: {
    value: listKeys('${resourceId('Microsoft.Web/sites', names.rxFuncPropapi)}/host/default', '2024-04-01').functionKeys.default
    contentType: 'function key of ${names.rxFuncPropapi} for API Management'
    attributes: {
      exp: secretExpiresOn
    }
  }
  dependsOn: [
    rxKeyVault
    rxFuncPropapi
  ]
}

// The runner's function key for the Fabric notebook that starts runs (04 D-33): Activator -> pl_trigger_agent ->
// notebook -> managed private endpoints to Key Vault and to the runner. The notebook reads it with
// notebookutils.credentials.getSecret as the user who runs it, so only those users may read this one secret.
resource agentrunFabricKey 'Microsoft.KeyVault/vaults/secrets@2024-11-01' = if (deployAppKeys) {
  parent: rxKeyVaultRef
  name: 'agentrun-fabric-key'
  properties: {
    value: listKeys('${resourceId('Microsoft.Web/sites', names.rxFuncAgentrun)}/host/default', '2024-04-01').functionKeys.default
    contentType: 'function key of ${names.rxFuncAgentrun} for the Fabric notebook (D-33)'
    attributes: {
      exp: secretExpiresOn
    }
  }
  dependsOn: [
    rxKeyVault
    rxFuncAgentrun
  ]
}

resource agentrunFabricKeyReaders 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for id in (deployAppKeys ? fabricRunnerPrincipalIds : []): {
  scope: agentrunFabricKey
  name: guid(agentrunFabricKey.id, id, 'Key Vault Secrets User')
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '4633458b-17de-408a-b874-0445c86b69e6')
    principalId: id
    principalType: 'User'
  }
}]

// The runner's function key for the review screen (S7, T-68): Vigilance.Approver starts POST /runs (agent A-02,
// trigger manual, target assetId) from the screen. Same pattern as propapi-review-key: listKeys inside ARM, read by the
// screen's managed identity (Key Vault Secrets User from modules/app-service.bicep). Its own name per caller (D-47).
resource agentrunReviewKey 'Microsoft.KeyVault/vaults/secrets@2024-11-01' = if (deployAppKeys) {
  parent: rxKeyVaultRef
  name: 'agentrun-review-key'
  properties: {
    value: listKeys('${resourceId('Microsoft.Web/sites', names.rxFuncAgentrun)}/host/default', '2024-04-01').functionKeys.default
    contentType: 'function key of ${names.rxFuncAgentrun} for the review screen (S7, T-68)'
    attributes: {
      exp: secretExpiresOn
    }
  }
  dependsOn: [
    rxKeyVault
    rxFuncAgentrun
  ]
}

// The proposal API key for nb_reset (T-33): the notebook calls POST /api/demo/reset through the managed private
// endpoint mpe-func-propapi as the operator who runs it, reading this secret through mpe-kv-ama17 (same as D-33).
resource propapiFabricKey 'Microsoft.KeyVault/vaults/secrets@2024-11-01' = if (deployAppKeys && enableDemoReset) {
  parent: rxKeyVaultRef
  name: 'propapi-fabric-key'
  properties: {
    value: listKeys('${resourceId('Microsoft.Web/sites', names.rxFuncPropapi)}/host/default', '2024-04-01').functionKeys.default
    contentType: 'function key of ${names.rxFuncPropapi} for the Fabric notebook nb_reset (T-33)'
    attributes: {
      exp: secretExpiresOn
    }
  }
  dependsOn: [
    rxKeyVault
    rxFuncPropapi
  ]
}

resource propapiFabricKeyReaders 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for id in ((deployAppKeys && enableDemoReset) ? fabricRunnerPrincipalIds : []): {
  scope: propapiFabricKey
  name: guid(propapiFabricKey.id, id, 'Key Vault Secrets User')
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '4633458b-17de-408a-b874-0445c86b69e6')
    principalId: id
    principalType: 'User'
  }
}]

// Connection of the Foundry project that the agents' OpenAPI tool uses to call the read-only tools of the runner with
// its function key (T-29, T-30; 04 D-47). The key is written by ARM and never leaves Azure.
resource rxFoundryAccountRef 'Microsoft.CognitiveServices/accounts@2025-06-01' existing = {
  name: names.rxAif
}

resource rxFoundryProjectRef 'Microsoft.CognitiveServices/accounts/projects@2025-06-01' existing = {
  parent: rxFoundryAccountRef
  name: foundryProjectName
}

resource toolsConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2025-06-01' = if (deployAppKeys) {
  parent: rxFoundryProjectRef
  name: 'ama17-tools'
  properties: {
    category: 'CustomKeys'
    authType: 'CustomKeys'
    target: 'https://${names.rxFuncAgentrun}.azurewebsites.net/api'
    isSharedToAll: false
    credentials: {
      keys: {
        'x-functions-key': listKeys('${resourceId('Microsoft.Web/sites', names.rxFuncAgentrun)}/host/default', '2024-04-01').functionKeys.default
      }
    }
    metadata: {
      purpose: 'read-only tools of the agent runner (C4)'
    }
  }
  dependsOn: [
    rxFoundryProject
    rxFuncAgentrun
  ]
}

// ---------- Stage 3: API Management (APIs and policies are added in T-07 and T-29) ----------
module rxApim 'modules/api-management.bicep' = {
  name: 'rx-api-management'
  params: {
    location: rxLocation
    tags: tags
    name: names.rxApim
    publisherEmail: apimPublisherEmail
    publisherName: apimPublisherName
    subnetId: rxNetwork.outputs.subnetIds['snet-apim']
    workspaceId: workspaceId
    eventHubsNamespaceName: rxEventHubs.outputs.name
    eventHubName: rxEventHubs.outputs.hubName
    keyVaultName: rxKeyVault.outputs.name
    deployIngestApi: deployIngestApi
    mockOutboundIp: mockNat.outputs.publicIp
    proposalApiBaseUrl: 'https://${names.rxFuncPropapi}.azurewebsites.net/api'
    // Secret URI without version: the named value follows the latest key (T-29).
    proposalApiKeySecretUri: deployAppKeys ? '${rxKeyVault.outputs.uri}secrets/${propapiApimKey.name}' : ''
  }
}

// ---------- Stage 4: Fabric capacity (workspace and items are created in stage 3e) ----------
// Central India: Eventstream cannot use the workspace managed private endpoint on a South India capacity (T-18, D-56).
module rxFabric 'modules/fabric-capacity.bicep' = {
  name: 'rx-fabric-capacity'
  params: {
    location: fabricLocation
    tags: tags
    name: names.rxFabric
    adminMembers: fabricAdminMembers
  }
}

// ---------- Stage 5 (foundation part): mock side network, NAT, monitoring, Key Vault ----------
module mockNat 'modules/nat-gateway.bicep' = {
  name: 'mock-nat-gateway'
  scope: resourceGroup(mockResourceGroupName)
  params: {
    location: mockLocation
    tags: tags
    name: names.mockNat
    publicIpName: names.mockPip
    useExistingPublicIp: mockNatPublicIpExists
  }
}

module mockNetwork 'modules/network.bicep' = {
  name: 'mock-network'
  scope: resourceGroup(mockResourceGroupName)
  params: {
    location: mockLocation
    tags: tags
    name: names.mockVnet
    addressPrefix: '10.18.0.0/22'
    subnets: [
      {
        name: 'snet-aca'
        prefix: '10.18.0.0/23'
        delegation: 'Microsoft.App/environments'
        natGatewayId: mockNat.outputs.id
        nsgRules: [
          {
            name: 'allow-https-outbound'
            properties: {
              priority: 100
              direction: 'Outbound'
              access: 'Allow'
              protocol: 'Tcp'
              sourceAddressPrefix: '*'
              sourcePortRange: '*'
              destinationAddressPrefix: 'Internet'
              destinationPortRange: '443'
            }
          }
          {
            name: 'deny-other-internet-outbound'
            properties: {
              priority: 4000
              direction: 'Outbound'
              access: 'Deny'
              protocol: '*'
              sourceAddressPrefix: '*'
              sourcePortRange: '*'
              destinationAddressPrefix: 'Internet'
              destinationPortRange: '*'
            }
          }
        ]
      }
    ]
  }
}

module mockMonitoring 'modules/monitoring.bicep' = {
  name: 'mock-monitoring'
  scope: resourceGroup(mockResourceGroupName)
  params: {
    location: mockLocation
    tags: tags
    workspaceName: names.mockLog
    dailyQuotaGb: '0.1'
    retentionInDays: logRetentionDays
  }
}

module mockKeyVault 'modules/key-vault.bicep' = {
  name: 'mock-key-vault'
  scope: resourceGroup(mockResourceGroupName)
  params: {
    location: mockLocation
    tags: tags
    name: names.mockKv
    workspaceId: mockMonitoring.outputs.workspaceId
  }
}

// The mock side stands for the utility premises and is outside the closed network (no private endpoints).
module mockStorage 'modules/storage.bicep' = {
  name: 'mock-storage'
  scope: resourceGroup(mockResourceGroupName)
  params: {
    location: mockLocation
    tags: tags
    name: names.mockSt
    workspaceId: mockMonitoring.outputs.workspaceId
    containers: [
      'seed'
    ]
    tables: [
      'readings'
      'events'
      'feeder'
      'customers'
      'proposals'
      'state'
    ]
  }
}

module mockRegistry 'modules/container-registry.bicep' = {
  name: 'mock-container-registry'
  scope: resourceGroup(mockResourceGroupName)
  params: {
    location: mockLocation
    tags: tags
    name: names.mockCr
    workspaceId: mockMonitoring.outputs.workspaceId
  }
}

module mockIdentity 'modules/managed-identity.bicep' = {
  name: 'mock-identity'
  scope: resourceGroup(mockResourceGroupName)
  params: {
    location: mockLocation
    tags: tags
    name: names.mockId
    keyVaultName: mockKeyVault.outputs.name
    storageName: mockStorage.outputs.name
    registryName: mockRegistry.outputs.name
  }
}

module mockEnvironment 'modules/container-apps.bicep' = {
  name: 'mock-container-apps-env'
  scope: resourceGroup(mockResourceGroupName)
  params: {
    location: mockLocation
    tags: tags
    name: names.mockCae
    infrastructureSubnetId: mockNetwork.outputs.subnetIds['snet-aca']
    workspaceId: mockMonitoring.outputs.workspaceId
    image: mockImage
    appNames: names.mockApps
    identityId: mockIdentity.outputs.id
    identityClientId: mockIdentity.outputs.clientId
    registryLoginServer: mockRegistry.outputs.loginServer
    screenAllowedIps: reviewAllowedIpRanges
    screenAuthClientId: mockScreenAuthClientId
    screenAllowedPrincipalIds: mockScreenAllowedPrincipalIds
    settings: union({
      AMA17_TABLE_ENDPOINT: 'https://${names.mockSt}.table.${environment().suffixes.storage}'
      AMA17_KEYVAULT_URL: mockKeyVault.outputs.uri
      AMA17_INGEST_URL: '${rxApim.outputs.gatewayUrl}/v1'
      AMA17_PUSH_MAX_INTERVALS: '4'
    }, empty(mockSwitchTime) ? {} : { AMA17_SWITCH_TIME: mockSwitchTime })
  }
}

// ---------- Azure Policy (T-34; NFR-04, NFR-05) ----------
// Assigned to the two demo resource groups only (the subscription holds unrelated resources). The platform-managed
// group of the Container Apps environment is not assigned. Both regions are allowed in both groups: the Fabric
// capacity sits in the receiving group but in Central India (D-56).
var policyAllowedLocations = union([rxLocation, mockLocation], [fabricLocation])

module rxPolicy 'modules/policy.bicep' = {
  name: 'rx-policy'
  params: {
    tags: tags
    allowedLocations: policyAllowedLocations
    closedNetwork: true
    // Accepted deviations (exempted): D-46 review screen, D-39 Log Analytics and Application Insights, D-55 local auth.
    reviewAppName: rxReviewApp.outputs.name
    logAnalyticsName: last(split(rxMonitoring.outputs.workspaceId, '/'))
    appInsightsName: last(split(rxMonitoring.outputs.appInsightsId, '/'))
    eventHubsNamespaceName: rxEventHubs.outputs.name
  }
}

// The mock side stands for the utility premises (no private endpoints): region, tags and diagnostics only.
module mockPolicy 'modules/policy.bicep' = {
  name: 'mock-policy'
  scope: resourceGroup(mockResourceGroupName)
  params: {
    tags: tags
    allowedLocations: policyAllowedLocations
  }
}

// ---------- Outputs (no secrets) ----------
output rxVnetId string = rxNetwork.outputs.id
output rxSubnetIds object = rxNetwork.outputs.subnetIds
output privateDnsZoneIds object = rxDns.outputs.zoneIds
output rxLogAnalyticsId string = rxMonitoring.outputs.workspaceId
output rxAppInsightsId string = rxMonitoring.outputs.appInsightsId
output rxCostWorkbookId string = rxCostWorkbook.outputs.id
output rxHealthWorkbookId string = rxHealthWorkbook.outputs.id
output rxKeyVaultName string = rxKeyVault.outputs.name
output rxStorageName string = rxStorage.outputs.name
output rxEventHubsNamespace string = rxEventHubs.outputs.name
output rxEventHubName string = rxEventHubs.outputs.hubName
output rxEventHubListenRuleName string = rxEventHubs.outputs.eventstreamListenRuleName
output rxFoundryName string = rxFoundry.outputs.name
output rxFoundryEndpoint string = rxFoundry.outputs.endpoint
output rxFoundryProjectName string = rxFoundryProject.outputs.name
output rxFoundryProjectEndpoint string = rxFoundryProject.outputs.endpoint
output rxContentSafetyEndpoint string = rxContentSafety.outputs.endpoint
output rxContentSafetyName string = rxContentSafety.outputs.name
output rxFuncStorageName string = rxFuncStorage.outputs.name
output rxSearchId string = rxSearch.outputs.id
output rxCosmosId string = rxCosmos.outputs.id
output rxBackupVaultName string = rxBackup.outputs.name
output rxBackupVaultPrincipalId string = rxBackup.outputs.principalId
output rxBackupInstanceName string = rxBackup.outputs.backupInstanceName
output rxAgentStorageId string = rxAgentStorage.outputs.id
output rxApimName string = rxApim.outputs.name
output rxApimGatewayUrl string = rxApim.outputs.gatewayUrl
output rxApimPrincipalId string = rxApim.outputs.principalId
output rxFuncAgentrunName string = rxFuncAgentrun.outputs.name
output rxFuncAgentrunPrincipalId string = rxFuncAgentrun.outputs.principalId
output rxFuncPropapiName string = rxFuncPropapi.outputs.name
output rxFuncPropapiPrincipalId string = rxFuncPropapi.outputs.principalId
output rxReviewAppName string = rxReviewApp.outputs.name
output rxReviewAppHostName string = rxReviewApp.outputs.defaultHostName
output rxReviewAppPrincipalId string = rxReviewApp.outputs.principalId
output rxReviewAuthIdentityPrincipalId string = rxReviewApp.outputs.authIdentityPrincipalId
output rxReviewAuthIdentityClientId string = rxReviewApp.outputs.authIdentityClientId
output rxFabricCapacityName string = rxFabric.outputs.name
output mockStorageName string = mockStorage.outputs.name
output mockRegistryLoginServer string = mockRegistry.outputs.loginServer
output mockRegistryName string = mockRegistry.outputs.name
output mockIdentityId string = mockIdentity.outputs.id
output mockScreenFqdn string = mockEnvironment.outputs.screenFqdn
output mockScreenName string = mockEnvironment.outputs.screenName
output mockIdentityPrincipalId string = mockIdentity.outputs.principalId
output mockIdentityClientId string = mockIdentity.outputs.clientId
output mockEnvironmentId string = mockEnvironment.outputs.id
output mockVnetId string = mockNetwork.outputs.id
output mockSubnetIds object = mockNetwork.outputs.subnetIds
output mockOutboundIp string = mockNat.outputs.publicIp
output mockLogAnalyticsId string = mockMonitoring.outputs.workspaceId
output mockKeyVaultName string = mockKeyVault.outputs.name
output rxPolicyAssignmentNames array = rxPolicy.outputs.assignmentNames
output mockPolicyAssignmentNames array = mockPolicy.outputs.assignmentNames
