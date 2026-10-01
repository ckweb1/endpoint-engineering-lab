<#
.SYNOPSIS
Configures Windows Point-in-Time Restore locally for lab and validation use.

.DESCRIPTION
Writes undocumented PITR UX or CSP-priority registry values and starts the
Microsoft PITRTask so Windows synchronizes the scheduled task and VSS limit.
Supports state queries and restoration from a baseline backup.

.PARAMETER Mode
Query reports the current state, Apply writes PITR values, Restore restores the
selected baseline backup, and Purge removes the four values for the selected
priority level without changing the PITR task or deleting VSS snapshots.

.PARAMETER Managed
Selects the managed CSP priority level. Without this switch, Apply, Restore,
and Purge operate on the local UX priority level.

.PARAMETER AllSettingLevels
Valid with Purge. Removes all four UX and all four CSP PITR values. When this
switch is used, Managed has no effect on the purge scope.

.EXAMPLE
.\Set-PITR-LocalHack.ps1 -Mode Purge -Confirm:$false

Removes the four local _UX PITR values.

.EXAMPLE
.\Set-PITR-LocalHack.ps1 -Mode Purge -Managed -Confirm:$false

Removes the four managed _CSP PITR values.

.EXAMPLE
.\Set-PITR-LocalHack.ps1 -Mode Purge -AllSettingLevels -Confirm:$false

Removes all eight _UX and _CSP PITR values.

.NOTES
Version: 1.2.0
Status: Experimental and unsupported

NO WARRANTY: This script uses undocumented Windows implementation details and
is provided "as is", without warranty of any kind. Microsoft does not support
this configuration method. Test only on non-production systems. The behavior,
registry schema, task implementation, and priority levels can change in any
Windows update. Enabling PITR or reducing its storage limit can create or
delete VSS snapshots and consume significant disk space. The operator assumes
all risk and is responsible for backups, validation, and recovery.
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter()]
    [ValidateSet('Query', 'Apply', 'Restore', 'Purge')]
    [string] $Mode = 'Query',

    [Parameter()]
    [ValidateRange(2048, 51200)]
    [int] $MaxDiskUsageMB = 10240,

    [Parameter()]
    [ValidateSet(240, 360, 720, 960, 1440)]
    [int] $RestorePointFrequencyMinutes = 1440,

    [Parameter()]
    [ValidateSet(240, 360, 720, 960, 1440, 4320)]
    [int] $RestorePointRetentionMinutes = 4320,

    [Parameter()]
    [switch] $Managed,

    [Parameter()]
    [switch] $AllSettingLevels,

    [Parameter()]
    [switch] $ForceTaskRun,

    [Parameter()]
    [string] $BackupPath,

    [Parameter()]
    [string] $LogPath
)

$ErrorActionPreference = 'Stop'
$scriptVersion = '1.2.0'
$component = 'Set-PITR-LocalHack'
$settingsPath = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Setup\Recovery\PITR\Settings'
$taskPath = '\Microsoft\Windows\Setup\'
$taskName = 'PITRTask'
$settingLevel = if ($Managed) { 'CSP' } else { 'UX' }
if ([string]::IsNullOrWhiteSpace($BackupPath)) {
    $BackupPath = Join-Path $PSScriptRoot "PITR-LocalHack-$settingLevel-Backup.clixml"
}
$valueNames = @(
    "Active_$settingLevel",
    "SnapshotInterval_$settingLevel",
    "MaxTimespan_$settingLevel",
    "MaxGlobalSize_$settingLevel"
)

if ([string]::IsNullOrWhiteSpace($LogPath)) {
    $logDirectoryCandidates = @(
        (Join-Path $env:WINDIR 'CCM\Logs'),
        (Join-Path $env:WINDIR 'Logs'),
        (Join-Path $env:ProgramData 'Microsoft\IntuneManagementExtension\Logs')
    )
    $logDirectory = $logDirectoryCandidates |
        Where-Object { Test-Path $_ } |
        Select-Object -First 1
    if ([string]::IsNullOrWhiteSpace($logDirectory)) {
        $logDirectory = Join-Path $env:ProgramData 'Microsoft Scout\Logs'
    }
    $LogPath = Join-Path $logDirectory "$component.log"
}

