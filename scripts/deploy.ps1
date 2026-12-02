<#
.SYNOPSIS
    Deploys the lab. Core is always deployed; costly parts are opt-in. Remove them with teardown.ps1.
.EXAMPLE
    .\scripts\deploy.ps1                          # core only
    .\scripts\deploy.ps1 -AppGateway -FrontDoor   # core + App Gateway WAF + Front Door
#>
param([switch]$Vpn, [switch]$AppGateway, [switch]$FrontDoor)
. "$PSScriptRoot\common.ps1"

Invoke-Az account set --subscription $Lab.Subscription

$keyPath = Join-Path $HOME '.ssh\azlab_ed25519'
if (-not (Test-Path $keyPath)) {
    New-Item -ItemType Directory -Force (Split-Path $keyPath) | Out-Null
    # Through cmd so the empty passphrase "" survives on both Windows PowerShell 5.1 and PowerShell 7.
    cmd /c "ssh-keygen -q -t ed25519 -f `"$keyPath`" -N `"`""
    if ($LASTEXITCODE -ne 0) { throw 'ssh-keygen failed' }
}

$params = @(
    # common.ps1 is the single source of the names; teardown and invoke-runbook rely on it.
    "project=$($Lab.Project)"
    "location=$($Lab.Location)"
    "sshPublicKey=$((Get-Content "$keyPath.pub" -Raw).Trim())"
    "deployVpn=$("$Vpn".ToLower())"
    "deployAppGateway=$("$AppGateway".ToLower())"
    "deployFrontDoor=$("$FrontDoor".ToLower())"
)

if ($Vpn) {
    # P2S certificate auth: a self-signed root (public part uploaded to Azure) and a client cert
    # signed by it (stays in your user store; the VPN client presents it).
    $root = Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -EQ 'CN=azlab-p2s-root' | Select-Object -First 1
    if (-not $root) {
        $certArgs = @{ Type = 'Custom'; KeySpec = 'Signature'; KeyExportPolicy = 'Exportable'; HashAlgorithm = 'sha256'; KeyLength = 2048; CertStoreLocation = 'Cert:\CurrentUser\My' }
        $root = New-SelfSignedCertificate @certArgs -Subject 'CN=azlab-p2s-root' -KeyUsageProperty Sign -KeyUsage CertSign
        # PowerShell 7 returns a deserialized copy from the PKI module; -Signer needs the real certificate.
        $root = Get-Item "Cert:\CurrentUser\My\$($root.Thumbprint)"
        New-SelfSignedCertificate @certArgs -Subject 'CN=azlab-p2s-client' -DnsName 'azlab-p2s-client' -Signer $root `
            -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.2') | Out-Null
    }
    $params += "vpnRootCertData=$([Convert]::ToBase64String($root.RawData))"
    Write-Output 'VPN gateway selected: this deployment takes 30-45 minutes.'
}

$outputs = Invoke-Az deployment sub create `
    --name "$($Lab.Project)-$(Get-Date -Format yyyyMMdd-HHmm)" `
    --location $Lab.Location `
    --template-file "$PSScriptRoot\..\infra\main.bicep" `
    --parameters @params `
    --query properties.outputs --output json | ConvertFrom-Json

# Bicep can only create the runbook empty; upload the script as the draft, then publish it.
$runbookUrl = "https://management.azure.com$($outputs.runbookId.value)"
$script = Get-Content "$PSScriptRoot\..\runbooks\Set-LabVmPowerState.ps1" -Raw
Invoke-AzRest -Method put -Url "$runbookUrl/draft/content?api-version=2023-11-01" -Body $script -ContentType 'text/powershell' | Out-Null
# The draft upload is asynchronous, so publish can briefly fail until the draft lands.
foreach ($try in 1..6) {
    try { Invoke-AzRest -Method post -Url "$runbookUrl/publish?api-version=2023-11-01" | Out-Null; break }
    catch { if ($try -eq 6) { throw }; Start-Sleep -Seconds 5 }
}

$outputs.PSObject.Properties | Where-Object { $_.Value.value -and $_.Name -ne 'runbookId' } |
    ForEach-Object { '{0,-24} {1}' -f $_.Name, $_.Value.value }
