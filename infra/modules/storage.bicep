param project string
param location string
param tags object
param webSubnetId string
param peSubnetId string
param vnetIds array

var baseProperties = {
  minimumTlsVersion: 'TLS1_2'
  supportsHttpsTrafficOnly: true
  allowBlobPublicAccess: false
  allowSharedKeyAccess: false
}

resource stPe 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: 'st${project}pe${uniqueString(resourceGroup().id)}'
  location: location
  tags: tags
  sku: {
    name: 'Standard_LRS'
  }
  kind: 'StorageV2'
  properties: union(baseProperties, {
    publicNetworkAccess: 'Disabled'
  })
}

resource stSe 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: 'st${project}se${uniqueString(resourceGroup().id)}'
  location: location
  tags: tags
  sku: {
    name: 'Standard_LRS'
  }
  kind: 'StorageV2'
  properties: union(baseProperties, {
    networkAcls: {
      defaultAction: 'Deny'
      bypass: 'None'
      virtualNetworkRules: [
        { id: webSubnetId, action: 'Allow' }
      ]
    }
  })
}

resource dnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: 'privatelink.blob.${environment().suffixes.storage}'
  location: 'global'
  tags: tags
}

resource dnsLinks 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = [for id in vnetIds: {
  parent: dnsZone
  name: 'link-${last(split(id, '/'))}'
  location: 'global'
  tags: tags
  properties: {
    virtualNetwork: {
      id: id
    }
    registrationEnabled: false
  }
}]

resource pe 'Microsoft.Network/privateEndpoints@2024-05-01' = {
  name: 'pe-${project}-blob-${location}'
  location: location
  tags: tags
  properties: {
    subnet: {
      id: peSubnetId
    }
    privateLinkServiceConnections: [
      {
        name: 'blob'
        properties: {
          privateLinkServiceId: stPe.id
          groupIds: ['blob']
        }
      }
    ]
  }
}

resource peDns 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-05-01' = {
  parent: pe
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      {
        name: 'blob'
        properties: {
          privateDnsZoneId: dnsZone.id
        }
      }
    ]
  }
}

output privateEndpointAccount string = stPe.name
output serviceEndpointAccount string = stSe.name
