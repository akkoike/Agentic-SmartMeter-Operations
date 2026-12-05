// Function app on the Flex Consumption plan (Python), without code. Host storage and Application Insights use
// managed identity (no keys). Outbound through VNet integration; inbound only through a private endpoint.

@description('Region of the app.')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Function app name.')
param name string

@description('Flex Consumption plan name.')
param planName string

@description('Python version.')
param pythonVersion string = '3.13'

@description('Host storage account name (same resource group).')
param hostStorageName string

@description('Blob container in the host storage for deployment packages.')
param deploymentContainerName string

@description('Application Insights name (same resource group).')
param appInsightsName string

@description('Subnet ID for outbound VNet integration (delegated to Microsoft.App/environments).')
param integrationSubnetId string

@description('Subnet ID for the inbound private endpoint.')
param privateEndpointSubnetId string

@description('Private DNS zone ID for privatelink.azurewebsites.net.')
param privateDnsZoneId string

@description('Log Analytics workspace ID for diagnostics.')
param workspaceId string

@description('Extra app settings (name/value pairs).')
param extraAppSettings array = []

@description('Proposal store account (same resource group) the app reads and writes. Empty to skip.')
param dataStorageName string = ''

@description('Content Safety account (same resource group) the app calls with its identity. Empty to skip.')
param contentSafetyName string = ''

var roles = {
  storageBlobDataOwner: 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b'
  storageBlobDataContributor: 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
  storageQueueDataContributor: '974c5e8b-45b9-4653-ba55-5f855dd0fb88'
  storageTableDataContributor: '0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3'
  monitoringMetricsPublisher: '3913510d-42f4-4e42-8a64-420c390055eb'
  cognitiveServicesUser: 'a97b65f3-24c7-4388-baec-2e87135dc908'
}

resource hostStorage 'Microsoft.Storage/storageAccounts@2024-01-01' existing = {
  name: hostStorageName
}

resource dataStorage 'Microsoft.Storage/storageAccounts@2024-01-01' existing = if (!empty(dataStorageName)) {
  name: empty(dataStorageName) ? 'unused' : dataStorageName
}

resource contentSafety 'Microsoft.CognitiveServices/accounts@2025-06-01' existing = if (!empty(contentSafetyName)) {
  name: empty(contentSafetyName) ? 'unused' : contentSafetyName
}

resource appInsights 'Microsoft.Insights/components@2020-02-02' existing = {
  name: appInsightsName
}

resource plan 'Microsoft.Web/serverfarms@2024-04-01' = {
  name: planName
  location: location
  tags: tags
  kind: 'functionapp'
  sku: {
    name: 'FC1'
    tier: 'FlexConsumption'
  }
  properties: {
    reserved: true
  }
}

resource app 'Microsoft.Web/sites@2024-04-01' = {
  name: name
  location: location
  tags: tags
  kind: 'functionapp,linux'
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    serverFarmId: plan.id
    httpsOnly: true
    publicNetworkAccess: 'Disabled'
    virtualNetworkSubnetId: integrationSubnetId
    functionAppConfig: {
      deployment: {
        storage: {
          type: 'blobContainer'
          value: '${hostStorage.properties.primaryEndpoints.blob}${deploymentContainerName}'
          authentication: {
            type: 'SystemAssignedIdentity'
          }
        }
      }
      scaleAndConcurrency: {
        maximumInstanceCount: 40
        instanceMemoryMB: 2048
      }
      runtime: {
        name: 'python'
        version: pythonVersion
      }
    }
    siteConfig: {
      minTlsVersion: '1.2'
      ftpsState: 'Disabled'
      appSettings: concat([
        { name: 'AzureWebJobsStorage__credential', value: 'managedidentity' }
        { name: 'AzureWebJobsStorage__blobServiceUri', value: hostStorage.properties.primaryEndpoints.blob }
        { name: 'AzureWebJobsStorage__queueServiceUri', value: hostStorage.properties.primaryEndpoints.queue }
        { name: 'AzureWebJobsStorage__tableServiceUri', value: hostStorage.properties.primaryEndpoints.table }
        { name: 'APPLICATIONINSIGHTS_CONNECTION_STRING', value: appInsights.properties.ConnectionString }
        { name: 'APPLICATIONINSIGHTS_AUTHENTICATION_STRING', value: 'Authorization=AAD' }
        // Keep every span (FR-18, AC-05): the distro's default rate-limited sampler (5 traces per second) set a low
        // sampling percentage on spans started after bursts of SDK calls and dropped run, invoke and ack spans (T-39).
        { name: 'OTEL_TRACES_SAMPLER', value: 'microsoft.fixed_percentage' }
        { name: 'OTEL_TRACES_SAMPLER_ARG', value: '1.0' }
      ], extraAppSettings)
    }
  }
}

resource storageRoles 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for r in [
  roles.storageBlobDataOwner
  roles.storageQueueDataContributor
  roles.storageTableDataContributor
]: {
  scope: hostStorage
  name: guid(hostStorage.id, app.id, r)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', r)
    principalId: app.identity.principalId
    principalType: 'ServicePrincipal'
  }
}]

resource telemetryRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: appInsights
  name: guid(appInsights.id, app.id, roles.monitoringMetricsPublisher)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.monitoringMetricsPublisher)
    principalId: app.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource dataStorageRoles 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for r in (empty(dataStorageName) ? [] : [
  roles.storageQueueDataContributor
  roles.storageTableDataContributor
  roles.storageBlobDataContributor
]): {
  scope: dataStorage
  name: guid(dataStorage.id, app.id, r)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', r)
    principalId: app.identity.principalId
    principalType: 'ServicePrincipal'
  }
}]

resource contentSafetyRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(contentSafetyName)) {
  scope: contentSafety
  name: guid(contentSafety.id, app.id, roles.cognitiveServicesUser)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.cognitiveServicesUser)
    principalId: app.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource diagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: app
  name: 'diag-${name}'
  properties: {
    workspaceId: workspaceId
    logs: [
      {
        category: 'FunctionAppLogs'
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
    targetId: app.id
    groupId: 'sites'
    privateDnsZoneIds: [
      privateDnsZoneId
    ]
  }
}

output id string = app.id
output name string = app.name
output principalId string = app.identity.principalId
output defaultHostName string = app.properties.defaultHostName
