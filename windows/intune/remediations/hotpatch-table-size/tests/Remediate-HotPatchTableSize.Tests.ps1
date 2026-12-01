#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }

BeforeAll {
    $remediation = Join-Path $PSScriptRoot '..\Remediate-HotPatchTableSize.ps1'
    function Invoke-RemediationScript {
        param([hashtable]$Options = @{})
        $output = @(& $remediation -LogDirectory $global:HotPatchRemediationTestState.LogDirectory @Options)
        [pscustomobject]@{ Code = $LASTEXITCODE; Lines = $output; Text = $output -join "`n" }
    }
}

Describe 'HotPatchTableSize remediation contract' {
    BeforeEach {
        $global:HotPatchRemediationTestState = @{
            Present = $true; Value = [int]4096; Kind = 'DWord'; ReadFails = $false; ReadCount = 0; Administrator = $true
            PromoteBeforeWrite = $false; MarkerExists = $false; Previous = $null; At = $null
            DenyMarker = $false; CorruptMarker = $false; IgnoreMarkerTimestampWrite = $false
            DenyTarget = $false; IgnoreTargetWrite = $false
            Sequence = [Collections.Generic.List[string]]::new()
            LogDirectory = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        }
        Mock New-Object {
            & (Get-Command New-Object -CommandType Cmdlet) -TypeName $TypeName -ArgumentList $ArgumentList
        }
        Mock New-Object {
            $principal = [pscustomobject]@{ Administrator = $global:HotPatchRemediationTestState.Administrator }
            $principal | Add-Member ScriptMethod IsInRole { param($role) $this.Administrator }
            $principal
        } -ParameterFilter { $TypeName -eq 'Security.Principal.WindowsPrincipal' }
        Mock Get-Item {
            $s = $global:HotPatchRemediationTestState
            if ($LiteralPath -ne 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management') { throw 'Unexpected target read' }
            if ($s.ReadFails) { throw 'Registry read denied' }
            $s.ReadCount++
            if ($s.PromoteBeforeWrite -and $s.ReadCount -ge 2) { $s.Value = [int]16384 }
            $key = [pscustomobject]@{ Present = $s.Present; Value = $s.Value; Kind = $s.Kind }
            $key | Add-Member ScriptMethod GetValueNames { if ($this.Present) { 'HotPatchTableSize' } }
            $key | Add-Member ScriptMethod GetValueKind { param($name) [Microsoft.Win32.RegistryValueKind]$this.Kind }
            $key | Add-Member ScriptMethod GetValue { param($name) $this.Value }
            $key | Add-Member ScriptMethod Close { }
            $key
        }
        Mock Test-Path {
            if ($LiteralPath -ne 'HKLM:\SOFTWARE\HotPatchTableSizeRemediation') { throw 'Unexpected marker probe' }
            $global:HotPatchRemediationTestState.MarkerExists
        }
        Mock Get-ItemProperty {
            $s = $global:HotPatchRemediationTestState
            if ($LiteralPath -ne 'HKLM:\SOFTWARE\HotPatchTableSizeRemediation') { throw 'Unexpected marker read' }
            if ($null -eq $s.Previous -or $null -eq $s.At) { throw 'Incomplete marker' }
            [pscustomobject]@{ PreviousValue = $s.Previous; RemediatedAtUtc = if ($s.CorruptMarker) { 'invalid' } else { $s.At } }
        }
        Mock New-Item {
            if ($Path -eq 'HKLM:\SOFTWARE\HotPatchTableSizeRemediation') {
                if ($global:HotPatchRemediationTestState.DenyMarker) { throw 'Marker creation denied' }
                $global:HotPatchRemediationTestState.MarkerExists = $true
            } elseif ($ItemType -eq 'Directory' -and $Path.StartsWith($TestDrive, [StringComparison]::OrdinalIgnoreCase)) {
                [IO.Directory]::CreateDirectory($Path)
            } else { throw "Unexpected write outside TestDrive/marker: $Path" }
        }
        Mock New-ItemProperty {
            $s = $global:HotPatchRemediationTestState
            if ($LiteralPath -eq 'HKLM:\SOFTWARE\HotPatchTableSizeRemediation') {
                if ($s.DenyMarker) { throw 'Marker write denied' }
                if ($Name -eq 'PreviousValue') { $s.Previous = $Value }
                elseif ($Name -eq 'RemediatedAtUtc') {
                    if (-not $s.IgnoreMarkerTimestampWrite) { $s.At = $Value }
                }
                else { throw 'Unexpected marker value' }
                $s.Sequence.Add($Name)
            } elseif ($LiteralPath -eq 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management' -and $Name -eq 'HotPatchTableSize') {
                if ($s.DenyTarget) { throw 'Target write denied' }
                if ($PropertyType -ne 'DWord' -or $Value -ne 8192) { throw 'Wrong target write' }
                $s.Sequence.Add('Target')
                if (-not $s.IgnoreTargetWrite) { $s.Present = $true; $s.Value = [int]$Value; $s.Kind = 'DWord' }
            } else { throw 'Unexpected registry write' }
        }
    }

    AfterAll { Remove-Variable HotPatchRemediationTestState -Scope Global }

    It 'sets missing/lower DWORD <Label> to exactly hexadecimal 0x2000 and verifies' -TestCases @(
        @{ Label = 'missing'; Present = $false; Value = 0; Previous = 'NotSet' }
        @{ Label = 'decimal 2000'; Present = $true; Value = 2000; Previous = '0x7D0' }
        @{ Label = '0x1000'; Present = $true; Value = 4096; Previous = '0x1000' }
        @{ Label = 'one below the threshold'; Present = $true; Value = 8191; Previous = '0x1FFF' }
    ) {
        param($Label, $Present, $Value, $Previous)
        $s = $global:HotPatchRemediationTestState
        $s.Present = $Present
        $s.Value = [int]$Value
        $r = Invoke-RemediationScript
        $r.Code | Should -Be 0
        $r.Lines.Count | Should -Be 1
        $r.Text | Should -Match 'RESTART REQUIRED'
        $s.Value | Should -Be 8192
        $s.Previous | Should -Be $Previous
        $s.Sequence.IndexOf('PreviousValue') | Should -BeLessThan $s.Sequence.IndexOf('Target')
        $s.Sequence.IndexOf('RemediatedAtUtc') | Should -BeLessThan $s.Sequence.IndexOf('Target')
        Should -Invoke New-ItemProperty -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'HotPatchTableSize' -and $PropertyType -eq 'DWord' -and $Value -eq 8192
        }
        $s.ReadCount | Should -Be 3
    }
    It 'preserves compliant DWORD <Value> without target or marker writes' -TestCases @(
        @{ Value = 8192 }; @{ Value = 16384 }; @{ Value = -1 }
    ) {
        param($Value)
        $global:HotPatchRemediationTestState.Value = [int]$Value
        (Invoke-RemediationScript).Code | Should -Be 0
        Should -Invoke New-ItemProperty -Times 0 -Exactly
    }
    It 'does not lower a compliant value that appears immediately before writing' {
        $s = $global:HotPatchRemediationTestState
        $s.PromoteBeforeWrite = $true
        $r = Invoke-RemediationScript
        $r.Code | Should -Be 0
        $s.Value | Should -Be 16384
        $r.Text | Should -Match 'No write'
        Should -Invoke New-ItemProperty -Times 0 -ParameterFilter { $Name -eq 'HotPatchTableSize' }
    }
    It 'fails safely on registry read denial before marker or target writes' {
        $global:HotPatchRemediationTestState.ReadFails = $true
        $r = Invoke-RemediationScript
        $r.Code | Should -Be 1
        $r.Text | Should -Match 'Registry read denied'
        Should -Invoke New-ItemProperty -Times 0
    }
    It 'refuses a numeric value with wrong type <Kind>' -TestCases @(@{ Kind = 'String' }; @{ Kind = 'QWord' }) {
        param($Kind)
        $global:HotPatchRemediationTestState.Kind = $Kind
        (Invoke-RemediationScript).Code | Should -Be 1
        Should -Invoke New-ItemProperty -Times 0
    }
    It 'stops before target changes when a backup cannot be created' {
        $global:HotPatchRemediationTestState.DenyMarker = $true
        (Invoke-RemediationScript).Code | Should -Be 1
        Should -Invoke New-ItemProperty -Times 0 -ParameterFilter { $Name -eq 'HotPatchTableSize' }
    }
    It 'does not report success when the backup read-back is corrupt' {
        $global:HotPatchRemediationTestState.CorruptMarker = $true
        (Invoke-RemediationScript).Code | Should -Be 1
        Should -Invoke New-ItemProperty -Times 0 -ParameterFilter { $Name -eq 'HotPatchTableSize' }
    }
    It 'requires exact marker read-back before changing the target' {
        $s = $global:HotPatchRemediationTestState
        $s.MarkerExists = $true
        $s.Previous = '0x1000'
        $s.At = '2026-11-30T12:00:00.0000000+00:00'
        $s.IgnoreMarkerTimestampWrite = $true
        $r = Invoke-RemediationScript
        $r.Code | Should -Be 1
        $r.Text | Should -Match 'marker read-back verification failed'
        Should -Invoke New-ItemProperty -Times 0 -ParameterFilter { $Name -eq 'HotPatchTableSize' }
    }
    It 'retains the first valid rollback baseline on repeated drift remediation' {
        $s = $global:HotPatchRemediationTestState
        $s.MarkerExists = $true
        $s.Previous = 'NotSet'
        $s.At = '2026-11-30T12:00:00.0000000+00:00'
        (Invoke-RemediationScript).Code | Should -Be 0
        $s.Previous | Should -Be 'NotSet'
        Should -Invoke New-ItemProperty -Times 0 -ParameterFilter { $Name -eq 'PreviousValue' }
    }
    It 'refuses to overwrite an incomplete existing rollback marker' {
        $global:HotPatchRemediationTestState.MarkerExists = $true
        (Invoke-RemediationScript).Code | Should -Be 1
        Should -Invoke New-ItemProperty -Times 0
    }
    It 'reports a failed target write while retaining the pre-change backup' {
        $s = $global:HotPatchRemediationTestState
        $s.DenyTarget = $true
        (Invoke-RemediationScript).Code | Should -Be 1
        $s.Previous | Should -Be '0x1000'
        $s.Value | Should -Be 4096
    }
    It 'fails when a write did not persist or was reverted by policy' {
        $global:HotPatchRemediationTestState.IgnoreTargetWrite = $true
        $r = Invoke-RemediationScript
        $r.Code | Should -Be 1
        $r.Text | Should -Match 'Verification failed'
    }
    It 'supports script-level WhatIf with logging but no registry writes' {
        $r = Invoke-RemediationScript @{ WhatIf = $true }
        $r.Code | Should -Be 0
        $r.Lines.Count | Should -Be 1
        $r.Text | Should -Match 'Preview only'
        Should -Invoke New-ItemProperty -Times 0
        Should -Invoke New-Item -Times 0 -ParameterFilter { $Path -like 'HKLM:*' }
        [IO.File]::Exists((Join-Path $global:HotPatchRemediationTestState.LogDirectory 'Remediate-HotPatchTableSize.log')) | Should -BeTrue
    }
    It 'is idempotent and keeps valid CMTrace logs on a repeated run' {
        (Invoke-RemediationScript).Code | Should -Be 0
        (Invoke-RemediationScript).Code | Should -Be 0
        Should -Invoke New-ItemProperty -Times 1 -Exactly -ParameterFilter { $Name -eq 'HotPatchTableSize' }
        $lines = Get-Content (Join-Path $global:HotPatchRemediationTestState.LogDirectory 'Remediate-HotPatchTableSize.log')
        $lines.Count | Should -Be 5
        foreach ($line in $lines) {
            $line | Should -Match '^<!\[LOG\[.*\]LOG\]!><time="\d{2}:\d{2}:\d{2}\.\d{3}\+000" date="\d{2}-\d{2}-\d{4}" component="HotPatchTableSize.Remediation" context="" type="[123]" thread="\d+" file="Remediate-HotPatchTableSize.ps1">$'
        }
    }
    It 'does not modify registry state when logging is unavailable before the change' {
        $blocker = Join-Path $TestDrive 'blocked-log-directory'
        [IO.File]::WriteAllText($blocker, 'fixture')
        $global:HotPatchRemediationTestState.LogDirectory = $blocker
        $r = Invoke-RemediationScript
        $r.Code | Should -Be 1
        $r.Text | Should -Match 'Logging failed'
        Should -Invoke New-ItemProperty -Times 0
    }
    It 'reports a post-change log failure honestly without automatic rollback' {
        Mock New-Item { throw 'Post-change logging unavailable' } -ParameterFilter {
            $ItemType -eq 'Directory' -and $global:HotPatchRemediationTestState.Sequence.Contains('Target')
        }
        $r = Invoke-RemediationScript
        $r.Code | Should -Be 1
        $r.Text | Should -Match '^Logging failed:.*Post-change logging unavailable'
        $global:HotPatchRemediationTestState.Value | Should -Be 8192
        $global:HotPatchRemediationTestState.Previous | Should -Be '0x1000'
    }
    It 'rejects unsupported execution before backup or target changes' {
        . $remediation -LogDirectory $global:HotPatchRemediationTestState.LogDirectory
        Mock Assert-ExecutionContext { throw 'Use 64-bit PowerShell on Windows' }
        $result = @(Invoke-Remediation)
        $result[-1] | Should -Be 1
        Should -Invoke Get-Item -Times 0
        Should -Invoke New-ItemProperty -Times 0
    }
    It 'refuses a manual non-elevated run before backup or target changes' {
        $global:HotPatchRemediationTestState.Administrator = $false
        $r = Invoke-RemediationScript
        $r.Code | Should -Be 1
        $r.Text | Should -Match 'Administrator or SYSTEM context required'
        Should -Invoke Get-Item -Times 0
        Should -Invoke New-ItemProperty -Times 0
    }
}
