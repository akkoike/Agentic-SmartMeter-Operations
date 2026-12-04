// Helper: private endpoint with a DNS zone group. Called from the service modules so that each service module
// still contains its own private endpoints (Bicep conventions).

@description('Region of the private endpoint (same as its virtual network).')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Private endpoint name (pep-<target name>[-<group>]).')
param name string

@description('Subnet ID for the private endpoint.')
param subnetId string

@description('Resource ID of the target service.')
param targetId string

@description('Target sub-resource (group ID), e.g. blob, namespace, account, searchService, Sql.')
param groupId string

@description('Private DNS zone IDs to register the endpoint in.')
param privateDnsZoneIds array

resource privateEndpoint 'Microsoft.Network/privateEndpoints@2024-05-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    subnet: {
      id: subnetId
    }
    privateLinkServiceConnections: [
      {
        name: name
        properties: {
          privateLinkServiceId: targetId
          groupIds: [
            groupId
          ]
        }
      }
    ]
  }
}

resource dnsGroup 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-05-01' = {
  parent: privateEndpoint
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [for (zoneId, i) in privateDnsZoneIds: {
      name: 'zone-${i}'
      properties: {
        privateDnsZoneId: zoneId
      }
    }]
  }
}

output id string = privateEndpoint.id
