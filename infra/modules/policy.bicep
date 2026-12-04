// Azure Policy for one demo resource group (T-34; 02 NFR-04, NFR-05). Built-in definitions only, assigned at the
// resource group: the subscription holds unrelated resources, and custom definitions would live outside the groups.
// Only the tag assignments (Modify) have a managed identity, so only they take a location; assignments carry no tags.
// Effects: Deny only where nothing in the demo opens the setting on purpose; Audit where a scripted or approved
// temporary opening exists (D-54 Foundry, 3b-app-code.ps1 on Functions) or where a deviation is accepted and exempted.

@description('Location of the managed identity of the Modify tag assignments.')
param location string = resourceGroup().location

@description('Tags of the deployment. The values of requiredTagNames are evaluated on every resource of the group.')
param tags object

@description('Tag names whose value (taken from tags) every resource must carry.')
param requiredTagNames array = [
  'SecurityControl'
  'CostControl'
]

@description('Regions allowed for resources of this group (D-56: Fabric capacity in Central India lives in the receiving group). Resources at "global" are excluded by the built-in.')
param allowedLocations array

@description('Assign the closed-network policies (receiving side). The mock side stands for the utility premises and has no private endpoints.')
param closedNetwork bool = false

@description('Review screen app (public with Easy Auth and IP restriction, 04 D-46). Exempted from the App Service public access policy.')
param reviewAppName string = ''

@description('Log Analytics workspace on public endpoints (04 D-39). Exempted from the public ingestion and query policy.')
param logAnalyticsName string = ''

@description('Application Insights on public endpoints (04 D-39). Exempted from the public ingestion and query policy.')
param appInsightsName string = ''

@description('Event Hubs namespace with local authentication enabled for the Eventstream SAS (04 D-55). Exempted from the local authentication policy only.')
param eventHubsNamespaceName string = ''

var prefix = 'ama17'
var meta = {
  assignedBy: 'AMA-17 infra/main.bicep (06-tasks T-34)'
}

// Closed network (NFR-04) and the Event Hubs SAS scope (D-55 (g)). Built-in definition IDs (Microsoft Learn, Azure
// Policy built-in definitions; checked with az policy definition show on 2026-11-06).
var closedNetworkPolicies = [
  {
    key: 'pna-storage'
    definition: 'b2982f36-99f2-4db5-8eff-283140c09693' // Storage accounts should disable public network access
    version: '1.*.*'
    effect: 'Deny'
    reason: 'Storage accounts are reached through private endpoints only (NFR-04).'
  }
  {
    key: 'pna-keyvault'
    definition: '405c5871-3e91-4644-8a63-58e19d68ff5b' // Azure Key Vault should disable public network access
    version: '1.*.*'
    effect: 'Deny'
    reason: 'Key Vault is reached through its private endpoint only (NFR-04).'
  }
  {
    key: 'pna-eventhubs'
    definition: '0602787f-9896-402a-a6e1-39ee63ee435e' // Event Hub Namespaces should disable public network access
    version: '1.*.*'
    effect: 'Deny'
    reason: 'Event Hubs stays closed even with the Listen-only SAS rule (D-51, D-55): the key is useless outside the VNet.'
  }
  {
    key: 'pna-cosmosdb'
    definition: '797b37f7-06b8-444c-b1ad-fc62867f335a' // Azure Cosmos DB should disable public network access
    version: '1.*.*'
    effect: 'Deny'
    reason: 'Cosmos DB (Agent Service thread store) is reached through its private endpoint only (NFR-04).'
  }
  {
    key: 'pna-search'
    definition: 'ee980b6d-0eca-4501-8d54-f6290fd512c3' // Azure AI Search services should disable public network access
    version: '1.*.*'
    effect: 'Deny'
    reason: 'AI Search (Agent Service vector store) is reached through its private endpoint only (NFR-04).'
  }
  {
    // Deprecated built-in kept on purpose: it is the only one that flags publicNetworkAccess alone. Its successor
    // (037eea7a) treats Enabled with defaultAction Deny and an IP rule as restricted, which is exactly the temporary
    // window of D-54, so the forgotten window would not show up.
    key: 'pna-cognitive'
    definition: '0725b4dd-7e76-479c-a735-68e7ee23d5ca' // [Deprecated]: Cognitive Services accounts should disable public network access
    version: '3.*.*'
    effect: 'Audit'
    reason: 'Foundry and Content Safety are closed. Audit, not Deny: an approved temporary window for operator tests (D-54) must deploy, and a window left open shows as non-compliant.'
  }
  {
    key: 'pna-appservice'
    definition: '1b5ef780-c53c-4a64-87f3-bb9c8c8094ba' // App Service apps should disable public network access (function apps too)
    version: '1.*.*'
    effect: 'Audit'
    reason: 'Function apps are closed. Audit, not Deny: 3b-app-code.ps1 opens a function app briefly for the code upload and closes it again. The review screen is exempted (D-46).'
  }
  {
    key: 'pna-loganalytics'
    definition: '6c53d030-cc64-46f0-906d-2bc061cd1334' // Log Analytics workspaces should block log ingestion and querying from public networks
    version: '1.*.*'
    effect: 'Audit'
    reason: 'Accepted deviation D-39 (no AMPLS): the workspace is exempted; another workspace on public endpoints shows as non-compliant.'
  }
  {
    key: 'pna-appinsights'
    definition: '1bc02227-0cb6-4e11-8f53-eb0b22eab7e8' // Application Insights components should block log ingestion and querying from public networks
    version: '1.*.*'
    effect: 'Audit'
    reason: 'Accepted deviation D-39 (no AMPLS, Entra ID ingestion): the component is exempted; another one shows as non-compliant.'
  }
  {
    key: 'eh-localauth'
    definition: '5d4e3c65-4873-47be-94f3-6f8b953a3598' // Azure Event Hub namespaces should have local authentication methods disabled
    version: '1.*.*'
    effect: 'Audit'
    reason: 'Accepted deviation D-55 (Eventstream Basic needs SAS): the demo namespace is exempted; any other namespace with local authentication shows as non-compliant.'
  }
  {
    key: 'eh-namespace-rules'
    definition: 'b278e460-7cfc-4451-8294-cccc40a940d7' // All authorization rules except RootManageSharedAccessKey should be removed from Event Hub namespace
    version: '1.*.*'
    effect: 'Audit'
    reason: 'D-55 (c): only the Listen rule on the hub evh-ingest is allowed; a namespace-level rule shows as non-compliant. Not exempted.'
  }
]

