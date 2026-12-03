@{
    ExcludeRules = @(
        # Remove-LabGroup is a private helper in teardown.ps1, a -WhatIf on it alone would lie about the VPN deletes
        'PSUseShouldProcessForStateChangingFunctions'
    )
}
