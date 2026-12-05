// Log Analytics workspace for the Container Apps environment (console and system logs).

@description('Region of the resource.')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Workspace name.')
param name string

@description('Retention in days.')
param retentionInDays int = 30

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: retentionInDays
  }
}

output id string = workspace.id
output name string = workspace.name
