<#
.SYNOPSIS
Detects whether Windows is configured to prefer IPv4 over IPv6.

.DESCRIPTION
Checks whether DisabledComponents is present as decimal 32 (0x20). This value
changes default prefix policy preference; it does not disable IPv6. Exit code 0
means compliant. Exit code 1 means remediation is required or detection failed.

.NOTES
Run as SYSTEM in 64-bit PowerShell. A restart is required after changing the
registry value before the preference takes effect.
#>

[CmdletBinding()]
param(
    [Parameter(DontShow)]
    [switch] $TestMode
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$script:RegistryPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters'
$script:RegistryValueName = 'DisabledComponents'
$script:DesiredValue = 32

function Get-PreferIPv4RegistryState {
    $item = Get-ItemProperty -LiteralPath $script:RegistryPath -ErrorAction Stop
    $property = $item.PSObject.Properties[$script:RegistryValueName]

    [pscustomobject]@{
        Exists = $null -ne $property
        Value = if ($null -ne $property) { $property.Value } else { $null }
    }
}

function Invoke-PreferIPv4Detection {
    try {
        $state = Get-PreferIPv4RegistryState
        if ($state.Exists -and $state.Value -eq $script:DesiredValue) {
            Write-Host 'Compliant: IPv4 is preferred over IPv6 (DisabledComponents = 0x20).'
            return 0
        }

        $currentValue = if ($state.Exists) { "0x{0:X}" -f [uint32]$state.Value } else { 'not configured' }
        Write-Host "Non-compliant: DisabledComponents is $currentValue; expected 0x20."
        return 1
    } catch {
        Write-Host "Detection error: $($_.Exception.Message)"
        return 1
    }
}

if (-not $TestMode) {
    exit [int](Invoke-PreferIPv4Detection)
}
