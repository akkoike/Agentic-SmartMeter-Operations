// Foundry resource (Cognitive Services, kind AIServices) with network injection for Agent Service (BYO VNet),
// model deployments, private endpoint and diagnostics. Based on the official sample
// microsoft-foundry/foundry-samples 15-private-network-standard-agent-setup (ai-account-identity.bicep).
// The project, connections and capability host are created in T-10, because capability settings must be in place
// before the project is created.

@description('Region of the resource (must be the same as the agent subnet).')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Resource name (also used as the custom subdomain).')
param name string

@description('Subnet ID delegated to Microsoft.App/environments for Agent Service.')
param agentSubnetId string

@description('Model deployments: name, model, version, sku, capacity (thousands of tokens per minute). Deployed one by one.')
param deployments array

@description('Log Analytics workspace ID for diagnostics.')
param workspaceId string

@description('Subnet ID for the private endpoint.')
param privateEndpointSubnetId string

@description('Private DNS zone IDs: cognitiveservices, openai, services.ai.')
param privateDnsZoneIds array

@description('Public IPs allowed to reach the account temporarily (operator tests, T-10). Empty keeps public access disabled.')
param testAllowedIps array = []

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
    allowProjectManagement: true
    customSubDomainName: name
    publicNetworkAccess: empty(testAllowedIps) ? 'Disabled' : 'Enabled'
    disableLocalAuth: true
    networkAcls: {
      defaultAction: 'Deny'
      virtualNetworkRules: []
      ipRules: [for ip in testAllowedIps: {
        value: ip
      }]
      bypass: 'AzureServices'
    }
    networkInjections: [
      {
        scenario: 'agent'
        subnetArmId: agentSubnetId
        useMicrosoftManagedNetwork: false
      }
    ]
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
  // Model deployments put the account into the Accepted state; creating the PE at the same time fails with
  // AccountProvisioningStateInvalid.
  dependsOn: [
    modelDeployments
  ]
  params: {
    location: location
    tags: tags
    name: 'pep-${name}'
    subnetId: privateEndpointSubnetId
    targetId: account.id
    groupId: 'account'
    privateDnsZoneIds: privateDnsZoneIds
  }
}

output id string = account.id
output name string = account.name
output endpoint string = account.properties.endpoint
output principalId string = account.identity.principalId
