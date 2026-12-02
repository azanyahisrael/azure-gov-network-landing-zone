# Azure Gov Network Landing Zone

A small hub-spoke network landing zone on Azure, built with **Bicep**, **PowerShell** and the **Azure CLI**. It has its own management group and subscription, and is designed to cost cents per hour: the core is cheap and always on, and the expensive edge services are switches you turn on, test and tear down the same day.

## What it covers

| Topic | Where |
|---|---|
| Management group + subscription (governance boundary) | [scripts/bootstrap.ps1](scripts/bootstrap.ps1) |
| Virtual networks, subnets, NSGs, hub-spoke peering | [infra/modules/network.bicep](infra/modules/network.bicep), [peering.bicep](infra/modules/peering.bicep) |
| VPN Gateway (point-to-site, gateway transit) | [infra/modules/vpn.bicep](infra/modules/vpn.bicep) |
| Standard Load Balancer (inbound + outbound rules) | [infra/modules/compute.bicep](infra/modules/compute.bicep) |
| Private Endpoint vs Service Endpoint | [infra/modules/storage.bicep](infra/modules/storage.bicep) |
| Application Gateway + WAF | [infra/modules/appgw.bicep](infra/modules/appgw.bicep) |
| Front Door + WAF | [infra/modules/frontdoor.bicep](infra/modules/frontdoor.bicep) |
| Traffic Manager (priority failover) | [infra/modules/trafficmanager.bicep](infra/modules/trafficmanager.bicep) |
| Log Analytics + diagnostic settings + activity log | [infra/modules/monitoring.bicep](infra/modules/monitoring.bicep), [infra/main.bicep](infra/main.bicep) |
| Automation Account + PowerShell runbook (managed identity) | [runbooks/Set-LabVmPowerState.ps1](runbooks/Set-LabVmPowerState.ps1), [scripts/invoke-runbook.ps1](scripts/invoke-runbook.ps1) |
| PowerShell + Azure CLI scripting | [scripts/](scripts/) |

ExpressRoute is out of scope: a circuit needs a connectivity provider and bills from creation.

## Architecture

```mermaid
flowchart LR
    user((Client)) --> afd[Front Door + WAF<br/>optional]
    user --> tm[Traffic Manager<br/>DNS, priority]
    laptop((Laptop<br/>P2S VPN)) --> vgw
    tm -. priority 1 .-> lb
    tm -. priority 2 .-> agw
    afd --> lb
    subgraph mg[mg-azlab / sub-azlab]
      subgraph hub[vnet-hub 10.10.0.0/16]
        vgw[VPN Gateway<br/>GatewaySubnet, optional]
        agw[App Gateway WAF_v2<br/>snet-appgw, optional]
      end
      subgraph spoke[vnet-spoke 10.20.0.0/16]
        lb[Standard LB<br/>public] --> vms[2 x Ubuntu nginx<br/>snet-web + NSG]
        pe[Private endpoint<br/>snet-pe]
      end
      hub <-- peering + gateway transit --> spoke
      agw --> vms
      pe --> stpe[(Storage<br/>public access off)]
      vms -- service endpoint --> stse[(Storage<br/>firewall: snet-web)]
      law[(Log Analytics)]
      aa[Automation<br/>runbook] -- managed identity --> vms
    end
```

## Prerequisites

- Azure CLI 2.60+ and Bicep (`az bicep install`)
- Windows PowerShell 5.1 or PowerShell 7
- Rights to create a management group under the Tenant Root Group, and an MCA invoice section to bill the subscription to

## Run it

```powershell
az login
.\scripts\bootstrap.ps1 -BillingScope '/providers/Microsoft.Billing/billingAccounts/<id>/billingProfiles/<id>/invoiceSections/<id>'

.\scripts\deploy.ps1                         # core only
.\scripts\deploy.ps1 -AppGateway -FrontDoor  # add costly parts when you want to test them
.\scripts\deploy.ps1 -Vpn                    # 30-45 minutes

.\scripts\teardown.ps1 -Component AppGateway # remove one costly part
.\scripts\teardown.ps1 -Component All        # delete every lab resource group
```

