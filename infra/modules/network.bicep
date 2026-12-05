// Virtual network with subnets and an optional NSG per subnet. Used for both the receiving side and the mock side.

@description('Region of the virtual network.')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Virtual network name.')
param name string

@description('Address prefix of the virtual network.')
param addressPrefix string

@description('Subnets: name, prefix, optional delegation, optional nsgRules (array of security rules), optional natGatewayId.')
param subnets array

resource nsgs 'Microsoft.Network/networkSecurityGroups@2024-05-01' = [for s in subnets: if (contains(s, 'nsgRules')) {
  name: 'nsg-${name}-${s.name}'
  location: location
  tags: tags
  properties: {
    securityRules: s.?nsgRules ?? []
  }
}]

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: [
        addressPrefix
      ]
    }
    subnets: [for (s, i) in subnets: {
      name: s.name
      properties: union(
        {
          addressPrefix: s.prefix
          privateEndpointNetworkPolicies: 'Disabled'
          delegations: contains(s, 'delegation') ? [
            {
              name: 'delegation'
              properties: {
                serviceName: s.delegation
              }
            }
          ] : []
        },
        contains(s, 'nsgRules') ? { networkSecurityGroup: { id: nsgs[i].id } } : {},
        contains(s, 'natGatewayId') ? { natGateway: { id: s.natGatewayId } } : {}
      )
    }]
  }
}

output id string = vnet.id
output name string = vnet.name
output subnetIds object = toObject(subnets, s => s.name, s => resourceId('Microsoft.Network/virtualNetworks/subnets', name, s.name))
