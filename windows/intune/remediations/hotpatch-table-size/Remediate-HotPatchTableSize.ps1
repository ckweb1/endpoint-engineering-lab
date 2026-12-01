#Requires -Version 5.1
<#
.SYNOPSIS
Applies the documented HotPatchTableSize workaround for KB5132043.
.DESCRIPTION
For approved affected devices only: writes REG_DWORD 0x2000 (8192 decimal) if
missing/lower, preserves higher DWORDs, and verifies the result. Wrong types
and read errors fail without overwriting the value. Requires 64-bit Windows.
Before a value write, persists and verifies a rollback marker. An existing
valid PreviousValue is retained, including across policy-induced drift.
No automatic restart, rollback, module installation or network operation.
Exit 0 = verified/no change or explicitly reported preview/operator skip;
exit 1 = error, including any logging or marker failure.
.PARAMETER LogDirectory
Local CMTrace directory, created if needed. Logs are appended as UTF-8 without
BOM. WhatIf still writes logs but changes no registry value or marker.
.EXAMPLE
.\Remediate-HotPatchTableSize.ps1 -WhatIf
.NOTES
Version: 1.1.0. Intune: SYSTEM, 64-bit PowerShell.
A restart is required after a real change. Registry compliance is not proof
that the running kernel has applied the workaround. See README for rollback.
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param([ValidateNotNullOrEmpty()][string]$LogDirectory = "$env:ProgramData\Microsoft\IntuneManagementExtension\Logs")

$script:RegistryPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management'
$script:ValueName = 'HotPatchTableSize'
$script:TargetValue = 0x2000
$script:MarkerPath = 'HKLM:\SOFTWARE\HotPatchTableSizeRemediation'
$script:LogFile = Join-Path $LogDirectory 'Remediate-HotPatchTableSize.log'

function Write-CMTraceLog {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Message, [ValidateRange(1, 3)][int]$Severity = 1)
    New-Item -Path (Split-Path $script:LogFile -Parent) -ItemType Directory -Force -ErrorAction Stop -WhatIf:$false -Confirm:$false | Out-Null
    $now = [DateTimeOffset]::UtcNow
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $safe = ($Message -replace '[\r\n]+', ' ').Replace(']LOG]!>', ']LOG] !>')
    $line = '<![LOG[{0}]LOG]!><time="{1}+000" date="{2}" component="HotPatchTableSize.Remediation" context="" type="{3}" thread="{4}" file="Remediate-HotPatchTableSize.ps1">' -f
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

function Set-RemediationMarker {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([AllowNull()][Nullable[long]]$PreviousValue)
    $existing = Get-RemediationMarker
    $previous = if ($existing) { $existing.PreviousValue }
        elseif ($null -eq $PreviousValue) { 'NotSet' } else { '0x{0:X}' -f $PreviousValue }
    $at = [DateTimeOffset]::UtcNow
    if ($PSCmdlet.ShouldProcess($script:MarkerPath, 'Persist and verify pre-change rollback marker')) {
        if (-not $existing) {
            New-Item -Path $script:MarkerPath -Force -ErrorAction Stop | Out-Null
            New-ItemProperty -LiteralPath $script:MarkerPath -Name 'PreviousValue' -PropertyType String -Value $previous -Force -ErrorAction Stop | Out-Null
        }
        New-ItemProperty -LiteralPath $script:MarkerPath -Name 'RemediatedAtUtc' -PropertyType String `
            -Value ($at.ToString('o', [Globalization.CultureInfo]::InvariantCulture)) -Force -ErrorAction Stop | Out-Null
        $saved = Get-RemediationMarker
        if ($null -eq $saved -or $saved.PreviousValue -cne $previous -or $saved.RemediatedAtUtc -ne $at) {
            throw 'Rollback marker read-back verification failed; HotPatchTableSize has not been written.'
        }
    }
}

function Set-HotPatchTableSize {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([bool])]
    param()
    $current = Get-HotPatchTableSize
    if ($null -ne $current -and $current -ge $script:TargetValue) { return $false }
    if ($PSCmdlet.ShouldProcess("$script:RegistryPath\$script:ValueName", 'Set REG_DWORD to 0x2000 (8192)')) {
        New-ItemProperty -LiteralPath $script:RegistryPath -Name $script:ValueName -PropertyType DWord `
            -Value $script:TargetValue -Force -ErrorAction Stop | Out-Null
        return $true
    }
    return $false
}

function Invoke-Remediation {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType([object])]
    param()
    $code = 1
    $severity = 3
    try {
        Write-CMTraceLog -Message 'Starting remediation. Version=1.1.0.'
        Assert-ExecutionContext
        $before = Get-HotPatchTableSize
        if ($null -ne $before -and $before -ge $script:TargetValue) {
            $message = 'No change: REG_DWORD HotPatchTableSize = 0x{0:X} ({0}) is already >= 0x2000 (8192).' -f $before
        } elseif ($PSCmdlet.ShouldProcess("$script:RegistryPath\$script:ValueName", 'Back up original state and apply the HotPatchTableSize workaround')) {
            Set-RemediationMarker -PreviousValue $before -Confirm:$false
            Write-CMTraceLog -Message 'Pre-change rollback marker persisted and verified.'
            $changed = Set-HotPatchTableSize -Confirm:$false
            $after = Get-HotPatchTableSize
            if ($null -eq $after -or $after -lt $script:TargetValue) {
                throw 'Verification failed: expected REG_DWORD >= 0x2000 (8192). Check for a conflicting policy.'
            }
            $message = if ($changed) { 'Remediated: REG_DWORD HotPatchTableSize verified >= 0x2000 (8192). RESTART REQUIRED.' }
                else { 'No write: a compliant DWORD appeared during remediation. Restart status requires review.' }
        } else {
            $message = if ($WhatIfPreference) { 'Preview only: would back up and set REG_DWORD 0x2000 (8192); no registry changes.' }
                else { 'Remediation skipped by operator; no registry changes.' }
        }
        $code = 0
        $severity = 1
    } catch { $message = "Remediation failed: $($_.Exception.Message)" }
    $message = $message -replace '[\r\n]+', ' '
    try { Write-CMTraceLog -Message "$message ExitCode=$code." -Severity $severity }
    catch {
        $message = "Logging failed: $($_.Exception.Message) Result: $message" -replace '[\r\n]+', ' '
        $code = 1
    }
    Write-Output $message
    return $code
}

if ($MyInvocation.InvocationName -ne '.') {
    $invokeParameters = @{}
    foreach ($name in 'WhatIf', 'Confirm') {
        if ($PSBoundParameters.ContainsKey($name)) { $invokeParameters[$name] = $PSBoundParameters[$name] }
    }
    $result = @(Invoke-Remediation @invokeParameters)
    $result | Select-Object -SkipLast 1 | Write-Output
    exit ([int]$result[-1])
}
