// Interview lab: hub-spoke network, load balancing, private access, monitoring and automation.
// Core is cheap and always on. VPN, App Gateway and Front Door are opt-in (see README costs).
targetScope = 'subscription'

@description('Region for every regional resource.')
param location string = 'eastus'

@description('Short name used in every resource name and tag.')
param project string = 'azlab'

@description('SSH public key for the web VMs. deploy.ps1 generates one.')
param sshPublicKey string

@description('Base64 public data of the point-to-site root certificate. deploy.ps1 creates it with -Vpn.')
param vpnRootCertData string = ''

@description('VPN gateway VpnGw1AZ with point-to-site. About $0.19/hr, 30-45 min to create.')
param deployVpn bool = false

@description('Application Gateway WAF_v2. About $0.45/hr.')
param deployAppGateway bool = false

@description('Front Door Standard with a WAF policy. About $35/month, prorated.')
param deployFrontDoor bool = false

@description('Monthly budget in USD for the lab subscription.')
param monthlyBudget int = 20

@description('Budgets start on the first day of a month and the start date cannot move later, so it is fixed.')
param budgetStartDate string = '2026-12-01'

var tags = {
  project: project
  managed_by: 'bicep'
}

resource rgCore 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: 'rg-${project}-core-${location}'
  location: location
  tags: tags
}

// Costly parts get their own resource group so teardown is one `az group delete`.
resource rgAppGw 'Microsoft.Resources/resourceGroups@2024-03-01' = if (deployAppGateway) {
  name: 'rg-${project}-appgw-${location}'
  location: location
  tags: tags
}

resource rgFrontDoor 'Microsoft.Resources/resourceGroups@2024-03-01' = if (deployFrontDoor) {
  name: 'rg-${project}-frontdoor-${location}'
  location: location
  tags: tags
}

module monitoring 'modules/monitoring.bicep' = {
  scope: rgCore
  name: 'monitoring'
  params: {
    project: project
    location: location
    tags: tags
  }
}

module network 'modules/network.bicep' = {
  scope: rgCore
  name: 'network'
  params: {
    project: project
    location: location
    tags: tags
    workspaceId: monitoring.outputs.workspaceId
  }
}

module vpn 'modules/vpn.bicep' = if (deployVpn) {
  scope: rgCore
  name: 'vpn'
  params: {
    project: project
    location: location
    tags: tags
    gatewaySubnetId: network.outputs.gatewaySubnetId
    rootCertData: vpnRootCertData
    workspaceId: monitoring.outputs.workspaceId
  }
}

// After the gateway: the spoke can only use the hub gateway once it exists.
module peering 'modules/peering.bicep' = {
  scope: rgCore
  name: 'peering'
  params: {
    hubVnetName: network.outputs.hubVnetName
    spokeVnetName: network.outputs.spokeVnetName
    useHubGateway: deployVpn
  }
  dependsOn: [
    vpn
  ]
}

module compute 'modules/compute.bicep' = {
  scope: rgCore
  name: 'compute'
  params: {
    project: project
    location: location
    tags: tags
    subnetId: network.outputs.webSubnetId
    sshPublicKey: sshPublicKey
    workspaceId: monitoring.outputs.workspaceId
  }
}

module storage 'modules/storage.bicep' = {
  scope: rgCore
  name: 'storage'
  params: {
    project: project
    location: location
    tags: tags
    webSubnetId: network.outputs.webSubnetId
    peSubnetId: network.outputs.peSubnetId
    vnetIds: [
      network.outputs.hubVnetId
      network.outputs.spokeVnetId
    ]
  }
}

module appGateway 'modules/appgw.bicep' = if (deployAppGateway) {
  scope: rgAppGw
  name: 'appgw'
  params: {
    project: project
    location: location
    tags: tags
    subnetId: network.outputs.appGwSubnetId
    backendIps: compute.outputs.vmPrivateIps
    workspaceId: monitoring.outputs.workspaceId
  }
}

module frontDoor 'modules/frontdoor.bicep' = if (deployFrontDoor) {
  scope: rgFrontDoor
  name: 'frontdoor'
  params: {
    project: project
    tags: tags
    originHostName: compute.outputs.lbFqdn
    workspaceId: monitoring.outputs.workspaceId
  }
}

module trafficManager 'modules/trafficmanager.bicep' = {
  scope: rgCore
  name: 'trafficmanager'
  params: {
    project: project
    tags: tags
    lbPublicIpId: compute.outputs.lbPublicIpId
    appGwFqdn: deployAppGateway ? appGateway!.outputs.fqdn : ''
    workspaceId: monitoring.outputs.workspaceId
  }
}

// Activity log (who changed what in the subscription) into the same workspace.
resource activityLog 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'diag-activity-to-law'
  properties: {
    workspaceId: monitoring.outputs.workspaceId
    logs: [for category in ['Administrative', 'Security', 'Policy', 'Alert']: {
      category: category
      enabled: true
    }]
  }
}

// Same thresholds as the CloudCTRLS budgets. Owners are notified by role, so no email in code.
var budgetAlerts = [
  { name: 'actual50', threshold: 50, type: 'Actual' }
  { name: 'actual80', threshold: 80, type: 'Actual' }
  { name: 'forecast100', threshold: 100, type: 'Forecasted' }
]

resource budget 'Microsoft.Consumption/budgets@2023-05-01' = {
  name: 'budget-${project}'
  properties: {
    category: 'Cost'
    amount: monthlyBudget
    timeGrain: 'Monthly'
    timePeriod: {
      startDate: budgetStartDate
    }
    notifications: toObject(budgetAlerts, a => a.name, a => {
      enabled: true
      operator: 'GreaterThanOrEqualTo'
      threshold: a.threshold
      thresholdType: a.type
      contactRoles: ['Owner']
    })
  }
}

output coreResourceGroup string = rgCore.name
output runbookId string = monitoring.outputs.runbookId
output loadBalancerUrl string = 'http://${compute.outputs.lbFqdn}'
output trafficManagerUrl string = 'http://${trafficManager.outputs.fqdn}'
output appGatewayUrl string = deployAppGateway ? 'http://${appGateway!.outputs.fqdn}' : ''
output frontDoorUrl string = deployFrontDoor ? 'https://${frontDoor!.outputs.hostName}' : ''
output privateEndpointStorage string = storage.outputs.privateEndpointAccount
output serviceEndpointStorage string = storage.outputs.serviceEndpointAccount
