// API Management Standard v2 with outbound virtual network integration and a system-assigned identity.
// APIs, policies, products and certificates are added in later tasks (T-07, T-29).

@description('Region of the instance.')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Instance name.')
param name string

@description('Publisher e-mail (required by APIM). Use a non-personal address because the repository is public.')
param publisherEmail string

@description('Publisher name.')
param publisherName string

@description('Subnet ID for outbound integration (delegated to Microsoft.Web/serverFarms, with an NSG).')
param subnetId string

@description('Log Analytics workspace ID for diagnostics.')
param workspaceId string

@description('Event Hubs namespace (same resource group) the gateway sends ingested data to. Empty to skip.')
param eventHubsNamespaceName string = ''

@description('Event hub in the namespace. The send role is scoped to this hub only.')
param eventHubName string = ''

@description('Key Vault (same resource group) referenced by named values and certificates. Empty to skip.')
param keyVaultName string = ''

@description('Create the inbound API ama17-ingest (I-01 to I-04): XML schemas, API, operations, policies, product. Enable it only after infra/scripts/postdeploy/3c-mtls.ps1 has created the named value mock-hes-client-thumbprint that the API policy references (T-06, T-08).')
param deployIngestApi bool = false

@description('Outbound public IP of the mock side, the only source allowed by the inbound API (named value mock-nat-ip).')
param mockOutboundIp string = ''

@description('Base URL of the proposal API, e.g. https://<app>.azurewebsites.net/api (reached through the VNet; T-29).')
param proposalApiBaseUrl string = ''

@description('Key Vault secret URI (without version) of the proposal API function key for APIM. Empty: no proposal API.')
param proposalApiKeySecretUri string = ''

var roles = {
  eventHubsDataSender: '2b629674-e913-4c01-ae53-ef4638d8f975'
  keyVaultSecretsUser: '4633458b-17de-408a-b874-0445c86b69e6'
}

resource namespace 'Microsoft.EventHub/namespaces@2024-01-01' existing = if (!empty(eventHubsNamespaceName)) {
  name: empty(eventHubsNamespaceName) ? 'unused' : eventHubsNamespaceName
}

resource hub 'Microsoft.EventHub/namespaces/eventhubs@2024-01-01' existing = if (!empty(eventHubsNamespaceName)) {
  parent: namespace
  name: empty(eventHubName) ? 'unused' : eventHubName
}

resource vault 'Microsoft.KeyVault/vaults@2024-11-01' existing = if (!empty(keyVaultName)) {
  name: empty(keyVaultName) ? 'unused' : keyVaultName
}

resource apim 'Microsoft.ApiManagement/service@2024-05-01' = {
  name: name
  location: location
  tags: tags
  sku: {
    name: 'StandardV2'
    capacity: 1
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    publisherEmail: publisherEmail
    publisherName: publisherName
    // v2 tiers: request a client certificate in the TLS handshake (mutual TLS, F-301). v2 cannot trust a custom CA or
    // match the issuer, so policies pin the client certificate thumbprint (named value mock-hes-client-thumbprint, T-06).
    enableClientCertificate: true
    virtualNetworkType: 'External'
    virtualNetworkConfiguration: {
      subnetResourceId: subnetId
    }
  }
}

resource diagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: apim
  name: 'diag-${name}'
  properties: {
    workspaceId: workspaceId
    logAnalyticsDestinationType: 'Dedicated'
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

resource sendRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(eventHubsNamespaceName)) {
  scope: hub
  name: guid(hub.id, apim.id, roles.eventHubsDataSender)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.eventHubsDataSender)
    principalId: apim.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource vaultRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(keyVaultName)) {
  scope: vault
  name: guid(vault.id, apim.id, roles.keyVaultSecretsUser)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.keyVaultSecretsUser)
    principalId: apim.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// ---------- Inbound API ama17-ingest (I-01 to I-04; design doc 7.1) ----------
