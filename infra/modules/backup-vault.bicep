// Azure Backup vault with a vaulted (off-site) backup of block blobs in one storage account: the proposal store's
// evidence and audit trail (T-82). Vault tier only: no operational backup, so Azure Backup adds no delete lock to the
// storage account. Azure Backup turns on object replication from the account to the vault; the account must keep
// versioning and the change feed (modules/storage.bicep enableChangeFeed). Restores go to another storage account.

@description('Region of the vault (the same as the storage account).')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Backup vault name.')
param name string

@description('Name of the storage account to protect (same resource group).')
param storageAccountName string

@description('Blob containers to protect (at least one; they must exist).')
param containers array

@description('Days to keep each daily recovery point in the vault.')
@minValue(7)
param retentionDays int = 30

@description('Daily backup time (UTC, HH:mm).')
param backupTimeUtc string = '20:00'

@description('Redundancy of the vault storage. South India has no availability zones; GeoRedundant copies to the paired region (Central India).')
@allowed([
  'LocallyRedundant'
  'GeoRedundant'
])
param redundancy string = 'LocallyRedundant'

@description('Log Analytics workspace ID for diagnostics.')
param workspaceId string

var datasourceType = 'Microsoft.Storage/storageAccounts/blobServices'
var vaultStore = {
  dataStoreType: 'VaultStore'
  objectType: 'DataStoreInfoBase'
}

resource account 'Microsoft.Storage/storageAccounts@2024-01-01' existing = {
  name: storageAccountName
}

resource vault 'Microsoft.DataProtection/backupVaults@2024-04-01' = {
  name: name
  location: location
  tags: tags
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    storageSettings: [
      {
        datastoreType: 'VaultStore'
        type: redundancy
      }
    ]
    securitySettings: {
      softDeleteSettings: {
        state: 'On'
        retentionDurationInDays: 14
      }
    }
  }
}

resource policy 'Microsoft.DataProtection/backupVaults/backupPolicies@2024-04-01' = {
  parent: vault
  name: 'bkpol-blob-daily-${retentionDays}d'
  properties: {
    objectType: 'BackupPolicy'
    datasourceTypes: [
      datasourceType
    ]
    policyRules: [
      {
        name: 'Default'
        objectType: 'AzureRetentionRule'
        isDefault: true
        lifecycles: [
          {
            deleteAfter: {
              objectType: 'AbsoluteDeleteOption'
              duration: 'P${retentionDays}D'
            }
            sourceDataStore: vaultStore
            targetDataStoreCopySettings: []
          }
        ]
      }
      {
        name: 'BackupDaily'
        objectType: 'AzureBackupRule'
        backupParameters: {
          objectType: 'AzureBackupParams'
          backupType: 'Discrete'
        }
        dataStore: vaultStore
        trigger: {
          objectType: 'ScheduleBasedTriggerContext'
          schedule: {
            timeZone: 'UTC'
            repeatingTimeIntervals: [
              'R/2026-11-26T${backupTimeUtc}:00+00:00/P1D'
            ]
          }
          taggingCriteria: [
            {
              isDefault: true
              taggingPriority: 99
              tagInfo: {
                tagName: 'Default'
              }
            }
          ]
        }
      }
    ]
  }
}

// Storage Account Backup Contributor for the vault identity on the protected account only.
resource backupRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: account
  name: guid(vault.id, account.id, 'Storage Account Backup Contributor')
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'e5e2a7ff-d759-4cd2-bb51-3152d37e2eb1')
    principalId: vault.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource instance 'Microsoft.DataProtection/backupVaults/backupInstances@2024-04-01' = {
  parent: vault
  name: storageAccountName
  properties: {
    objectType: 'BackupInstance'
    friendlyName: storageAccountName
    dataSourceInfo: {
      objectType: 'Datasource'
      resourceID: account.id
      resourceName: storageAccountName
      resourceType: 'Microsoft.Storage/storageAccounts'
      resourceUri: account.id
      resourceLocation: location
      datasourceType: datasourceType
    }
    dataSourceSetInfo: {
      objectType: 'DatasourceSet'
      resourceID: account.id
      resourceName: storageAccountName
      resourceType: 'Microsoft.Storage/storageAccounts'
      resourceUri: account.id
      resourceLocation: location
      datasourceType: datasourceType
    }
    policyInfo: {
      policyId: policy.id
      policyParameters: {
        backupDatasourceParametersList: [
          {
            objectType: 'BlobBackupDatasourceParameters'
            containersList: containers
          }
        ]
      }
    }
  }
  dependsOn: [
    backupRole
  ]
}

resource diagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: vault
  name: 'diag-${name}'
  properties: {
    workspaceId: workspaceId
    logs: [
      {
        categoryGroup: 'allLogs'
        enabled: true
      }
    ]
  }
}

output id string = vault.id
output name string = vault.name
output principalId string = vault.identity.principalId
output backupInstanceName string = instance.name
