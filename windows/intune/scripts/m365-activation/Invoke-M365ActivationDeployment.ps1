#requires -Version 5.1
<#
.SYNOPSIS
    Runs one-time Office cache recovery or read-only Intune detection.
.DESCRIPTION
    Requires the affected logged-on user's credentials and a nonzero Windows
    session. Never prompts, closes applications, updates Office or reboots.
    Use Export-M365ActivationDeployment.ps1 to build standalone Intune scripts.
.PARAMETER Mode
    Repair or Restore performs a guarded cache operation. DetectApp reports
    completion for Win32 detection. DetectRemediation exits 1 only when a reset
    is eligible, 0 when completed and 2 when blocked or deferred.
.EXAMPLE
    .\Invoke-M365ActivationDeployment.ps1 -Mode Repair -WhatIf
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateSet('Repair', 'Restore', 'DetectApp', 'DetectRemediation')]
    [string]$Mode = 'Repair'
)

. (Join-Path $PSScriptRoot 'M365Activation.Common.ps1')
try {
    $context = Get-ActivationUserContext
    $script:CurrentUserSid = $context.UserSid
    $script:CurrentSessionId = $context.SessionId
    $status = if ($Mode -in @('DetectApp', 'DetectRemediation')) {
        Get-ActivationDeploymentStatus
    }
    else { Invoke-ActivationDeployment -Mode $Mode }
    Write-Output ("{0}: {1}" -f $status.Status, $status.Message)
    exit (Get-ActivationDeploymentExitCode -Mode $Mode -Status $status.Status)
}
catch {
    $failure = $_
    if ($Mode -notin @('DetectApp', 'DetectRemediation')) {
        try { Write-ActivationLog -Severity 3 -Message $failure.Exception.Message }
        catch { Write-Error -Message "Could not write the deployment log: $($_.Exception.Message)" -ErrorAction Continue }
    }
    Write-Error -Message "Deployment failed; no activation success is asserted: $($failure.Exception.Message)" -ErrorAction Continue
    if ($Mode -eq 'DetectRemediation') { exit 2 }
    exit 1
}
