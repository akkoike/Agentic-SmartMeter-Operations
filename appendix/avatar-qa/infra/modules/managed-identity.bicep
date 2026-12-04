// User-assigned managed identity of the avatar app. It exists before the app, so its role assignments
// (image pull, Voice Live, AI Search) are in place when the first revision starts.

@description('Region of the resource.')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Identity name.')
param name string

resource identity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: name
  location: location
  tags: tags
}

output id string = identity.id
output principalId string = identity.properties.principalId
output clientId string = identity.properties.clientId
