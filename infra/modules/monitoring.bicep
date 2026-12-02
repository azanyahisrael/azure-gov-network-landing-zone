// Log Analytics (every diagnostic setting points here) and Automation (VM start/stop runbook).
import { allLogsTo } from '../shared.bicep'

param project string
param location string
param tags object

resource law 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'log-${project}-core-${location}'
  location: location
  tags: tags
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
    // Hard stop on ingestion so a noisy resource cannot run up the bill.
    workspaceCapping: {
      dailyQuotaGb: 1
    }
  }
}

resource automation 'Microsoft.Automation/automationAccounts@2023-11-01' = {
  name: 'aa-${project}-core-${location}'
  location: location
  tags: tags
  // Managed identity replaces the retired Run As account: no certificate to store or rotate.
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    sku: {
      name: 'Basic'
    }
    disableLocalAuth: true
  }
}

// Created empty; deploy.ps1 uploads runbooks/Set-LabVmPowerState.ps1 and publishes it.
resource runbook 'Microsoft.Automation/automationAccounts/runbooks@2023-11-01' = {
  parent: automation
  name: 'Set-LabVmPowerState'
  location: location
  tags: tags
  properties: {
    runbookType: 'PowerShell'
    description: 'Starts or stops every VM in a resource group.'
    logProgress: false
    logVerbose: false
  }
}

// Least privilege: start/stop VMs in this resource group only, not the subscription.
resource vmContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, automation.id, 'Virtual Machine Contributor')
  properties: {
    principalId: automation.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '9980e02c-c2be-4d73-94e8-173b1dc7cf3c')
  }
}

resource automationDiag 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: automation
  name: 'diag-to-law'
  properties: allLogsTo(law.id)
}

output workspaceId string = law.id
output runbookId string = runbook.id