$logDirectory = Split-Path -Path $LogPath -Parent
if (-not (Test-Path $logDirectory)) {
    New-Item -Path $logDirectory -ItemType Directory -Force | Out-Null
}

function Write-CMTraceLog {
    param(
        [Parameter(Mandatory)]
        [string] $Message,

        [Parameter()]
        [ValidateSet(1, 2, 3)]
        [int] $Severity = 1
    )

    $timestamp = Get-Date
    $context = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $safeMessage = ($Message -replace '[\r\n]+', ' ') -replace '\]LOG\]!>', ']LOG] >'
    $entry = '<![LOG[{0}]LOG]!><time="{1}" date="{2}" component="{3}" context="{4}" type="{5}" thread="{6}" file="">' -f
        $safeMessage,
        $timestamp.ToString('HH:mm:ss.ffffff'),
        $timestamp.ToString('MM-dd-yyyy'),
        $component,
        $context,
        $Severity,
        $PID

    try {
        Add-Content -Path $LogPath -Value $entry -Encoding UTF8 -ErrorAction Stop
    } catch {
        Write-Warning "Unable to write CMTrace log '$LogPath': $($_.Exception.Message)"
    }
}

Write-CMTraceLog -Message "==== $component v$scriptVersion starting ===="
Write-CMTraceLog -Severity 2 -Message 'UNSUPPORTED LAB SCRIPT: undocumented implementation, provided as-is with no warranty.'
Write-CMTraceLog -Message "Mode=$Mode; Level=$settingLevel; Managed=$Managed; ForceTaskRun=$ForceTaskRun; MaxDiskUsageMB=$MaxDiskUsageMB; FrequencyMinutes=$RestorePointFrequencyMinutes; RetentionMinutes=$RestorePointRetentionMinutes"
Write-CMTraceLog -Message "BackupPath=$BackupPath; LogPath=$LogPath"

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-CMTraceLog -Severity 3 -Message 'Administrative rights check failed.'
    throw 'Run this lab script from an elevated PowerShell session.'
}
Write-CMTraceLog -Message "Running elevated as $($identity.Name)."

function Get-PitrState {
    $settings = Get-ItemProperty -Path $settingsPath -ErrorAction SilentlyContinue
    $task = Get-ScheduledTask -TaskPath $taskPath -TaskName $taskName
    $taskInfo = Get-ScheduledTaskInfo -TaskPath $taskPath -TaskName $taskName
    $unsignedTaskResult = [BitConverter]::ToUInt32(
        [BitConverter]::GetBytes([int] $taskInfo.LastTaskResult), 0)

    [pscustomobject]@{
        SelectedLevel = $settingLevel
        ActiveUX = $settings.Active_UX
        SnapshotIntervalUX = $settings.SnapshotInterval_UX
        RetentionUX = $settings.MaxTimespan_UX
        MaxDiskUsageUX = $settings.MaxGlobalSize_UX
        ActiveCSP = $settings.Active_CSP
        SnapshotIntervalCSP = $settings.SnapshotInterval_CSP
        RetentionCSP = $settings.MaxTimespan_CSP
        MaxDiskUsageCSP = $settings.MaxGlobalSize_CSP
        TaskState = $task.State
        TaskEnabled = $task.Settings.Enabled
        LastTaskRun = $taskInfo.LastRunTime
        LastTaskResult = ('0x{0:X8}' -f $unsignedTaskResult)
        Triggers = ($task.Triggers | ForEach-Object {
            [pscustomobject]@{
                Type = $_.CimClass.CimClassName
                Enabled = $_.Enabled
                StartBoundary = $_.StartBoundary
                Delay = $_.Delay
                RepetitionInterval = $_.Repetition.Interval
            }
        })
    }
}

