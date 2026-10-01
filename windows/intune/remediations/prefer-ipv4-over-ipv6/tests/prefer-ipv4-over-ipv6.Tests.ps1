#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

BeforeAll {
    $script:PackageRoot = Split-Path -Path $PSScriptRoot -Parent
    $script:DetectPath = Join-Path $script:PackageRoot 'Detect.ps1'
    $script:RemediatePath = Join-Path $script:PackageRoot 'Remediate.ps1'
    $script:DetectText = Get-Content -LiteralPath $script:DetectPath -Raw
    $script:RemediateText = Get-Content -LiteralPath $script:RemediatePath -Raw

    $script:DetectParseErrors = $null
    $script:RemediateParseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile(
        $script:DetectPath,
        [ref] $null,
        [ref] $script:DetectParseErrors) | Out-Null
    [System.Management.Automation.Language.Parser]::ParseFile(
        $script:RemediatePath,
        [ref] $null,
        [ref] $script:RemediateParseErrors) | Out-Null

    . $script:DetectPath -TestMode
    . $script:RemediatePath -TestMode
}

Describe 'Prefer IPv4 package - static contract' {
    It 'parses both Intune scripts without syntax errors' {
        $script:DetectParseErrors | Should -BeNullOrEmpty
        $script:RemediateParseErrors | Should -BeNullOrEmpty
    }

    It 'uses the documented DisabledComponents value 0x20' {
        $script:DetectText | Should -Match '\$script:DesiredValue = 32'
        $script:RemediateText | Should -Match '\$script:DesiredValue = 32'
        $script:DetectText | Should -Match 'Tcpip6\\Parameters'
    }

    It 'contains no imported PAW metadata or signature block' {
        $combinedText = $script:DetectText + $script:RemediateText
        $combinedText | Should -Not -Match 'PAW|group-paw|tag-paw|Begin signature block'
    }

    It 'supports WhatIf for the state-changing script' {
        (Get-Command -Name $script:RemediatePath).Parameters.Keys | Should -Contain 'WhatIf'
    }

    It 'uses the required CMTrace log directory priority' {
        $ccmIndex = $script:RemediateText.IndexOf("'CCM\Logs'")
        $windowsIndex = $script:RemediateText.IndexOf("'Logs'", $ccmIndex + 1)
        $imeIndex = $script:RemediateText.IndexOf("'Microsoft\IntuneManagementExtension\Logs'")
        $fallbackIndex = $script:RemediateText.IndexOf("'Microsoft Scout\Logs'")

        $ccmIndex | Should -BeGreaterOrEqual 0
        $windowsIndex | Should -BeGreaterThan $ccmIndex
        $imeIndex | Should -BeGreaterThan $windowsIndex
        $fallbackIndex | Should -BeGreaterThan $imeIndex
    }
}

Describe 'Invoke-PreferIPv4Detection' {
    BeforeEach {
        Mock Get-ItemProperty { [pscustomobject]@{ DisabledComponents = 32 } }
    }

    It 'returns compliant only for decimal 32' {
        Invoke-PreferIPv4Detection | Should -Be 0
    }

    It 'requests remediation when the value is missing' {
        Mock Get-ItemProperty { [pscustomobject]@{ PSPath = 'HKLM:\Test' } }

        Invoke-PreferIPv4Detection | Should -Be 1
    }

    It 'requests remediation for another bitmask' {
        Mock Get-ItemProperty { [pscustomobject]@{ DisabledComponents = 16 } }

        Invoke-PreferIPv4Detection | Should -Be 1
    }

    It 'returns non-compliant when the registry cannot be read' {
        Mock Get-ItemProperty { throw 'registry unavailable' }

        Invoke-PreferIPv4Detection | Should -Be 1
    }
}

Describe 'Invoke-PreferIPv4Remediation' {
    BeforeEach {
        Mock Write-CMTraceLog { }
        Mock New-ItemProperty { [pscustomobject]@{ DisabledComponents = 32 } }
        Mock Get-ItemProperty { [pscustomobject]@{ DisabledComponents = 32 } }
    }

    It 'does nothing when the desired value already exists' {
        Invoke-PreferIPv4Remediation | Should -Be 0

        Should -Invoke New-ItemProperty -Times 0 -Exactly
    }

    It 'creates a DWORD value and verifies a missing setting' {
        $script:registryRead = 0
        Mock Get-ItemProperty {
            $script:registryRead++
            if ($script:registryRead -eq 1) {
                return [pscustomobject]@{ PSPath = 'HKLM:\Test' }
            }
            [pscustomobject]@{ DisabledComponents = 32 }
        }

        Invoke-PreferIPv4Remediation -Confirm:$false | Should -Be 0

        Should -Invoke New-ItemProperty -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'DisabledComponents' -and
            $Value -eq 32 -and
            $PropertyType -eq 'DWord' -and
            $Force
        }
    }

    It 'replaces another bitmask with the explicit desired value' {
        $script:registryRead = 0
        Mock Get-ItemProperty {
            $script:registryRead++
            [pscustomobject]@{ DisabledComponents = if ($script:registryRead -eq 1) { 17 } else { 32 } }
        }

        Invoke-PreferIPv4Remediation -Confirm:$false | Should -Be 0

        Should -Invoke New-ItemProperty -Times 1 -Exactly -ParameterFilter { $Value -eq 32 }
    }

    It 'does not write during WhatIf' {
        Mock Get-ItemProperty { [pscustomobject]@{ DisabledComponents = 0 } }

        Invoke-PreferIPv4Remediation -WhatIf | Should -Be 0

        Should -Invoke New-ItemProperty -Times 0 -Exactly
    }

    It 'fails when registry verification does not observe the desired value' {
        Mock Get-ItemProperty { [pscustomobject]@{ DisabledComponents = 0 } }

        Invoke-PreferIPv4Remediation -Confirm:$false | Should -Be 1

        Should -Invoke New-ItemProperty -Times 1 -Exactly
        Should -Invoke Write-CMTraceLog -Times 1 -ParameterFilter { $Severity -eq 3 }
    }

    It 'fails without throwing when the registry write fails' {
        Mock Get-ItemProperty { [pscustomobject]@{ DisabledComponents = 0 } }
        Mock New-ItemProperty { throw 'access denied' }

        { $script:result = Invoke-PreferIPv4Remediation -Confirm:$false } | Should -Not -Throw
        $script:result | Should -Be 1
        Should -Invoke Write-CMTraceLog -Times 1 -ParameterFilter { $Severity -eq 3 }
    }
}
