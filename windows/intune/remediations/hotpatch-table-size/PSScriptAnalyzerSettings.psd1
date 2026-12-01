@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # Intune reads STDOUT; Write-Output is intentional.
        'PSAvoidUsingWriteHost'
    )
}
