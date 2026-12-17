#requires -Version 5.1
<#
.SYNOPSIS
    Exports standalone Win32 and Intune Remediations scripts without running them.
.PARAMETER OutputDirectory
    New directory outside the source topic for the five generated scripts.
.EXAMPLE
    .\Export-M365ActivationDeployment.ps1 -OutputDirectory "$env:TEMP\M365Activation-Package"
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param([Parameter(Mandatory)][string]$OutputDirectory)

$ErrorActionPreference = 'Stop'
$target = [IO.Path]::GetFullPath($OutputDirectory)
if (Test-Path -LiteralPath $target) { throw 'OutputDirectory must not already exist. Use a new directory to avoid mixing package revisions.' }
$common = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'M365Activation.Common.ps1') -Raw
$entry = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'Invoke-M365ActivationDeployment.ps1') -Raw
$include = '. (Join-Path $PSScriptRoot ''M365Activation.Common.ps1'')'
$defaultMode = '[string]$Mode = ''Repair'''
if ($entry.Split(@($include), [StringSplitOptions]::None).Count -ne 2 -or
    $entry.Split(@($defaultMode), [StringSplitOptions]::None).Count -ne 2) {
    throw 'The deployment entry point changed; update the export template before packaging.'
}
$exports = [ordered]@{
    'Install-M365Activation.ps1' = 'Repair'
    'Uninstall-M365Activation.ps1' = 'Restore'
    'Detect-M365ActivationApp.ps1' = 'DetectApp'
    'Detect-M365ActivationRemediation.ps1' = 'DetectRemediation'
    'Remediate-M365Activation.ps1' = 'Repair'
}
$scripts = @{}
foreach ($file in $exports.Keys) {
    $text = $entry.Replace($defaultMode, "[string]`$Mode = '$($exports[$file])'").Replace($include, $common)
    $tokens = $null
    $errors = $null
    $null = [Management.Automation.Language.Parser]::ParseInput($text, [ref]$tokens, [ref]$errors)
    if ($errors.Count -gt 0) { throw "Generated script has invalid syntax: $file." }
    $scripts[$file] = $text
}
if ($PSCmdlet.ShouldProcess($target, 'Export five standalone Intune deployment scripts')) {
    $null = New-Item -Path $target -ItemType Directory -ErrorAction Stop
    foreach ($file in $exports.Keys) {
        $path = Join-Path $target $file
        [IO.File]::WriteAllText($path, $scripts[$file], [Text.UTF8Encoding]::new($true))
        Get-Item -LiteralPath $path | Select-Object Name, FullName
    }
}
