<#
.SYNOPSIS
Pushes the current branch to the personal and Microsoft GitHub remotes.

.DESCRIPTION
Requires a clean working tree and pushes to the personal origin first. A failed
personal push stops the operation. A failed Microsoft mirror push is reported as
a warning so loss of organizational access does not block personal preservation.

.PARAMETER Branch
Branch to push. Defaults to the currently checked-out branch.

.PARAMETER LogPath
CMTrace-compatible log path. Defaults to the current user's temporary directory.

.PARAMETER PersonalAccount
GitHub CLI account used for the personal origin.

.PARAMETER MicrosoftAccount
GitHub CLI account used for the Microsoft mirror.

.EXAMPLE
.\tools\Sync-GitRemotes.ps1

.EXAMPLE
.\tools\Sync-GitRemotes.ps1 -WhatIf
#>

[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter()]
    [string] $Branch,

    [Parameter()]
    [string] $LogPath = (Join-Path $env:TEMP 'EndpointEngineeringLab-GitSync.log'),

    [Parameter()]
    [string] $PersonalAccount = 'ckweb1',

    [Parameter()]
    [string] $MicrosoftAccount = 'chkielho_microsoft'
)

$ErrorActionPreference = 'Stop'
$repositoryRoot = Split-Path -Path $PSScriptRoot -Parent

function Write-CMTraceLog {
    param(
        [Parameter(Mandatory)]
        [string] $Message,

        [Parameter()]
        [ValidateSet(1, 2, 3)]
        [int] $Severity = 1
    )

    $timestamp = Get-Date
    $context = [Environment]::UserName
    if ($env:OS -eq 'Windows_NT') {
        $context = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    }
    $safeMessage = ($Message -replace '[\r\n]+', ' ') -replace '\]LOG\]!>', ']LOG] >'
    $entry = '<![LOG[{0}]LOG]!><time="{1}" date="{2}" component="Sync-GitRemotes" context="{3}" type="{4}" thread="{5}" file="">' -f
        $safeMessage,
        $timestamp.ToString('HH:mm:ss.ffffff'),
        $timestamp.ToString('MM-dd-yyyy'),
        $context,
        $Severity,
        $PID

    try {
        Add-Content -LiteralPath $LogPath -Value $entry -Encoding UTF8 -ErrorAction Stop
    } catch {
        Write-Warning "Unable to write CMTrace log '$LogPath': $($_.Exception.Message)"
    }
}

function Invoke-Git {
    param(
        [Parameter(Mandatory)]
        [string[]] $ArgumentList,

        [Parameter()]
        [switch] $AllowFailure
    )

    $output = & git -C $repositoryRoot @ArgumentList 2>&1
    $exitCode = $LASTEXITCODE
    $message = ($output | ForEach-Object { $_.ToString() }) -join ' '

    if ($exitCode -ne 0 -and -not $AllowFailure) {
        Write-CMTraceLog -Message "git $($ArgumentList -join ' ') failed: $message" -Severity 3
        throw "git $($ArgumentList -join ' ') failed: $message"
    }

    [pscustomobject]@{
        ExitCode = $exitCode
        Output = $message
    }
}

function Set-GitHubAccount {
    param(
        [Parameter(Mandatory)]
        [string] $Account
    )

    if (-not (Get-Command -Name gh -ErrorAction SilentlyContinue)) {
        return
    }

    $output = & gh auth switch --hostname github.com --user $Account 2>&1
    if ($LASTEXITCODE -ne 0) {
        $message = ($output | ForEach-Object { $_.ToString() }) -join ' '
        throw "Unable to activate GitHub account '$Account': $message"
    }

    Write-CMTraceLog -Message "Activated GitHub account '$Account'."
}

Write-CMTraceLog -Message 'Starting dual-remote synchronization.'

$status = Invoke-Git -ArgumentList @('status', '--porcelain')
if (-not [string]::IsNullOrWhiteSpace($status.Output)) {
    Write-CMTraceLog -Message 'Working tree is not clean; synchronization stopped.' -Severity 3
    throw 'Commit or stash local changes before synchronizing remotes.'
}

if ([string]::IsNullOrWhiteSpace($Branch)) {
    $Branch = (Invoke-Git -ArgumentList @('branch', '--show-current')).Output.Trim()
}
if ([string]::IsNullOrWhiteSpace($Branch)) {
    throw 'Unable to determine the current Git branch.'
}

$remoteNames = (Invoke-Git -ArgumentList @('remote')).Output -split '\s+' | Where-Object { $_ }
if ('origin' -notin $remoteNames) {
    throw "Required personal remote 'origin' is not configured."
}

$personalPushed = $false
$microsoftPushed = $false

if ($PSCmdlet.ShouldProcess("origin/$Branch", 'Push personal GitHub remote')) {
    Set-GitHubAccount -Account $PersonalAccount
    $personalResult = Invoke-Git -ArgumentList @('push', 'origin', "HEAD:refs/heads/$Branch")
    $personalPushed = $true
    Write-CMTraceLog -Message "Personal push succeeded: $($personalResult.Output)"
}

if ('microsoft' -in $remoteNames) {
    if ($PSCmdlet.ShouldProcess("microsoft/$Branch", 'Push Microsoft GitHub mirror')) {
        try {
            Set-GitHubAccount -Account $MicrosoftAccount
            $microsoftResult = Invoke-Git -ArgumentList @('push', 'microsoft', "HEAD:refs/heads/$Branch") -AllowFailure
            if ($microsoftResult.ExitCode -eq 0) {
                $microsoftPushed = $true
                Write-CMTraceLog -Message "Microsoft mirror push succeeded: $($microsoftResult.Output)"
            } else {
                Write-CMTraceLog -Message "Microsoft mirror push failed: $($microsoftResult.Output)" -Severity 2
                Write-Warning 'Personal push succeeded, but the Microsoft mirror could not be updated.'
            }
        } catch {
            Write-CMTraceLog -Message "Microsoft mirror authentication failed: $($_.Exception.Message)" -Severity 2
            Write-Warning 'Personal push succeeded, but the Microsoft GitHub account could not be activated.'
        } finally {
            Set-GitHubAccount -Account $PersonalAccount
        }
    }
} else {
    Write-CMTraceLog -Message "Optional Microsoft remote is not configured." -Severity 2
}

Write-CMTraceLog -Message 'Dual-remote synchronization completed.'

[pscustomobject]@{
    Branch = $Branch
    PersonalRemote = 'origin'
    PersonalPushed = $personalPushed
    MicrosoftRemote = if ('microsoft' -in $remoteNames) { 'microsoft' } else { $null }
    MicrosoftPushed = $microsoftPushed
    LogPath = $LogPath
}
