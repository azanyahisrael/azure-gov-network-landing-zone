<#
.SYNOPSIS
    One-time setup: management group mg-azlab under the Tenant Root Group, and subscription
    sub-azlab inside it. Safe to rerun.
.PARAMETER BillingScope
    MCA invoice section the subscription is billed to:
    /providers/Microsoft.Billing/billingAccounts/<id>/billingProfiles/<id>/invoiceSections/<id>
    Portal: Cost Management + Billing > Billing scopes > your account > Invoice sections > Properties.
#>
param([Parameter(Mandatory)][string]$BillingScope)
. "$PSScriptRoot\common.ps1"

# No parent given, so Azure places it under the Tenant Root Group (separate from other projects).
Invoke-Az account management-group create --name $Lab.MgName --display-name $Lab.MgName --output none

# Subscription creation is asynchronous: PUT the alias, then poll until it has a subscription ID.
# Rerunning with the same alias name returns the existing subscription instead of creating another.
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

# A new subscription is missing from the CLI cache until it refreshes, and the next command checks that cache.
Invoke-Az account list --refresh --output none
Invoke-Az account management-group subscription add --name $Lab.MgName --subscription $subId --output none

# New subscriptions start with 0 vCPUs for the Basv2 family the VMs use. 4 = two 2-vCPU VMs; small
# requests like this are normally approved automatically within minutes.
Invoke-Az provider register --namespace Microsoft.Quota --subscription $subId --wait
Invoke-AzRest -Method put -Url "https://management.azure.com/subscriptions/$subId/providers/Microsoft.Compute/locations/$($Lab.Location)/providers/Microsoft.Quota/quotas/standardBasv2Family?api-version=2023-02-01" -Body @{
    properties = @{ limit = @{ limitObjectType = 'LimitValue'; value = 4 }; name = @{ value = 'standardBasv2Family' } }
} | Out-Null
Write-Output "Subscription $($Lab.Subscription) is in $($Lab.MgName). Next: .\scripts\deploy.ps1"
