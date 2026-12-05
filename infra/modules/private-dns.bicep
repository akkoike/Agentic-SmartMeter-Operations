// Private DNS zones for private endpoints, linked to the receiving-side virtual network.

@description('Tags applied to every resource.')
param tags object

@description('Private DNS zone names.')
param zoneNames array

@description('Resource ID of the virtual network to link.')
param vnetId string

resource zones 'Microsoft.Network/privateDnsZones@2024-06-01' = [for z in zoneNames: {
  name: z
  location: 'global'
  tags: tags
}]

resource links 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = [for (z, i) in zoneNames: {
  parent: zones[i]
  name: 'link-${last(split(vnetId, '/'))}'
  location: 'global'
  tags: tags
  properties: {
    registrationEnabled: false
    virtualNetwork: {
      id: vnetId
    }
  }
}]

output zoneIds object = toObject(zoneNames, z => z, z => resourceId('Microsoft.Network/privateDnsZones', z))
