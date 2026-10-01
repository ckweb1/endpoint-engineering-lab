[CmdletBinding()]
param(
    [Parameter()]
    [ValidateRange(0, 2147483647)]
    [int] $InterfaceVersion = 2,

    [Parameter()]
    [switch] $DumpVtable
)

$ErrorActionPreference = 'Stop'
$pitrDll = Join-Path $env:WINDIR 'System32\OOBE\PITR.dll'
if (-not (Test-Path $pitrDll)) {
    throw "PITR.dll not found at '$pitrDll'."
}

$source = @'
using System;
using System.Runtime.InteropServices;

public static class PitrNative
{
    [DllImport("C:\\Windows\\System32\\OOBE\\PITR.dll",
        EntryPoint = "GetPITRInterface_Internal",
        CallingConvention = CallingConvention.Winapi)]
    public static extern int GetPITRInterface(IntPtr context, int version, out IntPtr pitr);

    [DllImport("C:\\Windows\\System32\\OOBE\\PITR.dll",
        EntryPoint = "GetSettingsInterface_Internal",
        CallingConvention = CallingConvention.Winapi)]
    public static extern int GetSettingsInterface(IntPtr pitr, int version, out IntPtr settings);
}
'@

Add-Type -TypeDefinition $source -Language CSharp

$pitr = [IntPtr]::Zero
$pitrHresult = [PitrNative]::GetPITRInterface([IntPtr]::Zero, 1, [ref] $pitr)
$unsignedPitrHresult = [BitConverter]::ToUInt32([BitConverter]::GetBytes([int] $pitrHresult), 0)
Write-Host ('GetPITRInterface_Internal(version=1) returned HRESULT 0x{0:X8}, pointer 0x{1:X}' -f
    $unsignedPitrHresult, $pitr.ToInt64())

if ($pitrHresult -lt 0 -or $pitr -eq [IntPtr]::Zero) {
    exit 1
}

$settings = [IntPtr]::Zero
$hresult = [PitrNative]::GetSettingsInterface($pitr, $InterfaceVersion, [ref] $settings)
$unsignedHresult = [BitConverter]::ToUInt32([BitConverter]::GetBytes([int] $hresult), 0)
Write-Host ('GetSettingsInterface_Internal(version={0}) returned HRESULT 0x{1:X8}, pointer 0x{2:X}' -f
    $InterfaceVersion, $unsignedHresult, $settings.ToInt64())

if ($DumpVtable -and $settings -ne [IntPtr]::Zero) {
    $module = (Get-Process -Id $PID).Modules |
        Where-Object ModuleName -eq 'PITR.dll' |
        Select-Object -First 1
    $moduleStart = $module.BaseAddress.ToInt64()
    $moduleEnd = $moduleStart + $module.ModuleMemorySize
    $vtable = [Runtime.InteropServices.Marshal]::ReadIntPtr($settings)

    Write-Host ('PITR.dll base 0x{0:X}, VTable 0x{1:X}' -f $moduleStart, $vtable.ToInt64())
    for ($slot = 0; $slot -lt 24; $slot++) {
        $function = [Runtime.InteropServices.Marshal]::ReadIntPtr($vtable, $slot * [IntPtr]::Size)
        $address = $function.ToInt64()
        if ($address -lt $moduleStart -or $address -ge $moduleEnd) {
            Write-Host ('Slot {0,2}: 0x{1:X} (outside PITR.dll; stopping)' -f $slot, $address)
            break
        }

        $bytes = New-Object byte[] 24
        [Runtime.InteropServices.Marshal]::Copy($function, $bytes, 0, $bytes.Length)
        Write-Host ('Slot {0,2}: RVA 0x{1:X6}  {2}' -f
            $slot, ($address - $moduleStart), (($bytes | ForEach-Object { $_.ToString('X2') }) -join ' '))
    }
}

if ($settings -ne [IntPtr]::Zero) {
    [void][Runtime.InteropServices.Marshal]::Release($settings)
    Write-Host 'Released the returned interface without invoking any methods.' -ForegroundColor Green
}

[void][Runtime.InteropServices.Marshal]::Release($pitr)
Write-Host 'Released the PITR base interface.' -ForegroundColor Green

if ($hresult -lt 0) {
    exit 1
}