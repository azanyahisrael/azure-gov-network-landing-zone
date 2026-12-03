# azure-gov-network-landing-zone

[![scan](https://github.com/azanyahisrael/azure-gov-network-landing-zone/actions/workflows/scan.yml/badge.svg)](https://github.com/azanyahisrael/azure-gov-network-landing-zone/actions/workflows/scan.yml)

Hub-spoke network on Azure: VNet peering with gateway transit, VPN Gateway (P2S), Standard Load Balancer, App Gateway with WAF, Front Door, Traffic Manager, private and service endpoints, Log Analytics and an Automation runbook. Infra is Bicep, everything around it is PowerShell and the az CLI.

## Why I built this

A reference build of the network patterns that sit in front of a typical Azure workload, done end to end in code: Front Door and WAF at the edge, a load balancer and App Gateway in front of the web servers, VPN access through the hub, and private access to storage. It is isolated in its own management group and subscription, every resource sends logs to one Log Analytics workspace, and a nightly GitHub Actions job (OIDC, no stored credentials) removes anything billed by the hour. Idle, the whole lab costs about a dollar a day.

## What broke

- New pay-as-you-go subscriptions get 0 B-series quota. The automatic increase came back `QuotaNotAvailableForResource`, and B1s was `NotAvailableForSubscription` in every region I tried.
- My next pick, D2ls_v5, was offered in East US but still failed with `QuotaExceeded`. Offered and has quota are two separate checks. I compared `az vm list-skus` against `az vm list-usage`, priced what was left with the Retail Prices API, and D2als_v6 was the cheapest 2 vCPU size that passed both.
- v6 sizes only support NVMe disks, so the template sets `diskControllerType: 'NVMe'`.
- bootstrap creates the subscription and then moves it into the management group, but the move said the subscription didn't exist. The CLI just hadn't seen it yet. `az account list --refresh` before the move fixed it.
- The first deploy failed because `Microsoft.Compute` wasn't registered on the new subscription. bootstrap registers it now, along with the EncryptionAtHost feature the VMs use.
- Windows PowerShell 5.1 strips the quotes out of JSON passed inline to az. `Invoke-AzRest` in `common.ps1` writes the body to a temp file and passes `@file` instead.
- The first cost-guard run failed to log in with `AADSTS700213`. New GitHub repos put the owner and repo IDs in the OIDC token subject (`repo:owner@id/name@id:ref:...`), so a federated credential set to `repo:owner/name:ref:...` never matches. `setup-github-oidc.ps1` now reads the prefix from GitHub's API instead of building it.
- A redeploy failed with `PropertyChangeNotAllowed` on `osProfile.customData`. Git for Windows ships with `core.autocrlf=true`, the working copy had come back with CRLF line endings, and the cloud-init text inside the template changed with it. Azure won't let a VM's customData change after creation. I converted the files back to LF, and the template now strips `\r` before encoding the cloud-init so the checkout can't matter.
- A runbook job sat in `Activating` for 15 minutes before Automation gave it a sandbox, so `invoke-runbook.ps1` gave up after its 10 minute wait and reported a failure. The job still ran later and started the VMs. The script now waits up to 40 minutes.

```
infra/main.bicep      resource groups, budget, activity log, wires the modules together
infra/modules/        network, peering, compute, storage, vpn, appgw, frontdoor, trafficmanager, monitoring
scripts/              bootstrap, deploy, teardown, invoke-runbook, setup-github-oidc
runbooks/             start/stop all VMs in a resource group (managed identity)
.github/workflows/    cost-guard: nightly cleanup of anything billed by the hour. scan: Bicep lint, Checkov, Trivy and PSScriptAnalyzer on every push
```

```mermaid
flowchart LR
    user((Client)) --> afd[Front Door + WAF]
    user --> tm[Traffic Manager]
    laptop((Laptop P2S)) --> vgw
    tm -. priority 1 .-> lb
    tm -. priority 2 .-> agw
    afd --> lb
    subgraph sub[mg-azlab / sub-azlab]
      subgraph hub[hub 10.10.0.0/16]
        vgw[VPN Gateway]
        agw[App Gateway WAF_v2]
      end
      subgraph spoke[spoke 10.20.0.0/16]
        lb[Standard LB] --> vms[2 x Ubuntu nginx]
        pe[Private endpoint]
      end
      hub <-- peering + gateway transit --> spoke
      agw --> vms
      pe --> stpe[(Storage, public access off)]
      vms -- service endpoint --> stse[(Storage, firewall: snet-web)]
    end
```

## Usage

```powershell
az login
.\scripts\bootstrap.ps1 -BillingScope '/providers/Microsoft.Billing/billingAccounts/<id>/billingProfiles/<id>/invoiceSections/<id>'
.\scripts\deploy.ps1                          # core
.\scripts\deploy.ps1 -Vpn -AppGateway -FrontDoor  # the expensive parts, pass the ones you want on
.\scripts\teardown.ps1 -Component AppGateway  # or Vpn, FrontDoor, All
.\scripts\invoke-runbook.ps1 -Action Stop     # deallocate the VMs
```

Notes:
- Switches aren't remembered. Running deploy without `-Vpn` while the gateway exists turns gateway transit off but the gateway keeps billing.
- The VMs are `Standard_D2als_v6`. New pay-as-you-go subs get 0 B-series quota and the automatic increase was refused (`QuotaNotAvailableForResource`).
- The SSH key is created on first deploy at `~\.ssh\azlab_ed25519`. A VM's key can't change after creation, so deploy from one machine.
- scan skips are in `.checkov.yaml`, `.trivyignore` and `PSScriptAnalyzerSettings.psd1`, each with the reason.
- cost-guard needs `scripts\setup-github-oidc.ps1 -Repo <owner/name>` once. It creates the `cost-guard` environment (main only), and Azure only trusts tokens from jobs in that environment. It runs at 23:00 Eastern and can be started from the Actions tab (`all` deletes everything).

## Cost (East US)

| | |
|---|---|
| Core without VMs | ~$1.10/day (LB, public IP, private endpoint, DNS zone, disks) |
| 2 VMs running | ~$0.16/hr, auto-shutdown at 19:00 Eastern |
| VPN gateway (VpnGw1AZ) | ~$0.19/hr, 30-45 min to create |
| App Gateway WAF_v2 | ~$0.45/hr |
| Front Door Standard | ~$35/month prorated |

Budget alerts at 50%/80% actual and 100% forecast of $20.

## Testing

```powershell
# LB spreads across web1 and web2 (new connection each call)
1..6 | % { (Invoke-WebRequest <loadBalancerUrl> -UseBasicParsing -DisableKeepAlive).Content }

# effective NSG rules and routes on a NIC
az network nic list-effective-nsg -g rg-azlab-core-eastus -n nic-azlab-web1-eastus
az network nic show-effective-route-table -g rg-azlab-core-eastus -n nic-azlab-web1-eastus -o table

# private endpoint resolves to 10.20.2.x from inside, public IP from outside
az vm run-command invoke -g rg-azlab-core-eastus -n vm-azlab-web1-eastus --command-id RunShellScript --scripts "nslookup <peStorage>.blob.core.windows.net"
Resolve-DnsName <peStorage>.blob.core.windows.net

# service endpoint: AuthorizationFailure from the laptop, gets through the firewall from the VM
curl.exe -s "https://<seStorage>.blob.core.windows.net/?comp=list"
az vm run-command invoke -g rg-azlab-core-eastus -n vm-azlab-web1-eastus --command-id RunShellScript --scripts "curl -s 'https://<seStorage>.blob.core.windows.net/?comp=list'"

# WAF: XSS is blocked by App Gateway managed rules (Front Door Standard has custom rules only)
curl.exe -s -o NUL -w "%{http_code}" "<appGatewayUrl>/?q=<script>alert(1)</script>"
curl.exe -s -o NUL -w "%{http_code}" -H "x-lab-block: 1" "<appGatewayUrl or frontDoorUrl>"

# Traffic Manager failover: disable the LB endpoint, DNS moves to the App Gateway
az network traffic-manager endpoint update -g rg-azlab-core-eastus --profile-name tm-azlab-web -n ep-lb --type azureEndpoints --endpoint-status Disabled

# VPN: get the client profile, connect, SSH to a private IP
az network vnet-gateway vpn-client generate -g rg-azlab-core-eastus -n vgw-azlab-hub-eastus -o tsv
ssh -i $HOME\.ssh\azlab_ed25519 azureuser@10.20.1.4
```