// Schemas reference each other as /schemas/<id>: the header and payload schemas are created before the envelopes.
var ingestBaseSchemas = {
  'cim-message-header': loadTextContent('../apim/schemas/cim-message-header.xsd')
  'cim-meterreadings-payload': loadTextContent('../apim/schemas/cim-meterreadings-payload.xsd')
  'cim-enddeviceevents-payload': loadTextContent('../apim/schemas/cim-enddeviceevents-payload.xsd')
  'ama17-customers-payload': loadTextContent('../apim/schemas/ama17-customers-payload.xsd')
}
var ingestEnvelopeSchemas = {
  'cim-meterreadings': loadTextContent('../apim/schemas/cim-meterreadings.xsd')
  'cim-enddeviceevents': loadTextContent('../apim/schemas/cim-enddeviceevents.xsd')
  'ama17-customers': loadTextContent('../apim/schemas/ama17-customers.xsd')
}
var ingestOperations = [
  { name: 'readings', displayName: 'I-01 Send meter readings', urlTemplate: '/readings', policy: loadTextContent('../apim/policies/i01-readings.xml') }
  { name: 'events', displayName: 'I-02 Send meter events', urlTemplate: '/events', policy: loadTextContent('../apim/policies/i02-events.xml') }
  { name: 'feeder-readings', displayName: 'I-03 Send transformer and feeder readings', urlTemplate: '/feeder-readings', policy: loadTextContent('../apim/policies/i03-feeder-readings.xml') }
  { name: 'customers', displayName: 'I-04 Send customer snapshot', urlTemplate: '/customers', policy: loadTextContent('../apim/policies/i04-customers.xml') }
]

resource mockNatIp 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = if (deployIngestApi) {
  parent: apim
  name: 'mock-nat-ip'
  properties: {
    displayName: 'mock-nat-ip'
    value: mockOutboundIp
    secret: false
  }
}

resource baseSchemas 'Microsoft.ApiManagement/service/schemas@2024-05-01' = [for s in items(ingestBaseSchemas): if (deployIngestApi) {
  parent: apim
  name: s.key
  properties: {
    schemaType: 'xml'
    value: s.value
  }
}]

resource envelopeSchemas 'Microsoft.ApiManagement/service/schemas@2024-05-01' = [for s in items(ingestEnvelopeSchemas): if (deployIngestApi) {
  parent: apim
  name: s.key
  properties: {
    schemaType: 'xml'
    value: s.value
  }
  dependsOn: [
    baseSchemas
  ]
}]

resource ingestApi 'Microsoft.ApiManagement/service/apis@2024-05-01' = if (deployIngestApi) {
  parent: apim
  name: 'ama17-ingest'
  properties: {
    displayName: 'AMA-17 ingest (I-01 to I-04)'
    path: 'v1'
    protocols: [
      'https'
    ]
    subscriptionRequired: true
    serviceUrl: 'https://${eventHubsNamespaceName}.servicebus.windows.net/${eventHubName}'
  }
}

resource ingestApiPolicy 'Microsoft.ApiManagement/service/apis/policies@2024-05-01' = if (deployIngestApi) {
  parent: ingestApi
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: loadTextContent('../apim/policies/ingest-api.xml')
  }
  dependsOn: [
    mockNatIp
  ]
}

resource ingestOps 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = [for op in ingestOperations: if (deployIngestApi) {
  parent: ingestApi
  name: op.name
  properties: {
    displayName: op.displayName
    method: 'POST'
    urlTemplate: op.urlTemplate
    // validate-content only accepts content types declared on the operation ("Unspecified content type" otherwise).
    request: {
      representations: [
        {
          contentType: 'application/xml'
        }
      ]
    }
  }
}]

resource ingestOpPolicies 'Microsoft.ApiManagement/service/apis/operations/policies@2024-05-01' = [for (op, i) in ingestOperations: if (deployIngestApi) {
  parent: ingestOps[i]
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: op.policy
  }
  dependsOn: [
    envelopeSchemas
    maxSizeFragment
  ]
}]

