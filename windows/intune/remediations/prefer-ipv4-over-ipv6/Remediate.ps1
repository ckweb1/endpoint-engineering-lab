<#
.SYNOPSIS
Configures Windows to prefer IPv4 over IPv6.

.DESCRIPTION
Sets DisabledComponents to decimal 32 (0x20) and verifies the registry write.
This changes default prefix policy preference; it does not disable IPv6. A
restart is required before the preference takes effect.

.NOTES
Run as SYSTEM in 64-bit PowerShell. Review the package README before deployment
because this desired state replaces any existing DisabledComponents bitmask.
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [Parameter(DontShow)]
    [switch] $TestMode
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$script:RegistryPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters'
$script:RegistryValueName = 'DisabledComponents'
$script:DesiredValue = 32
$script:LogComponent = 'PreferIPv4OverIPv6'

function Get-PreferIPv4RegistryState {
    $item = Get-ItemProperty -LiteralPath $script:RegistryPath -ErrorAction Stop
    $property = $item.PSObject.Properties[$script:RegistryValueName]

    [pscustomobject]@{
        Exists = $null -ne $property
        Value = if ($null -ne $property) { $property.Value } else { $null }
    }
}

function Resolve-CMTraceLogPath {
    $candidateDirectories = @(
        (Join-Path $env:SystemRoot 'CCM\Logs'),
        (Join-Path $env:SystemRoot 'Logs'),
        (Join-Path $env:ProgramData 'Microsoft\IntuneManagementExtension\Logs'),
        (Join-Path $env:ProgramData 'Microsoft Scout\Logs')
    )

    foreach ($directory in $candidateDirectories) {
        if (Test-Path -LiteralPath $directory -PathType Container) {
            return (Join-Path $directory 'PreferIPv4OverIPv6.log')
        }
    }

    $fallbackDirectory = $candidateDirectories[-1]
    $null = New-Item -Path $fallbackDirectory -ItemType Directory -Force -ErrorAction Stop
    Join-Path $fallbackDirectory 'PreferIPv4OverIPv6.log'
}

function Write-CMTraceLog {
    param(
        [Parameter(Mandatory)]
        [string] $Message,

        [Parameter()]
        [ValidateSet(1, 2, 3)]
        [int] $Severity = 1
    )

    try {
        $timestamp = Get-Date
        $context = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        $safeMessage = ($Message -replace '[\r\n]+', ' ') -replace '\]LOG\]!>', ']LOG] >'
        $entry = '<![LOG[{0}]LOG]!><time="{1}" date="{2}" component="{3}" context="{4}" type="{5}" thread="{6}" file="">' -f
            $safeMessage,
            $timestamp.ToString('HH:mm:ss.ffffff'),
            $timestamp.ToString('MM-dd-yyyy'),
            $script:LogComponent,
            $context,
            $Severity,
            $PID

        Add-Content -LiteralPath (Resolve-CMTraceLogPath) -Value $entry -Encoding UTF8 -ErrorAction Stop
    } catch {
        Write-Host "Logging warning: $($_.Exception.Message)"
    }
}

function Invoke-PreferIPv4Remediation {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param()

    try {
        $state = Get-PreferIPv4RegistryState
        if ($state.Exists -and $state.Value -eq $script:DesiredValue) {
            Write-CMTraceLog -Message 'No change required; DisabledComponents is already 0x20.'
            Write-Host 'Compliant: IPv4 is already preferred over IPv6.'
            return 0
        }

        $currentValue = if ($state.Exists) { "0x{0:X}" -f [uint32]$state.Value } else { 'not configured' }
        if (-not $PSCmdlet.ShouldProcess($script:RegistryPath, "Set $($script:RegistryValueName) from $currentValue to 0x20")) {
            Write-Host "WhatIf: DisabledComponents would change from $currentValue to 0x20."
            return 0
        }

        $null = New-ItemProperty -LiteralPath $script:RegistryPath -Name $script:RegistryValueName -Value $script:DesiredValue -PropertyType DWord -Force -ErrorAction Stop

        $verifiedState = Get-PreferIPv4RegistryState
        if (-not $verifiedState.Exists -or $verifiedState.Value -ne $script:DesiredValue) {
            throw 'Registry verification failed after writing DisabledComponents.'
        }

        Write-CMTraceLog -Message "Changed DisabledComponents from $currentValue to 0x20. A restart is required."
        Write-Host 'Remediated: IPv4 preference is configured. Restart required for the change to take effect.'
        return 0
    } catch {
        Write-CMTraceLog -Message "Remediation failed: $($_.Exception.Message)" -Severity 3
        Write-Host "Remediation error: $($_.Exception.Message)"
        return 1
    }
}

if (-not $TestMode) {
    exit [int](Invoke-PreferIPv4Remediation -WhatIf:$WhatIfPreference)
}
