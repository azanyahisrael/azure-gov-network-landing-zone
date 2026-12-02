import { allLogsTo } from '../shared.bicep'

param project string
param location string
param tags object
param gatewaySubnetId string
param rootCertData string
param workspaceId string

resource pip 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: 'pip-${project}-vgw-${location}'
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  // AZ SKUs need a zone-redundant IP
  zones: ['1', '2', '3']
  properties: {
    publicIPAllocationMethod: 'Static'
  }
}

resource vgw 'Microsoft.Network/virtualNetworkGateways@2024-05-01' = {
  name: 'vgw-${project}-hub-${location}'
  location: location
  tags: tags
  properties: {
    gatewayType: 'Vpn'
    vpnType: 'RouteBased'
    vpnGatewayGeneration: 'Generation1'
    sku: {
      name: 'VpnGw1AZ'
      tier: 'VpnGw1AZ'
    }
    activeActive: false
    enableBgp: false
    ipConfigurations: [
      {
        name: 'default'
        properties: {
          privateIPAllocationMethod: 'Dynamic'
          publicIPAddress: {
            id: pip.id
          }
          subnet: {
            id: gatewaySubnetId
          }
        }
      }
    ]
    vpnClientConfiguration: {
      vpnClientAddressPool: {
        addressPrefixes: ['172.16.201.0/24']
      }
      vpnClientProtocols: ['OpenVPN', 'IkeV2']
      vpnAuthenticationTypes: ['Certificate']
      vpnClientRootCertificates: [
        {
          name: 'azlab-p2s-root'
          properties: {
            publicCertData: rootCertData
          }
        }
      ]
    }
  }
}

resource vgwDiag 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: vgw
  name: 'diag-to-law'
  properties: allLogsTo(workspaceId)
}
