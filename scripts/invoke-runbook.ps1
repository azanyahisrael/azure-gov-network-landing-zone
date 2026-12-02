<#
.SYNOPSIS
    Starts the Set-LabVmPowerState runbook as an Automation job and prints its output.
.EXAMPLE
    .\scripts\invoke-runbook.ps1 -Action Stop
#>
param([Parameter(Mandatory)][ValidateSet('Start', 'Stop')][string]$Action)
. "$PSScriptRoot\common.ps1"

Invoke-Az account set --subscription $Lab.Subscription
$subId = Invoke-Az account show --query id --output tsv
$aaUrl = "https://management.azure.com/subscriptions/$subId/resourceGroups/$($Lab.CoreRg)/providers/Microsoft.Automation/automationAccounts/aa-$($Lab.Project)-core-$($Lab.Location)"

$jobUrl = "$aaUrl/jobs/$([guid]::NewGuid())?api-version=2023-11-01"
Invoke-AzRest -Method put -Url $jobUrl -Body @{
    properties = @{
        runbook    = @{ name = 'Set-LabVmPowerState' }
        parameters = @{ ResourceGroupName = $Lab.CoreRg; Action = $Action }
    }
} | Out-Null

$status = $null
# Automation can queue a job for 15+ minutes before it starts, wait up to 40
foreach ($try in 1..240) {
    $status = (Invoke-AzRest -Method get -Url $jobUrl | ConvertFrom-Json).properties.status
    if ($status -in 'Completed', 'Failed', 'Stopped', 'Suspended') { break }
    Start-Sleep -Seconds 10
}
Write-Output "Job status: $status"

$streams = Invoke-AzRest -Method get -Url ($jobUrl -replace '\?', '/streams?') | ConvertFrom-Json
$streams.value | ForEach-Object { "[$($_.properties.streamType)] $($_.properties.summary)" }
if ($status -ne 'Completed') { throw "Runbook job ended as '$status'." }
