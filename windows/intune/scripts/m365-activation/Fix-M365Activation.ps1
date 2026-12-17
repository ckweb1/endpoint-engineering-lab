#requires -Version 5.1
<#
.SYNOPSIS
    Diagnoses Office sign-in issues and optionally backs up per-user identity caches.
.DESCRIPTION
    Intended for manual use by the affected interactive user, not SYSTEM or an
    unattended Intune remediation. Updates Office before resetting caches when
    the installed build is not confirmed fixed. Never changes the update channel.
    Cache resets affect other Microsoft applications and can require MFA.

    The build reference is a snapshot for incident MO1588495, not a guarantee
    that every activation problem has that cause. Unlisted builds remain unknown.
    Verify the incident and supported fix in Microsoft 365 Service health.

    Writes a local CMTrace-compatible log only during a real operation.
    CheckOnly and WhatIf do not create logs or change application/cache state.
.PARAMETER CheckOnly
    Reports Office version, channel and selected device join/PRT fields.
.PARAMETER TriggerUpdate
    Requests an Office update if the build is not confirmed fixed, then exits.
    Wait for the update to finish before running the repair again.
.PARAMETER Force
    Skips the save-work prompt and permits force-stopping this user's Office,
    Teams and OneDrive processes in the current session. Unsaved work can be lost.
.PARAMETER Restore
    Restores the latest available backup of each cache. Preserves displaced caches.
.EXAMPLE
    .\Fix-M365Activation.ps1 -CheckOnly
.EXAMPLE
    .\Fix-M365Activation.ps1 -WhatIf
.EXAMPLE
    .\Fix-M365Activation.ps1 -TriggerUpdate
.EXAMPLE
    .\Fix-M365Activation.ps1 -Restore
#>
[CmdletBinding(SupportsShouldProcess = $true, DefaultParameterSetName = 'Repair')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Check')]
    [switch]$CheckOnly,
    [Parameter(ParameterSetName = 'Repair')]
    [switch]$TriggerUpdate,
    [Parameter(ParameterSetName = 'Repair')]
    [Parameter(ParameterSetName = 'Restore')]
    [switch]$Force,
    [Parameter(Mandatory, ParameterSetName = 'Restore')]
    [switch]$Restore
)

$ErrorActionPreference = 'Stop'
$stamp = '{0}_{1}' -f (Get-Date -Format 'yyyyMMdd_HHmmss_fff'), ([guid]::NewGuid().ToString('N').Substring(0, 8))
$script:LogFile = Join-Path $env:TEMP "M365-ActivationFix_$stamp.log"
$script:LogToFile = $false
$MsLocal = Join-Path $env:LOCALAPPDATA 'Microsoft'
$CacheFolders = @('OneAuth', 'IdentityCache')
$FixedBuilds = @{
    20625 = @{ Version = '2611'; MinRevision = 20232 }
    20527 = @{ Version = '2610'; MinRevision = 20288 }
    20430 = @{ Version = '2609'; MinRevision = 20340 }
    20326 = @{ Version = '2608'; MinRevision = 20468 }
    17932 = @{ Version = 'LTSC 2024'; MinRevision = 21222 }
}
$Channels = @{
    '492350f6-3a01-4f97-b9c0-c7c6ddf67d60' = 'Current Channel'
    '64256afe-f5d9-4f86-8936-8840a6a4f5be' = 'Current Channel (Preview)'
    '55336b82-a18d-4dd6-b5f6-9e5095c314a6' = 'Monthly Enterprise Channel'
    '7ffbc6bf-bc32-4f92-8982-f9dd17fd3114' = 'Semi-Annual Enterprise Channel'
    'b8f9b850-328d-4355-9145-c59439a0c4cf' = 'Semi-Annual Enterprise Channel (Preview)'
    '5030841d-c919-4594-8d2d-84ae4f96e58e' = 'Office LTSC 2021'
    '7983bac0-e531-40cf-be00-fd24fe66619c' = 'Office LTSC 2024'
}
$OfficeProcesses = @(
    'WINWORD', 'EXCEL', 'POWERPNT', 'OUTLOOK', 'olk', 'ONENOTE', 'MSACCESS',
    'MSPUB', 'VISIO', 'WINPROJ', 'lync', 'ms-teams', 'Teams', 'OneDrive'
)

