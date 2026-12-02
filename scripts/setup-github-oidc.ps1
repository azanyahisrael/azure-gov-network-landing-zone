<#
.SYNOPSIS
    One-time: lets the cost-guard workflow sign in to Azure with GitHub OIDC, so no Azure secret is stored.
    Creates an Entra app + service principal, trusts only this repo's main branch, grants Contributor on
    the lab subscription only, and saves the three IDs as GitHub secrets (needs `gh auth login`). Safe to rerun.
.EXAMPLE
    .\scripts\setup-github-oidc.ps1 -Repo azanyahisrael/azure-gov-network-landing-zone
#>
param([Parameter(Mandatory)][string]$Repo)
. "$PSScriptRoot\common.ps1"

Invoke-Az account set --subscription $Lab.Subscription
$subId = Invoke-Az account show --query id --output tsv
$tenantId = Invoke-Az account show --query tenantId --output tsv

$name = "app-$($Lab.Project)-github-cost-guard"
$app = Invoke-Az ad app list --display-name $name --query '[0]' --output json | ConvertFrom-Json
if (-not $app) { $app = Invoke-Az ad app create --display-name $name --output json | ConvertFrom-Json }
$spId = Invoke-Az ad sp list --filter "appId eq '$($app.appId)'" --query '[0].id' --output tsv
if (-not $spId) { $spId = Invoke-Az ad sp create --id $app.appId --query id --output tsv }

# Scheduled and manual runs both use the default branch, so main is the only subject trusted.
$credUrl = "https://graph.microsoft.com/v1.0/applications/$($app.id)/federatedIdentityCredentials"
$existing = Invoke-AzRest -Method get -Url $credUrl | ConvertFrom-Json
if (-not ($existing.value | Where-Object name -EQ 'github-main')) {
    Invoke-AzRest -Method post -Url $credUrl -Body @{
        name      = 'github-main'
        issuer    = 'https://token.actions.githubusercontent.com'
        subject   = "repo:${Repo}:ref:refs/heads/main"
        audiences = @('api://AzureADTokenExchange')
    } | Out-Null
}

# Contributor on the lab subscription only: enough to delete groups, gateways and start runbook jobs.
$scope = "/subscriptions/$subId"
if (-not (Invoke-Az role assignment list --assignee $spId --scope $scope --role Contributor --query '[0].id' --output tsv)) {
    Invoke-Az role assignment create --assignee-object-id $spId --assignee-principal-type ServicePrincipal --role Contributor --scope $scope --output none
}

$secrets = @{ AZURE_CLIENT_ID = $app.appId; AZURE_TENANT_ID = $tenantId; AZURE_SUBSCRIPTION_ID = $subId }
foreach ($s in $secrets.GetEnumerator()) {
    & gh secret set $s.Key --repo $Repo --body $s.Value
    if ($LASTEXITCODE -ne 0) { throw "gh secret set $($s.Key) failed" }
}
Write-Output "OIDC ready for $Repo. Test it: Actions tab > cost-guard > Run workflow."
