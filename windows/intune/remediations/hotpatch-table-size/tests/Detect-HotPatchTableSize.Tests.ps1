#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }

BeforeAll {
    $detection = Join-Path $PSScriptRoot '..\Detect-HotPatchTableSize.ps1'
    function Invoke-DetectionScript {
        param([hashtable]$Options = @{})
        $output = @(& $detection -LogDirectory $global:HotPatchDetectionTestState.LogDirectory @Options)
        [pscustomobject]@{ Code = $LASTEXITCODE; Lines = $output; Text = $output -join "`n" }
    }
}

Describe 'HotPatchTableSize detection contract' {
    BeforeEach {
        $global:HotPatchDetectionTestState = @{
            Present = $true; Value = [int]8192; Kind = 'DWord'; ReadFails = $false; Administrator = $true
            Marker = $null; PolicyExists = $false; PolicyValue = 1; PolicyKind = 'DWord'
            CimFails = $false; LastBoot = [datetime]'2026-11-30T10:00:00Z'
            LogDirectory = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        }
        Mock New-Object {
            & (Get-Command New-Object -CommandType Cmdlet) -TypeName $TypeName -ArgumentList $ArgumentList
        }
        Mock New-Object {
            $principal = [pscustomobject]@{ Administrator = $global:HotPatchDetectionTestState.Administrator }
            $principal | Add-Member ScriptMethod IsInRole { param($role) $this.Administrator }
            $principal
        } -ParameterFilter { $TypeName -eq 'Security.Principal.WindowsPrincipal' }
        Mock Get-Item {
            $s = $global:HotPatchDetectionTestState
            if ($s.ReadFails) { throw "Read denied`r`n]LOG]!>injected" }
            if ($LiteralPath -eq 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management') {
                $key = [pscustomobject]@{ Present = $s.Present; Value = $s.Value; Kind = $s.Kind; Name = 'HotPatchTableSize' }
            } elseif ($LiteralPath -eq 'HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\Update') {
                $key = [pscustomobject]@{ Present = $true; Value = $s.PolicyValue; Kind = $s.PolicyKind; Name = 'AllowRebootlessUpdates' }
            } else { throw "Unexpected registry read: $LiteralPath" }
            $key | Add-Member ScriptMethod GetValueNames { if ($this.Present) { $this.Name } }
            $key | Add-Member ScriptMethod GetValueKind { param($name) [Microsoft.Win32.RegistryValueKind]$this.Kind }
            $key | Add-Member ScriptMethod GetValue { param($name) $this.Value }
            $key | Add-Member ScriptMethod Close { }
            $key
        }
        Mock Test-Path {
            if ($LiteralPath -eq 'HKLM:\SOFTWARE\HotPatchTableSizeRemediation') {
                return ($null -ne $global:HotPatchDetectionTestState.Marker)
            }
            if ($LiteralPath -eq 'HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\Update') {
                return $global:HotPatchDetectionTestState.PolicyExists
            }
            throw "Unexpected Test-Path: $LiteralPath"
        }
        Mock Get-ItemProperty {
            if ($LiteralPath -ne 'HKLM:\SOFTWARE\HotPatchTableSizeRemediation') { throw 'Unexpected marker path' }
            $global:HotPatchDetectionTestState.Marker
        }
        Mock Get-CimInstance {
            if ($global:HotPatchDetectionTestState.CimFails) { throw 'Boot-time query denied' }
            [pscustomobject]@{ LastBootUpTime = $global:HotPatchDetectionTestState.LastBoot }
        }
        Mock New-Item {
            if ($ItemType -ne 'Directory' -or -not $Path.StartsWith($TestDrive, [StringComparison]::OrdinalIgnoreCase)) {
                throw "Unexpected write outside TestDrive: $Path"
            }
            [IO.Directory]::CreateDirectory($Path)
        }
        Mock New-ItemProperty { throw 'Detection must not write registry state' }
    }

    AfterAll { Remove-Variable HotPatchDetectionTestState -Scope Global }

    It 'reports <Label> with the correct exit code and exactly one output line' -TestCases @(
        @{ Label = 'missing'; Present = $false; Value = 0; Code = 1 }
        @{ Label = 'zero'; Present = $true; Value = 0; Code = 1 }
        @{ Label = 'decimal 2000'; Present = $true; Value = 2000; Code = 1 }
        @{ Label = '0x1000'; Present = $true; Value = 4096; Code = 1 }
        @{ Label = 'one below the threshold'; Present = $true; Value = 8191; Code = 1 }
        @{ Label = 'exactly 0x2000'; Present = $true; Value = 8192; Code = 0 }
        @{ Label = 'higher 0x4000'; Present = $true; Value = 16384; Code = 0 }
        @{ Label = 'unsigned maximum DWORD'; Present = $true; Value = -1; Code = 0 }
    ) {
        param($Label, $Present, $Value, $Code)
        $global:HotPatchDetectionTestState.Present = $Present
        $global:HotPatchDetectionTestState.Value = [int]$Value
        $r = Invoke-DetectionScript
        $r.Code | Should -Be $Code
        $r.Lines.Count | Should -Be 1
        Should -Invoke New-ItemProperty -Times 0 -Exactly
    }
    It 'rejects a numeric value stored as <Kind> rather than a DWORD' -TestCases @(
        @{ Kind = 'String' }; @{ Kind = 'QWord' }
    ) {
        param($Kind)
        $global:HotPatchDetectionTestState.Kind = $Kind
        $r = Invoke-DetectionScript
        $r.Code | Should -Be 2
        $r.Text | Should -Match 'must be REG_DWORD'
    }
    It 'does not mistake read denial for a missing value and sanitizes CMTrace messages' {
        $global:HotPatchDetectionTestState.ReadFails = $true
        $r = Invoke-DetectionScript
        $r.Code | Should -Be 2
        $r.Lines.Count | Should -Be 1
        $log = Get-Content (Join-Path $global:HotPatchDetectionTestState.LogDirectory 'Detect-HotPatchTableSize.log')
        $log.Count | Should -Be 2
        $log[-1] | Should -Match 'Read denied \]LOG\] !>injected.*ExitCode=2.*type="3"'
    }
    It 'retains the configurable missing-value exemption' {
        $global:HotPatchDetectionTestState.Present = $false
        (Invoke-DetectionScript @{ TreatMissingAsNonCompliant = $false }).Code | Should -Be 0
    }
    It 'does not silently enable enrollment filtering by default' {
        $global:HotPatchDetectionTestState.Present = $false
        (Invoke-DetectionScript).Code | Should -Be 1
        Should -Invoke Test-Path -Times 0 -ParameterFilter { $LiteralPath -like '*PolicyManager*' }
    }
    It 'skips a missing enrollment policy only when explicitly requested' {
        (Invoke-DetectionScript @{ RequireHotpatchEnrollment = $true }).Code | Should -Be 0
        Should -Invoke Get-Item -Times 0
    }
    It 'still detects enrolled devices when the enrollment filter is enabled' {
        $global:HotPatchDetectionTestState.PolicyExists = $true
        $global:HotPatchDetectionTestState.Value = [int]4096
        (Invoke-DetectionScript @{ RequireHotpatchEnrollment = $true }).Code | Should -Be 1
    }
    It 'reports enrollment read errors instead of claiming the device is out of scope' {
        $global:HotPatchDetectionTestState.PolicyExists = $true
        $global:HotPatchDetectionTestState.ReadFails = $true
        (Invoke-DetectionScript @{ RequireHotpatchEnrollment = $true }).Code | Should -Be 2
    }
    It 'reports <Label> from the backup timestamp and actual boot time' -TestCases @(
        @{ Label = 'a pending restart'; Boot = '2026-11-30T10:00:00Z'; Pending = $true }
        @{ Label = 'a completed restart'; Boot = '2026-11-30T14:00:00Z'; Pending = $false }
    ) {
        param($Label, $Boot, $Pending)
        $global:HotPatchDetectionTestState.Marker = [pscustomobject]@{
            PreviousValue = '0x1000'; RemediatedAtUtc = '2026-11-30T12:00:00.0000000+00:00'
        }
        $global:HotPatchDetectionTestState.LastBoot = [datetime]$Boot
        $r = Invoke-DetectionScript
        $r.Code | Should -Be 0
        if ($Pending) { $r.Text | Should -Match 'REBOOT PENDING' }
        else { $r.Text | Should -Not -Match 'REBOOT PENDING' }
    }
    It 'reports corrupt marker data instead of hiding a possibly pending restart' {
        $global:HotPatchDetectionTestState.Marker = [pscustomobject]@{ PreviousValue = '0x1000'; RemediatedAtUtc = 'broken' }
        (Invoke-DetectionScript).Code | Should -Be 2
    }
    It 'accepts the original package UTC Z timestamp format' {
        $global:HotPatchDetectionTestState.Marker = [pscustomobject]@{
            PreviousValue = 'NotSet'; RemediatedAtUtc = '2026-11-30T12:00:00.0000000Z'
        }
        $r = Invoke-DetectionScript
        $r.Code | Should -Be 0
        $r.Text | Should -Match 'REBOOT PENDING'
    }
    It 'rejects a 32-bit or unsupported execution context before reading managed state' {
        . $detection -LogDirectory $global:HotPatchDetectionTestState.LogDirectory
        Mock Assert-ExecutionContext { throw 'Use 64-bit PowerShell on Windows' }
        $result = @(Invoke-Detection)
        $result[-1] | Should -Be 2
        Should -Invoke Get-Item -Times 0
    }
    It 'reports missing administrator rights without triggering remediation' {
        $global:HotPatchDetectionTestState.Administrator = $false
        $r = Invoke-DetectionScript
        $r.Code | Should -Be 2
        $r.Text | Should -Match 'Administrator or SYSTEM context required'
        Should -Invoke Get-Item -Times 0
        Should -Invoke New-ItemProperty -Times 0
    }
    It 'reports boot-time query failure instead of claiming the restart is complete' {
        $global:HotPatchDetectionTestState.Marker = [pscustomobject]@{
            PreviousValue = '0x1000'; RemediatedAtUtc = '2026-11-30T12:00:00.0000000+00:00'
        }
        $global:HotPatchDetectionTestState.CimFails = $true
        (Invoke-DetectionScript).Code | Should -Be 2
    }
    It 'appends valid CMTrace records without a UTF-8 BOM' {
        (Invoke-DetectionScript).Code | Should -Be 0
        (Invoke-DetectionScript).Code | Should -Be 0
        $path = Join-Path $global:HotPatchDetectionTestState.LogDirectory 'Detect-HotPatchTableSize.log'
        $lines = @(Get-Content $path)
        $lines.Count | Should -Be 4
        foreach ($line in $lines) {
            $line | Should -Match '^<!\[LOG\[.*\]LOG\]!><time="\d{2}:\d{2}:\d{2}\.\d{3}\+000" date="\d{2}-\d{2}-\d{4}" component="HotPatchTableSize.Detection" context="" type="[123]" thread="\d+" file="Detect-HotPatchTableSize.ps1">$'
        }
        [IO.File]::ReadAllBytes($path)[0] | Should -Be 60
    }
    It 'makes logging failure an inspection error without registry writes' {
        $blocker = Join-Path $TestDrive 'not-a-directory'
        [IO.File]::WriteAllText($blocker, 'fixture')
        $global:HotPatchDetectionTestState.LogDirectory = $blocker
        $r = Invoke-DetectionScript
        $r.Code | Should -Be 2
        $r.Text | Should -Match 'Logging failed'
        Should -Invoke Get-Item -Times 0
    }
}
