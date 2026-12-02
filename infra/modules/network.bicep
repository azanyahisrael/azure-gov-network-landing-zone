// Hub-spoke. Hub: shared edge (VPN gateway, App Gateway). Spoke: workload (web VMs, private endpoints).
// Peering lives in peering.bicep because it must be updated after the VPN gateway exists.
import { allLogsTo } from '../shared.bicep'

param project string
param location string
param tags object
param workspaceId string

resource nsgWeb 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: 'nsg-${project}-web-${location}'
  location: location
  tags: tags
  properties: {
    // Standard LB keeps the client IP, so HTTP must be allowed from Internet, not from the LB.
    // SSH needs no rule: the default AllowVnetInBound covers the hub, peered VNets and P2S clients.
    securityRules: [
      {
        name: 'Allow-HTTP-Inbound'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'Internet'
          sourcePortRange: '*'
          destinationAddressPrefix: 'VirtualNetwork'
          destinationPortRange: '80'
        }
      }
    ]
  }
}

resource hub 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: 'vnet-${project}-hub-${location}'
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: ['10.10.0.0/16']
    }
    subnets: [
      {
        // Name is fixed by Azure; /27 is the minimum Microsoft recommends for VPN or ExpressRoute.
        name: 'GatewaySubnet'
        properties: {
          addressPrefix: '10.10.0.0/27'
        }
      }
      {
        // App Gateway v2 needs a dedicated subnet.
        name: 'snet-appgw'
        properties: {
          addressPrefix: '10.10.1.0/24'
        }
      }
    ]
  }
}

resource spoke 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: 'vnet-${project}-spoke-${location}'
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: ['10.20.0.0/16']
    }
    subnets: [
      {
        name: 'snet-web'
        properties: {
          addressPrefix: '10.20.1.0/24'
          networkSecurityGroup: {
            id: nsgWeb.id
          }
          // Service endpoint: traffic to Storage leaves with the subnet identity, so the storage
          // firewall can allow this subnet. The account still has a public IP.
          serviceEndpoints: [
            { service: 'Microsoft.Storage' }
          ]
          // Private subnet: outbound internet only through an explicit path (the LB outbound rule).
          defaultOutboundAccess: false
        }
      }
      {
        name: 'snet-pe'
        properties: {
          addressPrefix: '10.20.2.0/24'
        }
      }
    ]
  }
}

resource nsgDiag 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: nsgWeb
  name: 'diag-to-law'
  properties: allLogsTo(workspaceId)
}

output hubVnetName string = hub.name
output spokeVnetName string = spoke.name
output hubVnetId string = hub.id
output spokeVnetId string = spoke.id
output gatewaySubnetId string = '${hub.id}/subnets/GatewaySubnet'
output appGwSubnetId string = '${hub.id}/subnets/snet-appgw'
output webSubnetId string = '${spoke.id}/subnets/snet-web'
output peSubnetId string = '${spoke.id}/subnets/snet-pe'
