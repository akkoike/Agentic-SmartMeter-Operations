// App Service (Linux, B1, Python) for the review screen. Outbound through VNet integration.
// Inbound: a private endpoint, plus public access limited to allow-listed IPs and, once an app registration client ID
// is given, App Service authentication (Easy Auth, Microsoft Entra, single tenant; 04 D-46). With an empty allow-list,
// all public access is denied. Easy Auth uses no client secret: a user-assigned managed identity is trusted by the app
// registration through a federated identity credential (Learn "Use a managed identity instead of a secret"; T-49).

@description('Region of the app.')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Web app name.')
param name string

@description('App Service plan name.')
param planName string

@description('Python version.')
param pythonVersion string = '3.13'

@description('Application Insights name (same resource group).')
param appInsightsName string

@description('Subnet ID for outbound VNet integration (delegated to Microsoft.Web/serverFarms).')
param integrationSubnetId string

@description('Subnet ID for the inbound private endpoint.')
param privateEndpointSubnetId string

@description('Private DNS zone ID for privatelink.azurewebsites.net.')
param privateDnsZoneId string

@description('Log Analytics workspace ID for diagnostics.')
param workspaceId string

@description('Public IP ranges (CIDR) allowed to reach the review screen. Empty denies all public access.')
param allowedIpRanges array = []

@description('Proposal store account (same resource group) the screen reads. Empty to skip.')
param dataStorageName string = ''

@description('Key Vault (same resource group) referenced from app settings. Empty to skip.')
param keyVaultName string = ''

@description('Extra app settings (name/value pairs, no secrets).')
param extraAppSettings array = []

@description('Startup command of the app (empty: the platform default).')
param appCommandLine string = ''

@description('Client ID of the Easy Auth app registration (infra/scripts/postdeploy/3c-easyauth-app.ps1). Empty: no Easy Auth.')
param authClientId string = ''

@description('Object IDs of the users allowed to sign in (allowedPrincipals; 04 D-46 (b)). Passed at deploy time, never committed.')
param authAllowedPrincipalIds array = []

@description('Name of the user-assigned managed identity used as the federated credential of the app registration.')
param authIdentityName string = ''

var easyAuth = !empty(authClientId) && !empty(authIdentityName)
var ficSetting = 'OVERRIDE_USE_MI_FIC_ASSERTION_CLIENTID'

var monitoringMetricsPublisher = '3913510d-42f4-4e42-8a64-420c390055eb'
var readerRoles = [
  '76199698-9eea-4c19-bc75-cec21354c6b6' // Storage Table Data Reader
  '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1' // Storage Blob Data Reader
]
var keyVaultSecretsUser = '4633458b-17de-408a-b874-0445c86b69e6'

resource appInsights 'Microsoft.Insights/components@2020-02-02' existing = {
  name: appInsightsName
}

resource dataStorage 'Microsoft.Storage/storageAccounts@2024-01-01' existing = if (!empty(dataStorageName)) {
  name: empty(dataStorageName) ? 'unused' : dataStorageName
}

resource vault 'Microsoft.KeyVault/vaults@2024-11-01' existing = if (!empty(keyVaultName)) {
  name: empty(keyVaultName) ? 'unused' : keyVaultName
}

resource authIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = if (!empty(authIdentityName)) {
  name: empty(authIdentityName) ? 'unused' : authIdentityName
  location: location
  tags: tags
}

resource plan 'Microsoft.Web/serverfarms@2024-04-01' = {
  name: planName
  location: location
  tags: tags
  kind: 'linux'
  sku: {
    name: 'B1'
    tier: 'Basic'
  }
  properties: {
    reserved: true
  }
}

