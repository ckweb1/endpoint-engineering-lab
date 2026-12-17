#requires -Version 5.1
<#
.SYNOPSIS
    Manually diagnoses and repairs per-user Office activation caches.
.DESCRIPTION
    Run as the affected interactive user, not SYSTEM. Review README.md first.
    Incident MO1588495 build references are a snapshot, not an activation test.
    CheckOnly and WhatIf create no log and change no application/cache state.
    For Intune use Invoke-M365ActivationDeployment.ps1 instead.
.PARAMETER CheckOnly
    Reports Office version, channel and selected device join/PRT fields.
.PARAMETER TriggerUpdate
    Requests an Office update if the build is not confirmed fixed, then exits.
.PARAMETER Force
    Skips the save-work prompt and permits forced application termination.
    Unsaved work can be lost. Does not apply to the Intune entry point.
.PARAMETER Restore
    Restores the latest available backup of each cache, preserving displaced caches.
.EXAMPLE
    .\Fix-M365Activation.ps1 -CheckOnly
.EXAMPLE
    .\Fix-M365Activation.ps1 -WhatIf
.EXAMPLE
    .\Fix-M365Activation.ps1 -TriggerUpdate
.EXAMPLE
    .\Fix-M365Activation.ps1 -Restore
#>
[CmdletBinding(SupportsShouldProcess = $true, DefaultParameterSetName = 'Repair')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Check')]
    [switch]$CheckOnly,
    [Parameter(ParameterSetName = 'Repair')]
    [switch]$TriggerUpdate,
    [Parameter(ParameterSetName = 'Repair')]
    [Parameter(ParameterSetName = 'Restore')]
    [switch]$Force,
    [Parameter(Mandatory, ParameterSetName = 'Restore')]
    [switch]$Restore
)

. (Join-Path $PSScriptRoot 'M365Activation.Common.ps1')
try {
    $context = Get-ActivationUserContext
    $script:CurrentUserSid = $context.UserSid
    $script:CurrentSessionId = $context.SessionId
    Invoke-ActivationRepair -CheckOnly:$CheckOnly -TriggerUpdate:$TriggerUpdate -Force:$Force -Restore:$Restore
}
catch {
    $failure = $_
    try { Write-ActivationLog -Severity 3 -Message $failure.Exception.Message }
    catch { Write-Error -Message "Could not write the local diagnostic log: $($_.Exception.Message)" -ErrorAction Continue }
    Write-Error -ErrorRecord $failure -ErrorAction Continue
    exit 1
}