Deploy prints the URLs and storage account names used in the tests below.

- Switches are not remembered: pass every costly part you still want on, for example `deploy.ps1 -Vpn -AppGateway`. A run without `-Vpn` turns gateway transit off while the gateway keeps billing.
- VM size is `Standard_D2als_v6`, not a B-series: new pay-as-you-go subscriptions get 0 B-series v2 quota, automatic increases are refused (`QuotaNotAvailableForResource`), and B1s is not offered. Stop the VMs when idle (`invoke-runbook.ps1 -Action Stop`); auto-shutdown runs at 19:00 Eastern.
- Deploy from one computer, or copy `~\.ssh\azlab_ed25519*` to the other one first. A VM's SSH key cannot change after creation.

## Cost (East US list prices, approximate)

| Part | Rate | Notes |
|---|---|---|
| Core | ~$1.10/day + $0.16/hr while VMs run | Standard LB, public IP, private endpoint, DNS zone, disks. 2 D2als_v6 VMs at $0.08/hr each (~$3.90/day if never stopped) |
| `-Vpn` | ~$0.19/hr | VpnGw1AZ |
| `-AppGateway` | ~$0.45/hr | WAF_v2 fixed charge, autoscale min 0 |
| `-FrontDoor` | ~$35/month prorated | Standard tier + requests |

Guardrails: budget alerts at 50% and 80% actual and 100% forecast of $20, VM auto-shutdown at 19:00 Eastern, Log Analytics daily cap of 1 GB.

## Prove each piece works

```powershell
# Load Balancer: both web1 and web2 show up (new connection per call; the LB hashes, it does not take turns)
1..6 | ForEach-Object { (Invoke-WebRequest <loadBalancerUrl> -UseBasicParsing -DisableKeepAlive).Content }

# NSG and routes actually applied to a NIC (VM must be running)
az network nic list-effective-nsg -g rg-azlab-core-eastus -n nic-azlab-web1-eastus
az network nic show-effective-route-table -g rg-azlab-core-eastus -n nic-azlab-web1-eastus -o table

# Private endpoint: private IP from inside the VNet, public IP from your laptop
az vm run-command invoke -g rg-azlab-core-eastus -n vm-azlab-web1-eastus --command-id RunShellScript --scripts "nslookup <privateEndpointStorage>.blob.core.windows.net"
Resolve-DnsName <privateEndpointStorage>.blob.core.windows.net

# Service endpoint: the laptop is stopped by the firewall (AuthorizationFailure); the VM gets past it
curl.exe -s "https://<serviceEndpointStorage>.blob.core.windows.net/?comp=list"
az vm run-command invoke -g rg-azlab-core-eastus -n vm-azlab-web1-eastus --command-id RunShellScript --scripts "curl -s 'https://<serviceEndpointStorage>.blob.core.windows.net/?comp=list'"

# WAF: managed rules (XSS) are App Gateway only; Front Door Standard has custom rules only, so it returns 200 here
curl.exe -s -o NUL -w "%{http_code}" "<appGatewayUrl>/?q=<script>alert(1)</script>"
# Custom header rule: 403 on both App Gateway and Front Door
curl.exe -s -o NUL -w "%{http_code}" -H "x-lab-block: 1" "<appGatewayUrl or frontDoorUrl>"

# Traffic Manager: CNAME points at the LB; disable it and the answer moves to the App Gateway
Resolve-DnsName <trafficManagerUrl host>
az network traffic-manager endpoint update -g rg-azlab-core-eastus --profile-name tm-azlab-web -n ep-lb --type azureEndpoints --endpoint-status Disabled

# VPN: download the client profile, connect, then SSH to a private IP
az network vnet-gateway vpn-client generate -g rg-azlab-core-eastus -n vgw-azlab-hub-eastus -o tsv
ssh -i $HOME\.ssh\azlab_ed25519 azureuser@10.20.1.4

# Automation runbook (managed identity) stops or starts the VMs
.\scripts\invoke-runbook.ps1 -Action Stop
```

Log Analytics queries are in [docs/interview-cheatsheet.md](docs/interview-cheatsheet.md#log-analytics).
