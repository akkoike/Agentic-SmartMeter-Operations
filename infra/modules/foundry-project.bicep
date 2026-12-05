// Foundry project for Agent Service standard setup (BYO Cosmos DB, Storage and AI Search behind private endpoints),
// following the official sample microsoft-foundry/foundry-samples 19-private-network-agent-tools (T-10, D-Q03):
// project with system-assigned identity, three AAD connections, roles before the capability host, project capability
// host, then the roles scoped to the project workspace, plus an Application Insights connection for agent traces.
// The account (foundry.bicep) already has the agent network injection (Data Proxy), so tools behind the VNet work.

@description('Region of the project (same as the Foundry account).')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Foundry account name (same resource group).')
param accountName string

@description('Project name.')
param projectName string

@description('Cosmos DB account for threads (same resource group).')
param cosmosName string

@description('Storage account for agent files (same resource group).')
param storageName string

@description('AI Search service for vector stores (same resource group).')
param searchName string

@description('Application Insights component for agent traces (same resource group).')
param appInsightsName string

@description('Principals (service principals) that call the agents of this project: Foundry User at the project scope (T-48, 04 D-49).')
param agentCallerPrincipalIds array = []

var roles = {
  storageBlobDataContributor: 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
  storageBlobDataOwner: 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b'
  cosmosDbOperator: '230815da-be43-4aae-9cb4-875f7bd000aa'
  searchIndexDataContributor: '8ebe5a00-799e-43f5-93ac-243d3dce84a7'
  searchServiceContributor: '7ca78c08-252a-4471-8644-bb5ff32d4ba0'
  logAnalyticsReader: '73c42c96-874c-492b-b04d-ab87d138a893'
  privilegedMonitoringDataReader: 'dbc9c667-e97f-4491-aee6-90b9cf960190'
  foundryUser: '53ca6127-db72-4b80-b1b0-d745d6d5456d' // Foundry User (formerly Azure AI User; the old name no longer assigns)
}

resource account 'Microsoft.CognitiveServices/accounts@2025-06-01' existing = {
  name: accountName
}

resource cosmos 'Microsoft.DocumentDB/databaseAccounts@2024-11-15' existing = {
  name: cosmosName
}

resource storage 'Microsoft.Storage/storageAccounts@2024-01-01' existing = {
  name: storageName
}

resource search 'Microsoft.Search/searchServices@2025-05-01' existing = {
  name: searchName
}

resource appInsights 'Microsoft.Insights/components@2020-02-02' existing = {
  name: appInsightsName
}

// Connection metadata is kept in variables: the tag hook treats a "location:" line inside a resource body as a
// tracked resource, but connections are untracked child resources without tags.
var cosmosMetadata = {
  ApiType: 'Azure'
  ResourceId: cosmos.id
  location: cosmos.location
}
var storageMetadata = {
  ApiType: 'Azure'
  ResourceId: storage.id
  location: storage.location
}
var searchMetadata = {
  ApiType: 'Azure'
  ResourceId: search.id
  location: search.location
}

resource project 'Microsoft.CognitiveServices/accounts/projects@2025-06-01' = {
  parent: account
  name: projectName
  location: location
  tags: tags
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    displayName: projectName
    description: 'AMA-17 demo agents (A-01 to A-05)'
  }
}

// Agent Service accepts only AAD connections with metadata.ResourceId for the standard setup.
resource cosmosConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2025-06-01' = {
  parent: project
  name: cosmosName
  properties: {
    category: 'CosmosDB'
    target: cosmos.properties.documentEndpoint
    authType: 'AAD'
    metadata: cosmosMetadata
  }
}

resource storageConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2025-06-01' = {
  parent: project
  name: storageName
  properties: {
    category: 'AzureStorageAccount'
    target: storage.properties.primaryEndpoints.blob
    authType: 'AAD'
    metadata: storageMetadata
  }
}

resource searchConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2025-06-01' = {
  parent: project
  name: searchName
  properties: {
    category: 'CognitiveSearch'
    target: 'https://${searchName}.search.windows.net'
    authType: 'AAD'
    metadata: searchMetadata
  }
}

