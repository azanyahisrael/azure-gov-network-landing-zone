$ErrorActionPreference = 'Stop'

$Lab = @{
    Project      = 'azlab'
    Location     = 'eastus'
    Subscription = 'sub-azlab'
    MgName       = 'mg-azlab'
}
$Lab.CoreRg = "rg-$($Lab.Project)-core-$($Lab.Location)"
$Lab.AppGwRg = "rg-$($Lab.Project)-appgw-$($Lab.Location)"
$Lab.FrontDoorRg = "rg-$($Lab.Project)-frontdoor-$($Lab.Location)"

# az and gh don't throw on failure, check the exit code
function Invoke-Checked {
    $exe, $rest = $args
    $out = & $exe @rest
    if ($LASTEXITCODE -ne 0) { throw "$exe $($rest -join ' ') failed (exit $LASTEXITCODE)" }
    if ($out) { $out -join "`n" }
}
function Invoke-Az { Invoke-Checked az @args }
function Invoke-Gh { Invoke-Checked gh @args }

# PS 5.1 mangles quotes in JSON passed inline, so use a temp file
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
