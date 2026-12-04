// Azure AI Search (dependency of the Agent Service standard setup). Public access disabled, Entra ID only (no API keys),
// private endpoint and diagnostics. Settings follow the official standard agent sample except the tier.

@description('Region of the service.')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Service name.')
param name string

@description('Pricing tier. Design: basic (the official sample uses standard; confirmed in T-10).')
param skuName string = 'basic'

@description('Log Analytics workspace ID for diagnostics.')
param workspaceId string

@description('Subnet ID for the private endpoint.')
param privateEndpointSubnetId string

@description('Private DNS zone ID for privatelink.search.windows.net.')
param privateDnsZoneId string

resource search 'Microsoft.Search/searchServices@2025-05-01' = {
  name: name
  location: location
  tags: tags
  sku: {
    name: skuName
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    replicaCount: 1
    partitionCount: 1
    hostingMode: 'Default'
    publicNetworkAccess: 'disabled'
    // Entra ID only (04 D-81 superseded 2026-11-10, user's decision): the Agent Service standard setup reaches the
    // service with the project managed identity and its RBAC roles (foundry-project.bicep); no API key is used.
    disableLocalAuth: true
    semanticSearch: 'disabled'
    networkRuleSet: {
      bypass: 'None'
      ipRules: []
    }
  }
}

resource diagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: search
  name: 'diag-${name}'
  properties: {
    workspaceId: workspaceId
    logs: [
      {
        categoryGroup: 'allLogs'
        enabled: true
      }
    ]
    metrics: [
      {
        category: 'AllMetrics'
        enabled: true
      }
    ]
  }
}

module privateEndpoint 'private-endpoint.bicep' = {
  name: 'pep-${name}'
  params: {
    location: location
    tags: tags
    name: 'pep-${name}'
    subnetId: privateEndpointSubnetId
    targetId: search.id
    groupId: 'searchService'
    privateDnsZoneIds: [
      privateDnsZoneId
    ]
  }
}

output id string = search.id
output name string = search.name
