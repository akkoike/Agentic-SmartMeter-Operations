// Storage account (StorageV2, LRS) with optional containers, queues, tables, a time-based immutability (WORM)
// container, blob and container soft delete, the change feed for Azure Backup, private endpoints and diagnostics.
// Shared keys are disabled; access is by Entra ID only.

@description('Region of the account.')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Storage account name (3-24 lowercase letters and digits).')
@maxLength(24)
param name string

@description('Log Analytics workspace ID for diagnostics.')
param workspaceId string

@description('Blob containers to create.')
param containers array = []

@description('Name of a container to protect with a time-based retention policy (WORM). Empty for none.')
param wormContainerName string = ''

@description('Retention days for the WORM container (demo: 7, unlocked).')
param wormRetentionDays int = 7

@description('Soft delete retention in days for blobs and containers. 0 leaves both off.')
param softDeleteDays int = 0

@description('Enable versioning and the change feed, which Azure Backup vaulted blob backup needs (object replication). Declared here so that a redeployment does not turn them off under the backup.')
param enableChangeFeed bool = false

@description('Queues to create.')
param queues array = []

@description('Tables to create.')
param tables array = []

@description('Subnet ID for private endpoints. Empty for none (public access stays enabled).')
param privateEndpointSubnetId string = ''

@description('Private DNS zone IDs keyed by sub-resource: blob, queue, table. Only the listed ones get an endpoint.')
param privateDnsZoneIds object = {}

var usePrivateEndpoint = !empty(privateEndpointSubnetId)
var softDelete = softDeleteDays > 0 ? {
  deleteRetentionPolicy: {
    enabled: true
    days: softDeleteDays
  }
  containerDeleteRetentionPolicy: {
    enabled: true
    days: softDeleteDays
  }
} : {}
var changeFeed = enableChangeFeed ? {
  changeFeed: {
    enabled: true
  }
} : {}

resource account 'Microsoft.Storage/storageAccounts@2024-01-01' = {
  name: name
  location: location
  tags: tags
  kind: 'StorageV2'
  sku: {
    name: 'Standard_LRS'
  }
  properties: {
    minimumTlsVersion: 'TLS1_2'
    allowBlobPublicAccess: false
    allowSharedKeyAccess: false
    supportsHttpsTrafficOnly: true
    publicNetworkAccess: usePrivateEndpoint ? 'Disabled' : 'Enabled'
    networkAcls: {
      bypass: 'AzureServices'
      defaultAction: usePrivateEndpoint ? 'Deny' : 'Allow'
    }
  }
}

resource blobService 'Microsoft.Storage/storageAccounts/blobServices@2024-01-01' = {
  parent: account
  name: 'default'
  properties: union({
    isVersioningEnabled: !empty(wormContainerName) || enableChangeFeed
  }, softDelete, changeFeed)
}

resource blobContainers 'Microsoft.Storage/storageAccounts/blobServices/containers@2024-01-01' = [for c in containers: {
  parent: blobService
  name: c
  properties: {
    publicAccess: 'None'
  }
}]

resource wormContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2024-01-01' = if (!empty(wormContainerName)) {
  parent: blobService
  name: empty(wormContainerName) ? 'unused' : wormContainerName
  properties: {
    publicAccess: 'None'
  }
}

resource wormPolicy 'Microsoft.Storage/storageAccounts/blobServices/containers/immutabilityPolicies@2024-01-01' = if (!empty(wormContainerName)) {
  parent: wormContainer
  name: 'default'
  properties: {
    immutabilityPeriodSinceCreationInDays: wormRetentionDays
    allowProtectedAppendWrites: true
  }
}

resource queueService 'Microsoft.Storage/storageAccounts/queueServices@2024-01-01' = if (!empty(queues)) {
  parent: account
  name: 'default'
}

resource queueItems 'Microsoft.Storage/storageAccounts/queueServices/queues@2024-01-01' = [for q in queues: {
  parent: queueService
  name: q
}]

resource tableService 'Microsoft.Storage/storageAccounts/tableServices@2024-01-01' = if (!empty(tables)) {
  parent: account
  name: 'default'
}

resource tableItems 'Microsoft.Storage/storageAccounts/tableServices/tables@2024-01-01' = [for t in tables: {
  parent: tableService
  name: t
}]

resource accountDiagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: account
  name: 'diag-${name}'
  properties: {
    workspaceId: workspaceId
    metrics: [
      {
        category: 'Transaction'
        enabled: true
      }
    ]
  }
}

resource blobDiagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: blobService
  name: 'diag-${name}-blob'
  properties: {
    workspaceId: workspaceId
    logs: [
      {
        category: 'StorageWrite'
        enabled: true
      }
      {
        category: 'StorageDelete'
        enabled: true
      }
    ]
  }
}

module privateEndpoints 'private-endpoint.bicep' = [for sub in items(privateDnsZoneIds): if (usePrivateEndpoint) {
  name: 'pep-${name}-${sub.key}'
  params: {
    location: location
    tags: tags
    name: 'pep-${name}-${sub.key}'
    subnetId: privateEndpointSubnetId
    targetId: account.id
    groupId: sub.key
    privateDnsZoneIds: [
      sub.value
    ]
  }
}]

output id string = account.id
output name string = account.name
