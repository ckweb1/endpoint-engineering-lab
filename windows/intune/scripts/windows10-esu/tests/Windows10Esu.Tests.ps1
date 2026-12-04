#Requires -Version 5.1
BeforeAll {
    $topic = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $topic 'Windows10Esu.psm1') -Force
    $ids = @{
        1 = 'f520e45e-7413-4a34-a497-d2765967d094'
        2 = '1043add5-23b1-4afb-9a0f-64343c8f3f8d'
        3 = '83d49986-add3-41d7-ba33-87c7bfb5c0fb'
    }

    # Synthetic test strings, never real licensing material.
    $testKeys = @{
        1 = 'AAAAA-BBBBB-CCCCC-DDDDD-11111'
        2 = 'AAAAA-BBBBB-CCCCC-DDDDD-22222'
        3 = 'AAAAA-BBBBB-CCCCC-DDDDD-33333'
    }
    function Invoke-TestInstallation {
        param([switch] $WhatIf)
        Invoke-EsuInstallation -KeyFile $script:keyFile -ConfigurationPath $script:configuration `
            -InstallDirectory (Join-Path $TestDrive 'installed') -LogPath $script:logPath -WhatIf:$WhatIf -Confirm:$false
    }
}

Describe 'Guarded ESU licensing' {
    BeforeEach {
        $script:configuration = Join-Path $TestDrive 'EsuDeployment.json'
        $script:keyFile = Join-Path $TestDrive 'EsuKeys.private.json'
        $script:logPath = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.log')
        [IO.File]::WriteAllText($script:configuration, '{"Format":"windows10-esu","Version":1,"Years":[1,2]}')
        [IO.File]::WriteAllText($script:keyFile, (@{ Keys = @{ '1' = $testKeys[1]; '2' = $testKeys[2]; '3' = $testKeys[3] } } | ConvertTo-Json))
        $global:Windows10EsuTest = @{
            Ids = $ids; Keys = $testKeys; Products = @{}; Installed = @(); Activated = @()
            ReturnCode = 0; FailMethod = $false; WrongYear = $false
            Os = [pscustomobject]@{ ProductType = 1; BuildNumber = '19045' }
            Version = [pscustomobject]@{ EditionID = 'Professional'; UBR = 6456 }
            Preparation = $true
        }
        Mock -ModuleName Windows10Esu Assert-EsuHost {}
        Mock -ModuleName Windows10Esu Assert-EsuPrivateFile {}
        Mock -ModuleName Windows10Esu Set-EsuDeploymentFile {}
        Mock -ModuleName Windows10Esu Test-Path { $false } -ParameterFilter { $LiteralPath -like 'HKLM:*' }
        Mock -ModuleName Windows10Esu Get-ItemProperty { $global:Windows10EsuTest.Version }
        Mock -ModuleName Windows10Esu Get-CimInstance {
            $s = $global:Windows10EsuTest
            switch ($ClassName) {
                'Win32_OperatingSystem' { $s.Os }
                'Win32_QuickFixEngineering' { if ($s.Preparation) { [pscustomobject]@{ HotFixID = 'KB5072653' } } }
                'SoftwareLicensingService' {
                    New-CimInstance -ClassName SoftwareLicensingService -ClientOnly -Property @{ Version = 'test' }
                }
                'SoftwareLicensingProduct' {
                    if ($Filter -notmatch "^ID = '([0-9a-f-]+)'$") { throw 'Unexpected licensing query' }
                    $id = $Matches[1]
                    if ($s.Products.ContainsKey($id)) { $s.Products[$id] }
                }
                default { throw 'Unexpected CIM class' }
            }
        }
        Mock -ModuleName Windows10Esu Invoke-CimMethod {
            $s = $global:Windows10EsuTest
            if ($s.FailMethod) { throw ('Provider echoed ' + $s.Keys[1]) }
            if ($s.ReturnCode -ne 0) { return [pscustomobject]@{ ReturnValue = $s.ReturnCode } }
            if ($MethodName -eq 'InstallProductKey') {
                $year = @(1, 2, 3 | Where-Object { $s.Keys[$_] -ceq $Arguments.ProductKey })[0]
                $s.Installed += $year
                if (-not $s.WrongYear) {
                    $s.Products[$s.Ids[$year]] = New-CimInstance -ClassName SoftwareLicensingProduct -ClientOnly -Property @{
                        ID = $s.Ids[$year]; PartialProductKey = $Arguments.ProductKey.Substring(24); LicenseStatus = [uint32]0
                    }
                }
            } elseif ($MethodName -eq 'Activate') {
                $s.Activated += $InputObject.ID
                $s.Products[$InputObject.ID].LicenseStatus = 1
            } else { throw 'Unexpected licensing method' }
            [pscustomobject]@{ ReturnValue = 0 }
        }
    }

    AfterAll { Remove-Variable -Name Windows10EsuTest -Scope Global }

    It 'installs and verifies every selected activation ID and is idempotent on a second run' {
        $first = Invoke-TestInstallation
        $first.Preview | Should -BeFalse
        $global:Windows10EsuTest.Installed -join ',' | Should -Be '1,2'
        $global:Windows10EsuTest.Activated -join ',' | Should -Be ($ids[1] + ',' + $ids[2])
        $null = Invoke-TestInstallation
        Should -Invoke -ModuleName Windows10Esu Invoke-CimMethod -Times 4 -Exactly
        Test-EsuDeployment -ConfigurationPath $script:configuration -LogPath $script:logPath | Should -BeTrue
        $log = [IO.File]::ReadAllText($script:logPath)
        $log | Should -Match '<!\[LOG\[.*\]LOG\]!><time="\d{2}:\d{2}:\d{2}\.\d{3}\+000"'
        foreach ($key in $testKeys.Values) { $log | Should -Not -Match ([regex]::Escape($key)) }
    }

    It 'accepts a specifically selected year 3 without requiring unrelated keys' {
        [IO.File]::WriteAllText($script:configuration, '{"Years":[3],"Version":1,"Format":"windows10-esu"}')
        $null = Invoke-TestInstallation
        $global:Windows10EsuTest.Installed -join ',' | Should -Be '3'
        $global:Windows10EsuTest.Activated[0] | Should -Be $ids[3]
    }

    It 'activates an already installed year without replacing its key' {
        foreach ($year in 1, 2) {
            $global:Windows10EsuTest.Products[$ids[$year]] = New-CimInstance -ClassName SoftwareLicensingProduct -ClientOnly -Property @{
                ID = $ids[$year]; PartialProductKey = 'ZZZZZ'; LicenseStatus = [uint32]0
            }
        }
        $null = Invoke-TestInstallation
        $global:Windows10EsuTest.Installed.Count | Should -Be 0
        $global:Windows10EsuTest.Activated.Count | Should -Be 2
    }

    It 'previews without deploying files or calling licensing methods' {
        (Invoke-TestInstallation -WhatIf).Preview | Should -BeTrue
        Should -Invoke -ModuleName Windows10Esu Set-EsuDeploymentFile -Times 0 -Exactly
        Should -Invoke -ModuleName Windows10Esu Invoke-CimMethod -Times 0 -Exactly
    }

    It 'does not treat a licensed unrelated ID with a matching partial key as ESU compliance' {
        $global:Windows10EsuTest.Products['unrelated'] = [pscustomobject]@{
            ID = 'unrelated'; PartialProductKey = '11111'; LicenseStatus = 1
        }
        Test-EsuDeployment -ConfigurationPath $script:configuration -LogPath $script:logPath | Should -BeFalse
        Should -Invoke -ModuleName Windows10Esu Invoke-CimMethod -Times 0 -Exactly
    }

    It 'fails if year 2 fails even when year 1 is already licensed' {
        $global:Windows10EsuTest.Products[$ids[1]] = New-CimInstance -ClassName SoftwareLicensingProduct -ClientOnly -Property @{
            ID = $ids[1]; PartialProductKey = '11111'; LicenseStatus = [uint32]1
        }
        $global:Windows10EsuTest.ReturnCode = 5
        { Invoke-TestInstallation } | Should -Throw '*ESU_LICENSING_METHOD_NONZERO*'
        Test-EsuDeployment -ConfigurationPath $script:configuration -LogPath $script:logPath | Should -BeFalse
    }

    It 'rejects a provider result without ReturnValue' {
        Mock -ModuleName Windows10Esu Invoke-CimMethod { [pscustomobject]@{ ReturnValue = $null } }
        { Invoke-TestInstallation } | Should -Throw '*ESU_LICENSING_METHOD_NONZERO*'
    }

    It 'redacts provider errors that echo key arguments' {
        $global:Windows10EsuTest.FailMethod = $true
        $caught = $null
        try { $null = Invoke-TestInstallation } catch { $caught = $_ }
        $caught | Should -Not -BeNullOrEmpty
        (Get-EsuErrorCode -Record $caught) | Should -Be 'ESU_LICENSING_METHOD_FAILED'
        ($caught | Out-String) | Should -Not -Match ([regex]::Escape($testKeys[1]))
        [IO.File]::ReadAllText($script:logPath) | Should -Not -Match ([regex]::Escape($testKeys[1]))
    }

    It 'never declares success without verified licensing state' {
        Mock -ModuleName Windows10Esu Wait-EsuProduct { throw 'ESU_LICENSE_VERIFICATION_TIMEOUT' }
        { Invoke-TestInstallation } | Should -Throw '*ESU_LICENSE_VERIFICATION_TIMEOUT*'
        Should -Invoke -ModuleName Windows10Esu Invoke-CimMethod -Times 1 -Exactly
    }

    It 'does not activate a newly installed key for a different selected year' {
        Mock -ModuleName Windows10Esu Wait-EsuProduct {
            [pscustomobject]@{ ID = $global:Windows10EsuTest.Ids[1]; PartialProductKey = 'XXXXX'; LicenseStatus = 0 }
        }
        { Invoke-TestInstallation } | Should -Throw '*ESU_INSTALLED_KEY_DOES_NOT_MATCH_SELECTED_YEAR*'
        $global:Windows10EsuTest.Activated.Count | Should -Be 0
    }

    It 'stops before licensing on unsupported OS, edition or missing preparation package' -TestCases @(
        @{ Fault = 'Windows11' }, @{ Fault = 'Server' }, @{ Fault = 'LTSC' },
        @{ Fault = 'OldUpdate' }, @{ Fault = 'MissingPreparation' }
    ) {
        param($Fault)
        switch ($Fault) {
            'Windows11' { $global:Windows10EsuTest.Os.BuildNumber = '26100' }
            'Server' { $global:Windows10EsuTest.Os.ProductType = 3 }
            'LTSC' { $global:Windows10EsuTest.Version.EditionID = 'EnterpriseS' }
            'OldUpdate' { $global:Windows10EsuTest.Version.UBR = 6455 }
            'MissingPreparation' { $global:Windows10EsuTest.Preparation = $false }
        }
        { Invoke-TestInstallation } | Should -Throw '*ESU_*'
        Should -Invoke -ModuleName Windows10Esu Invoke-CimMethod -Times 0 -Exactly
        Should -Invoke -ModuleName Windows10Esu Set-EsuDeploymentFile -Times 0 -Exactly
    }

    It 'refuses a configuration with invalid, duplicate, empty or string years' -TestCases @(
        @{ Years = '[]' }, @{ Years = '[1,1]' }, @{ Years = '[4]' }, @{ Years = '["1"]' }, @{ Years = '1' }
    ) {
        param($Years)
        [IO.File]::WriteAllText($script:configuration, ('{"Format":"windows10-esu","Version":1,"Years":' + $Years + '}'))
        { Invoke-TestInstallation } | Should -Throw '*ESU_*'
        Should -Invoke -ModuleName Windows10Esu Invoke-CimMethod -Times 0 -Exactly
    }

    It 'refuses placeholder, missing or malformed private keys without echoing file content' -TestCases @(
        @{ Json = '{"Keys":{"1":"<YEAR-1-ESU-MAK>"}}' }
        @{ Json = '{"Keys":{}}' }
        @{ Json = '{"Keys":{"1":"short"}}' }
        @{ Json = '{not-json' }
    ) {
        param($Json)
        [IO.File]::WriteAllText($script:keyFile, $Json)
        { Invoke-TestInstallation } | Should -Throw '*ESU_*'
        Should -Invoke -ModuleName Windows10Esu Invoke-CimMethod -Times 0 -Exactly
    }

    It 'fails closed on broad key-file permissions or a failed deployment-file copy' {
        Mock -ModuleName Windows10Esu Assert-EsuPrivateFile { throw 'ESU_PRIVATE_FILE_ACL_TOO_BROAD' }
        { Invoke-TestInstallation } | Should -Throw '*ESU_PRIVATE_FILE_ACL_TOO_BROAD*'
        Mock -ModuleName Windows10Esu Assert-EsuPrivateFile {}
        Mock -ModuleName Windows10Esu Set-EsuDeploymentFile { throw 'ESU_DEPLOYMENT_COPY_MISMATCH' }
        { Invoke-TestInstallation } | Should -Throw '*ESU_DEPLOYMENT_COPY_MISMATCH*'
        Should -Invoke -ModuleName Windows10Esu Invoke-CimMethod -Times 0 -Exactly
    }

    It 'fails before licensing if CMTrace cannot be written' {
        Mock -ModuleName Windows10Esu Write-EsuLog { throw 'Test log unavailable' }
        { Invoke-TestInstallation } | Should -Throw
        Should -Invoke -ModuleName Windows10Esu Invoke-CimMethod -Times 0 -Exactly
    }

    It 'requires servicing restart completion before any licensing writes' {
        Mock -ModuleName Windows10Esu Test-Path { $true } -ParameterFilter { $LiteralPath -like 'HKLM:*RebootPending' }
        { Invoke-TestInstallation } | Should -Throw '*ESU_RESTART_REQUIRED*'
        Should -Invoke -ModuleName Windows10Esu Invoke-CimMethod -Times 0 -Exactly
    }

    It 'does not install or activate anything during a failed detection' {
        Mock -ModuleName Windows10Esu Get-CimInstance { throw 'Test provider unavailable' }
        { Test-EsuDeployment -ConfigurationPath $script:configuration -LogPath $script:logPath } | Should -Throw
        Should -Invoke -ModuleName Windows10Esu Invoke-CimMethod -Times 0 -Exactly
    }
}

Describe 'ESU package files and detection contract' {
    It 'deploys only the module and public configuration, never the key file' {
        InModuleScope Windows10Esu -Parameters @{ Root = $TestDrive } {
            param($Root)
            Mock Set-Acl {}
            $configuration = Join-Path $Root 'configuration.json'
            [IO.File]::WriteAllText($configuration, '{"Format":"windows10-esu","Version":1,"Years":[1]}')
            $directory = Join-Path $Root 'Windows10Esu'
            Set-EsuDeploymentFile -Directory $directory -ConfigurationPath $configuration -Confirm:$false
            @(Get-ChildItem -LiteralPath $directory -File).Count | Should -Be 2
            Test-Path -LiteralPath (Join-Path $directory 'Windows10Esu.psm1') | Should -BeTrue
            [IO.File]::ReadAllText((Join-Path $directory 'EsuDeployment.json')) | Should -Match '"Years":\[1\]'
        }
    }

    It 'refuses a root or unintended install directory before changing permissions' {
        InModuleScope Windows10Esu {
            Mock Set-Acl {}
            { Set-EsuDeploymentFile -Directory 'C:\' -ConfigurationPath 'not-read' -Confirm:$false } |
                Should -Throw '*ESU_UNSAFE_INSTALL_DIRECTORY*'
            Should -Invoke Set-Acl -Times 0 -Exactly
        }
    }

    It 'accepts a restricted private file and rejects one readable by Everyone' {
        InModuleScope Windows10Esu -Parameters @{ Root = $TestDrive } {
            param($Root)
            $file = Join-Path $Root 'acl-test.private.json'
            [IO.File]::WriteAllText($file, '{}')
            $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
            $acl = [Security.AccessControl.FileSecurity]::new()
            $acl.SetOwner($identity.User)
            $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($identity.User, 'FullControl', 'Allow'))
            $identity.Dispose()
            Mock Get-Acl ({ $acl }.GetNewClosure())
            { Assert-EsuPrivateFile -Path $file } | Should -Not -Throw
            $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
                [Security.Principal.SecurityIdentifier]::new('S-1-1-0'), 'Read', 'Allow'))
            { Assert-EsuPrivateFile -Path $file } | Should -Throw '*ESU_PRIVATE_FILE_ACL_TOO_BROAD*'
        }
    }

    It 'uses Win32 stdout and exit codes only for verified detection' -TestCases @(
        @{ Compliant = $true; ExpectedExit = 0 }
        @{ Compliant = $false; ExpectedExit = 1 }
    ) {
        param($Compliant, $ExpectedExit)
        $directory = Join-Path $TestDrive 'detection'
        $null = [IO.Directory]::CreateDirectory($directory)
        [IO.File]::WriteAllText((Join-Path $directory 'Windows10Esu.psm1'), '')
        [IO.File]::WriteAllText((Join-Path $directory 'EsuDeployment.json'), '{}')
        Mock Import-Module {}
        Mock Test-EsuDeployment ({ $Compliant }.GetNewClosure())
        $output = & (Join-Path $topic 'Detect-Windows10Esu.ps1') -InstallDirectory $directory
        $LASTEXITCODE | Should -Be $ExpectedExit
        if ($Compliant) { ($output -join "`n") | Should -Match '^Detected:' }
        else { $output | Should -BeNullOrEmpty }
    }
}