// ---------- Every group: region (NFR-05), tags, diagnostic settings ----------
resource allowedLocationsAssignment 'Microsoft.Authorization/policyAssignments@2024-04-01' = {
  name: '${prefix}-allowed-locations'
  properties: {
    displayName: '[AMA-17] Allowed locations: ${join(allowedLocations, ', ')}'
    description: 'Data stays in the two Indian regions (NFR-05, D-01). Central India is allowed in the receiving group for the Fabric capacity (D-56). Deny: nothing in the demo deploys elsewhere.'
    policyDefinitionId: tenantResourceId('Microsoft.Authorization/policyDefinitions', 'e56962a6-4747-49cd-b67b-bf8b01975c4c')
    definitionVersion: '1.*.*'
    enforcementMode: 'Default'
    parameters: {
      effect: {
        value: 'Deny'
      }
      listOfAllowedLocations: {
        value: allowedLocations
      }
    }
    nonComplianceMessages: [
      {
        message: 'AMA-17 keeps resources in ${join(allowedLocations, ' or ')} (NFR-05, D-56).'
      }
    ]
    metadata: meta
  }
}

// Required tags are put back automatically (Modify, built-in "Add or replace a tag on resources / on resource groups").
// On 2026-11-19 an outside process rewrote the tags of most resources without SecurityControl and CostControl, and a
// security automation then disabled Event Hubs local authentication (D-55) and public access on the mock side. Modify
// adds the tags on every create and update; existing resources are fixed with a remediation task. It never denies, so
// platform-created resources (Defender for Storage system topics) still deploy. The identity needs Contributor (the
// role the built-ins declare), on this group only.
var tagModifyDefinitions = [
  {
    scope: 'res'
    definition: '5ffd78d9-436d-4b41-a421-5baa819e3008' // Add or replace a tag on resources
  }
  {
    scope: 'rg'
    definition: 'd157c373-a6c4-483d-aaad-570756956268' // Add or replace a tag on resource groups
  }
]
var tagModifies = flatten(map(requiredTagNames, t => map(tagModifyDefinitions, d => {
  tag: t
  scope: d.scope
  definition: d.definition
})))
var contributorRoleId = 'b24988ac-6180-42a0-ab88-20f7382dd24c'

