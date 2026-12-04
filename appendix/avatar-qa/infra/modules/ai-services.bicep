// Foundry resource (Cognitive Services, kind AIServices). Called twice from main.bicep:
// - Voice Live with the real-time avatar (Central India; Voice Live models are fully managed, no deployment needed)
// - Embeddings for AI Search (South India; Central India has no embedding model)
// Key-based authentication is disabled; callers use Microsoft Entra ID through the role assignments below.

@description('Region of the resource.')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Resource name (also used as the custom subdomain).')
param name string

@description('Model deployments: name, model, version, sku, capacity (thousands of tokens per minute).')
param deployments array = []

@description('Data-plane role assignments: principalId, principalType (User or ServicePrincipal), roleId.')
param roleAssignments array = []

@description('Public IPs (plain addresses, not CIDR) allowed to reach the endpoint. Empty allows all networks (Entra ID is still required).')
param allowedIps array = []

resource account 'Microsoft.CognitiveServices/accounts@2025-06-01' = {
  name: name
  location: location
  tags: tags
  kind: 'AIServices'
  sku: {
    name: 'S0'
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    customSubDomainName: name
    publicNetworkAccess: 'Enabled'
    disableLocalAuth: true
    networkAcls: {
      defaultAction: empty(allowedIps) ? 'Allow' : 'Deny'
      virtualNetworkRules: []
      ipRules: [for ip in allowedIps: {
        value: ip
      }]
    }
  }
}

@batchSize(1)
resource modelDeployments 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = [for d in deployments: {
  parent: account
  name: d.name
  sku: {
    name: d.sku
    capacity: d.capacity
  }
  properties: {
    model: {
      format: 'OpenAI'
      name: d.model
      version: d.version
    }
  }
}]

resource roles 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for r in roleAssignments: {
  scope: account
  name: guid(account.id, r.principalId, r.roleId)
  properties: {
    principalId: r.principalId
    principalType: r.principalType
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', r.roleId)
  }
}]

output id string = account.id
output name string = account.name
output endpoint string = 'https://${name}.services.ai.azure.com/'
output openAiEndpoint string = 'https://${name}.openai.azure.com/'
