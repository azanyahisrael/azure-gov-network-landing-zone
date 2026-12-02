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
Write-Output "Subscription $($Lab.Subscription) is in $($Lab.MgName). Next: .\scripts\deploy.ps1"
