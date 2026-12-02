<#
.SYNOPSIS
    Starts or stops every VM in a resource group. Runs in Azure Automation as the account's managed identity.
#>
param(
    [Parameter(Mandatory)][string]$ResourceGroupName,
    [Parameter(Mandatory)][ValidateSet('Start', 'Stop')][string]$Action
)

$ErrorActionPreference = 'Stop'

# No stored credentials: the token comes from the Automation account's system-assigned identity.
Connect-AzAccount -Identity | Out-Null

$vms = Get-AzVM -ResourceGroupName $ResourceGroupName
if (-not $vms) { throw "No VMs found in $ResourceGroupName (or the identity lacks access)." }

foreach ($vm in $vms) {
    Write-Output "$Action $($vm.Name)"
    if ($Action -eq 'Start') {
        Start-AzVM -ResourceGroupName $ResourceGroupName -Name $vm.Name -NoWait | Out-Null
    }
    else {
        # Stop-AzVM deallocates by default, which is what stops compute billing.
        Stop-AzVM -ResourceGroupName $ResourceGroupName -Name $vm.Name -Force -NoWait | Out-Null
    }
}
