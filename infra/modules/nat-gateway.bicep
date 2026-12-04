// NAT Gateway with a static public IP. Fixes the outbound IP of the mock side so that APIM can allow-list it.

@description('Region of the NAT Gateway.')
param location string

@description('Tags applied to every resource.')
param tags object

@description('NAT Gateway name.')
param name string

@description('Public IP name.')
param publicIpName string

@description('Reference the public IP that already exists instead of deploying it again. On subscriptions governed by such a policy, a PUT of a public IP needs the Microsoft.Network/AllowBringYourOwnPublicIpAddress feature (2026-11-05); the IP is allow-listed in APIM and must not change anyway.')
param useExistingPublicIp bool = false

resource pip 'Microsoft.Network/publicIPAddresses@2024-05-01' = if (!useExistingPublicIp) {
  name: publicIpName
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIPAllocationMethod: 'Static'
    publicIPAddressVersion: 'IPv4'
  }
}

// Same IP either way. No dependsOn here: it has the same ID as `pip`, and ARM rejects a dependency on itself.
resource pipRef 'Microsoft.Network/publicIPAddresses@2024-05-01' existing = {
  name: publicIpName
}

resource natGateway 'Microsoft.Network/natGateways@2024-05-01' = {
  name: name
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  properties: {
    idleTimeoutInMinutes: 4
    publicIpAddresses: [
      {
        id: pipRef.id
      }
    ]
  }
  dependsOn: [
    pip
  ]
}

output id string = natGateway.id
output publicIp string = pipRef.properties.ipAddress
