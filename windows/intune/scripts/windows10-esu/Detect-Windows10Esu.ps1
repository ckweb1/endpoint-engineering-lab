#Requires -Version 5.1
<#
.SYNOPSIS
Standalone Intune Win32 detection for the installed ESU deployment.
#>
[CmdletBinding()]
param(
    [string] $InstallDirectory = (Join-Path $env:ProgramData 'EndpointEngineeringLab\Windows10Esu'),
    [string] $LogDirectory = (Join-Path $env:ProgramData 'Microsoft\IntuneManagementExtension\Logs')
)
$ErrorActionPreference = 'Stop'
$logPath = Join-Path $LogDirectory 'Detect-Windows10Esu.log'
$modulePath = Join-Path $InstallDirectory 'Windows10Esu.psm1'
$configurationPath = Join-Path $InstallDirectory 'EsuDeployment.json'
try {
    if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $configurationPath -PathType Leaf)) {
        [Console]::Error.WriteLine('ESU deployment dependencies are not installed.')
        exit 1
    }
    Import-Module $modulePath -Force -ErrorAction Stop
    if (Test-EsuDeployment -ConfigurationPath $configurationPath -LogPath $logPath) {
        Write-Output 'Detected: all configured ESU activation IDs are licensed.'
        exit 0
    }
    exit 1
} catch {
    if (Get-Command Write-EsuLog -ErrorAction SilentlyContinue) {
        try { Write-EsuLog -Path $logPath -Message 'Detection failed; check prerequisites and licensing-provider access.' -Severity 3 }
        catch { [Console]::Error.WriteLine('ESU detection logging also failed.') }
    }
    [Console]::Error.WriteLine('ESU detection failed. Check prerequisites, protected deployment files and licensing-provider access.')
    exit 2
}
