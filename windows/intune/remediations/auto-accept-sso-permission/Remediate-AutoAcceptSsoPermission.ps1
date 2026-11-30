#Requires -Version 5.1
<#
.SYNOPSIS
Enables automatic acceptance of the SSO permission.
.DESCRIPTION
Creates HKLM:\SOFTWARE\Policies\Microsoft\Windows\AAD if needed and sets
AutoAcceptSsoPermission (REG_DWORD) = 1. Verifies the value after writing.
Other registry values are not modified.
Writes persistent CMTrace logs and a short result for Intune.
.PARAMETER LogDirectory
Directory for Remediate-AutoAcceptSsoPermission.log. Created if needed.
WhatIf writes local logs but does not create or change registry policy state.
.EXAMPLE
.\Remediate-AutoAcceptSsoPermission.ps1
.NOTES
Version: 1.2.0
Changelog:
1.2.0 - Add ShouldProcess and explicit preview/skipped results.
1.1.0 - Add persistent CMTrace logging, documented versioning and 64-bit guard.
1.0.0 - Initial registry remediation with read-back verification.

Intune Remediations: run using logged-on credentials = No;
run in 64-bit PowerShell = Yes.
Exit 0 = successfully verified or explicitly reported preview/operator skip;
exit 1 = remediation failed.
Default logs: %ProgramData%\Microsoft\IntuneManagementExtension\Logs.
Log failures are reported to Intune and cause exit 1. Logs are appended.
No modules, credentials, network access or user data are required.
This policy enables automatic SSO permission acceptance. Assign only to
approved device groups; it intentionally changes the SSO consent behavior.
No automatic rollback is performed, including after a logging failure.
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [ValidateNotNullOrEmpty()]
    [string]$LogDirectory = "$env:ProgramData\Microsoft\IntuneManagementExtension\Logs"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AAD'
$name = 'AutoAcceptSsoPermission'
$scriptVersion = '1.2.0'
$logPath = Join-Path $LogDirectory 'Remediate-AutoAcceptSsoPermission.log'

function Write-CMTraceLog {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [ValidateRange(1, 3)][int]$Severity = 1
    )

    $now = [DateTimeOffset]::UtcNow
    $culture = [System.Globalization.CultureInfo]::InvariantCulture
    $safeMessage = ($Message -replace '[\r\n]+', ' ').Replace(']LOG]!>', ']LOG] !>')
    $line = '<![LOG[{0}]LOG]!><time="{1}+000" date="{2}" component="AutoAcceptSsoPermission.Remediation" context="" type="{3}" thread="{4}" file="Remediate-AutoAcceptSsoPermission.ps1">' -f
        $safeMessage, $now.ToString('HH:mm:ss.fff', $culture),
        $now.ToString('MM-dd-yyyy', $culture), $Severity,
        [System.Threading.Thread]::CurrentThread.ManagedThreadId
    [System.IO.File]::AppendAllText($logPath, $line + [Environment]::NewLine,
        (New-Object System.Text.UTF8Encoding($false)))
}

$exitCode = 1
$severity = 3
try {
    New-Item -Path $LogDirectory -ItemType Directory -Force -WhatIf:$false -Confirm:$false | Out-Null
    Write-CMTraceLog -Message "Starting remediation. Version=$scriptVersion."
    if (-not [Environment]::Is64BitProcess) {
        throw '64-bit PowerShell is required. Enable the Intune 64-bit PowerShell setting.'
    }

    if ($PSCmdlet.ShouldProcess("$path\$name", 'Set REG_DWORD to 1')) {
        if (-not (Test-Path -LiteralPath $path)) {
            New-Item -Path $path -Force | Out-Null
            Write-CMTraceLog -Message 'Created registry key.'
        }

        New-ItemProperty -LiteralPath $path -Name $name -Value 1 -PropertyType DWord -Force |
            Out-Null
        Write-CMTraceLog -Message 'Set AutoAcceptSsoPermission to REG_DWORD = 1; verifying.'

        $key = Get-Item -LiteralPath $path
        if ($key.GetValueNames() -notcontains $name -or
            $key.GetValueKind($name) -ne [Microsoft.Win32.RegistryValueKind]::DWord -or
            $key.GetValue($name) -ne 1) {
            throw 'Verification failed: AutoAcceptSsoPermission is not REG_DWORD = 1.'
        }
        $message = 'Remediation successful: AutoAcceptSsoPermission is REG_DWORD = 1.'
    } else {
        $message = if ($WhatIfPreference) {
            'Preview only: AutoAcceptSsoPermission would be set to REG_DWORD = 1; no registry changes.'
        } else {
            'Remediation skipped by operator; no registry changes.'
        }
    }
    $exitCode = 0
    $severity = 1
} catch {
    $message = "Remediation failed: $($_.Exception.Message)"
}

try {
    Write-CMTraceLog -Message "$message ExitCode=$exitCode." -Severity $severity
} catch {
    Write-Output "Logging failed: $($_.Exception.Message) Result: $message"
    exit 1
}
Write-Output $message
exit $exitCode
