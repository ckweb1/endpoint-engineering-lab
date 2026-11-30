#Requires -Version 5.1
# Run with Pester 5 or later: Invoke-Pester .\AutoAcceptSsoPermission.Tests.ps1
BeforeAll {
    $registryPath = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AAD'
    $detection = Join-Path (Split-Path $PSScriptRoot -Parent) 'Detect-AutoAcceptSsoPermission.ps1'
    $remediation = Join-Path (Split-Path $PSScriptRoot -Parent) 'Remediate-AutoAcceptSsoPermission.ps1'

    function Invoke-PolicyScript {
        param([string]$Script, [string]$LogDirectory = $script:logDirectory)
        $output = & $Script -LogDirectory $LogDirectory
        [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output -join "`n" }
    }
}

Describe 'AutoAcceptSsoPermission Intune remediation' {
    BeforeEach {
        $script:logDirectory = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:state = @{
            KeyExists = $true
            ValueExists = $true
            Kind = [Microsoft.Win32.RegistryValueKind]::DWord
            Value = 1
            ReadFails = $false
            WriteFails = $false
            CreateFails = $false
            IgnoreWrite = $false
            LogDirectory = $script:logDirectory
        }
        $global:AutoAcceptSsoPesterState = $script:state
        Mock Test-Path { $global:AutoAcceptSsoPesterState.KeyExists } -ParameterFilter {
            $LiteralPath -eq 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AAD'
        }
        Mock Get-Item {
            if ($global:AutoAcceptSsoPesterState.ReadFails) { throw 'Simulated registry read denied' }
            $key = [pscustomobject]@{
                ValueExists = $global:AutoAcceptSsoPesterState.ValueExists
                Kind = $global:AutoAcceptSsoPesterState.Kind
                Value = $global:AutoAcceptSsoPesterState.Value
            }
            $key | Add-Member ScriptMethod GetValueNames {
                if ($this.ValueExists) { 'AutoAcceptSsoPermission' }
            }
            $key | Add-Member ScriptMethod GetValueKind { param($name) $this.Kind }
            $key | Add-Member ScriptMethod GetValue { param($name) $this.Value }
            $key
        } -ParameterFilter {
            $LiteralPath -eq 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AAD'
        }
        Mock New-Item {
            if ($ItemType -ne 'Directory' -or $Path -like 'HKLM:*') {
                throw "Unexpected New-Item call: $Path"
            }
            [System.IO.Directory]::CreateDirectory($Path)
        }
        Mock New-Item {
            if ($global:AutoAcceptSsoPesterState.CreateFails) { throw 'Simulated registry creation denied' }
            $global:AutoAcceptSsoPesterState.KeyExists = $true
        } -ParameterFilter {
            $Path -eq 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AAD'
        }
        Mock New-ItemProperty {
            if ($global:AutoAcceptSsoPesterState.WriteFails) { throw 'Simulated registry write denied' }
            if (-not $global:AutoAcceptSsoPesterState.IgnoreWrite) {
                $global:AutoAcceptSsoPesterState.ValueExists = $true
                $global:AutoAcceptSsoPesterState.Kind = [Microsoft.Win32.RegistryValueKind]::DWord
                $global:AutoAcceptSsoPesterState.Value = 1
            }
        }
    }

    AfterAll {
        Remove-Variable -Name AutoAcceptSsoPesterState -Scope Global
    }

    It 'detects compliance without modifying the registry and appends valid CMTrace records' {
        $first = Invoke-PolicyScript $detection
        $second = Invoke-PolicyScript $detection
        $first.ExitCode | Should -Be 0
        $second.ExitCode | Should -Be 0
        $first.Output | Should -Match '^Compliant:'
        $lines = @(Get-Content -LiteralPath (Join-Path $script:logDirectory 'Detect-AutoAcceptSsoPermission.log'))
        $lines.Count | Should -Be 4
        foreach ($line in $lines) {
            $line | Should -Match '^<!\[LOG\[.*\]LOG\]!><time="\d{2}:\d{2}:\d{2}\.\d{3}\+000" date="\d{2}-\d{2}-\d{4}" component="AutoAcceptSsoPermission.Detection" context="" type="[123]" thread="\d+" file="Detect-AutoAcceptSsoPermission.ps1">$'
        }
        $lines[0] | Should -Match 'Version=1\.1\.0'
        $lines[1] | Should -Match 'ExitCode=0.*type="1"'
        Should -Invoke New-ItemProperty -Times 0 -Exactly
        Should -Invoke New-Item -Times 0 -Exactly -ParameterFilter { $Path -eq 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AAD' }
    }

    It 'detects a missing key' {
        $script:state.KeyExists = $false
        $result = Invoke-PolicyScript $detection
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'key is missing'
    }

    It 'detects a missing value' {
        $script:state.ValueExists = $false
        $result = Invoke-PolicyScript $detection
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'Permission is missing'
    }

    It 'rejects <Kind> value <Value>' -TestCases @(
        @{ Kind = 'String'; Value = '1' }
        @{ Kind = 'QWord'; Value = 1 }
        @{ Kind = 'DWord'; Value = 0 }
        @{ Kind = 'DWord'; Value = 2 }
    ) {
        param($Kind, $Value)
        $script:state.Kind = [Microsoft.Win32.RegistryValueKind]$Kind
        $script:state.Value = $Value
        (Invoke-PolicyScript $detection).ExitCode | Should -Be 1
        $log = Get-Content -LiteralPath (Join-Path $script:logDirectory 'Detect-AutoAcceptSsoPermission.log') -Raw
        $log | Should -Match 'ExitCode=1.*type="2"'
    }

    It 'reports read failures and safely logs multiline CMTrace delimiters' {
        Mock Get-Item { throw "Read denied`r`n]LOG]!>injected" } -ParameterFilter { $LiteralPath -eq 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AAD' }
        $result = Invoke-PolicyScript $detection
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'Detection failed:'
        $lines = @(Get-Content -LiteralPath (Join-Path $script:logDirectory 'Detect-AutoAcceptSsoPermission.log'))
        $lines.Count | Should -Be 2
        $lines[1] | Should -Match 'Read denied \]LOG\] !>injected.*type="3"'
    }

    It 'creates a missing registry key and verifies the exact DWORD write' {
        $script:state.KeyExists = $false
        $script:state.ValueExists = $false
        $result = Invoke-PolicyScript $remediation
        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match '^Remediation successful:'
        Should -Invoke New-Item -Times 1 -Exactly -ParameterFilter { $Path -eq 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AAD' -and $Force }
        Should -Invoke New-ItemProperty -Times 1 -Exactly -ParameterFilter {
            $LiteralPath -eq 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AAD' -and $Name -eq 'AutoAcceptSsoPermission' -and
            $Value -eq 1 -and $PropertyType -eq 'DWord' -and $Force
        }
        Should -Invoke Get-Item -Times 1 -Exactly -ParameterFilter { $LiteralPath -eq 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AAD' }
        $log = Get-Content -LiteralPath (Join-Path $script:logDirectory 'Remediate-AutoAcceptSsoPermission.log') -Raw
        $log | Should -Match 'Created registry key'
        $log | Should -Match 'ExitCode=0.*component="AutoAcceptSsoPermission.Remediation".*type="1"'
    }

    It 'corrects an existing value with the wrong type' {
        $script:state.Kind = [Microsoft.Win32.RegistryValueKind]::String
        $script:state.Value = '0'
        (Invoke-PolicyScript $remediation).ExitCode | Should -Be 0
        $script:state.Kind | Should -Be ([Microsoft.Win32.RegistryValueKind]::DWord)
        $script:state.Value | Should -Be 1
        Should -Invoke New-Item -Times 0 -Exactly -ParameterFilter { $Path -eq 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AAD' }
    }

    It 'is repeatable on an already compliant device' {
        (Invoke-PolicyScript $remediation).ExitCode | Should -Be 0
        (Invoke-PolicyScript $remediation).ExitCode | Should -Be 0
        (Invoke-PolicyScript $detection).ExitCode | Should -Be 0
    }

    It 'previews without touching registry state when KeyExists=<KeyExists>' -TestCases @(
        @{ KeyExists = $false }
        @{ KeyExists = $true }
    ) {
        param($KeyExists)
        $script:state.KeyExists = $KeyExists
        $script:state.Value = 0
        $output = & $remediation -LogDirectory $script:logDirectory -WhatIf
        $LASTEXITCODE | Should -Be 0
        ($output -join "`n") | Should -Match '^Preview only:'
        $script:state.KeyExists | Should -Be $KeyExists
        $script:state.Value | Should -Be 0
        Should -Invoke New-ItemProperty -Times 0 -Exactly
        Should -Invoke New-Item -Times 0 -Exactly -ParameterFilter {
            $Path -eq 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AAD'
        }
        $log = Get-Content -LiteralPath (Join-Path $script:logDirectory 'Remediate-AutoAcceptSsoPermission.log') -Raw
        $log | Should -Match 'Preview only:.*no registry changes'
    }

    It 'reports <Failure> failures instead of success' -TestCases @(
        @{ Failure = 'CreateFails'; Message = 'creation denied' }
        @{ Failure = 'WriteFails'; Message = 'write denied' }
        @{ Failure = 'ReadFails'; Message = 'read denied' }
    ) {
        param($Failure, $Message)
        $script:state[$Failure] = $true
        if ($Failure -eq 'CreateFails') { $script:state.KeyExists = $false }
        $result = Invoke-PolicyScript $remediation
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match $Message
        $log = Get-Content -LiteralPath (Join-Path $script:logDirectory 'Remediate-AutoAcceptSsoPermission.log') -Raw
        $log | Should -Match 'Remediation failed:.*ExitCode=1.*type="3"'
    }

    It 'fails verification for <Scenario>' -TestCases @(
        @{ Scenario = 'missing value'; Exists = $false; Kind = 'DWord'; Value = 1 }
        @{ Scenario = 'wrong type'; Exists = $true; Kind = 'String'; Value = '1' }
        @{ Scenario = 'wrong value'; Exists = $true; Kind = 'DWord'; Value = 0 }
    ) {
        param($Scenario, $Exists, $Kind, $Value)
        $script:state.IgnoreWrite = $true
        $script:state.ValueExists = $Exists
        $script:state.Kind = [Microsoft.Win32.RegistryValueKind]$Kind
        $script:state.Value = $Value
        $result = Invoke-PolicyScript $remediation
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'Verification failed'
    }

    It 'does not touch the registry when initial logging fails for <Mode>' -TestCases @(
        @{ Mode = 'Detection' }
        @{ Mode = 'Remediation' }
    ) {
        param($Mode)
        $blocked = Join-Path $TestDrive 'blocked.log'
        Set-Content -LiteralPath $blocked -Value 'Not a directory'
        $target = if ($Mode -eq 'Detection') { $detection } else { $remediation }
        $result = Invoke-PolicyScript -Script $target -LogDirectory $blocked
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'Logging failed:'
        Should -Invoke Test-Path -Times 0 -Exactly -ParameterFilter { $LiteralPath -eq 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AAD' }
        Should -Invoke New-ItemProperty -Times 0 -Exactly
    }

    It 'returns failure if final logging fails after a successful registry write' {
        Mock Get-Item {
            $logPath = Join-Path $global:AutoAcceptSsoPesterState.LogDirectory 'Remediate-AutoAcceptSsoPermission.log'
            Remove-Item -LiteralPath $logPath
            New-Item -Path $logPath -ItemType Directory | Out-Null
            $key = [pscustomobject]@{}
            $key | Add-Member ScriptMethod GetValueNames { 'AutoAcceptSsoPermission' }
            $key | Add-Member ScriptMethod GetValueKind { param($name) [Microsoft.Win32.RegistryValueKind]::DWord }
            $key | Add-Member ScriptMethod GetValue { param($name) 1 }
            $key
        } -ParameterFilter { $LiteralPath -eq 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AAD' }
        $result = Invoke-PolicyScript $remediation
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match '^Logging failed:'
        Should -Invoke New-ItemProperty -Times 1 -Exactly
        $result.Output | Should -Match 'Result: Remediation successful:'
        $script:state.Value | Should -Be 1
    }
}
