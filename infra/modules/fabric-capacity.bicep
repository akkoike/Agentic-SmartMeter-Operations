// Microsoft Fabric capacity. Workspaces and items are not Azure resources and are created in stage 3e.
// The capacity is paused outside the demo hours by infra/scripts (design 11.3).

@description('Region of the capacity.')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Capacity name (lowercase letters and digits).')
param name string

@description('SKU (design: F8).')
param skuName string = 'F8'

@description('Capacity administrators (UPNs). Passed at deploy time; not stored in the repository.')
param adminMembers array

resource capacity 'Microsoft.Fabric/capacities@2023-11-01' = {
  name: name
  location: location
  tags: tags
  sku: {
    name: skuName
    tier: 'Fabric'
  }
  properties: {
    administration: {
      members: adminMembers
    }
  }
}

output id string = capacity.id
output name string = capacity.name