// ---------- Roles required before the capability host ----------
resource storageRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: storage
  name: guid(storage.id, project.id, roles.storageBlobDataContributor)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.storageBlobDataContributor)
    principalId: project.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource cosmosRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: cosmos
  name: guid(cosmos.id, project.id, roles.cosmosDbOperator)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.cosmosDbOperator)
    principalId: project.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource searchRoles 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for r in [
  roles.searchIndexDataContributor
  roles.searchServiceContributor
]: {
  scope: search
  name: guid(search.id, project.id, r)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', r)
    principalId: project.identity.principalId
    principalType: 'ServicePrincipal'
  }
}]

// The project capability host only lists the connections; capabilityHostKind belongs to the account capability host,
// which the service creates with the agent network injection.
resource capabilityHost 'Microsoft.CognitiveServices/accounts/projects/capabilityHosts@2025-06-01' = {
  parent: project
  name: 'caphost-agents'
  properties: {
    threadStorageConnections: [
      cosmosConnection.name
    ]
    storageConnections: [
      storageConnection.name
    ]
    vectorStoreConnections: [
      searchConnection.name
    ]
  }
  dependsOn: [
    storageRole
    cosmosRole
    searchRoles
  ]
}

// ---------- Roles scoped to the project workspace, after the capability host ----------
#disable-next-line BCP053
var internalId = string(project.properties.internalId)
var workspaceId = '${substring(internalId, 0, 8)}-${substring(internalId, 8, 4)}-${substring(internalId, 12, 4)}-${substring(internalId, 16, 4)}-${substring(internalId, 20, 12)}'

resource storageContainerRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: storage
  name: guid(storage.id, project.id, roles.storageBlobDataOwner, 'agent-containers')
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.storageBlobDataOwner)
    principalId: project.identity.principalId
    principalType: 'ServicePrincipal'
    conditionVersion: '2.0'
    condition: '((!(ActionMatches{\'Microsoft.Storage/storageAccounts/blobServices/containers/blobs/tags/read\'})  AND  !(ActionMatches{\'Microsoft.Storage/storageAccounts/blobServices/containers/blobs/filter/action\'}) AND  !(ActionMatches{\'Microsoft.Storage/storageAccounts/blobServices/containers/blobs/tags/write\'}) ) OR (@Resource[Microsoft.Storage/storageAccounts/blobServices/containers:name] StringStartsWithIgnoreCase \'${workspaceId}\' AND @Resource[Microsoft.Storage/storageAccounts/blobServices/containers:name] StringLikeIgnoreCase \'*-azureml-agent\'))'
  }
  dependsOn: [
    capabilityHost
  ]
}

resource cosmosDataRole 'Microsoft.DocumentDB/databaseAccounts/sqlRoleAssignments@2024-11-15' = {
  parent: cosmos
  name: guid(cosmos.id, project.id, 'cosmos-built-in-data-contributor')
  properties: {
    roleDefinitionId: '${cosmos.id}/sqlRoleDefinitions/00000000-0000-0000-0000-000000000002'
    principalId: project.identity.principalId
    scope: cosmos.id
  }
  dependsOn: [
    capabilityHost
    storageContainerRole
  ]
}

// ---------- Agent traces to Application Insights ----------
// Connection used by the Foundry portal for agent traces. Classic agent runs are traced client-side by the caller
// (agent runner Functions, OpenTelemetry with Entra ID; T-22): Application Insights keeps local auth disabled (D-39).
resource appInsightsConnection 'Microsoft.CognitiveServices/accounts/connections@2025-06-01' = {
  parent: account
  name: '${accountName}-appinsights'
  properties: {
    category: 'AppInsights'
    target: appInsights.id
    authType: 'ApiKey'
    isSharedToAll: true
    credentials: {
      key: appInsights.properties.ConnectionString
    }
    metadata: {
      ApiType: 'Azure'
      ResourceId: appInsights.id
    }
  }
}

resource appInsightsRoles 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for r in [
  roles.logAnalyticsReader
  roles.privilegedMonitoringDataReader
]: {
  scope: appInsights
  name: guid(appInsights.id, project.id, r)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', r)
    principalId: project.identity.principalId
    principalType: 'ServicePrincipal'
  }
}]

output name string = project.name
output id string = project.id
output principalId string = project.identity.principalId
output endpoint string = 'https://${accountName}.services.ai.azure.com/api/projects/${projectName}'
output capabilityHostName string = capabilityHost.name

// ---------- Callers of the agents (T-48) ----------
resource callerRoles 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for principalId in agentCallerPrincipalIds: {
  scope: project
  name: guid(project.id, principalId, roles.foundryUser)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.foundryUser)
    principalId: principalId
    principalType: 'ServicePrincipal'
  }
}]
