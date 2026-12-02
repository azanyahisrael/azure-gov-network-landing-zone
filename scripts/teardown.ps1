<#
.SYNOPSIS
    Removes a costly component, or the whole lab. The subscription and management group stay (free when empty).
    Parts that are already gone are skipped, so the nightly cost-guard workflow can run it every time.
.EXAMPLE
    .\scripts\teardown.ps1 -Component AppGateway
    .\scripts\teardown.ps1 -Component All
#>
param([Parameter(Mandatory)][ValidateSet('Vpn', 'AppGateway', 'FrontDoor', 'All')][string]$Component)
. "$PSScriptRoot\common.ps1"

Invoke-Az account set --subscription $Lab.Subscription
$p = $Lab.Project
$l = $Lab.Location

function Remove-LabGroup([string]$Name, [switch]$NoWait) {
    if ((Invoke-Az group exists --name $Name) -ne 'true') { Write-Output "$Name not found, skipping."; return }
    Write-Output "Deleting $Name"
    if ($NoWait) { Invoke-Az group delete --name $Name --yes --no-wait } else { Invoke-Az group delete --name $Name --yes }
}

switch ($Component) {
    'Vpn' {
        if (-not (Invoke-Az resource list --name "vgw-$p-hub-$l" --query '[].id' --output tsv)) { Write-Output 'No VPN gateway, skipping.'; return }
        # The gateway lives in the core group (same group as its VNet). Peerings using it must stop
        # first, then the gateway goes, then its public IP.
        Invoke-Az network vnet peering update -g $Lab.CoreRg --vnet-name "vnet-$p-spoke-$l" -n peer-spoke-to-hub --set useRemoteGateways=false --output none
        Invoke-Az network vnet peering update -g $Lab.CoreRg --vnet-name "vnet-$p-hub-$l" -n peer-hub-to-spoke --set allowGatewayTransit=false --output none
        Invoke-Az network vnet-gateway delete -g $Lab.CoreRg -n "vgw-$p-hub-$l"
        Invoke-Az network public-ip delete -g $Lab.CoreRg -n "pip-$p-vgw-$l"
    }
    'AppGateway' { Remove-LabGroup $Lab.AppGwRg }
    'FrontDoor' { Remove-LabGroup $Lab.FrontDoorRg }
    'All' {
        # App Gateway uses a subnet in the core VNet, so it must be gone before the core group is deleted.
        Remove-LabGroup $Lab.AppGwRg
        $groups = Invoke-Az group list --query "[?tags.project=='$p'].name" --output tsv
        foreach ($rg in $groups -split "`n" | Where-Object { $_ }) { Remove-LabGroup $rg -NoWait }
        # The P2S certs are exportable; do not leave them in the user store after the lab is gone.
        Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -In 'CN=azlab-p2s-root', 'CN=azlab-p2s-client' | Remove-Item -DeleteKey
    }
}
Write-Output "$Component removed. Run deploy.ps1 without that switch to keep the template in sync."
