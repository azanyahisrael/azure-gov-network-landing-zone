param project string
param location string
param tags object
param subnetId string
param sshPublicKey string
param workspaceId string
param adminUsername string = 'azureuser'

var vmCount = 2
var lbName = 'lbe-${project}-web-${location}'
var lbId = resourceId('Microsoft.Network/loadBalancers', lbName)

var cloudInit = '''
#cloud-config
package_update: true
packages:
  - nginx
runcmd:
  - echo "Served by $(hostname)" > /var/www/html/index.html
'''

resource pip 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: 'pip-${project}-lb-${location}'
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  zones: ['1', '2', '3']
  properties: {
    publicIPAllocationMethod: 'Static'
    dnsSettings: {
      domainNameLabel: '${project}-web-${uniqueString(resourceGroup().id)}'
    }
  }
}

resource lb 'Microsoft.Network/loadBalancers@2024-05-01' = {
  name: lbName
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  properties: {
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
    backendAddressPools: [
      { name: 'be-web' }
    ]
    probes: [
      {
        name: 'probe-http'
        properties: {
          protocol: 'Http'
          port: 80
          requestPath: '/'
          intervalInSeconds: 5
        }
      }
    ]
    loadBalancingRules: [
      {
        name: 'rule-http'
        properties: {
          frontendIPConfiguration: { id: '${lbId}/frontendIPConfigurations/fe-public' }
          backendAddressPool: { id: '${lbId}/backendAddressPools/be-web' }
          probe: { id: '${lbId}/probes/probe-http' }
          protocol: 'Tcp'
          frontendPort: 80
          backendPort: 80
          idleTimeoutInMinutes: 4
          disableOutboundSnat: true
        }
      }
    ]
    // no default outbound on the subnet, VMs need this for apt
    outboundRules: [
      {
        name: 'outbound-web'
        properties: {
          frontendIPConfigurations: [
            { id: '${lbId}/frontendIPConfigurations/fe-public' }
          ]
          backendAddressPool: { id: '${lbId}/backendAddressPools/be-web' }
          protocol: 'All'
        }
      }
    ]
  }
}

resource nic 'Microsoft.Network/networkInterfaces@2024-05-01' = [for i in range(1, vmCount): {
  name: 'nic-${project}-web${i}-${location}'
  location: location
  tags: tags
  properties: {
    ipConfigurations: [
      {
        name: 'ipconfig1'
        properties: {
          subnet: {
            id: subnetId
          }
          privateIPAllocationMethod: 'Dynamic'
          loadBalancerBackendAddressPools: [
            { id: lb.properties.backendAddressPools[0].id }
          ]
        }
      }
    ]
  }
}]

resource vm 'Microsoft.Compute/virtualMachines@2024-07-01' = [for i in range(1, vmCount): {
  name: 'vm-${project}-web${i}-${location}'
  location: location
  tags: tags
  properties: {
    hardwareProfile: {
      // B-series quota is 0 on new subs and increases get refused
      vmSize: 'Standard_D2als_v6'
    }
    osProfile: {
      computerName: 'web${i}'
      adminUsername: adminUsername
      // customData can't change after creation, so a CRLF checkout would break redeploys
      customData: base64(replace(cloudInit, '\r', ''))
      linuxConfiguration: {
        disablePasswordAuthentication: true
        ssh: {
          publicKeys: [
            {
              path: '/home/${adminUsername}/.ssh/authorized_keys'
              keyData: sshPublicKey
            }
          ]
        }
      }
    }
    storageProfile: {
      // v6 sizes are NVMe only
      diskControllerType: 'NVMe'
      imageReference: {
        publisher: 'Canonical'
        offer: 'ubuntu-24_04-lts'
        sku: 'server'
        version: 'latest'
      }
      osDisk: {
        createOption: 'FromImage'
        deleteOption: 'Delete'
        managedDisk: {
          storageAccountType: 'Standard_LRS'
        }
      }
    }
    networkProfile: {
      networkInterfaces: [
        {
          id: nic[i - 1].id
          properties: {
            deleteOption: 'Delete'
          }
        }
      ]
    }
    // needs the EncryptionAtHost feature registered (bootstrap.ps1)
    securityProfile: {
      encryptionAtHost: true
    }
    diagnosticsProfile: {
      bootDiagnostics: {
        enabled: true
      }
    }
  }
}]

resource shutdown 'Microsoft.DevTestLab/schedules@2018-09-15' = [for i in range(1, vmCount): {
  name: 'shutdown-computevm-vm-${project}-web${i}-${location}'
  location: location
  tags: tags
  properties: {
    status: 'Enabled'
    taskType: 'ComputeVmShutdownTask'
    dailyRecurrence: {
      time: '1900'
    }
    timeZoneId: 'Eastern Standard Time'
    notificationSettings: {
      status: 'Disabled'
    }
    targetResourceId: vm[i - 1].id
  }
}]

resource lbDiag 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: lb
  name: 'diag-to-law'
  properties: {
    workspaceId: workspaceId
    metrics: [
      { category: 'AllMetrics', enabled: true }
    ]
  }
}

output lbPublicIpId string = pip.id
output lbFqdn string = pip.properties.dnsSettings.fqdn
output vmPrivateIps array = [for i in range(0, vmCount): nic[i].properties.ipConfigurations[0].properties.privateIPAddress]
