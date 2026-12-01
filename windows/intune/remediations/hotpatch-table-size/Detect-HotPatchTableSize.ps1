#Requires -Version 5.1
<#
.SYNOPSIS
Detects the documented HotPatchTableSize workaround for KB5132043.
.DESCRIPTION
Reads configuration without modifying registry state. A REG_DWORD below 0x2000
(8192 decimal), or an optionally noncompliant missing value, needs remediation.
Exit 0 = configuration compliant/not applicable; 1 = remediation needed;
2 = inspection/logging error, not permission to remediate.
Writes append-only UTF-8 CMTrace logs. Registry compliance does not prove that
the workaround is active in the running kernel; a restart is required.
.PARAMETER LogDirectory
Local directory for the detection log. Created if necessary.
.PARAMETER TreatMissingAsNonCompliant
Preserves the original default: a missing value needs remediation.
.PARAMETER RequireHotpatchEnrollment
Optionally require the effective AllowRebootlessUpdates policy to equal DWORD 1.
This does not prove that KB5132043 is installed or that the device is affected.
.NOTES
Version: 1.1.0. Intune: SYSTEM, 64-bit PowerShell. No modules or network needed.
Assign only to approved affected devices. This script does not identify the KB.
#>
[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()][string]$LogDirectory = "$env:ProgramData\Microsoft\IntuneManagementExtension\Logs",
    [bool]$TreatMissingAsNonCompliant = $true,
    [switch]$RequireHotpatchEnrollment
)

$script:RegistryPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management'
$script:ValueName = 'HotPatchTableSize'
$script:MinimumValue = 0x2000
$script:TreatMissingAsNonCompliant = $TreatMissingAsNonCompliant
$script:RequireHotpatchEnrollment = $RequireHotpatchEnrollment.IsPresent
$script:HotpatchPolicyPath = 'HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\Update'
$script:HotpatchPolicyValue = 'AllowRebootlessUpdates'
$script:MarkerPath = 'HKLM:\SOFTWARE\HotPatchTableSizeRemediation'
$script:LogFile = Join-Path $LogDirectory 'Detect-HotPatchTableSize.log'

function Write-CMTraceLog {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Message, [ValidateRange(1, 3)][int]$Severity = 1)
    New-Item -Path (Split-Path $script:LogFile -Parent) -ItemType Directory -Force -ErrorAction Stop -WhatIf:$false -Confirm:$false | Out-Null
    $now = [DateTimeOffset]::UtcNow
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $safe = ($Message -replace '[\r\n]+', ' ').Replace(']LOG]!>', ']LOG] !>')
    $line = '<![LOG[{0}]LOG]!><time="{1}+000" date="{2}" component="HotPatchTableSize.Detection" context="" type="{3}" thread="{4}" file="Detect-HotPatchTableSize.ps1">' -f
        $safe, $now.ToString('HH:mm:ss.fff', $culture), $now.ToString('MM-dd-yyyy', $culture),
        $Severity, [Threading.Thread]::CurrentThread.ManagedThreadId
    [IO.File]::AppendAllText($script:LogFile, $line + [Environment]::NewLine, (New-Object Text.UTF8Encoding($false)))
}

function Assert-ExecutionContext {
    [CmdletBinding()]
    param()
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT -or -not [Environment]::Is64BitProcess) {
        throw 'Use 64-bit PowerShell on Windows; enable the Intune 64-bit PowerShell setting.'
    }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        if (-not $identity.IsSystem) {
            $principal = New-Object -TypeName Security.Principal.WindowsPrincipal -ArgumentList $identity
            if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
                throw 'Administrator or SYSTEM context required. Run PowerShell as administrator, or use Intune SYSTEM execution.'
            }
        }
    } finally { $identity.Dispose() }
}

function Get-HotPatchTableSize {
    [CmdletBinding()]
    [OutputType([Nullable[long]])]
    param([string]$Path = $script:RegistryPath, [string]$Name = $script:ValueName)
    $key = Get-Item -LiteralPath $Path -ErrorAction Stop
    try {
        if ($key.GetValueNames() -notcontains $Name) { return $null }
        if ($key.GetValueKind($Name) -ne [Microsoft.Win32.RegistryValueKind]::DWord) {
            throw "$Name must be REG_DWORD. Review the unexpected registry type; it will not be overwritten."
        }
        $value = $key.GetValue($Name)
        if ($value -isnot [int]) { throw "$Name did not return valid REG_DWORD data." }
        return ([long]$value) -band 0xFFFFFFFFL
    } finally { $key.Close() }
}