function Write-ActivationLog {
    param([string]$Message, [ValidateSet(1, 2, 3)][int]$Severity = 1)
    Write-Information -MessageData $Message -InformationAction Continue
    if ($script:LogToFile) {
        $now = Get-Date
        $safeMessage = $Message.Replace("`r", ' ').Replace("`n", ' ').Replace(']LOG]!>', '] LOG]!>')
        $entry = '<![LOG[{0}]LOG]!><time="{1}" date="{2}" component="M365Activation" context="" type="{3}" thread="{4}" file="">' -f
            $safeMessage, $now.ToString('HH:mm:ss.fff'), $now.ToString('MM-dd-yyyy'), $Severity, $PID
        Add-Content -LiteralPath $script:LogFile -Value $entry -Encoding UTF8 -ErrorAction Stop
    }
}

function Get-OfficeC2RInfo {
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey(
        [Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64
    )
    $configuration = $null
    try {
        $configuration = $base.OpenSubKey('SOFTWARE\Microsoft\Office\ClickToRun\Configuration')
        if ($null -eq $configuration) { return $null }
        $version = $null
        if (-not [version]::TryParse([string]$configuration.GetValue('VersionToReport'), [ref]$version)) {
            throw 'Click-to-Run reported an invalid Office version.'
        }
        $channel = 'Unknown'
        foreach ($name in @('UpdateChannel', 'CDNBaseUrl')) {
            $value = [string]$configuration.GetValue($name)
            if ($value) {
                $channelId = ($value.TrimEnd('/') -split '/')[-1].ToLowerInvariant()
                if ($Channels.ContainsKey($channelId)) { $channel = $Channels[$channelId] }
                break
            }
        }
        [pscustomobject]@{
            Version = $version
            Channel = $channel
            Platform = [string]$configuration.GetValue('Platform')
        }
    }
    finally {
        if ($null -ne $configuration) { $configuration.Dispose() }
        $base.Dispose()
    }
}

function Get-FixState {
    param([version]$Version)
    if ($Version.Major -eq 16 -and $Version.Minor -eq 0 -and $FixedBuilds.ContainsKey($Version.Build)) {
        $reference = $FixedBuilds[$Version.Build]
        $fixed = $Version.Revision -ge $reference.MinRevision
        return [pscustomobject]@{
            Fixed = $fixed
            Text = "Version $($reference.Version); reference minimum 16.0.$($Version.Build).$($reference.MinRevision); fixed=$fixed"
        }
    }
    [pscustomobject]@{ Fixed = $null; Text = 'Build not in the incident reference; verify before resetting caches.' }
}

function Get-DsregValue {
    param([string[]]$Lines, [string]$Name)
    $match = $Lines | Select-String -Pattern ('^\s*{0}\s*:\s*(.+)$' -f [regex]::Escape($Name)) |
        Select-Object -First 1
    if ($match) { return $match.Matches[0].Groups[1].Value.Trim() }
    return 'not reported'
}

function Get-DeviceJoinState {
    $dsregPath = Join-Path $env:SystemRoot 'System32\dsregcmd.exe'
    if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
        $dsregPath = Join-Path $env:SystemRoot 'Sysnative\dsregcmd.exe'
    }
    $lines = & $dsregPath /status 2>&1
    if ($LASTEXITCODE -ne 0) { throw "dsregcmd failed with exit code $LASTEXITCODE; caches are unchanged." }
    $state = [ordered]@{}
    foreach ($name in @('AzureAdJoined', 'DomainJoined', 'WorkplaceJoined', 'AzureAdPrt')) {
        $state[$name] = Get-DsregValue -Lines $lines -Name $name
    }
    return [pscustomobject]$state
}

