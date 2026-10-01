#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
Pester tests for Set-PITR-LocalHack.ps1.

.DESCRIPTION
Validates metadata, parameters, safety guards, log-directory priority, and
CMTrace output without changing PITR registry values, VSS, or scheduled tasks.

.EXAMPLE
Invoke-Pester -Path .\Set-PITR-LocalHack.Tests.ps1 -Output Detailed
#>

BeforeAll {
    $script:ScriptPath = Join-Path $PSScriptRoot '..\scripts\Set-PITR-LocalHack.ps1'
    $script:ScriptText = Get-Content -LiteralPath $script:ScriptPath -Raw
    $script:Tokens = $null
    $script:ParseErrors = $null
    $script:Ast = [System.Management.Automation.Language.Parser]::ParseFile(
        $script:ScriptPath,
        [ref] $script:Tokens,
        [ref] $script:ParseErrors)

    $logFunctionAst = $script:Ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
        $node.Name -eq 'Write-CMTraceLog'
    }, $true)
    Invoke-Expression $logFunctionAst.Extent.Text

    $purgeFunctionAst = $script:Ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
        $node.Name -eq 'Remove-PitrLevel'
    }, $true)
    Invoke-Expression $purgeFunctionAst.Extent.Text
}

Describe 'Set-PITR-LocalHack - static contract' {
    It 'parses without syntax errors' {
        $script:ParseErrors | Should -BeNullOrEmpty
    }

    It 'exposes comment-based help' {
        $help = Get-Help -Name $script:ScriptPath
        $help.Synopsis | Should -Not -BeNullOrEmpty
        $help.Description.Text | Should -Match 'undocumented PITR'
    }

    It 'declares version 1.2.0 and an explicit no-warranty disclaimer' {
        $script:ScriptText.Contains('$scriptVersion = ''1.2.0''') | Should -BeTrue
        $script:ScriptText | Should -Match 'NO WARRANTY:'
        $script:ScriptText | Should -Match 'Experimental and unsupported'
    }

    It 'only accepts Query, Apply, Restore, and Purge modes' {
        $command = Get-Command -Name $script:ScriptPath
        $validateSet = $command.Parameters['Mode'].Attributes |
            Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] }

        $validateSet.ValidValues | Should -Be @('Query', 'Apply', 'Restore', 'Purge')
    }

    It 'exposes the expected operational switches and paths' {
        $command = Get-Command -Name $script:ScriptPath

        $command.Parameters.Keys | Should -Contain 'Managed'
        $command.Parameters.Keys | Should -Contain 'AllSettingLevels'
        $command.Parameters.Keys | Should -Contain 'ForceTaskRun'
        $command.Parameters.Keys | Should -Contain 'BackupPath'
        $command.Parameters.Keys | Should -Contain 'LogPath'
    }

    It 'rejects disk usage outside the supported range' {
        { & $script:ScriptPath -MaxDiskUsageMB 2047 -WhatIf } | Should -Throw
        { & $script:ScriptPath -MaxDiskUsageMB 51201 -WhatIf } | Should -Throw
    }

    It 'does not recreate an existing settings key during Apply' {
        $script:ScriptText | Should -Match 'if \(-not \(Test-Path \$settingsPath\)\)'
        $script:ScriptText | Should -Not -Match 'New-Item -Path \$settingsPath -Force \| Out-Null\s*New-ItemProperty'
    }

    It 'backs up registry values and the full task XML before Apply' {
        $script:ScriptText | Should -Match 'RegistryValues = \$registryValues'
        $script:ScriptText | Should -Match 'TaskXml = Export-ScheduledTask'
        $script:ScriptText | Should -Match 'Save-PitrState\s+\$currentTask'
    }
}