function Test-HotpatchEnrollment {
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    if (-not (Test-Path -LiteralPath $script:HotpatchPolicyPath -ErrorAction Stop)) { return $false }
    return ((Get-HotPatchTableSize -Path $script:HotpatchPolicyPath -Name $script:HotpatchPolicyValue) -eq 1)
}

function Get-RemediationMarker {
    [CmdletBinding()]
    param()
    if (-not (Test-Path -LiteralPath $script:MarkerPath -ErrorAction Stop)) { return $null }
    $marker = Get-ItemProperty -LiteralPath $script:MarkerPath -Name 'PreviousValue', 'RemediatedAtUtc' -ErrorAction Stop
    if ($marker.PreviousValue -isnot [string] -or $marker.PreviousValue -notmatch '^(NotSet|0x[0-9A-Fa-f]{1,8})$' -or
        $marker.RemediatedAtUtc -isnot [string]) { throw 'Invalid remediation marker; review its backup before continuing.' }
    $at = [DateTimeOffset]::ParseExact($marker.RemediatedAtUtc, 'o', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None)
    if ($at.Offset -ne [TimeSpan]::Zero) { throw 'Remediation marker timestamp must be UTC.' }
    [pscustomobject]@{ PreviousValue = $marker.PreviousValue; RemediatedAtUtc = $at }
}

function Test-RebootPending {
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    $marker = Get-RemediationMarker
    if ($null -eq $marker) { return $false }
    $lastBoot = (Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime
    if ($lastBoot -isnot [datetime]) { throw 'Windows did not return a valid last boot time.' }
    return ($lastBoot.ToUniversalTime() -lt $marker.RemediatedAtUtc.UtcDateTime)
}

function Invoke-Detection {
    [CmdletBinding()]
    [OutputType([object])]
    param()
    $code = 2
    $severity = 3
    try {
        Write-CMTraceLog -Message 'Starting detection. Version=1.1.0.'
        Assert-ExecutionContext
        if ($script:RequireHotpatchEnrollment -and -not (Test-HotpatchEnrollment)) {
            $message = 'Not applicable: effective hotpatch enrollment policy is not DWORD 1.'
            $code = 0
        } else {
            $current = Get-HotPatchTableSize
            if ($null -eq $current -and $script:TreatMissingAsNonCompliant) {
                $message = 'Non-compliant: HotPatchTableSize is missing; expected REG_DWORD >= 0x2000 (8192).'
                $code = 1
            } elseif ($null -eq $current) {
                $message = 'Compliant by configuration: missing HotPatchTableSize is tolerated.'
                $code = 0
            } elseif ($current -lt $script:MinimumValue) {
                $message = 'Non-compliant: HotPatchTableSize = 0x{0:X} ({0}); expected >= 0x2000 (8192).' -f $current
                $code = 1
            } else {
                $suffix = if (Test-RebootPending) { ' REBOOT PENDING; restart required.' } else { '' }
                $message = 'Compliant: HotPatchTableSize = 0x{0:X} ({0}).{1}' -f $current, $suffix
                $code = 0
            }
        }
        $severity = if ($code -eq 1) { 2 } else { 1 }
    } catch { $message = "Detection failed: $($_.Exception.Message)" }
    $message = $message -replace '[\r\n]+', ' '
    try { Write-CMTraceLog -Message "$message ExitCode=$code." -Severity $severity }
    catch {
        $message = "Logging failed: $($_.Exception.Message) Result: $message" -replace '[\r\n]+', ' '
        $code = 2
    }
    Write-Output $message
    return $code
}

if ($MyInvocation.InvocationName -ne '.') {
    $result = @(Invoke-Detection)
    $result | Select-Object -SkipLast 1 | Write-Output
    exit ([int]$result[-1])
}