function Get-OfficeProcess {
    $processes = Get-CimInstance -ClassName Win32_Process -Filter "SessionId = $script:CurrentSessionId" `
        -Property ProcessId, Name, SessionId -ErrorAction Stop
    foreach ($process in $processes) {
        if ($process.SessionId -ne $script:CurrentSessionId -or
            [IO.Path]::GetFileNameWithoutExtension($process.Name) -notin $OfficeProcesses) { continue }
        $owner = Invoke-CimMethod -InputObject $process -MethodName GetOwnerSid -ErrorAction Stop
        if ($owner.ReturnValue -ne 0) {
            throw "Cannot validate the owner of process $($process.ProcessId); no cache changes will be made."
        }
        if ($owner.Sid -eq $script:CurrentUserSid) { $process }
    }
}

function Stop-OfficeApplication {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([bool])]
    param([switch]$Force)
    $running = @(Get-OfficeProcess)
    if ($running.Count -eq 0) { return $true }
    if (-not $PSCmdlet.ShouldProcess('Current-user Office, Teams and OneDrive processes', 'Close applications')) {
        return [bool]$WhatIfPreference
    }
    foreach ($process in $running) {
        try {
            $nativeProcess = Get-Process -Id $process.ProcessId -ErrorAction Stop
            $null = $nativeProcess.CloseMainWindow()
        }
        catch {
            Write-ActivationLog -Severity 2 -Message "Graceful close failed for process $($process.ProcessId): $($_.Exception.Message)"
        }
    }
    Start-Sleep -Seconds 10
    $remaining = @(Get-OfficeProcess)
    if ($remaining.Count -gt 0 -and $Force) {
        foreach ($process in $remaining) {
            Stop-Process -Id $process.ProcessId -Force -ErrorAction Stop
        }
        Start-Sleep -Seconds 2
        $remaining = @(Get-OfficeProcess)
    }
    if ($remaining.Count -gt 0) {
        throw 'Applications are still running. Save and close them manually, then retry. Force-stopping requires -Force.'
    }
    return $true
}

function Rename-CacheFolder {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([ValidateSet('OneAuth', 'IdentityCache')][string]$Name)
    $path = Join-Path $MsLocal $Name
    if (-not (Test-Path -LiteralPath $path -PathType Container)) {
        Write-ActivationLog -Message "$Name is not present; no reset needed."
        return
    }
    $newName = "$Name.old_$stamp"
    if (-not $PSCmdlet.ShouldProcess($path, "Rename to $newName")) { return }
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            Rename-Item -LiteralPath $path -NewName $newName -ErrorAction Stop
            return [pscustomobject]@{ Name = $Name; OriginalPath = $path; BackupPath = (Join-Path $MsLocal $newName) }
        }
        catch {
            if ($attempt -eq 3) { throw }
            Write-ActivationLog -Severity 2 -Message "Cache rename attempt $attempt failed: $($_.Exception.Message)"
            Start-Sleep -Seconds 3
        }
    }
}

function Get-CacheBackup {
    param([ValidateSet('OneAuth', 'IdentityCache')][string]$Name)
    if (-not (Test-Path -LiteralPath $MsLocal -PathType Container)) { return }
    Get-ChildItem -LiteralPath $MsLocal -Directory -Force -ErrorAction Stop |
        Where-Object { $_.Name -like "$Name.old_*" } |
        Sort-Object Name -Descending | Select-Object -First 1
}

function Restore-CacheFolder {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([bool])]
    param([ValidateSet('OneAuth', 'IdentityCache')][string]$Name)
    $backup = Get-CacheBackup -Name $Name
    if ($null -eq $backup) {
        Write-ActivationLog -Severity 2 -Message "No backup of $Name exists; this cache is unchanged."
        return
    }
    $path = Join-Path $MsLocal $Name
    if (-not $PSCmdlet.ShouldProcess($path, "Restore from $($backup.Name)")) { return }
    $displacedPath = $null
    if (Test-Path -LiteralPath $path) {
        $displacedName = "$Name.replaced_$stamp"
        Rename-Item -LiteralPath $path -NewName $displacedName -ErrorAction Stop
        $displacedPath = Join-Path $MsLocal $displacedName
    }
    try {
        Rename-Item -LiteralPath $backup.FullName -NewName $Name -ErrorAction Stop
    }
    catch {
        $restoreError = $_
        if ($null -ne $displacedPath) {
            try {
                Rename-Item -LiteralPath $displacedPath -NewName $Name -ErrorAction Stop
            }
            catch {
                throw "Restore failed: $($restoreError.Exception.Message). Recovery also failed: $($_.Exception.Message). Preserved cache: $displacedPath"
            }
        }
        throw $restoreError
    }
    Write-ActivationLog -Message "Restored $Name. Any displaced current cache has been preserved."
    return $true
}

function Reset-ActivationCache {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()
    if (-not $PSCmdlet.ShouldProcess('OneAuth and IdentityCache', 'Back up identity caches')) { return }
    $completed = @()
    try {
        foreach ($name in $CacheFolders) {
            $change = Rename-CacheFolder -Name $name -Confirm:$false
            if ($null -ne $change) { $completed += $change }
        }
    }
    catch {
        $resetError = $_
        $rollbackErrors = @()
        for ($index = $completed.Count - 1; $index -ge 0; $index--) {
            $change = $completed[$index]
            try {
                if (Test-Path -LiteralPath $change.OriginalPath) { throw 'The original cache path has been recreated; refusing to overwrite it.' }
                Rename-Item -LiteralPath $change.BackupPath -NewName $change.Name -ErrorAction Stop
            }
            catch {
                $rollbackErrors += "$($change.Name): $($_.Exception.Message)"
            }
        }
        if ($rollbackErrors.Count -gt 0) {
            throw "Cache reset failed: $($resetError.Exception.Message). Rollback incomplete: $($rollbackErrors -join '; '). Backups are retained."
        }
        throw $resetError
    }
    return $completed.Count
}

function Invoke-ActivationRepair {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [switch]$CheckOnly,
        [switch]$TriggerUpdate,
        [switch]$Force,
        [switch]$Restore
    )
    $script:LogToFile = -not ($CheckOnly -or $WhatIfPreference)
    $office = $null
    if (-not $Restore) {
        $office = Get-OfficeC2RInfo
        if ($null -eq $office) { throw 'No Click-to-Run Office installation was found; caches are unchanged.' }
        Write-ActivationLog -Message "Office $($office.Version); channel $($office.Channel); platform $($office.Platform)."
        $fix = Get-FixState -Version $office.Version
        Write-ActivationLog -Message $fix.Text
        $joinState = Get-DeviceJoinState
        foreach ($property in $joinState.PSObject.Properties) {
            Write-ActivationLog -Message ('{0}: {1}' -f $property.Name, $property.Value)
        }
        if ($CheckOnly) { return }
        if ($fix.Fixed -ne $true) {
            if (-not $TriggerUpdate) {
                throw 'Office is not confirmed fixed. Update Office or verify the incident reference before resetting caches. Use -TriggerUpdate to request an update.'
            }
            $commonFiles = [Environment]::GetEnvironmentVariable('CommonProgramW6432')
            if (-not $commonFiles) { $commonFiles = $env:CommonProgramFiles }
            $client = Join-Path $commonFiles 'microsoft shared\ClickToRun\OfficeC2RClient.exe'
            if (-not (Test-Path -LiteralPath $client -PathType Leaf)) { throw 'OfficeC2RClient.exe was not found; request an update through your administrator.' }
            if ($PSCmdlet.ShouldProcess('Microsoft 365 Apps', 'Request an update using the configured update channel')) {
                Start-Process -FilePath $client -ArgumentList '/update user displaylevel=true' -ErrorAction Stop
                Write-ActivationLog -Message 'Update requested, not confirmed installed. Wait for completion before rerunning the repair.'
            }
            return
        }
    }
    if ($Restore) {
        $available = @($CacheFolders | ForEach-Object { Get-CacheBackup -Name $_ })
        if ($available.Count -eq 0) { throw 'No cache backups exist; no applications or caches have been changed.' }
    }
    else {
        $available = @($CacheFolders | Where-Object { Test-Path -LiteralPath (Join-Path $MsLocal $_) -PathType Container })
        if ($available.Count -eq 0) {
            Write-ActivationLog -Message 'No identity caches are present; no applications or caches have been changed.'
            return
        }
    }
    if (-not $WhatIfPreference -and -not $Force) {
        $answer = Read-Host 'Save your work. Close Office, Teams and OneDrive and change identity caches? [y/N]'
        if ($answer -notmatch '^(y|yes|j|ja)$') {
            Write-ActivationLog -Message 'Cancelled by user; no applications or caches have been changed.'
            return
        }
    }
    if (-not $PSCmdlet.ShouldProcess('Current-user Office identity caches', 'Close applications and reset or restore caches')) { return }
    if (-not (Stop-OfficeApplication -Force:$Force -Confirm:$false)) { return }
    if ($Restore) {
        foreach ($name in $CacheFolders) { $null = Restore-CacheFolder -Name $name -Confirm:$false }
    }
    else {
        $count = Reset-ActivationCache -Confirm:$false
        Write-ActivationLog -Message "Backed up $count cache folder(s). To undo, rerun with -Restore."
    }
    Write-ActivationLog -Message 'Cache operation completed. Reopen Office, Teams and OneDrive as needed. Sign-in and MFA may be required. Confirm Office activation and document editing manually.'
}

try {
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { throw 'This script requires Windows.' }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $script:CurrentUserSid = $identity.User.Value
    $script:CurrentSessionId = [Diagnostics.Process]::GetCurrentProcess().SessionId
    if ($identity.IsSystem -or $script:CurrentSessionId -eq 0 -or
        $script:CurrentUserSid -in @('S-1-5-19', 'S-1-5-20')) {
        throw 'Run this script as the affected interactive user, not SYSTEM, a service or an unattended session.'
    }
    Invoke-ActivationRepair -CheckOnly:$CheckOnly -TriggerUpdate:$TriggerUpdate -Force:$Force -Restore:$Restore
}
catch {
    $failure = $_
    try { Write-ActivationLog -Severity 3 -Message $failure.Exception.Message }
    catch { Write-Error -Message "Could not write the local diagnostic log: $($_.Exception.Message)" -ErrorAction Continue }
    Write-Error -ErrorRecord $failure -ErrorAction Continue
    exit 1
}
