// Azure AI Search for the avatar's grounding documents: hybrid (keyword + vector) search with the semantic ranker.
// Entra ID only (no API keys). The service's managed identity calls the embedding deployment at query time
// (index vectorizer), so it gets Cognitive Services OpenAI User on the embedding Foundry resource.

@description('Region of the service.')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Service name.')
param name string

@description('Pricing tier. basic is the smallest tier with the semantic ranker and managed identity.')
param skuName string = 'basic'

@description('Principal ID of the app identity (query only).')
param appPrincipalId string

@description('Object IDs of the operators who create the index and upload documents.')
param operatorObjectIds array

@description('Name of the embedding Foundry resource in this resource group.')
param embeddingAccountName string

var roleIds = {
  indexDataReader: '1407120a-92aa-4202-b7e9-c0e197c71c8f'
  indexDataContributor: '8ebe5a00-799e-43f5-93ac-243d3dce84a7'
  serviceContributor: '7ca78c08-252a-4471-8644-bb5ff32d4ba0'
  openAiUser: '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd'
}

var operatorRoles = flatten(map(operatorObjectIds, id => [
  { principalId: id, roleId: roleIds.indexDataContributor }
  { principalId: id, roleId: roleIds.serviceContributor }
]))

resource search 'Microsoft.Search/searchServices@2025-05-01' = {
  name: name
  location: location
  tags: tags
  sku: {
    name: skuName
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    replicaCount: 1
    partitionCount: 1
    hostingMode: 'Default'
    publicNetworkAccess: 'enabled'
    disableLocalAuth: true
    semanticSearch: 'free'
  }
}

resource appReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: search
  name: guid(search.id, appPrincipalId, roleIds.indexDataReader)
  properties: {
    principalId: appPrincipalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleIds.indexDataReader)
  }
}

resource operators 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for r in operatorRoles: {
  scope: search
  name: guid(search.id, r.principalId, r.roleId)
  properties: {
    principalId: r.principalId
    principalType: 'User'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', r.roleId)
  }
}]

resource embeddingAccount 'Microsoft.CognitiveServices/accounts@2025-06-01' existing = {
  name: embeddingAccountName
}

resource vectorizerRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: embeddingAccount
  name: guid(embeddingAccount.id, search.id, roleIds.openAiUser)
  properties: {
    principalId: search.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleIds.openAiUser)
  }
}

output name string = search.name
output endpoint string = 'https://${name}.search.windows.net'
