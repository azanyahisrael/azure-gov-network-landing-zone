<#
.SYNOPSIS
    Entra app + OIDC trust for the cost-guard workflow, Contributor on the lab sub. Azure only trusts jobs
    in the cost-guard environment, and only main can use that environment. IDs saved as environment secrets.
    Needs gh auth login.
.EXAMPLE
    .\scripts\setup-github-oidc.ps1 -Repo azanyahisrael/azure-gov-network-landing-zone
#>
param([Parameter(Mandatory)][string]$Repo)
. "$PSScriptRoot\common.ps1"

$envName = 'cost-guard'

Invoke-Az account set --subscription $Lab.Subscription
$subId = Invoke-Az account show --query id --output tsv
$tenantId = Invoke-Az account show --query tenantId --output tsv

$name = "app-$($Lab.Project)-github-cost-guard"
$app = Invoke-Az ad app list --display-name $name --query '[0]' --output json | ConvertFrom-Json
if (-not $app) { $app = Invoke-Az ad app create --display-name $name --output json | ConvertFrom-Json }
$spId = Invoke-Az ad sp list --filter "appId eq '$($app.appId)'" --query '[0].id' --output tsv
if (-not $spId) { $spId = Invoke-Az ad sp create --id $app.appId --query id --output tsv }

Invoke-Gh api --method PUT "repos/$Repo/environments/$envName" -F 'deployment_branch_policy[protected_branches]=false' -F 'deployment_branch_policy[custom_branch_policies]=true' | Out-Null
$branches = Invoke-Gh api "repos/$Repo/environments/$envName/deployment-branch-policies" --jq '.branch_policies[].name'
if (-not ($branches -split "`n" -contains 'main')) {
    Invoke-Gh api --method POST "repos/$Repo/environments/$envName/deployment-branch-policies" -f name=main -f type=branch | Out-Null
}

# newer repos put owner and repo IDs in the token subject, ask GitHub instead of guessing
$prefix = Invoke-Gh api "repos/$Repo/actions/oidc/customization/sub" --jq '.sub_claim_prefix // empty'
if (-not $prefix) { $prefix = "repo:$Repo" }
$subject = "${prefix}:environment:$envName"

$credUrl = "https://graph.microsoft.com/v1.0/applications/$($app.id)/federatedIdentityCredentials"
$cred = (Invoke-AzRest -Method get -Url $credUrl | ConvertFrom-Json).value | Where-Object name -EQ "github-$envName"
if (-not $cred) {
    Invoke-AzRest -Method post -Url $credUrl -Body @{
        name      = "github-$envName"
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
foreach ($s in $secrets.GetEnumerator()) { Invoke-Gh secret set $s.Key --repo $Repo --env $envName --body $s.Value }
Write-Output "OIDC ready for $Repo. Test it: Actions tab > cost-guard > Run workflow."
