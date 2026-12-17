BeforeAll {
    $script:RenameItemCommand = Get-Command -Name Rename-Item -CommandType Cmdlet
    $scriptPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Fix-M365Activation.ps1'
    $tokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile(
        $scriptPath, [ref]$tokens, [ref]$parseErrors
    )
    if ($parseErrors.Count -gt 0) { throw ($parseErrors.Message -join [Environment]::NewLine) }

    # Never load the entry point, user context discovery or native diagnostics.
    foreach ($statement in $ast.EndBlock.Statements) {
        if ($statement -is [System.Management.Automation.Language.AssignmentStatementAst] -and
            $statement.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and
            $statement.Left.VariablePath.UserPath -in @('FixedBuilds', 'OfficeProcesses', 'Channels', 'CacheFolders')) {
            . ([scriptblock]::Create($statement.Extent.Text))
        }
        if ($statement -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
            . ([scriptblock]::Create($statement.Extent.Text))
        }
    }
}

Describe 'Office activation build classification' {
    It 'rejects the affected build and the revision immediately before the fix' {
        (Get-FixState -Version ([version]'16.0.20625.20206')).Fixed | Should -BeFalse
        (Get-FixState -Version ([version]'16.0.20625.20231')).Fixed | Should -BeFalse
    }

    It 'accepts the first fixed revision and later revisions in that branch' {
        (Get-FixState -Version ([version]'16.0.20625.20232')).Fixed | Should -BeTrue
        (Get-FixState -Version ([version]'16.0.20625.20233')).Fixed | Should -BeTrue
    }

    It 'does not assume that an unlisted branch or another Office major version is fixed' {
        foreach ($version in @('16.0.20000.10000', '16.0.20626.10000', '15.0.20625.20232')) {
            ($null -eq (Get-FixState -Version ([version]$version)).Fixed) | Should -BeTrue
        }
    }
}

Describe 'Current-user process boundaries' {
    BeforeEach {
        $script:CurrentSessionId = 7
        $script:CurrentUserSid = 'fixture-user'
        Mock Get-CimInstance {
            @(
                New-CimInstance -ClassName Win32_Process -ClientOnly -Property @{ ProcessId = [uint32]100; Name = 'WINWORD.EXE'; SessionId = [uint32]7 }
                New-CimInstance -ClassName Win32_Process -ClientOnly -Property @{ ProcessId = [uint32]101; Name = 'WINWORD.EXE'; SessionId = [uint32]7 }
                New-CimInstance -ClassName Win32_Process -ClientOnly -Property @{ ProcessId = [uint32]102; Name = 'WINWORD.EXE'; SessionId = [uint32]8 }
                New-CimInstance -ClassName Win32_Process -ClientOnly -Property @{ ProcessId = [uint32]103; Name = 'notepad.exe'; SessionId = [uint32]7 }
            )
        }
        Mock Invoke-CimMethod {
            param($InputObject)
            $owner = if ($InputObject.ProcessId -eq 100) { 'fixture-user' } else { 'other-fixture-user' }
            [pscustomobject]@{ ReturnValue = 0; Sid = $owner }
        }
    }

    It 'selects only this user in this session, never another user or session' {
        $result = @(Get-OfficeProcess)
        $result.Count | Should -Be 1
        $result[0].ProcessId | Should -Be 100
        Should -Invoke Invoke-CimMethod -Times 2 -Exactly
    }

    It 'fails explicitly when process ownership cannot be checked' {
        Mock Invoke-CimMethod { [pscustomobject]@{ ReturnValue = 2; Sid = $null } }
        { Get-OfficeProcess } | Should -Throw '*Cannot validate the owner*'
    }
}

