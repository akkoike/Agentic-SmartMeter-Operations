// Azure AI Content Safety (S0) with Entra ID only, public access disabled, private endpoint and diagnostics.

@description('Region of the resource.')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Resource name (also used as the custom subdomain).')
param name string

@description('Log Analytics workspace ID for diagnostics.')
param workspaceId string

@description('Subnet ID for the private endpoint.')
param privateEndpointSubnetId string

@description('Private DNS zone ID for privatelink.cognitiveservices.azure.com.')
param privateDnsZoneId string

resource account 'Microsoft.CognitiveServices/accounts@2025-06-01' = {
  name: name
  location: location
  tags: tags
  kind: 'ContentSafety'
  sku: {
    name: 'S0'
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    customSubDomainName: name
    publicNetworkAccess: 'Disabled'
    disableLocalAuth: true
    networkAcls: {
      defaultAction: 'Deny'
      virtualNetworkRules: []
      ipRules: []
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
    targetId: account.id
    groupId: 'account'
    privateDnsZoneIds: [
      privateDnsZoneId
    ]
  }
}

output id string = account.id
output name string = account.name
output endpoint string = account.properties.endpoint