resource tagAssignments 'Microsoft.Authorization/policyAssignments@2024-04-01' = [for m in tagModifies: {
  name: '${prefix}-tagfix-${m.scope}-${toLower(m.tag)}'
  location: location
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    displayName: '[AMA-17] Add or replace tag ${m.tag}=${tags[m.tag]} on ${m.scope == 'rg' ? 'the resource group' : 'resources'} (Modify)'
    description: 'Required tags of the demo (implementation rules). Modify puts the tag back on every create and update; run a remediation task for existing resources.'
    policyDefinitionId: tenantResourceId('Microsoft.Authorization/policyDefinitions', m.definition)
    definitionVersion: '1.*.*'
    enforcementMode: 'Default'
    parameters: {
      tagName: {
        value: m.tag
      }
      tagValue: {
        value: tags[m.tag]
      }
    }
    metadata: meta
  }
}]

resource tagRoleAssignments 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for (m, i) in tagModifies: {
  name: guid(resourceGroup().id, '${prefix}-tagfix-${m.scope}-${toLower(m.tag)}', contributorRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', contributorRoleId)
    principalId: tagAssignments[i].identity.principalId
    principalType: 'ServicePrincipal'
    description: 'AMA-17 Modify policy ${tagAssignments[i].name}: puts the required tags back (remediation).'
  }
}]

// AuditIfNotExists only: a DeployIfNotExists would add settings silently, and every module already declares them.
// Per-service built-ins (checked with az policy definition show and Microsoft Learn on 2026-11-06). They count the
// enabled entries of the logs array. The generic 7f89b1eb was dropped (T-34): it compares logs.enabled over the
// whole array, and the platform also returns disabled categories (e.g. allLogs: false), so every resource failed.
// Not covered (no such built-in): Cosmos DB, API Management, Container Registry, Container Apps environment; storage
// accounts (logs on the blob service). Their modules still declare the settings.
var diagnosticPolicies = [
  {
    key: 'diag-keyvault'
    definition: 'cf820ca0-f99e-4f3e-84fb-66e913812d21' // Resource logs in Key Vault should be enabled
    version: '5.*.*'
  }
  {
    key: 'diag-eventhubs'
    definition: '83a214f7-d01a-484b-91a9-ed54470c9a6a' // Resource logs in Event Hub should be enabled
    version: '5.*.*'
  }
  {
    key: 'diag-search'
    definition: 'b4330a05-a843-4bc8-bf9a-cacce50c67f4' // Resource logs in Search services should be enabled
    version: '5.*.*'
  }
  {
    key: 'diag-appservice'
    definition: '91a78b24-f231-4a8a-8da9-02c35b2b6510' // App Service apps should have resource logs enabled (not function apps)
    version: '2.*.*'
  }
  {
    key: 'diag-functions'
    definition: 'a209d6bd-0ace-468c-9883-71a82870b46b' // Function apps should have resource logs enabled
    version: '1.*.*'
  }
  {
    key: 'diag-aiservices'
    definition: '1b4d1c4e-934c-4703-944c-27c82c06bebb' // Diagnostic logs in Azure AI services resources should be enabled
    version: '1.*.*'
  }
]

resource diagnosticsAssignments 'Microsoft.Authorization/policyAssignments@2024-04-01' = [for d in diagnosticPolicies: {
  name: '${prefix}-${d.key}'
  properties: {
    displayName: '[AMA-17] ${d.key} (AuditIfNotExists)'
    description: 'Resource logs go to Log Analytics (A5). The modules declare the diagnostic settings; this only reports a missing one.'
    policyDefinitionId: tenantResourceId('Microsoft.Authorization/policyDefinitions', d.definition)
    definitionVersion: d.version
    enforcementMode: 'Default'
    parameters: {
      effect: {
        value: 'AuditIfNotExists'
      }
    }
    metadata: meta
  }
}]

// ---------- Receiving side: closed network and Event Hubs SAS scope ----------
resource closedNetworkAssignments 'Microsoft.Authorization/policyAssignments@2024-04-01' = [for p in (closedNetwork ? closedNetworkPolicies : []): {
  name: '${prefix}-${p.key}'
  properties: {
    displayName: '[AMA-17] ${p.key} (${p.effect})'
    description: p.reason
    policyDefinitionId: tenantResourceId('Microsoft.Authorization/policyDefinitions', p.definition)
    definitionVersion: p.version
    enforcementMode: 'Default'
    parameters: {
      effect: {
        value: p.effect
      }
    }
    nonComplianceMessages: [
      {
        message: p.reason
      }
    ]
    metadata: meta
  }
}]

// ---------- Exemptions for the accepted deviations (copilot-instructions "demo deviations") ----------
// Waiver: the requirement is not met on purpose; the decision record carries the reason and the production fix.
// Exemptions have no GA API version. 2022-07-01-preview failed in ARM deployments with CheckAccessPrincipalTokenInvalid
// (T-34, 2026-11-06); the CLI (2026-01-01-preview) succeeded. 2024-12-01-preview is the newest version in Bicep types.
resource reviewApp 'Microsoft.Web/sites@2024-04-01' existing = if (closedNetwork && !empty(reviewAppName)) {
  name: reviewAppName
}

