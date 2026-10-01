# -----------------------------------------------------------------------------
# File: Generate-PITR-PPKG.ps1
# Adapted from: Generate-AAD-PPKG.ps1 by Michael Niehaus (https://oofhours.com)
#
# Description:
# A sample script to generate a provisioning package (.ppkg) that configures
# Windows 11 Point-in-Time Restore (PITR) via the Recovery CSP customization
# path used by Windows Configuration Designer (WCD) / ICD.exe.
#
# IMPORTANT / UNVERIFIED:
# As of ADK 10.1.28000.1 (November 2025 - the latest publicly available ADK
# release at time of writing; no separate Windows 11 26H2 ADK exists yet),
# the "Recovery" node used below is NOT present in the WCD provisioning
# catalogs (Microsoft-Common-Provisioning.dat / Microsoft-Desktop-Provisioning.dat).
# This was confirmed by loading both catalog hives and enumerating all
# top-level nodes - no "Recovery" entry exists today.
#
# Practical implication: ICD.exe may fail to build the package, or may build
# it while silently ignoring/dropping the unrecognized customization, since
# there is no matching schema entry. Treat this script as a ready-to-retest
# skeleton - re-run once a newer ADK (post-26H2) is released, or if Microsoft
# confirms provisioning-package support for the Recovery CSP.
#
# The documented, currently supported management path for PITR remains the
# Recovery CSP via MDM (e.g. Intune Custom OMA-URI):
#   ./Device/Vendor/MSFT/Recovery/PointInTimeRestore/EnablePointInTimeRestore
#   ./Device/Vendor/MSFT/Recovery/PointInTimeRestore/SetMaxDiskUsage
#   ./Device/Vendor/MSFT/Recovery/PointInTimeRestore/SetRestorePointFrequency
#   ./Device/Vendor/MSFT/Recovery/PointInTimeRestore/SetRestorePointRetention
#
# Provided as-is with no support/warranty. Test only in an isolated lab
# environment. Do not deploy to production devices.
# -----------------------------------------------------------------------------

[CmdletBinding()]
param(
    [Parameter(Mandatory=$False,ValueFromPipelineByPropertyName=$True,Position=0)]
    [String] $FileName = "PITR-PointInTimeRestore-$((Get-Date).ToString("yyyy-MM-dd-hh-mm-ss"))",

    [Parameter(Mandatory=$False)]
    [bool] $EnablePointInTimeRestore = $true,

    # CSP-supported range: 2048-51200 MB
    [Parameter(Mandatory=$False)]
    [ValidateRange(2048, 51200)]
    [int] $MaxDiskUsageMB = 10240,

    # Minutes. 1440 = 24 hours (once daily)
    [Parameter(Mandatory=$False)]
    [ValidateRange(1, 2147483647)]
    [int] $RestorePointFrequencyMinutes = 1440,

    # Minutes. 4320 = 72 hours (Microsoft product documentation describes
    # 72 hours as the maximum supported retention window)
    [Parameter(Mandatory=$False)]
    [ValidateRange(1, 2147483647)]
    [int] $RestorePointRetentionMinutes = 4320,

    # Explicit output directory for the generated .xml and .ppkg files.
    # Defaults to a "PITR-PPKG" subfolder next to this script, so output
    # location never depends on the current working directory at invocation.
    [Parameter(Mandatory=$False)]
    [String] $OutputPath = (Join-Path $PSScriptRoot "PITR-PPKG")
)

# Ensure output directory exists
if (-not (Test-Path $OutputPath)) {
    New-Item -Path $OutputPath -ItemType Directory -Force | Out-Null
}
Write-Host "Output directory: $OutputPath"

$xmlFilePath = Join-Path $OutputPath "$FileName.xml"
$ppkgFilePath = Join-Path $OutputPath "$FileName.ppkg"

# Generate the customizations xml file
$enableValue = if ($EnablePointInTimeRestore) { "true" } else { "false" }

$xml = @"
<?xml version="1.0" encoding="utf-8"?>
<WindowsCustomizations>
  <PackageConfig xmlns="urn:schemas-Microsoft-com:Windows-ICD-Package-Config.v1.0">
    <ID>{$((New-Guid).Guid)}</ID>
    <Name>$FileName</Name>
    <Version>1.0</Version>
    <OwnerType>ITAdmin</OwnerType>
    <Rank>0</Rank>
    <Notes></Notes>
  </PackageConfig>
  <Settings xmlns="urn:schemas-microsoft-com:windows-provisioning">
    <Customizations>
      <Common>
        <Recovery>
          <PointInTimeRestore>
            <EnablePointInTimeRestore>$enableValue</EnablePointInTimeRestore>
            <SetMaxDiskUsage>$MaxDiskUsageMB</SetMaxDiskUsage>
            <SetRestorePointFrequency>$RestorePointFrequencyMinutes</SetRestorePointFrequency>
            <SetRestorePointRetention>$RestorePointRetentionMinutes</SetRestorePointRetention>
          </PointInTimeRestore>
        </Recovery>
      </Common>
    </Customizations>
  </Settings>
</WindowsCustomizations>
"@
$xml | Out-File $xmlFilePath -Encoding UTF8 -Force

Write-Host "Customizations XML written to: $xmlFilePath"

# Find the ADK and ICD.exe
if (Test-Path "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows Kits\Installed Roots") {
    $kitsRoot = Get-ItemPropertyValue -Path "HKLM:\Software\WOW6432Node\Microsoft\Windows Kits\Installed Roots" -Name KitsRoot10
} elseif (Test-Path "HKLM:\SOFTWARE\Microsoft\Windows Kits\Installed Roots") {
    $kitsRoot = Get-ItemPropertyValue -Path "HKLM:\Software\Microsoft\Windows Kits\Installed Roots" -Name KitsRoot10
} else {
    Write-Error "ADK is not installed."
    return
}
$icdExe = "$kitsRoot\Assessment and Deployment Kit\Imaging and Configuration Designer\x86\ICD.exe"
if (-not (Test-Path $icdExe)) {
    Write-Error "ICD.exe not found."
    return
}

# Generate the PPKG
#
# NOTE: ICD.exe is invoked via cmd.exe /c rather than PowerShell's native "&"
# call operator. PowerShell's native-command argument marshaling does not
# reliably preserve quotes around "/Param:value with spaces"-style arguments
# (confirmed by testing: paths containing spaces, e.g. under
# "OneDrive - Microsoft", cause ICD.exe to report ">>Command-line has too
# many parameters" even when quoted with & "$icdExe" /Param:"$value").
# Building the full command line as a single string and running it through
# cmd.exe /c reproduces exactly what a normal cmd/batch invocation would do
# and avoids this PowerShell argument-passing quirk.
Write-Host "Building provisioning package with: $icdExe"
$cmdLine = '"{0}" /Build-ProvisioningPackage /CustomizationXML:"{1}" /PackagePath:"{2}" +Overwrite' -f $icdExe, $xmlFilePath, $ppkgFilePath
cmd.exe /c $cmdLine

if ($LASTEXITCODE -eq 0) {
    Write-Host "PPKG built successfully: $ppkgFilePath" -ForegroundColor Green
} else {
    Write-Warning "ICD.exe returned exit code $LASTEXITCODE. This is expected if the 'Recovery' customization node is not present in the currently installed ADK's provisioning catalog (confirmed missing as of ADK 10.1.28000.1 / November 2025)."
}
