// Container Apps environment and the avatar app with built-in authentication (Easy Auth, Microsoft Entra ID).
// The app registration has no client secret: Easy Auth uses the ID-token flow, which is enough for sign-in.
// Only the listed users may sign in (allowedPrincipals). The health probe path is the only anonymous path.

@description('Region of the resources.')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Environment name.')
param environmentName string

@description('Log Analytics workspace ID for the environment logs.')
param workspaceId string

@description('Deploy the app (needs an image and an app registration). False deploys the environment only.')
param deployApp bool

@description('App name.')
param appName string

@description('Image reference, e.g. <registry>.azurecr.io/avatar-qa:20261116-2100.')
param image string = ''

@description('Registry login server.')
param registryServer string

@description('Resource ID of the app user-assigned identity.')
param identityId string

@description('Client ID of the app user-assigned identity (DefaultAzureCredential).')
param identityClientId string

@description('Client ID of the Entra app registration for sign-in.')
param authClientId string = ''

@description('Object IDs of the users allowed to sign in.')
param allowedUserIds array

@description('Inbound CIDR ranges allowed to reach the app. Empty allows all (sign-in is still required).')
param allowedCidrs array = []

@description('Environment variables of the container (name, value). No secrets.')
param appSettings array

var port = 8000

resource environment 'Microsoft.App/managedEnvironments@2024-03-01' = {
  name: environmentName
  location: location
  tags: tags
  properties: {
    workloadProfiles: [
      {
        name: 'Consumption'
        workloadProfileType: 'Consumption'
      }
    ]
    appLogsConfiguration: {
      destination: 'azure-monitor'
    }
    zoneRedundant: false
  }
}

resource diagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: environment
  name: 'diag-${environmentName}'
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

resource app 'Microsoft.App/containerApps@2024-03-01' = if (deployApp) {
  name: appName
  location: location
  tags: tags
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${identityId}': {}
    }
  }
  properties: {
    environmentId: environment.id
    workloadProfileName: 'Consumption'
    configuration: {
      activeRevisionsMode: 'Single'
      ingress: {
        external: true
        targetPort: port
        transport: 'auto'
        allowInsecure: false
        ipSecurityRestrictions: [for (cidr, i) in allowedCidrs: {
          name: 'allow-${i}'
          action: 'Allow'
          ipAddressRange: cidr
        }]
      }
      registries: [
        {
          server: registryServer
          identity: identityId
        }
      ]
    }
    template: {
      containers: [
        {
          name: 'avatar-qa'
          image: image
          resources: {
            cpu: json('0.5')
            memory: '1Gi'
          }
          env: concat(appSettings, [
            { name: 'AZURE_CLIENT_ID', value: identityClientId }
            { name: 'AVATAR_QA_HOST', value: '0.0.0.0' }
            { name: 'AVATAR_QA_PORT', value: string(port) }
          ])
          probes: [
            {
              type: 'Readiness'
              httpGet: {
                path: '/health'
                port: port
              }
              periodSeconds: 10
            }
            {
              type: 'Liveness'
              httpGet: {
                path: '/health'
                port: port
              }
              periodSeconds: 30
            }
          ]
        }
      ]
      scale: {
        minReplicas: 0
        maxReplicas: 1
      }
    }
  }
}

resource auth 'Microsoft.App/containerApps/authConfigs@2024-03-01' = if (deployApp) {
  parent: app
  name: 'current'
  properties: {
    platform: {
      enabled: true
    }
    globalValidation: {
      unauthenticatedClientAction: 'RedirectToLoginPage'
      redirectToProvider: 'azureactivedirectory'
      excludedPaths: [
        '/health'
      ]
    }
    httpSettings: {
      requireHttps: true
    }
    identityProviders: {
      azureActiveDirectory: {
        enabled: true
        registration: {
          clientId: authClientId
          openIdIssuer: '${az.environment().authentication.loginEndpoint}${tenant().tenantId}/v2.0'
        }
        validation: {
          allowedAudiences: [
            authClientId
          ]
          defaultAuthorizationPolicy: {
            allowedPrincipals: {
              identities: allowedUserIds
            }
          }
        }
      }
    }
  }
}

output environmentName string = environment.name
output defaultDomain string = environment.properties.defaultDomain
output appFqdn string = '${appName}.${environment.properties.defaultDomain}'