resource app 'Microsoft.Web/sites@2024-04-01' = {
  name: name
  location: location
  tags: tags
  kind: 'app,linux'
  identity: empty(authIdentityName) ? { type: 'SystemAssigned' } : {
    type: 'SystemAssigned, UserAssigned'
    userAssignedIdentities: {
      '${authIdentity.id}': {}
    }
  }
  properties: {
    serverFarmId: plan.id
    httpsOnly: true
    publicNetworkAccess: 'Enabled'
    virtualNetworkSubnetId: integrationSubnetId
    siteConfig: {
      linuxFxVersion: 'PYTHON|${pythonVersion}'
      appCommandLine: appCommandLine
      minTlsVersion: '1.2'
      ftpsState: 'Disabled'
      vnetRouteAllEnabled: true
      ipSecurityRestrictionsDefaultAction: 'Deny'
      ipSecurityRestrictions: [for (cidr, i) in allowedIpRanges: {
        name: 'allow-${i}'
        ipAddress: cidr
        action: 'Allow'
        priority: 100 + i
      }]
      scmIpSecurityRestrictionsUseMain: true
      appSettings: concat([
        { name: 'APPLICATIONINSIGHTS_CONNECTION_STRING', value: appInsights.properties.ConnectionString }
        { name: 'APPLICATIONINSIGHTS_AUTHENTICATION_STRING', value: 'Authorization=AAD' }
        // Keep every span (FR-18, AC-05; the decision spans of the review screen): see function-app.bicep (T-39).
        { name: 'OTEL_TRACES_SAMPLER', value: 'microsoft.fixed_percentage' }
        { name: 'OTEL_TRACES_SAMPLER_ARG', value: '1.0' }
      ], extraAppSettings, easyAuth ? [
        // Not a secret: the client ID of the managed identity whose token replaces the client secret (04 D-46 (c)).
        { name: ficSetting, value: authIdentity!.properties.clientId }
      ] : [])
    }
  }
}

resource stickySettings 'Microsoft.Web/sites/config@2024-04-01' = if (easyAuth) {
  parent: app
  name: 'slotConfigNames'
  properties: {
    appSettingNames: [
      ficSetting
    ]
  }
}

resource auth 'Microsoft.Web/sites/config@2024-04-01' = if (easyAuth) {
  parent: app
  name: 'authsettingsV2'
  properties: {
    platform: {
      enabled: true
    }
    globalValidation: {
      requireAuthentication: true
      unauthenticatedClientAction: 'RedirectToLoginPage'
      redirectToProvider: 'azureactivedirectory'
    }
    httpSettings: {
      requireHttps: true
    }
    identityProviders: {
      azureActiveDirectory: {
        enabled: true
        registration: {
          clientId: authClientId
          clientSecretSettingName: ficSetting
          openIdIssuer: '${environment().authentication.loginEndpoint}${tenant().tenantId}/v2.0'
        }
        validation: {
          allowedAudiences: [
            'api://${authClientId}'
            authClientId
          ]
          defaultAuthorizationPolicy: {
            allowedPrincipals: {
              identities: authAllowedPrincipalIds
            }
          }
        }
      }
    }
    login: {
      tokenStore: {
        enabled: true
      }
    }
  }
}

resource telemetryRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: appInsights
  name: guid(appInsights.id, app.id, monitoringMetricsPublisher)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', monitoringMetricsPublisher)
    principalId: app.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource dataStorageRoles 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for r in (empty(dataStorageName) ? [] : readerRoles): {
  scope: dataStorage
  name: guid(dataStorage.id, app.id, r)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', r)
    principalId: app.identity.principalId
    principalType: 'ServicePrincipal'
  }
}]

resource vaultRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(keyVaultName)) {
  scope: vault
  name: guid(vault.id, app.id, keyVaultSecretsUser)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', keyVaultSecretsUser)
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
        category: 'AppServiceHTTPLogs'
        enabled: true
      }
      {
        category: 'AppServiceAppLogs'
        enabled: true
      }
      {
        // Access restriction decisions with the client IP: shows which address a browser actually arrives from (D-27).
        category: 'AppServiceIPSecAuditLogs'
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
output authIdentityPrincipalId string = empty(authIdentityName) ? '' : authIdentity!.properties.principalId
output authIdentityClientId string = empty(authIdentityName) ? '' : authIdentity!.properties.clientId
