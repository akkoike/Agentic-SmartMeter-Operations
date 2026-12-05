// Appendix: avatar Q&A agent. Deployed to AMA17_APPENDIX_RG (default AMA-17-Dev-appendix-rg; Central India; embeddings in South India).
// Separate from the main demo (infra/); shares only the naming rule and the required tags.
// Stages (see README): 1) base resources  2) image build  3) app registration  4) index  5) app (image + sign-in).

targetScope = 'resourceGroup'

@description('Region of the app, Voice Live and AI Search. Central India supports Voice Live, the real-time avatar and the semantic ranker.')
@allowed(['centralindia'])
param location string = 'centralindia'

@description('Region of the embedding model. Central India has none; South India keeps processing in India (Standard, regional).')
@allowed(['southindia'])
param embeddingLocation string = 'southindia'

@description('Environment label used in resource names.')
param env string = 'dev'

@description('Object IDs of the operators and users (Entra ID). They get data-plane roles and may sign in to the app. AMA17_AVATAR_USERS.')
param userObjectIds array

@description('Public IPs (plain addresses) allowed to reach the Voice Live endpoint. Empty allows all networks with Entra ID only.')
param allowedIps array = []

@description('App image (registry/repository:tag). Empty skips the app. AMA17_AVATAR_IMAGE.')
param appImage string = ''

@description('Client ID of the sign-in app registration. Empty skips the app. AMA17_AVATAR_AUTH_CLIENT_ID.')
param authClientId string = ''

@description('Inbound CIDR ranges allowed to reach the app. Empty allows all (sign-in is still required). AMA17_AVATAR_APP_CIDRS.')
param appAllowedCidrs array = []

// ---------- Tags (single definition; shared with the resource group script) ----------
var commonTags = loadJsonContent('tags.json')
var requiredTags = { SecurityControl: 'Ignore', CostControl: 'Ignore' }
var tags = union(commonTags, requiredTags)

// ---------- Names (CAF: <abbr>-<workload>[-<part>]-<env>-<region>-<seq>) ----------
var workload = 'ama17'
var region = 'inc' // Central India
var embRegion = 'ins' // South India
var names = {
  aif: 'aif-${workload}-avatar-${env}-${region}-001'
  aifEmb: 'aif-${workload}-avatar-emb-${env}-${embRegion}-001'
  srch: 'srch-${workload}-avatar-${env}-${region}-001'
  cr: 'cr${workload}avatar${env}${region}001'
  id: 'id-${workload}-avatar-${env}-${region}-001'
  log: 'log-${workload}-avatar-${env}-${region}-001'
  cae: 'cae-${workload}-avatar-${env}-${region}-001'
  ca: 'ca-${workload}-avatar-${env}-${region}-001'
}
var searchIndex = 'avatar-qa-docs'
var embeddingDeployment = 'text-embedding-3-large'
var deployApp = !empty(appImage) && !empty(authClientId)

var roleIds = {
  cognitiveServicesUser: 'a97b65f3-24c7-4388-baec-2e87135dc908'
  foundryUser: '53ca6127-db72-4b80-b1b0-d745d6d5456d'
  openAiUser: '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd'
}

module identity 'modules/managed-identity.bicep' = {
  name: 'managed-identity'
  params: {
    location: location
    tags: tags
    name: names.id
  }
}

module monitoring 'modules/monitoring.bicep' = {
  name: 'monitoring'
  params: {
    location: location
    tags: tags
    name: names.log
  }
}

module voice 'modules/ai-services.bicep' = {
  name: 'ai-services'
  params: {
    location: location
    tags: tags
    name: names.aif
    allowedIps: allowedIps
    roleAssignments: concat(
      flatten(map(userObjectIds, id => [
        { principalId: id, principalType: 'User', roleId: roleIds.cognitiveServicesUser }
        { principalId: id, principalType: 'User', roleId: roleIds.foundryUser }
      ])),
      [
        { principalId: identity.outputs.principalId, principalType: 'ServicePrincipal', roleId: roleIds.cognitiveServicesUser }
        { principalId: identity.outputs.principalId, principalType: 'ServicePrincipal', roleId: roleIds.foundryUser }
      ]
    )
  }
}

module embedding 'modules/ai-services.bicep' = {
  name: 'ai-services-embedding'
  params: {
    location: embeddingLocation
    tags: tags
    name: names.aifEmb
    deployments: [
      { name: embeddingDeployment, model: 'text-embedding-3-large', version: '1', sku: 'Standard', capacity: 120 }
    ]
    roleAssignments: map(userObjectIds, id => { principalId: id, principalType: 'User', roleId: roleIds.openAiUser })
  }
}

module search 'modules/ai-search.bicep' = {
  name: 'ai-search'
  params: {
    location: location
    tags: tags
    name: names.srch
    appPrincipalId: identity.outputs.principalId
    operatorObjectIds: userObjectIds
    embeddingAccountName: embedding.outputs.name
  }
}

module registry 'modules/container-registry.bicep' = {
  name: 'container-registry'
  params: {
    location: location
    tags: tags
    name: names.cr
    pullPrincipalId: identity.outputs.principalId
  }
}

module apps 'modules/container-apps.bicep' = {
  name: 'container-apps'
  params: {
    location: location
    tags: tags
    environmentName: names.cae
    workspaceId: monitoring.outputs.id
    deployApp: deployApp
    appName: names.ca
    image: appImage
    registryServer: registry.outputs.loginServer
    identityId: identity.outputs.id
    identityClientId: identity.outputs.clientId
    authClientId: authClientId
    allowedUserIds: userObjectIds
    allowedCidrs: appAllowedCidrs
    appSettings: [
      { name: 'AZURE_VOICELIVE_ENDPOINT', value: voice.outputs.endpoint }
      { name: 'AZURE_SEARCH_ENDPOINT', value: search.outputs.endpoint }
      { name: 'AZURE_SEARCH_INDEX', value: searchIndex }
    ]
  }
}

output foundryName string = voice.outputs.name
output foundryEndpoint string = voice.outputs.endpoint
output embeddingEndpoint string = embedding.outputs.openAiEndpoint
output embeddingDeployment string = embeddingDeployment
output searchEndpoint string = search.outputs.endpoint
output searchIndex string = searchIndex
output registryName string = registry.outputs.name
output registryServer string = registry.outputs.loginServer
output appName string = names.ca
output appFqdn string = apps.outputs.appFqdn
output appDeployed bool = deployApp
