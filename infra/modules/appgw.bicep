// Regional layer 7 load balancer with WAF, in front of the same two VMs the Standard LB uses.
import { allLogsTo } from '../shared.bicep'

param project string
param location string
param tags object
param subnetId string
param backendIps array
param workspaceId string

var name = 'agw-${project}-web-${location}'
var agwId = resourceId('Microsoft.Network/applicationGateways', name)

resource pip 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: 'pip-${project}-agw-${location}'
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  zones: ['1', '2', '3']
  properties: {
    publicIPAllocationMethod: 'Static'
    dnsSettings: {
      domainNameLabel: '${project}-agw-${uniqueString(resourceGroup().id)}'
    }
  }
}

resource waf 'Microsoft.Network/ApplicationGatewayWebApplicationFirewallPolicies@2024-05-01' = {
  name: 'waf-${project}-agw-${location}'
  location: location
  tags: tags
  properties: {
    // Prevention blocks; Detection only logs. Start in Detection in production to tune false positives.
    policySettings: {
      state: 'Enabled'
      mode: 'Prevention'
      requestBodyCheck: true
    }
    managedRules: {
      managedRuleSets: [
        {
          ruleSetType: 'Microsoft_DefaultRuleSet'
          ruleSetVersion: '2.1'
        }
      ]
    }
    // Custom rules run before managed rules. Test: curl -H "x-lab-block: 1" <url>  -> 403
    customRules: [
      {
        name: 'BlockLabTestHeader'
        priority: 10
        ruleType: 'MatchRule'
        action: 'Block'
        matchConditions: [
          {
            matchVariables: [
              {
                variableName: 'RequestHeaders'
                selector: 'x-lab-block'
              }
            ]
            operator: 'Equal'
            matchValues: ['1']
          }
        ]
      }
    ]
  }
}

resource agw 'Microsoft.Network/applicationGateways@2024-05-01' = {
  name: name
  location: location
  tags: tags
  zones: ['1', '2', '3']
  properties: {
    sku: {
      name: 'WAF_v2'
      tier: 'WAF_v2'
    }
    // Min 0 keeps only the fixed hourly charge when idle.
    autoscaleConfiguration: {
      minCapacity: 0
      maxCapacity: 2
    }
    firewallPolicy: {
      id: waf.id
    }
    gatewayIPConfigurations: [
      {
        name: 'gwip'
        properties: {
          subnet: {
            id: subnetId
          }
        }
      }
    ]
    frontendIPConfigurations: [
      {
        name: 'fe-public'
        properties: {
          publicIPAddress: {
            id: pip.id
          }
        }
      }
    ]
    frontendPorts: [
      {
        name: 'port-80'
        properties: {
          port: 80
        }
      }
    ]
    // VMs live in the spoke; App Gateway reaches them over the hub-spoke peering.
    backendAddressPools: [
      {
        name: 'be-web'
        properties: {
          backendAddresses: [for ip in backendIps: {
            ipAddress: ip
          }]
        }
      }
    ]
    backendHttpSettingsCollection: [
      {
        name: 'http-80'
        properties: {
          port: 80
          protocol: 'Http'
          cookieBasedAffinity: 'Disabled'
          requestTimeout: 20
        }
      }
    ]
    httpListeners: [
      {
        name: 'listener-80'
        properties: {
          frontendIPConfiguration: { id: '${agwId}/frontendIPConfigurations/fe-public' }
          frontendPort: { id: '${agwId}/frontendPorts/port-80' }
          protocol: 'Http'
        }
      }
    ]
    requestRoutingRules: [
      {
        name: 'rule-80'
        properties: {
          ruleType: 'Basic'
          priority: 100
          httpListener: { id: '${agwId}/httpListeners/listener-80' }
          backendAddressPool: { id: '${agwId}/backendAddressPools/be-web' }
          backendHttpSettings: { id: '${agwId}/backendHttpSettingsCollection/http-80' }
        }
      }
    ]
  }
}

resource agwDiag 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: agw
  name: 'diag-to-law'
  properties: allLogsTo(workspaceId)
}

output fqdn string = pip.properties.dnsSettings.fqdn