resource maxSizeFragment 'Microsoft.ApiManagement/service/policyFragments@2024-05-01' = if (deployIngestApi) {
  parent: apim
  name: 'ama17-max-size'
  properties: {
    description: 'Rejects request bodies over 1 MB with 413 (spec 7.1).'
    format: 'rawxml'
    value: loadTextContent('../apim/policies/fragment-max-size.xml')
  }
}

resource mockProduct 'Microsoft.ApiManagement/service/products@2024-05-01' = if (deployIngestApi) {
  parent: apim
  name: 'ama17-mock-hes'
  properties: {
    displayName: 'AMA-17 mock HES/MDMS'
    subscriptionRequired: true
    approvalRequired: true
    state: 'published'
  }
}

resource mockProductIngest 'Microsoft.ApiManagement/service/products/apis@2024-05-01' = if (deployIngestApi) {
  parent: mockProduct
  name: ingestApi.name
}

// Subscription of the mock HES/MDMS. Keys are generated by API Management and never output; tests and the mock side
// read them with listSecrets (T-08, T-29).
resource mockSubscription 'Microsoft.ApiManagement/service/subscriptions@2024-05-01' = if (deployIngestApi) {
  parent: apim
  name: 'ama17-mock-hes'
  properties: {
    displayName: 'AMA-17 mock HES/MDMS'
    scope: mockProduct.id
    state: 'active'
    allowTracing: false
  }
}

// ---------- Proposal API (I-05, I-06; T-29) ----------
var deployProposalApi = deployIngestApi && !empty(proposalApiBaseUrl) && !empty(proposalApiKeySecretUri)

resource proposalKey 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = if (deployProposalApi) {
  parent: apim
  name: 'propapi-apim-key'
  properties: {
    displayName: 'propapi-apim-key'
    secret: true
    keyVault: {
      secretIdentifier: proposalApiKeySecretUri
    }
  }
  dependsOn: [
    vaultRole
  ]
}

resource proposalApi 'Microsoft.ApiManagement/service/apis@2024-05-01' = if (deployProposalApi) {
  parent: apim
  name: 'ama17-proposals'
  properties: {
    displayName: 'AMA-17 proposals (I-05, I-06)'
    path: 'v1/proposals'
    protocols: [
      'https'
    ]
    subscriptionRequired: true
    serviceUrl: '${proposalApiBaseUrl}/proposals'
  }
}

resource proposalApiPolicy 'Microsoft.ApiManagement/service/apis/policies@2024-05-01' = if (deployProposalApi) {
  parent: proposalApi
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: loadTextContent('../apim/policies/proposals-api.xml')
  }
  dependsOn: [
    mockNatIp
    proposalKey
  ]
}

resource proposalList 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = if (deployProposalApi) {
  parent: proposalApi
  name: 'list-proposals'
  properties: {
    displayName: 'I-05 Get published proposals'
    method: 'GET'
    urlTemplate: '/'
    request: {
      queryParameters: [
        { name: 'status', type: 'string', required: false, values: [ 'published' ] }
        { name: 'limit', type: 'integer', required: false }
        { name: 'after', type: 'string', required: false }
      ]
    }
  }
}

resource proposalAck 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = if (deployProposalApi) {
  parent: proposalApi
  name: 'ack-proposal'
  properties: {
    displayName: 'I-06 Acknowledge a proposal (received, executed, failed)'
    method: 'POST'
    urlTemplate: '/{proposalId}/ack'
    templateParameters: [
      { name: 'proposalId', type: 'string', required: true }
    ]
  }
}

resource mockProductProposals 'Microsoft.ApiManagement/service/products/apis@2024-05-01' = if (deployProposalApi) {
  parent: mockProduct
  name: proposalApi.name
}

output id string = apim.id
output name string = apim.name
output principalId string = apim.identity.principalId
output gatewayUrl string = apim.properties.gatewayUrl