resource logAnalytics 'Microsoft.OperationalInsights/workspaces@2023-09-01' existing = if (closedNetwork && !empty(logAnalyticsName)) {
  name: logAnalyticsName
}

resource appInsights 'Microsoft.Insights/components@2020-02-02' existing = if (closedNetwork && !empty(appInsightsName)) {
  name: appInsightsName
}

resource eventHubs 'Microsoft.EventHub/namespaces@2024-01-01' existing = if (closedNetwork && !empty(eventHubsNamespaceName)) {
  name: eventHubsNamespaceName
}

resource reviewExemption 'Microsoft.Authorization/policyExemptions@2024-12-01-preview' = if (closedNetwork && !empty(reviewAppName)) {
  scope: reviewApp
  name: '${prefix}-d46-review-public'
  properties: {
    displayName: '[AMA-17] D-46 review screen is public'
    description: 'Accepted demo deviation D-46: the review screen keeps public access with Easy Auth (single tenant, allowed object IDs) and an IP allow list, plus its private endpoint. Production: public access disabled, private endpoint and Conditional Access.'
    policyAssignmentId: resourceId('Microsoft.Authorization/policyAssignments', '${prefix}-pna-appservice')
    exemptionCategory: 'Waiver'
    metadata: union(meta, { decision: 'D-46' })
  }
  dependsOn: [
    closedNetworkAssignments
  ]
}

resource logAnalyticsExemption 'Microsoft.Authorization/policyExemptions@2024-12-01-preview' = if (closedNetwork && !empty(logAnalyticsName)) {
  scope: logAnalytics
  name: '${prefix}-d39-loganalytics-public'
  properties: {
    displayName: '[AMA-17] D-39 Log Analytics on public endpoints'
    description: 'Accepted demo deviation D-39: no Azure Monitor Private Link Scope. Logs stay in South India and carry no personal data. Production: AMPLS.'
    policyAssignmentId: resourceId('Microsoft.Authorization/policyAssignments', '${prefix}-pna-loganalytics')
    exemptionCategory: 'Waiver'
    metadata: union(meta, { decision: 'D-39' })
  }
  dependsOn: [
    closedNetworkAssignments
  ]
}

resource appInsightsExemption 'Microsoft.Authorization/policyExemptions@2024-12-01-preview' = if (closedNetwork && !empty(appInsightsName)) {
  scope: appInsights
  name: '${prefix}-d39-appinsights-public'
  properties: {
    displayName: '[AMA-17] D-39 Application Insights on public endpoints'
    description: 'Accepted demo deviation D-39: no Azure Monitor Private Link Scope; local authentication is disabled, so ingestion needs Entra ID. Production: AMPLS.'
    policyAssignmentId: resourceId('Microsoft.Authorization/policyAssignments', '${prefix}-pna-appinsights')
    exemptionCategory: 'Waiver'
    metadata: union(meta, { decision: 'D-39' })
  }
  dependsOn: [
    closedNetworkAssignments
  ]
}

resource eventHubsLocalAuthExemption 'Microsoft.Authorization/policyExemptions@2024-12-01-preview' = if (closedNetwork && !empty(eventHubsNamespaceName)) {
  scope: eventHubs
  name: '${prefix}-d55-eventhubs-localauth'
  properties: {
    displayName: '[AMA-17] D-55 Event Hubs local authentication'
    description: 'Accepted demo deviation D-55 (option A): Eventstream Basic with the managed private endpoint authenticates with SAS only. Only the Listen rule sas-fabric-listen on evh-ingest; public access stays disabled. Production: local authentication disabled, workspace identity and VNet injection (option B).'
    policyAssignmentId: resourceId('Microsoft.Authorization/policyAssignments', '${prefix}-eh-localauth')
    exemptionCategory: 'Waiver'
    metadata: union(meta, { decision: 'D-55' })
  }
  dependsOn: [
    closedNetworkAssignments
  ]
}

@description('Names of the policy assignments in this group (3a-deploy.ps1 -Verify checks them).')
output assignmentNames array = concat(
  [allowedLocationsAssignment.name],
  map(diagnosticPolicies, d => '${prefix}-${d.key}'),
  map(tagModifies, m => '${prefix}-tagfix-${m.scope}-${toLower(m.tag)}'),
  map(closedNetwork ? closedNetworkPolicies : [], p => '${prefix}-${p.key}')
)
