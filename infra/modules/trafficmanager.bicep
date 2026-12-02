// DNS-level global routing: answers with the endpoint to use, never sees the traffic itself.
import { allLogsTo } from '../shared.bicep'

param project string
param tags object
param lbPublicIpId string

@description('App Gateway DNS name. When set, it becomes the priority-2 failover endpoint.')
param appGwFqdn string = ''

param workspaceId string

var lbEndpoint = [
  {
    name: 'ep-lb'
    type: 'Microsoft.Network/trafficManagerProfiles/azureEndpoints'
    properties: {
      targetResourceId: lbPublicIpId
      endpointStatus: 'Enabled'
      priority: 1
    }
  }
]

// External, not Azure, endpoint: deleting the App Gateway then only degrades it, which is the failover demo.
var appGwEndpoint = empty(appGwFqdn) ? [] : [
  {
    name: 'ep-appgw'
    type: 'Microsoft.Network/trafficManagerProfiles/externalEndpoints'
    properties: {
      target: appGwFqdn
      endpointStatus: 'Enabled'
      priority: 2
    }
  }
]

resource tm 'Microsoft.Network/trafficmanagerprofiles@2022-04-01' = {
  name: 'tm-${project}-web'
  location: 'global'
  tags: tags
  properties: {
    profileStatus: 'Enabled'
    trafficRoutingMethod: 'Priority'
    // Low TTL so clients pick up a failover quickly.
    dnsConfig: {
      relativeName: 'tm-${project}-${uniqueString(resourceGroup().id)}'
      ttl: 30
    }
    monitorConfig: {
      protocol: 'HTTP'
      port: 80
      path: '/'
    }
    endpoints: concat(lbEndpoint, appGwEndpoint)
  }
}

resource tmDiag 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: tm
  name: 'diag-to-law'
  properties: allLogsTo(workspaceId)
}

output fqdn string = tm.properties.dnsConfig.fqdn