function Save-PitrState {
    if (Test-Path $BackupPath) {
        Write-Host "Keeping existing baseline backup: $BackupPath"
        Write-CMTraceLog -Message "Keeping existing baseline backup: $BackupPath"
        return
    }

    $key = Get-Item -Path $settingsPath
    $registryValues = foreach ($name in $valueNames) {
        $exists = $null -ne $key.GetValue($name, $null)
        [pscustomobject]@{
            Name = $name
            Exists = $exists
            Value = if ($exists) { $key.GetValue($name) } else { $null }
            Kind = if ($exists) { $key.GetValueKind($name).ToString() } else { $null }
        }
    }

    [pscustomobject]@{
        Created = Get-Date
        RegistryValues = $registryValues
        TaskXml = Export-ScheduledTask -TaskPath $taskPath -TaskName $taskName
    } | Export-Clixml -Path $BackupPath

    Write-Host "Saved baseline backup: $BackupPath" -ForegroundColor Green
    Write-CMTraceLog -Message "Saved baseline backup: $BackupPath"
}

function Restore-PitrState {
    if (-not (Test-Path $BackupPath)) {
        Write-CMTraceLog -Severity 3 -Message "Backup not found: $BackupPath"
        throw "Backup not found: $BackupPath"
    }

    $backup = Import-Clixml -Path $BackupPath
    Write-CMTraceLog -Message "Restoring baseline created at $($backup.Created)."
    foreach ($value in $backup.RegistryValues) {
        if ($value.Exists) {
            New-ItemProperty -Path $settingsPath -Name $value.Name -Value $value.Value -PropertyType $value.Kind -Force | Out-Null
            Write-CMTraceLog -Message "Restored registry value $($value.Name)=$($value.Value)."
        } else {
            Remove-ItemProperty -Path $settingsPath -Name $value.Name -ErrorAction SilentlyContinue
            Write-CMTraceLog -Message "Removed registry value $($value.Name)."
        }
    }

    Register-ScheduledTask -TaskPath $taskPath -TaskName $taskName -Xml $backup.TaskXml -Force | Out-Null
    Write-Host 'Restored PITR registry values and scheduled task definition.' -ForegroundColor Green
    Write-CMTraceLog -Message 'Restored PITR registry values and scheduled task definition.'
}

function Remove-PitrLevel {
    param(
        [Parameter(Mandatory)]
        [string[]] $Names
    )

    if (-not (Test-Path $settingsPath)) {
        Write-CMTraceLog -Message 'PITR settings key does not exist; no values to purge.'
        return
    }

    foreach ($name in $Names) {
        Remove-ItemProperty -Path $settingsPath -Name $name -ErrorAction SilentlyContinue
        Write-CMTraceLog -Message "Removed registry value $name when present."
    }
}

