<#
.SYNOPSIS
    Entra app + OIDC trust for the cost-guard workflow (main branch only), Contributor on the lab sub,
    IDs saved as GitHub secrets. Needs gh auth login.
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

# newer repos put owner and repo IDs in the token subject, ask GitHub instead of guessing
$prefix = & gh api "repos/$Repo/actions/oidc/customization/sub" --jq '.sub_claim_prefix // empty'
if ($LASTEXITCODE -ne 0) { throw "gh api oidc/customization/sub failed for $Repo" }
if (-not $prefix) { $prefix = "repo:$Repo" }
$subject = "${prefix}:ref:refs/heads/main"

$credUrl = "https://graph.microsoft.com/v1.0/applications/$($app.id)/federatedIdentityCredentials"
$cred = (Invoke-AzRest -Method get -Url $credUrl | ConvertFrom-Json).value | Where-Object name -EQ 'github-main'
if (-not $cred) {
    Invoke-AzRest -Method post -Url $credUrl -Body @{
        name      = 'github-main'
        issuer    = 'https://token.actions.githubusercontent.com'
        subject   = $subject
        audiences = @('api://AzureADTokenExchange')
    } | Out-Null
}
elseif ($cred.subject -ne $subject) {
    Invoke-AzRest -Method patch -Url "$credUrl/$($cred.id)" -Body @{ subject = $subject } | Out-Null
}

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
