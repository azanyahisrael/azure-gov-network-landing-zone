<#
.SYNOPSIS
    Creates mg-azlab and sub-azlab inside it.
.PARAMETER BillingScope
    MCA invoice section ID: /providers/Microsoft.Billing/billingAccounts/<id>/billingProfiles/<id>/invoiceSections/<id>
#>
param([Parameter(Mandatory)][string]$BillingScope)
. "$PSScriptRoot\common.ps1"

Invoke-Az account management-group create --name $Lab.MgName --display-name $Lab.MgName --output none

$aliasUrl = "https://management.azure.com/providers/Microsoft.Subscription/aliases/$($Lab.Subscription)?api-version=2021-10-01"
Invoke-AzRest -Method put -Url $aliasUrl -Body @{
    properties = @{ displayName = $Lab.Subscription; billingScope = $BillingScope; workload = 'Production' }
} | Out-Null

$state = $null
foreach ($try in 1..30) {
    $alias = Invoke-AzRest -Method get -Url $aliasUrl | ConvertFrom-Json
    $state = $alias.properties.provisioningState
    if ($state -in 'Succeeded', 'Failed') { break }
    Start-Sleep -Seconds 10
}
if ($state -ne 'Succeeded') { throw "Subscription alias ended in state '$state'." }
$subId = $alias.properties.subscriptionId

# new sub isn't in the CLI cache yet and the next command checks it
Invoke-Az account list --refresh --output none
Invoke-Az account management-group subscription add --name $Lab.MgName --subscription $subId --output none

# the VMs use encryption at host, and the provider has to be re-registered to pick up the feature
Invoke-Az account set --subscription $subId
Invoke-Az feature register --namespace Microsoft.Compute --name EncryptionAtHost --output none
foreach ($try in 1..30) {
    if ((Invoke-Az feature show --namespace Microsoft.Compute --name EncryptionAtHost --query properties.state --output tsv) -eq 'Registered') { break }
    Start-Sleep -Seconds 10
}
Invoke-Az provider register --namespace Microsoft.Compute --wait
Write-Output "Subscription $($Lab.Subscription) is in $($Lab.MgName). Next: .\scripts\deploy.ps1"
