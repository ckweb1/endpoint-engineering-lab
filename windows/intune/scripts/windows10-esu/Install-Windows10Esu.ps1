#Requires -Version 5.1
<#
.SYNOPSIS
Installs and activates configured commercial Windows 10 ESU years.
.DESCRIPTION
Reads MAKs from a private file. Never supply a key on the command line.
Run as SYSTEM or an elevated administrator. See README.md before deployment.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string] $KeyFile,
    [string] $ConfigurationPath = (Join-Path $PSScriptRoot 'EsuDeployment.json'),
    [string] $InstallDirectory = (Join-Path $env:ProgramData 'EndpointEngineeringLab\Windows10Esu'),
    [string] $LogDirectory = (Join-Path $env:ProgramData 'Microsoft\IntuneManagementExtension\Logs')
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Windows10Esu.psm1') -Force -ErrorAction Stop
$logPath = Join-Path $LogDirectory 'Install-Windows10Esu.log'
try {
    $preview = -not $PSCmdlet.ShouldProcess('Local Windows 10 ESU licensing', 'Install configured years and activate online')
    $result = Invoke-EsuInstallation -KeyFile $KeyFile -ConfigurationPath $ConfigurationPath `
        -InstallDirectory $InstallDirectory -LogPath $logPath -WhatIf:$preview -Confirm:$false
    if ($result.Preview) { Write-Output 'Preview: no ESU license or deployment changes.' }
    else { Write-Output 'All configured ESU years are licensed.' }
    exit 0
} catch {
    $code = Get-EsuErrorCode -Record $_
    try { Write-EsuLog -Path $logPath -Message "Installation failed. Code=$code. See README troubleshooting." -Severity 3 }
    catch { [Console]::Error.WriteLine('ESU logging failed; installation was not reported as successful.') }
    [Console]::Error.WriteLine("ESU installation failed. Code=$code. See README troubleshooting.")
    exit 1
}
