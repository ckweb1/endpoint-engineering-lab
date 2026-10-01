[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter()]
    [ValidateSet('Query', 'Set', 'Remove')]
    [string] $Mode = 'Query',

    [Parameter()]
    [ValidateSet('Recovery', 'DeprecatedAlias')]
    [string] $BridgeTarget = 'Recovery',

    [Parameter()]
    [bool] $EnablePointInTimeRestore = $true,

    [Parameter()]
    [ValidateRange(2048, 51200)]
    [int] $MaxDiskUsageMB = 10240,

    [Parameter()]
    [ValidateRange(1, 2147483647)]
    [int] $RestorePointFrequencyMinutes = 1440,

    [Parameter()]
    [ValidateRange(1, 4320)]
    [int] $RestorePointRetentionMinutes = 4320,

    [Parameter()]
    [switch] $KeepBridgeClass
)

$ErrorActionPreference = 'Stop'
$namespace = 'root/cimv2/mdm/dmmap'
$className = if ($BridgeTarget -eq 'Recovery') {
    'MDM_Recovery_PointInTimeRestore'
} else {
    'MDM_PointInTimeRestore'
}
$parentId = if ($BridgeTarget -eq 'Recovery') {
    './Vendor/MSFT/Recovery'
} else {
    './Vendor/MSFT'
}
$instanceId = 'PointInTimeRestore'
$mofCompiler = Join-Path $env:WINDIR 'System32\wbem\mofcomp.exe'
$mofPath = Join-Path $env:TEMP "$className.mof"
$uninstallMofPath = Join-Path $env:TEMP "${className}_Uninstall.mof"

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this lab probe from an elevated PowerShell session.'
}

$mof = @"
#pragma namespace("\\\\.\\root\\cimv2\\mdm\\dmmap")

[InPartition{"local-system"}: ToSubClass, dynamic: ToInstance, provider("DMWmiBridgeProv"): ToInstance]
class $className
{
    [key] string InstanceID;
    [key] string ParentID;
    [read: ToSubClass, write: ToSubClass] boolean EnablePointInTimeRestore;
    [read: ToSubClass, write: ToSubClass] sint32 SetMaxDiskUsage;
    [read: ToSubClass, write: ToSubClass] sint32 SetRestorePointFrequency;
    [read: ToSubClass, write: ToSubClass] sint32 SetRestorePointRetention;
};
"@

$uninstallMof = @"
#pragma namespace("\\\\.\\root\\cimv2\\mdm\\dmmap")
#pragma deleteclass("$className", nofail)
"@

function Invoke-MofCompiler {
    param([Parameter(Mandatory)][string] $Path)

    & $mofCompiler $Path
    if ($LASTEXITCODE -ne 0) {
        throw "mofcomp.exe failed for '$Path' with exit code $LASTEXITCODE."
    }
}

function Remove-BridgeClass {
    $uninstallMof | Set-Content -Path $uninstallMofPath -Encoding ascii
    Invoke-MofCompiler -Path $uninstallMofPath
    Write-Host "Removed experimental WMI class: $className"
}

if ($Mode -eq 'Remove') {
    Remove-BridgeClass
    return
}

$classWasPresent = $null -ne (Get-CimClass -Namespace $namespace -ClassName $className -ErrorAction SilentlyContinue)
if (-not $classWasPresent) {
    $mof | Set-Content -Path $mofPath -Encoding ascii
    Invoke-MofCompiler -Path $mofPath
    Write-Host "Registered experimental WMI class: $className"
}

try {
    $filter = "ParentID='$parentId' AND InstanceID='$instanceId'"
    Write-Host "Querying deprecated CSP URI: $parentId/$instanceId"
    $current = Get-CimInstance -Namespace $namespace -ClassName $className -Filter $filter

    if ($null -eq $current) {
        Write-Warning 'The bridge class loaded, but the CSP returned no instance.'
    } else {
        $current | Select-Object ParentID, InstanceID, EnablePointInTimeRestore,
            SetMaxDiskUsage, SetRestorePointFrequency, SetRestorePointRetention |
            Format-List
    }

    if ($Mode -eq 'Set') {
        $values = @{
            EnablePointInTimeRestore = $EnablePointInTimeRestore
            SetMaxDiskUsage = $MaxDiskUsageMB
            SetRestorePointFrequency = $RestorePointFrequencyMinutes
            SetRestorePointRetention = $RestorePointRetentionMinutes
        }

        if ($PSCmdlet.ShouldProcess(
            "$parentId/$instanceId",
            'Write PITR values through an experimental WMI-to-CSP mapping')) {
            if ($null -eq $current) {
                $values.ParentID = $parentId
                $values.InstanceID = $instanceId
                New-CimInstance -Namespace $namespace -ClassName $className -Property $values | Out-Null
            } else {
                Set-CimInstance -InputObject $current -Property $values | Out-Null
            }

            Write-Host 'Write completed. Reading values back:' -ForegroundColor Green
            Get-CimInstance -Namespace $namespace -ClassName $className -Filter $filter |
                Select-Object ParentID, InstanceID, EnablePointInTimeRestore,
                    SetMaxDiskUsage, SetRestorePointFrequency, SetRestorePointRetention |
                Format-List
        }
    }
} catch {
    Write-Error @"
The experimental class did not map successfully to the CSP.
Exception: $($_.Exception.Message)

This disproves or narrows the guessed MDM class-to-URI mapping. Check:
  C:\Windows\Logs\RecoveryCSP\RecoveryCSP.log
  C:\Windows\Logs\RemoteRemediationCSP\RemoteRemediationCSP.log
"@
} finally {
    if (-not $classWasPresent -and -not $KeepBridgeClass) {
        Remove-BridgeClass
    }
}