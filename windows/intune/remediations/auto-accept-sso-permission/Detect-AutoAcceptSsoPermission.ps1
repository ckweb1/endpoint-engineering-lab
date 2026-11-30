#Requires -Version 5.1
<#
.SYNOPSIS
Detects whether automatic acceptance of the SSO permission is enabled.
.DESCRIPTION
Checks HKLM:\SOFTWARE\Policies\Microsoft\Windows\AAD for
AutoAcceptSsoPermission (REG_DWORD) = 1. Does not modify the registry.
Writes persistent CMTrace logs and a short result for Intune.
.PARAMETER LogDirectory
Directory for Detect-AutoAcceptSsoPermission.log. Created if needed.
.EXAMPLE
.\Detect-AutoAcceptSsoPermission.ps1
.NOTES
Version: 1.1.0
Changelog:
1.1.0 - Add persistent CMTrace logging, documented versioning and 64-bit guard.
1.0.0 - Initial registry detection.

Intune Remediations: run using logged-on credentials = No;
run in 64-bit PowerShell = Yes.
Exit 0 = compliant; exit 1 = remediation required or detection failed.
Default logs: %ProgramData%\Microsoft\IntuneManagementExtension\Logs.
Log failures are reported to Intune and cause exit 1. Logs are appended.
No modules, credentials, network access or user data are required.
#>
[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()]
    [string]$LogDirectory = "$env:ProgramData\Microsoft\IntuneManagementExtension\Logs"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AAD'
$name = 'AutoAcceptSsoPermission'
$scriptVersion = '1.1.0'
$logPath = Join-Path $LogDirectory 'Detect-AutoAcceptSsoPermission.log'

function Write-CMTraceLog {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [ValidateRange(1, 3)][int]$Severity = 1
    )

    $now = [DateTimeOffset]::UtcNow
    $culture = [System.Globalization.CultureInfo]::InvariantCulture
    $safeMessage = ($Message -replace '[\r\n]+', ' ').Replace(']LOG]!>', ']LOG] !>')
    $line = '<![LOG[{0}]LOG]!><time="{1}+000" date="{2}" component="AutoAcceptSsoPermission.Detection" context="" type="{3}" thread="{4}" file="Detect-AutoAcceptSsoPermission.ps1">' -f
        $safeMessage, $now.ToString('HH:mm:ss.fff', $culture),
        $now.ToString('MM-dd-yyyy', $culture), $Severity,
        [System.Threading.Thread]::CurrentThread.ManagedThreadId
    [System.IO.File]::AppendAllText($logPath, $line + [Environment]::NewLine,
        (New-Object System.Text.UTF8Encoding($false)))
}

$exitCode = 1
$severity = 2
try {
    New-Item -Path $LogDirectory -ItemType Directory -Force | Out-Null
    Write-CMTraceLog -Message "Starting detection. Version=$scriptVersion."
    if (-not [Environment]::Is64BitProcess) {
        throw '64-bit PowerShell is required. Enable the Intune 64-bit PowerShell setting.'
    }

    if (-not (Test-Path -LiteralPath $path)) {
        $message = 'Not compliant: registry key is missing.'
    } else {
        $key = Get-Item -LiteralPath $path
        if ($key.GetValueNames() -notcontains $name) {
            $message = 'Not compliant: AutoAcceptSsoPermission is missing.'
        } elseif ($key.GetValueKind($name) -ne [Microsoft.Win32.RegistryValueKind]::DWord -or
            $key.GetValue($name) -ne 1) {
            $message = 'Not compliant: AutoAcceptSsoPermission must be REG_DWORD = 1.'
        } else {
            $message = 'Compliant: AutoAcceptSsoPermission is REG_DWORD = 1.'
            $exitCode = 0
            $severity = 1
        }
    }
} catch {
    $message = "Detection failed: $($_.Exception.Message)"
    $severity = 3
}

try {
    Write-CMTraceLog -Message "$message ExitCode=$exitCode." -Severity $severity
} catch {
    Write-Output "Logging failed: $($_.Exception.Message) Result: $message"
    exit 1
}
Write-Output $message
exit $exitCode
