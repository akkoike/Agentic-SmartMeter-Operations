// Cosmos DB for NoSQL (serverless) for Agent Service thread storage. Entra ID only, public access disabled,
// private endpoint and diagnostics. Serverless is supported by the standard agent setup (Microsoft Learn).

@description('Region of the account.')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Account name.')
param name string

@description('Log Analytics workspace ID for diagnostics.')
param workspaceId string

@description('Subnet ID for the private endpoint.')
param privateEndpointSubnetId string

@description('Private DNS zone ID for privatelink.documents.azure.com.')
param privateDnsZoneId string

resource account 'Microsoft.DocumentDB/databaseAccounts@2024-11-15' = {
  name: name
  location: location
  tags: tags
  kind: 'GlobalDocumentDB'
  properties: {
    databaseAccountOfferType: 'Standard'
    consistencyPolicy: {
      defaultConsistencyLevel: 'Session'
    }
    locations: [
      {
        locationName: location
        failoverPriority: 0
        isZoneRedundant: false
      }
    ]
    capabilities: [
      {
        name: 'EnableServerless'
      }
    ]
    disableLocalAuth: true
    publicNetworkAccess: 'Disabled'
    enableAutomaticFailover: false
    enableMultipleWriteLocations: false
    enableFreeTier: false
    // Point-in-time restore by the operator (T-82). Periodic -> continuous is one-way. The 7-day tier has no backup
    // storage charge (restores are charged); the backup is locally redundant (South India has no zones).
    backupPolicy: {
      type: 'Continuous'
      continuousModeProperties: {
        tier: 'Continuous7Days'
      }
    }
  }
}

resource diagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: account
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
        category: 'Requests'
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
    targetId: account.id
    groupId: 'Sql'
    privateDnsZoneIds: [
      privateDnsZoneId
    ]
  }
}

output id string = account.id
output name string = account.name
