// Event Hubs namespace (Standard) with the ingest hub and consumer groups. Public access disabled, private endpoint
// and diagnostics. Local (SAS) auth is enabled only for the Listen-only hub rule used by the Fabric Eventstream
// connection (D-55: managed private endpoints require feature level Basic, which supports shared access keys only).

@description('Region of the namespace.')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Namespace name.')
param name string

@description('Event hub name.')
param hubName string = 'evh-ingest'

@description('Consumer groups on the hub.')
param consumerGroups array = [
  'evhcg-eventstream'
  'evhcg-debug'
]

@description('Listen-only authorization rule on the hub for the Fabric Eventstream connection (D-55).')
param eventstreamListenRuleName string = 'sas-fabric-listen'

@description('Log Analytics workspace ID for diagnostics.')
param workspaceId string

@description('Subnet ID for the private endpoint.')
param privateEndpointSubnetId string

@description('Private DNS zone ID for privatelink.servicebus.windows.net.')
param privateDnsZoneId string

resource namespace 'Microsoft.EventHub/namespaces@2024-01-01' = {
  name: name
  location: location
  tags: tags
  sku: {
    name: 'Standard'
    tier: 'Standard'
    capacity: 1
  }
  properties: {
    minimumTlsVersion: '1.2'
    publicNetworkAccess: 'Disabled'
    disableLocalAuth: false
    isAutoInflateEnabled: false
  }
}

resource hub 'Microsoft.EventHub/namespaces/eventhubs@2024-01-01' = {
  parent: namespace
  name: hubName
  properties: {
    partitionCount: 2
    messageRetentionInDays: 1
  }
}

resource groups 'Microsoft.EventHub/namespaces/eventhubs/consumergroups@2024-01-01' = [for g in consumerGroups: {
  parent: hub
  name: g
}]

// Keys stay in Azure and in the Fabric connection only; never output listKeys() (D-55 (a)).
resource eventstreamListenRule 'Microsoft.EventHub/namespaces/eventhubs/authorizationRules@2024-01-01' = {
  parent: hub
  name: eventstreamListenRuleName
  properties: {
    rights: [
      'Listen'
    ]
  }
}

resource diagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: namespace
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
    targetId: namespace.id
    groupId: 'namespace'
    privateDnsZoneIds: [
      privateDnsZoneId
    ]
  }
}

output id string = namespace.id
output name string = namespace.name
output hubName string = hub.name
output eventstreamListenRuleName string = eventstreamListenRule.name