Describe 'Application and cache safety' {
    BeforeEach {
        $directory = New-Item -Path (Join-Path $TestDrive ([guid]::NewGuid().ToString())) -ItemType Directory
        $script:MsLocal = $directory.FullName
        $script:stamp = '20261217_100000_000_fixture'
        $script:LogToFile = $false
        $script:LogFile = Join-Path $script:MsLocal 'test.log'
        $script:RunningProcesses = @()
        Mock Write-ActivationLog {}
        Mock Get-OfficeProcess { $script:RunningProcesses }
        Mock Get-CimInstance { throw 'Unexpected real process enumeration.' }
        Mock Invoke-CimMethod { throw 'Unexpected owner query.' }
        Mock Get-Process {
            $process = [pscustomobject]@{ Id = 100 }
            $process | Add-Member -MemberType ScriptMethod -Name CloseMainWindow -Value { return $false }
            return $process
        }
        Mock Stop-Process {}
        Mock Start-Sleep {}
        Mock Start-Process {}
        Mock Rename-Item {
            param($LiteralPath, $NewName)
            if (-not $LiteralPath.StartsWith($script:MsLocal + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
                throw 'Refusing to rename a path outside the disposable fixture.'
            }
            & $script:RenameItemCommand -LiteralPath $LiteralPath -NewName $NewName -ErrorAction Stop
        }
        Mock Read-Host { throw 'Unexpected interactive prompt.' }
        Mock Get-OfficeC2RInfo {
            [pscustomobject]@{ Version = [version]'16.0.20625.20232'; Channel = 'Fixture'; Platform = 'x64' }
        }
        Mock Get-DeviceJoinState { [pscustomobject]@{ AzureAdPrt = 'YES' } }
    }

    It 'does not touch processes if none are running' {
        Stop-OfficeApplication -Confirm:$false | Should -BeTrue
        Should -Invoke Get-Process -Times 0 -Exactly
        Should -Invoke Stop-Process -Times 0 -Exactly
    }

    It 'aborts when applications survive forced termination' {
        $script:RunningProcesses = @([pscustomobject]@{ ProcessId = 100 })
        { Stop-OfficeApplication -Force -Confirm:$false } | Should -Throw '*still running*'
        Should -Invoke Stop-Process -Times 1 -Exactly -ParameterFilter { $Id -eq 100 }
    }

    It 'never force-stops applications without the Force switch' {
        $script:RunningProcesses = @([pscustomobject]@{ ProcessId = 100 })
        { Stop-OfficeApplication -Confirm:$false } | Should -Throw '*still running*'
        Should -Invoke Stop-Process -Times 0 -Exactly
    }

    It 'reports exhausted cache rename retries as a terminating error' {
        $null = New-Item -Path (Join-Path $script:MsLocal 'OneAuth') -ItemType Directory
        Mock Rename-Item { throw 'Simulated cache lock.' }
        { Rename-CacheFolder -Name OneAuth -Confirm:$false } | Should -Throw '*Simulated cache lock*'
        Should -Invoke Rename-Item -Times 3 -Exactly
    }

    It 'undoes the first cache rename if the second cache cannot be renamed' {
        $oneAuth = Join-Path $script:MsLocal 'OneAuth'
        $script:LockedCache = Join-Path $script:MsLocal 'IdentityCache'
        $null = New-Item -Path $oneAuth, $script:LockedCache -ItemType Directory
        Mock Rename-Item { throw 'Simulated second-cache lock.' } -ParameterFilter {
            $LiteralPath -eq $script:LockedCache
        }

        { Reset-ActivationCache -Confirm:$false } | Should -Throw '*Simulated second-cache lock*'
        Test-Path -LiteralPath $oneAuth -PathType Container | Should -BeTrue
        Test-Path -LiteralPath $script:LockedCache -PathType Container | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:MsLocal "OneAuth.old_$script:stamp") | Should -BeFalse
        Should -Invoke Rename-Item -Times 3 -Exactly -ParameterFilter { $LiteralPath -eq $script:LockedCache }
    }

    It 'recovers the displaced active cache when its backup cannot be restored' {
        $active = Join-Path $script:MsLocal 'OneAuth'
        $script:LockedBackup = Join-Path $script:MsLocal 'OneAuth.old_20261216_090000'
        $null = New-Item -Path $active, $script:LockedBackup -ItemType Directory
        $marker = Join-Path $active 'active.marker'
        Set-Content -LiteralPath $marker -Value 'fixture'
        Mock Rename-Item { throw 'Simulated backup lock.' } -ParameterFilter {
            $LiteralPath -eq $script:LockedBackup
        }

        { Restore-CacheFolder -Name OneAuth -Confirm:$false } | Should -Throw '*Simulated backup lock*'
        Test-Path -LiteralPath $marker | Should -BeTrue
        Test-Path -LiteralPath $script:LockedBackup | Should -BeTrue
        Should -Invoke Rename-Item -Times 1 -Exactly -ParameterFilter { $LiteralPath -eq $script:LockedBackup }
    }

    It 'restores backups without requiring a current Office installation or starting an update' {
        $backup = Join-Path $script:MsLocal 'OneAuth.old_20261216_090000'
        $null = New-Item -Path $backup -ItemType Directory
        Invoke-ActivationRepair -Restore -Force -Confirm:$false
        Test-Path -LiteralPath (Join-Path $script:MsLocal 'OneAuth') | Should -BeTrue
        Should -Invoke Get-OfficeC2RInfo -Times 0 -Exactly
        Should -Invoke Start-Process -Times 0 -Exactly
    }

    It 'does not close applications or change caches in CheckOnly mode' {
        Mock Rename-Item { throw 'Unexpected cache mutation.' }
        Invoke-ActivationRepair -CheckOnly
        Should -Invoke Get-OfficeProcess -Times 0 -Exactly
        Should -Invoke Rename-Item -Times 0 -Exactly
        Should -Invoke Start-Process -Times 0 -Exactly
        $script:LogToFile | Should -BeFalse
    }

    It 'does not prompt or mutate application or cache state in WhatIf mode' {
        $oneAuth = Join-Path $script:MsLocal 'OneAuth'
        $null = New-Item -Path $oneAuth -ItemType Directory
        Mock Rename-Item { throw 'Unexpected cache mutation.' }
        Invoke-ActivationRepair -WhatIf
        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Get-OfficeProcess -Times 0 -Exactly
        Should -Invoke Rename-Item -Times 0 -Exactly
        Should -Invoke Start-Process -Times 0 -Exactly
        Test-Path -LiteralPath $oneAuth | Should -BeTrue
        $script:LogToFile | Should -BeFalse
    }

    It 'refuses a cache reset before Office is confirmed fixed' {
        Mock Get-OfficeC2RInfo {
            [pscustomobject]@{ Version = [version]'16.0.20625.20206'; Channel = 'Fixture'; Platform = 'x64' }
        }
        { Invoke-ActivationRepair -Force } | Should -Throw '*Office is not confirmed fixed*'
        Should -Invoke Get-OfficeProcess -Times 0 -Exactly
        Should -Invoke Start-Process -Times 0 -Exactly
    }

    It 'requests an Office update without also touching caches' {
        Mock Get-OfficeC2RInfo {
            [pscustomobject]@{ Version = [version]'16.0.20625.20206'; Channel = 'Fixture'; Platform = 'x64' }
        }
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*OfficeC2RClient.exe' }
        Invoke-ActivationRepair -TriggerUpdate -Force -Confirm:$false
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $FilePath -like '*OfficeC2RClient.exe' -and $ArgumentList -eq '/update user displaylevel=true'
        }
        Should -Invoke Get-OfficeProcess -Times 0 -Exactly
    }

    It 'refuses repair if Office is not installed' {
        Mock Get-OfficeC2RInfo { $null }
        { Invoke-ActivationRepair -Force } | Should -Throw '*No Click-to-Run*'
        Should -Invoke Get-OfficeProcess -Times 0 -Exactly
    }

    It 'honors user cancellation before closing applications' {
        $null = New-Item -Path (Join-Path $script:MsLocal 'OneAuth') -ItemType Directory
        Mock Read-Host { 'n' }
        Invoke-ActivationRepair -Confirm:$false
        Should -Invoke Get-OfficeProcess -Times 0 -Exactly
        Should -Invoke Start-Process -Times 0 -Exactly
    }
}

Describe 'Local diagnostic logging' {
    BeforeEach {
        $script:LogFile = Join-Path $TestDrive "$([guid]::NewGuid()).log"
        $script:LogToFile = $false
    }

    It 'does not create a file when file logging is disabled' {
        Write-ActivationLog -Message 'Fixture diagnostic.'
        Test-Path -LiteralPath $script:LogFile | Should -BeFalse
    }

    It 'writes CMTrace severity and escapes multiline entry delimiters' {
        $script:LogToFile = $true
        Write-ActivationLog -Severity 2 -Message "Fixture`n]LOG]!>"
        $content = Get-Content -LiteralPath $script:LogFile -Raw
        $content | Should -Match '^<!\[LOG\[Fixture \] LOG\]!>\]LOG\]!><time="\d{2}:\d{2}:\d{2}\.\d{3}"'
        $content | Should -Match 'component="M365Activation" context="" type="2"'
    }
}
