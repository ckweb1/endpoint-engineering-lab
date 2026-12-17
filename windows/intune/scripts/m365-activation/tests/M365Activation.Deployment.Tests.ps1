BeforeAll {
    $script:TopicRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $script:TopicRoot 'M365Activation.Common.ps1')
    $script:RenameCommand = Get-Command Rename-Item -CommandType Cmdlet
}

Describe 'One-time Intune cache recovery' {
    BeforeEach {
        $fixture = New-Item -Path (Join-Path $TestDrive ([guid]::NewGuid().ToString())) -ItemType Directory
        $script:MsLocal = $fixture.FullName
        $script:StatePath = Join-Path $script:MsLocal 'state\MO1588495.json'
        $script:CurrentUserSid = 'fixture-user'
        $script:CurrentSessionId = 7
        $script:stamp = '20261217_120000_000_fixture'
        $script:LogFile = Join-Path $script:MsLocal 'deployment.log'
        $script:LogToFile = $false
        $null = New-Item -Path (Join-Path $script:MsLocal 'OneAuth'), (Join-Path $script:MsLocal 'IdentityCache') -ItemType Directory
        Mock Get-ActivationStatePath { $script:StatePath }
        Mock Get-OfficeC2RInfo {
            [pscustomobject]@{ Version = [version]'16.0.20625.20232'; Channel = 'Fixture'; Platform = 'x64' }
        }
        Mock Get-OfficeProcess { @() }
        Mock Write-ActivationLog {}
        Mock Start-Sleep {}
        Mock Read-Host { throw 'Deployment must never prompt.' }
        Mock Stop-OfficeApplication { throw 'Deployment must not close applications.' }
        Mock Stop-Process { throw 'Deployment must never stop processes.' }
        Mock Start-Process { throw 'Deployment must not update Office or start applications.' }
        Mock Rename-Item {
            param($LiteralPath, $NewName)
            if (-not $LiteralPath.StartsWith($script:MsLocal + '\', [StringComparison]::OrdinalIgnoreCase)) {
                throw 'Path outside disposable fixture.'
            }
            & $script:RenameCommand -LiteralPath $LiteralPath -NewName $NewName -ErrorAction Stop
        }
    }

    It 'detects readiness without writing a marker, logs or cache changes' {
        $status = Get-ActivationDeploymentStatus
        $status.Status | Should -Be Ready
        Get-ActivationDeploymentExitCode -Mode DetectRemediation -Status $status.Status | Should -Be 1
        Get-ActivationDeploymentExitCode -Mode DetectApp -Status $status.Status | Should -Be 1
        Test-Path -LiteralPath $script:StatePath | Should -BeFalse
        Should -Invoke Rename-Item -Times 0 -Exactly
        Should -Invoke Write-ActivationLog -Times 0 -Exactly
    }

    It 'defers both detection and repair while applications are running without stopping them' {
        Mock Get-OfficeProcess { @([pscustomobject]@{ ProcessId = 100 }) }
        $detection = Get-ActivationDeploymentStatus
        $detection.Status | Should -Be Deferred
        Get-ActivationDeploymentExitCode -Mode DetectRemediation -Status $detection.Status | Should -Be 2
        $repair = Invoke-ActivationDeployment -Confirm:$false
        $repair.Status | Should -Be Deferred
        Get-ActivationDeploymentExitCode -Mode Repair -Status $repair.Status | Should -Be 1618
        Test-Path -LiteralPath $script:StatePath | Should -BeFalse
        Should -Invoke Stop-Process -Times 0 -Exactly
        Should -Invoke Stop-OfficeApplication -Times 0 -Exactly
        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Rename-Item -Times 0 -Exactly
    }

    It 'does not treat an unverified Office build as a cache-repair instruction' {
        Mock Get-OfficeC2RInfo {
            [pscustomobject]@{ Version = [version]'16.0.20626.10000'; Channel = 'Fixture'; Platform = 'x64' }
        }
        (Invoke-ActivationDeployment -Confirm:$false).Status | Should -Be Blocked
        Test-Path -LiteralPath $script:StatePath | Should -BeFalse
        Should -Invoke Rename-Item -Times 0 -Exactly
        Should -Invoke Start-Process -Times 0 -Exactly
    }

    It 'backs up caches once and shares completion between the app and remediation routes' {
        (Invoke-ActivationDeployment -Confirm:$false).Status | Should -Be Completed
        $state = Read-ActivationState
        $state.Status | Should -Be Completed
        $state.BackupNames.Count | Should -Be 2
        foreach ($name in $state.BackupNames) {
            Test-Path -LiteralPath (Join-Path $script:MsLocal $name) -PathType Container | Should -BeTrue
        }
        # A newly recreated sign-in cache must not trigger another reset.
        $null = New-Item -Path (Join-Path $script:MsLocal 'OneAuth') -ItemType Directory
        (Invoke-ActivationDeployment -Confirm:$false).Status | Should -Be Completed
        $status = Get-ActivationDeploymentStatus
        Get-ActivationDeploymentExitCode -Mode DetectApp -Status $status.Status | Should -Be 0
        Get-ActivationDeploymentExitCode -Mode DetectRemediation -Status $status.Status | Should -Be 0
        Should -Invoke Rename-Item -Times 2 -Exactly
        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Stop-OfficeApplication -Times 0 -Exactly
    }

    It 'persists a claim before mutation and blocks repeats after failure' {
        Mock Reset-ActivationCache {
            Test-Path -LiteralPath $script:StatePath | Should -BeTrue
            { [IO.File]::OpenRead($script:StatePath).Dispose() } | Should -Throw
            throw 'Simulated cache transaction failure.'
        }
        { Invoke-ActivationDeployment -Confirm:$false } | Should -Throw '*Simulated cache transaction failure*'
        (Read-ActivationState).Status | Should -Be Failed
        (Invoke-ActivationDeployment -Confirm:$false).Status | Should -Be ReviewRequired
        Should -Invoke Reset-ActivationCache -Times 1 -Exactly
    }

    It 'rejects malformed or interrupted state rather than treating it as a new deployment' {
        $null = New-Item -Path (Split-Path -Parent $script:StatePath) -ItemType Directory
        Set-Content -LiteralPath $script:StatePath -Value '{invalid'
        { Get-ActivationDeploymentStatus } | Should -Throw
        { Invoke-ActivationDeployment -Confirm:$false } | Should -Throw
        Should -Invoke Rename-Item -Times 0 -Exactly
    }

    It 'makes WhatIf write-free and noninteractive' {
        (Invoke-ActivationDeployment -WhatIf).Status | Should -Be Preview
        Test-Path -LiteralPath (Split-Path -Parent $script:StatePath) | Should -BeFalse
        Should -Invoke Rename-Item -Times 0 -Exactly
        Should -Invoke Read-Host -Times 0 -Exactly
        $script:LogToFile | Should -BeFalse
    }

    It 'restores only the exact deployment backups and prevents an automatic reset afterward' {
        $null = Invoke-ActivationDeployment -Confirm:$false
        $null = New-Item -Path (Join-Path $script:MsLocal 'OneAuth.old_99999999_unrelated') -ItemType Directory
        (Invoke-ActivationDeployment -Mode Restore -Confirm:$false).Status | Should -Be Restored
        foreach ($name in @('OneAuth', 'IdentityCache')) {
            Test-Path -LiteralPath (Join-Path $script:MsLocal $name) -PathType Container | Should -BeTrue
        }
        Test-Path -LiteralPath (Join-Path $script:MsLocal 'OneAuth.old_99999999_unrelated') | Should -BeTrue
        (Invoke-ActivationDeployment -Mode Restore -Confirm:$false).Status | Should -Be Restored
        (Invoke-ActivationDeployment -Confirm:$false).Status | Should -Be ReviewRequired
        Get-ActivationDeploymentExitCode -Mode DetectApp -Status ReviewRequired | Should -Be 1
        Get-ActivationDeploymentExitCode -Mode DetectRemediation -Status ReviewRequired | Should -Be 2
    }

    It 'validates every restore backup before moving an active cache' {
        $null = Invoke-ActivationDeployment -Confirm:$false
        $backup = (Read-ActivationState).BackupNames[1]
        & $script:RenameCommand -LiteralPath (Join-Path $script:MsLocal $backup) -NewName 'held-backup'
        { Invoke-ActivationDeployment -Mode Restore -Confirm:$false } | Should -Throw '*backup is missing*'
        (Read-ActivationState).Status | Should -Be Completed
        Should -Invoke Rename-Item -Times 2 -Exactly
    }

    It 'does not start a second transaction while the state is exclusively locked' {
        $null = Invoke-ActivationDeployment -Confirm:$false
        $stream = [IO.File]::Open($script:StatePath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        try {
            { Invoke-ActivationDeployment -Confirm:$false } | Should -Throw
        }
        finally { $stream.Dispose() }
        Should -Invoke Rename-Item -Times 2 -Exactly
    }

    It 'does not reset a cache which appeared after the deployment inventory was taken' {
        Mock Get-ActivationDeploymentStatus {
            [pscustomobject]@{
                Status = 'Ready'
                OfficeVersion = '16.0.20625.20232'
                CacheNames = @('OneAuth')
            }
        }
        (Invoke-ActivationDeployment -Confirm:$false).Status | Should -Be Completed
        (Read-ActivationState).BackupNames.Count | Should -Be 1
        Test-Path -LiteralPath (Join-Path $script:MsLocal 'IdentityCache') | Should -BeTrue
        Should -Invoke Rename-Item -Times 1 -Exactly
    }
}

Describe 'Standalone deployment exports' {
    It 'exports dependency-free entrypoints with the correct Intune behavior selected' {
        $target = Join-Path $TestDrive 'package'
        $files = @(& (Join-Path $script:TopicRoot 'Export-M365ActivationDeployment.ps1') -OutputDirectory $target -Confirm:$false)
        $files.Count | Should -Be 5
        $expected = @{
            'Install-M365Activation.ps1' = 'Repair'
            'Uninstall-M365Activation.ps1' = 'Restore'
            'Detect-M365ActivationApp.ps1' = 'DetectApp'
            'Detect-M365ActivationRemediation.ps1' = 'DetectRemediation'
            'Remediate-M365Activation.ps1' = 'Repair'
        }
        foreach ($name in $expected.Keys) {
            $path = Join-Path $target $name
            $tokens = $null
            $errors = $null
            $ast = [Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
            $errors.Count | Should -Be 0
            $mode = $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'Mode' }
            $mode.DefaultValue.SafeGetValue() | Should -Be $expected[$name]
            $includes = @($ast.FindAll({
                param($node)
                $node -is [Management.Automation.Language.CommandAst] -and
                $node.InvocationOperator -eq [Management.Automation.Language.TokenKind]::Dot
            }, $true))
            $includes.Count | Should -Be 0
            $helpers = @($ast.FindAll({
                param($node)
                $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -eq 'Invoke-ActivationDeployment'
            }, $true))
            $helpers.Count | Should -Be 1
            $repairMode = $helpers[0].Body.ParamBlock.Parameters |
                Where-Object { $_.Name.VariablePath.UserPath -eq 'Mode' }
            $repairMode.DefaultValue.SafeGetValue() | Should -Be Repair
        }
    }

    It 'does not generate files in WhatIf mode' {
        $target = Join-Path $TestDrive 'preview'
        & (Join-Path $script:TopicRoot 'Export-M365ActivationDeployment.ps1') -OutputDirectory $target -WhatIf
        Test-Path -LiteralPath $target | Should -BeFalse
    }
}