try {
    if ($Mode -eq 'Query') {
        $state = Get-PitrState
        Write-CMTraceLog -Message "PITR state: $($state | ConvertTo-Json -Compress -Depth 4)"
        $state | Format-List
        Write-Host 'VSS shadow storage:'
        $vssOutput = & vssadmin.exe list shadowstorage 2>&1
        $vssExitCode = $LASTEXITCODE
        $vssOutput | ForEach-Object { Write-Host $_ }
        Write-CMTraceLog -Severity $(if ($vssExitCode -eq 0) { 1 } else { 3 }) -Message "vssadmin exit code $vssExitCode`: $($vssOutput -join ' ')"
        return
    }

    if ($Mode -eq 'Restore') {
        if ($PSCmdlet.ShouldProcess('PITR registry values and scheduled task', 'Restore saved baseline')) {
            Restore-PitrState
            $state = Get-PitrState
            Write-CMTraceLog -Message "Restored PITR state: $($state | ConvertTo-Json -Compress -Depth 4)"
            $state | Format-List
        } else {
            Write-CMTraceLog -Severity 2 -Message 'Restore skipped by ShouldProcess.'
        }
        return
    }

    if ($Mode -eq 'Purge') {
        $purgeScope = if ($AllSettingLevels) { 'UX and CSP' } else { $settingLevel }
        $purgeValueNames = if ($AllSettingLevels) {
            @('UX', 'CSP') | ForEach-Object {
                $level = $_
                'Active', 'SnapshotInterval', 'MaxTimespan', 'MaxGlobalSize' |
                    ForEach-Object { "${_}_$level" }
            }
        } else {
            $valueNames
        }

        if ($PSCmdlet.ShouldProcess("PITR $purgeScope registry values", 'Purge selected priority level(s)')) {
            Remove-PitrLevel -Names $purgeValueNames
            Write-Host "Purged PITR $purgeScope registry values." -ForegroundColor Green
            Write-CMTraceLog -Message "Purged PITR $purgeScope registry values without changing PITRTask or VSS snapshots."
            $state = Get-PitrState
            Write-CMTraceLog -Message "Post-purge PITR state: $($state | ConvertTo-Json -Compress -Depth 4)"
            $state | Format-List
        } else {
            Write-CMTraceLog -Severity 2 -Message 'Purge skipped by ShouldProcess.'
        }
        return
    }

    if ($PSCmdlet.ShouldProcess(
        "Local PITR $settingLevel settings and Microsoft PITRTask",
        'Enable PITR and start its maintenance task')) {
        Save-PitrState

        $currentTask = Get-ScheduledTask -TaskPath $taskPath -TaskName $taskName
        if ($currentTask.State -in @('Queued', 'Running')) {
            Write-CMTraceLog -Message "Stopping PITRTask in state $($currentTask.State)."
            Stop-ScheduledTask -TaskPath $taskPath -TaskName $taskName
        }

        if (-not (Test-Path $settingsPath)) {
            New-Item -Path $settingsPath -Force | Out-Null
            Write-CMTraceLog -Message "Created registry key $settingsPath."
        }
        New-ItemProperty -Path $settingsPath -Name "Active_$settingLevel" -Value 1 -PropertyType DWord -Force | Out-Null
        New-ItemProperty -Path $settingsPath -Name "SnapshotInterval_$settingLevel" -Value $RestorePointFrequencyMinutes -PropertyType DWord -Force | Out-Null
        New-ItemProperty -Path $settingsPath -Name "MaxTimespan_$settingLevel" -Value $RestorePointRetentionMinutes -PropertyType DWord -Force | Out-Null
        New-ItemProperty -Path $settingsPath -Name "MaxGlobalSize_$settingLevel" -Value $MaxDiskUsageMB -PropertyType DWord -Force | Out-Null
        Write-CMTraceLog -Message "Wrote $settingLevel values: Active=1; SnapshotInterval=$RestorePointFrequencyMinutes; MaxTimespan=$RestorePointRetentionMinutes; MaxGlobalSize=$MaxDiskUsageMB."

        Enable-ScheduledTask -TaskPath $taskPath -TaskName $taskName | Out-Null
        Write-CMTraceLog -Message 'Enabled Microsoft PITRTask.'
        if ($ForceTaskRun) {
            $scheduler = New-Object -ComObject 'Schedule.Service'
            $scheduler.Connect()
            $folder = $scheduler.GetFolder($taskPath.TrimEnd('\'))
            $registeredTask = $folder.GetTask($taskName)
            $registeredTask.RunEx($null, 2, 0, $null) | Out-Null
            Write-CMTraceLog -Message 'Started PITRTask with TASK_RUN_IGNORE_CONSTRAINTS.'
        } else {
            Start-ScheduledTask -TaskPath $taskPath -TaskName $taskName
            Write-CMTraceLog -Message 'Started PITRTask with normal task constraints.'
        }

        Write-Host "PITR $settingLevel values written and PITRTask started." -ForegroundColor Green
        Write-Host 'Run this script again with -Mode Query after the task completes.'
        $state = Get-PitrState
        Write-CMTraceLog -Message "Post-apply PITR state: $($state | ConvertTo-Json -Compress -Depth 4)"
        $state | Format-List
    } else {
        Write-CMTraceLog -Severity 2 -Message 'Apply skipped by ShouldProcess.'
    }
} catch {
    Write-CMTraceLog -Severity 3 -Message "FAILED: $($_.Exception.Message)"
    throw
} finally {
    Write-CMTraceLog -Message "==== $component completed ===="
}