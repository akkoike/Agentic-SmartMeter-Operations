// Container Apps environment (workload profiles, Consumption) integrated into the mock-side subnet, whose outbound
// traffic leaves through the NAT Gateway. The jobs and the screen app of the mock HES/MDMS (design doc 6.1, T-17) are
// deployed only when `image` is set (the image is built by infra/scripts/postdeploy/3b-mock-image.ps1 first).
// Scheduled jobs evaluate their cron expressions in UTC.

@description('Region of the environment.')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Environment name.')
param name string

@description('Subnet ID delegated to Microsoft.App/environments.')
param infrastructureSubnetId string

@description('Log Analytics workspace ID. Logs are sent through diagnostic settings (no shared key in the template).')
param workspaceId string

@description('Mock image (<registry>/ama17-mock:<tag>). Empty: no jobs or apps.')
param image string = ''

@description('Names of the jobs and the app: metersim, hespush, hespull, custpush, mockhes.')
param appNames object = {}

@description('User-assigned identity of the mock side (Key Vault, Table storage, AcrPull).')
param identityId string = ''

@description('Client ID of that identity (DefaultAzureCredential).')
param identityClientId string = ''

@description('Login server of the mock Container Registry.')
param registryLoginServer string = ''

@description('Environment variables shared by every container (no secrets).')
param settings object = {}

@description('IP ranges allowed to open the mock HES/MDMS screen. Empty denies everyone.')
param screenAllowedIps array = []

@description('Client ID of the app registration the screen signs users in with (infra/scripts/postdeploy/3c-mock-easyauth-app.ps1). Empty: no sign-in (infra/scripts/3a-deploy.ps1 refuses to deploy the screen so).')
param screenAuthClientId string = ''

@description('Object IDs of the users allowed to sign in to the screen.')
param screenAllowedPrincipalIds array = []

var deployApps = !empty(image)
var deployAuth = deployApps && !empty(screenAuthClientId)
var env = [for item in items(union(settings, { AZURE_CLIENT_ID: identityClientId })): {
  name: item.key
  value: item.value
}]
var registries = [
  {
    server: registryLoginServer
    identity: identityId
  }
]
// Every minute: the jobs compute the elapsed data intervals themselves, so the same schedule serves the normal and the
// accelerated mode (design doc 6.1 switches the cron instead). custpush runs at 00:00 IST (18:30 UTC).
var jobs = [
  {
    key: 'metersim'
    cron: '* * * * *'
    args: [ 'simulate' ]
    cpu: '1.0'
    memory: '2Gi'
    timeout: 900
  }
  {
    key: 'hespush'
    cron: '* * * * *'
    args: [ 'hespush' ]
    cpu: '0.5'
    memory: '1Gi'
    timeout: 600
  }
  {
    key: 'hespull'
    cron: '*/5 * * * *'
    args: [ 'hespull' ]
    cpu: '0.5'
    memory: '1Gi'
    timeout: 300
  }
  {
    key: 'custpush'
    cron: '30 18 * * *'
    args: [ 'custpush' ]
    cpu: '0.5'
    memory: '1Gi'
    timeout: 600
  }
]
// Container Apps allows everything when there is no rule; an unroutable documentation address keeps it closed.
var screenRules = empty(screenAllowedIps) ? [ '192.0.2.1/32' ] : screenAllowedIps

resource environment 'Microsoft.App/managedEnvironments@2024-03-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    workloadProfiles: [
      {
        name: 'Consumption'
        workloadProfileType: 'Consumption'
      }
    ]
    vnetConfiguration: {
      infrastructureSubnetId: infrastructureSubnetId
      internal: false
    }
    appLogsConfiguration: {
      destination: 'azure-monitor'
    }
    zoneRedundant: false
  }
}

resource diagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: environment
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

output id string = environment.id
output name string = environment.name

resource job 'Microsoft.App/jobs@2024-03-01' = [for j in jobs: if (deployApps) {
  name: appNames[j.key]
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
      triggerType: 'Schedule'
      replicaTimeout: j.timeout
      replicaRetryLimit: 0
      scheduleTriggerConfig: {
        cronExpression: j.cron
        parallelism: 1
        replicaCompletionCount: 1
      }
      registries: registries
    }
    template: {
      containers: [
        {
          name: j.key
          image: image
          args: j.args
          env: env
          resources: {
            cpu: json(j.cpu)
            memory: j.memory
          }
        }
      ]
    }
  }
}]

resource screen 'Microsoft.App/containerApps@2024-03-01' = if (deployApps) {
  name: deployApps ? appNames.mockhes : 'unused'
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
      ingress: {
        external: true
        targetPort: 8000
        transport: 'auto'
        allowInsecure: false
        ipSecurityRestrictions: [for (ip, i) in screenRules: {
          name: 'allow-${i}'
          ipAddressRange: ip
          action: 'Allow'
        }]
      }
      registries: registries
    }
    template: {
      containers: [
        {
          name: 'mockhes'
          image: image
          args: [ 'serve', '--port', '8000' ]
          env: env
          resources: {
            cpu: json('0.5')
            memory: '1Gi'
          }
        }
      ]
      scale: {
        minReplicas: 0
        maxReplicas: 1
      }
    }
  }
}

// Built-in authentication (Microsoft Entra ID, this tenant) on top of the IP allow list. No client secret: without one,
// Container Apps signs users in with the ID-token flow. Unauthenticated requests are redirected to the sign-in page, and
// only the listed users pass. Scripts cannot call the screen (tests/integration/e2e/Invoke-E2E.ps1 stops on sign-in).
resource screenAuth 'Microsoft.App/containerApps/authConfigs@2024-03-01' = if (deployAuth) {
  parent: screen
  name: 'current'
  properties: {
    platform: {
      enabled: true
    }
    globalValidation: {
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
          clientId: screenAuthClientId
          openIdIssuer: '${az.environment().authentication.loginEndpoint}${tenant().tenantId}/v2.0'
        }
        validation: {
          allowedAudiences: [
            screenAuthClientId
          ]
          defaultAuthorizationPolicy: {
            allowedPrincipals: {
              identities: screenAllowedPrincipalIds
            }
          }
        }
      }
    }
  }
}

output screenFqdn string = deployApps ? screen!.properties.configuration.ingress.fqdn : ''
output screenName string = deployApps ? appNames.mockhes : ''
