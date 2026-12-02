# Shared settings and helpers. Every script dot-sources this file.
$ErrorActionPreference = 'Stop'

$Lab = @{
    Project      = 'azlab'
    Location     = 'eastus'
    Subscription = 'sub-azlab'
    MgName       = 'mg-azlab'
}
# Same <type>-<project>-<purpose>-<region> names as infra/main.bicep.
$Lab.CoreRg = "rg-$($Lab.Project)-core-$($Lab.Location)"
$Lab.AppGwRg = "rg-$($Lab.Project)-appgw-$($Lab.Location)"
$Lab.FrontDoorRg = "rg-$($Lab.Project)-frontdoor-$($Lab.Location)"

# az is a native exe: a failure sets $LASTEXITCODE instead of throwing, so check every call.
function Invoke-Az {
    $out = & az @args
    if ($LASTEXITCODE -ne 0) { throw "az $($args -join ' ') failed (exit $LASTEXITCODE)" }
    if ($out) { $out -join "`n" }
}

# Bodies go through a temp file: Windows PowerShell 5.1 strips the quotes from JSON passed inline.
function Invoke-AzRest {
    param(
        [Parameter(Mandatory)][string]$Method,
        [Parameter(Mandatory)][string]$Url,
        $Body,
        [string]$ContentType = 'application/json'
    )
    $azArgs = @('rest', '--method', $Method, '--url', $Url)
    $file = $null
    if ($null -ne $Body) {
        $file = New-TemporaryFile
        $text = if ($Body -is [string]) { $Body } else { $Body | ConvertTo-Json -Depth 10 -Compress }
        Set-Content -Path $file -Value $text -Encoding utf8
        $azArgs += @('--body', "@$file", '--headers', "Content-Type=$ContentType")
    }
    try { Invoke-Az @azArgs } finally { if ($file) { Remove-Item $file } }
}