Describe 'Remove-PitrLevel' {
    BeforeEach {
        $script:settingsPath = 'HKLM:\PITR-Test'
        $script:settingLevel = 'UX'
        $script:valueNames = @('Active_UX', 'SnapshotInterval_UX', 'MaxTimespan_UX', 'MaxGlobalSize_UX')
        Mock Test-Path { $true }
        Mock Remove-ItemProperty { }
        Mock Write-CMTraceLog { }
    }

    It 'removes exactly the four selected UX values' {
        Remove-PitrLevel -Names $script:valueNames

        Should -Invoke Remove-ItemProperty -Times 4 -Exactly
        Should -Invoke Remove-ItemProperty -Times 1 -Exactly -ParameterFilter { $Path -eq 'HKLM:\PITR-Test' -and $Name -eq 'Active_UX' }
        Should -Invoke Remove-ItemProperty -Times 1 -Exactly -ParameterFilter { $Path -eq 'HKLM:\PITR-Test' -and $Name -eq 'SnapshotInterval_UX' }
        Should -Invoke Remove-ItemProperty -Times 1 -Exactly -ParameterFilter { $Path -eq 'HKLM:\PITR-Test' -and $Name -eq 'MaxTimespan_UX' }
        Should -Invoke Remove-ItemProperty -Times 1 -Exactly -ParameterFilter { $Path -eq 'HKLM:\PITR-Test' -and $Name -eq 'MaxGlobalSize_UX' }
    }

    It 'removes exactly the four selected CSP values for managed mode' {
        $script:settingLevel = 'CSP'
        $script:valueNames = @('Active_CSP', 'SnapshotInterval_CSP', 'MaxTimespan_CSP', 'MaxGlobalSize_CSP')

        Remove-PitrLevel -Names $script:valueNames

        Should -Invoke Remove-ItemProperty -Times 4 -Exactly
        Should -Invoke Remove-ItemProperty -Times 0 -Exactly -ParameterFilter { $Name -like '*_UX' }
    }

    It 'does nothing when the settings key does not exist' {
        Mock Test-Path { $false }

        Remove-PitrLevel -Names $script:valueNames

        Should -Invoke Remove-ItemProperty -Times 0 -Exactly
    }

    It 'contains no scheduled-task or VSS operations' {
        $functionText = (Get-Command Remove-PitrLevel).ScriptBlock.ToString()
        $functionText | Should -Not -Match 'ScheduledTask|Schedule\.Service|vssadmin|Win32_ShadowCopy'
    }

    It 'can remove all eight UX and CSP values' {
        $allNames = @(
            'Active_UX', 'SnapshotInterval_UX', 'MaxTimespan_UX', 'MaxGlobalSize_UX',
            'Active_CSP', 'SnapshotInterval_CSP', 'MaxTimespan_CSP', 'MaxGlobalSize_CSP'
        )

        Remove-PitrLevel -Names $allNames

        Should -Invoke Remove-ItemProperty -Times 8 -Exactly
        Should -Invoke Remove-ItemProperty -Times 4 -Exactly -ParameterFilter { $Name -like '*_UX' }
        Should -Invoke Remove-ItemProperty -Times 4 -Exactly -ParameterFilter { $Name -like '*_CSP' }
    }
}

Describe 'Set-PITR-LocalHack - log directory priority' {
    It 'prefers CCM, then Windows Logs, then Intune Management Extension' {
        $ccmIndex = $script:ScriptText.IndexOf("'CCM\Logs'")
        $windowsIndex = $script:ScriptText.IndexOf("'Logs'", $ccmIndex + 1)
        $imeIndex = $script:ScriptText.IndexOf("'Microsoft\IntuneManagementExtension\Logs'")

        $ccmIndex | Should -BeGreaterOrEqual 0
        $windowsIndex | Should -BeGreaterThan $ccmIndex
        $imeIndex | Should -BeGreaterThan $windowsIndex
    }

    It 'retains a ProgramData fallback when none of the preferred directories exists' {
        $script:ScriptText.Contains("Join-Path `$env:ProgramData 'Microsoft Scout\Logs'") | Should -BeTrue
    }
}

Describe 'Write-CMTraceLog' {
    BeforeEach {
        $script:component = 'Set-PITR-LocalHack'
        $script:LogPath = Join-Path $TestDrive 'Set-PITR-LocalHack.log'
        Remove-Item -LiteralPath $script:LogPath -Force -ErrorAction SilentlyContinue
    }

    It 'writes a valid CMTrace line with the requested severity' {
        Write-CMTraceLog -Message 'hello world' -Severity 2

        $line = Get-Content -LiteralPath $script:LogPath -Raw
        $line | Should -Match '^<!\[LOG\[hello world\]LOG\]!>'
        $line | Should -Match 'component="Set-PITR-LocalHack"'
        $line | Should -Match 'type="2"'
        $line | Should -Match 'thread="\d+"'
    }

    It 'flattens multiline messages and neutralizes the CMTrace terminator' {
        Write-CMTraceLog -Message "first`r`nsecond ]LOG]!> third" -Severity 1

        $line = Get-Content -LiteralPath $script:LogPath -Raw
        $line | Should -Match 'first second \]LOG\] > third'
    ($line.TrimEnd() -split '\r?\n').Count | Should -Be 1
    }

    It 'does not throw when the log path is not writable' {
        $script:LogPath = Join-Path $TestDrive 'missing\directory\pitr.log'

        { Write-CMTraceLog -Message 'unwritable' -Severity 3 -WarningAction SilentlyContinue } |
            Should -Not -Throw
    }
}