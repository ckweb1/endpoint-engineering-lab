#Requires -Version 5.1
# Synthetic users and ephemeral in-memory public certificates only.
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$target = Join-Path (Split-Path $PSScriptRoot -Parent) 'Clear-CloudPkiPublishedCertificates.ps1'
$tokens = $null
$errors = $null
$null = [System.Management.Automation.Language.Parser]::ParseFile($target, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
$temp = Join-Path ([System.IO.Path]::GetTempPath()) "CloudPkiCleanupTests-$([guid]::NewGuid().ToString('N'))"
$null = [System.IO.Directory]::CreateDirectory($temp)
$tenant = '11111111-1111-1111-1111-111111111111'
$ca = '22222222-2222-2222-2222-222222222222'
$leaf = '33333333-3333-3333-3333-333333333333'
$user = '44444444-4444-4444-4444-444444444444'
$adGuid = '55555555-5555-5555-5555-555555555555'
$upn = 'test-user@example.invalid'
$passed = 0

function New-TestCertificate {
    param([string]$Name, [bool]$Smime = $true, [bool]$IsCa = $false)
    $rsa = [System.Security.Cryptography.RSACng]::new(2048)
    try {
        $request = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new(
            "CN=$Name", $rsa, [System.Security.Cryptography.HashAlgorithmName]::SHA256,
            [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $request.CertificateExtensions.Add(
            [System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($IsCa, $false, 0, $true))
        $oids = New-Object System.Security.Cryptography.OidCollection
        $oid = if ($Smime) { '1.3.6.1.5.5.7.3.4' } else { '1.3.6.1.5.5.7.3.2' }
        $null = $oids.Add([System.Security.Cryptography.Oid]::new($oid))
        $request.CertificateExtensions.Add(
            [System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]::new($oids, $false))
        $request.CreateSelfSigned([DateTimeOffset]::UtcNow.AddDays(-1), [DateTimeOffset]::UtcNow.AddDays(1))
    } finally { $rsa.Dispose() }
}

$cert = New-TestCertificate 'Synthetic target'
$other = New-TestCertificate 'Synthetic unrelated'
$root = New-TestCertificate 'Synthetic CA' $false $true
$nonSmime = New-TestCertificate 'Synthetic non-SMIME' $false
$publicType = [System.Security.Cryptography.X509Certificates.X509ContentType]::Cert
$targetBytes = $cert.Export($publicType)
$otherBytes = $other.Export($publicType)
$collection = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2Collection
$null = $collection.Add($cert)
$null = $collection.Add($root)
$bundle = $collection.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Pkcs7)
$null = $collection.Add($other)
$mixedBundle = $collection.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Pkcs7)

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Get-MgContext {
    [pscustomobject]@{
        TenantId = $global:CleanupOfflineState.GraphTenant
        AuthType = 'Delegated'; Environment = 'Global'
        Scopes = @('DeviceManagementCloudCA.ReadWrite.All', 'DeviceManagementConfiguration.Read.All')
    }
}
function Get-OrganizationConfig {
    [CmdletBinding()]param()
    [pscustomobject]@{ ExternalDirectoryOrganizationId = $global:CleanupOfflineState.ExchangeTenant }
}
function Invoke-MgGraphRequest {
    param($Method, $Uri, $OutputType)
    if ($global:CleanupOfflineState.Mixed -and $Method -eq 'GET' -and
        $Uri -eq "https://graph.microsoft.com/beta/deviceManagement/cloudCertificationAuthority/$ca/cloudCertificationAuthorityLeafCertificate/66666666-6666-6666-6666-666666666666") {
        return @{
            id = '66666666-6666-6666-6666-666666666666'; issuerId = $ca
            thumbprint = $other.Thumbprint; serialNumber = $other.SerialNumber
            certificateStatus = 'revoked'; userPrincipalName = 'second-user@example.invalid'
        }
    }
    if ($Method -ne 'GET' -or $OutputType -ne 'Hashtable' -or
        $Uri -ne "https://graph.microsoft.com/beta/deviceManagement/cloudCertificationAuthority/$ca/cloudCertificationAuthorityLeafCertificate/$leaf") {
        throw "Unexpected Graph operation: $Method $Uri"
    }
    @{
        id = $leaf; issuerId = $ca
        thumbprint = $global:CleanupOfflineState.Thumbprint
        serialNumber = $cert.SerialNumber
        certificateStatus = $global:CleanupOfflineState.CertificateStatus
        userPrincipalName = $upn
    }
}
function Get-Recipient {
    [CmdletBinding()]param($Identity)
    if ($global:CleanupOfflineState.Mixed -and $Identity -eq 'second-user@example.invalid') {
        return [pscustomobject]@{ RecipientType = 'UserMailbox'; ExternalDirectoryObjectId = '77777777-7777-7777-7777-777777777777' }
    }
    if ($Identity -ne $upn) { throw 'Unexpected recipient lookup.' }
    if ($global:CleanupOfflineState.BackupCollision) {
        [System.IO.File]::WriteAllText((Join-Path $global:CleanupOfflineState.Output "$user.xml"), 'preserve-backup')
    }
    [pscustomobject]@{
        RecipientType = $global:CleanupOfflineState.Kind
        ExternalDirectoryObjectId = $user
    }
}
function Get-Mailbox {
    [CmdletBinding()]param($Identity)
    if ($global:CleanupOfflineState.Mixed -and $Identity -eq '77777777-7777-7777-7777-777777777777') {
        return $global:CleanupOfflineState.CloudSecond
    }
    if ($Identity -ne $user) { throw 'Unexpected mailbox lookup.' }
    $global:CleanupOfflineState.CloudReads++
    if ($global:CleanupOfflineState.Concurrent -and $global:CleanupOfflineState.CloudReads -eq 2) {
        $global:CleanupOfflineState.Cloud.UserCertificate += ,$otherBytes
    }
    $global:CleanupOfflineState.Cloud
}
function Get-MailUser {
    [CmdletBinding()]param($Identity)
    Get-Mailbox -Identity $Identity
}
function Get-ADUser {
    [CmdletBinding()]param($Identity, $Server, $Properties)
    if ($Identity -ne $adGuid -or $Server -ne 'dc.example.invalid') { throw 'Unexpected AD lookup.' }
    $global:CleanupOfflineState.AD
}
function Set-ADUser {
    [CmdletBinding(SupportsShouldProcess)]param($Identity, $Server, $Remove)
    if ($Identity -ne $adGuid -or $Server -ne 'dc.example.invalid') { throw 'Unexpected AD mutation.' }
    if (-not $global:CleanupOfflineState.Cloud.IsDirSynced) { throw 'AD mutation for cloud-only user.' }
    $global:CleanupOfflineState.ADWrites++
    Apply-Removal $global:CleanupOfflineState.AD $Remove $false
}
function Set-Mailbox {
    [CmdletBinding(SupportsShouldProcess)]param($Identity, $UserCertificate, $UserSMimeCertificate)
    if ($Identity -eq '77777777-7777-7777-7777-777777777777' -and $global:CleanupOfflineState.Mixed) {
        $cloudObject = $global:CleanupOfflineState.CloudSecond
    } elseif ($Identity -eq $user -and -not $global:CleanupOfflineState.Cloud.IsDirSynced) {
        $cloudObject = $global:CleanupOfflineState.Cloud
    } else { throw 'Wrong cloud mutation target.' }
    $global:CleanupOfflineState.CloudWrites++
    $changes = @{}
    if ($PSBoundParameters.ContainsKey('UserCertificate')) { $changes.UserCertificate = $UserCertificate }
    if ($PSBoundParameters.ContainsKey('UserSMimeCertificate')) { $changes.UserSMimeCertificate = $UserSMimeCertificate }
    Apply-Removal $cloudObject $changes $true
}
function Set-MailUser {
    [CmdletBinding(SupportsShouldProcess)]param($Identity, $UserCertificate, $UserSMimeCertificate)
    $args = @{ Identity = $Identity; Confirm = $false }
    if ($PSBoundParameters.ContainsKey('UserCertificate')) { $args.UserCertificate = $UserCertificate }
    if ($PSBoundParameters.ContainsKey('UserSMimeCertificate')) { $args.UserSMimeCertificate = $UserSMimeCertificate }
    Set-Mailbox @args
}
function Apply-Removal {
    param($Object, $Changes, [bool]$Cloud)
    if ($global:CleanupOfflineState.WriteFails) { throw 'Simulated directory write failure.' }
    if ($global:CleanupOfflineState.WriteNoOp) { return }
    foreach ($attribute in $Changes.Keys) {
        $removals = @(if ($Cloud) { $Changes[$attribute].Remove } else { $Changes[$attribute] })
        $base64 = @(
            foreach ($value in $removals) {
                if ($value -is [string]) { $value } else { [Convert]::ToBase64String($value) }
            }
        )
        $Object.$attribute = @(
            foreach ($value in $Object.$attribute) {
                $encoded = if ($value -is [string]) { $value } else { [Convert]::ToBase64String($value) }
                if ($encoded -cnotin $base64) { ,$value }
            }
        )
    }
}

function Invoke-TestCase {
    param([string]$Name, [scriptblock]$Arrange, [scriptblock]$Check, [switch]$Preview, [switch]$ExpectError)
    $global:CleanupOfflineState = @{
        GraphTenant = $tenant; ExchangeTenant = $tenant; Thumbprint = $cert.Thumbprint
        CertificateStatus = 'revoked'; Kind = 'UserMailbox'; ADWrites = 0; CloudWrites = 0; CloudReads = 0
        Concurrent = $false; WriteFails = $false; WriteNoOp = $false
        NoMapping = $false; WrongMapping = $false; ExistingOutput = $false
        Mixed = $false; BackupCollision = $false; Output = ''
        CloudSecond = [pscustomobject]@{
            UserPrincipalName = 'second-user@example.invalid'
            ExternalDirectoryObjectId = '77777777-7777-7777-7777-777777777777'; IsDirSynced = $false
            UserCertificate = [object[]]@(,$otherBytes); UserSMimeCertificate = @()
        }
        Cloud = [pscustomobject]@{
            UserPrincipalName = $upn; ExternalDirectoryObjectId = $user; IsDirSynced = $false
            UserCertificate = [object[]]@(,$targetBytes); UserSMimeCertificate = @()
        }
        AD = [pscustomobject]@{
            UserPrincipalName = $upn; ObjectGUID = $adGuid
            UserCertificate = [object[]]@(,$targetBytes); UserSMimeCertificate = @()
        }
        RowStatus = 'revoked'
    }
    & $Arrange
    $s = $global:CleanupOfflineState
    $csv = Join-Path $temp "$Name-input.csv"
    $mapping = Join-Path $temp "$Name-mapping.csv"
    $output = Join-Path $temp $Name
    $s.Output = $output
    $row = [pscustomobject]@{
        tenantId = $tenant; caId = $ca; leafId = $leaf; userPrincipalName = $upn
        serialNumber = $cert.SerialNumber; action = 'revokeLeafCertificate'; status = $s.RowStatus
    }
    $inputRows = @($row)
    if ($s.Mixed) {
        $inputRows += [pscustomobject]@{
            tenantId = $tenant; caId = $ca; leafId = '66666666-6666-6666-6666-666666666666'
            userPrincipalName = 'second-user@example.invalid'; serialNumber = $other.SerialNumber
            action = 'revokeLeafCertificate'; status = 'revoked'
        }
    }
    [System.IO.File]::WriteAllLines($csv, [string[]]@($inputRows | ConvertTo-Csv -NoTypeInformation))
    $mappedId = if ($s.WrongMapping) { $ca } else { $user }
    $map = [pscustomobject]@{ userPrincipalName = $upn; externalDirectoryObjectId = $mappedId; adObjectGuid = $adGuid }
    [System.IO.File]::WriteAllLines($mapping, [string[]]@($map | ConvertTo-Csv -NoTypeInformation))
    $arguments = @{
        RevokeReportPath = $csv; OutputDirectory = $output; ADServer = 'dc.example.invalid'
        WhatIf = [bool]$Preview; Confirm = $false
    }
    if (-not $s.NoMapping) { $arguments.ADMappingPath = $mapping }
    if ($s.ExistingOutput) { $null = [System.IO.Directory]::CreateDirectory($output) }
    $caught = $null
    try { & $target @arguments } catch { $caught = $_ }
    if ($ExpectError) { Assert-True ($null -ne $caught) "$Name should fail." }
    elseif ($null -ne $caught) { throw "$Name failed: $caught at $($caught.ScriptStackTrace)" }
    $results = @()
    if (Test-Path -LiteralPath (Join-Path $output 'results.csv')) { $results = @(Import-Csv -LiteralPath (Join-Path $output 'results.csv')) }
    if (-not $s.ExistingOutput) {
        $lines = [System.IO.File]::ReadAllLines((Join-Path $output 'cleanup.log'))
        foreach ($line in $lines) {
            Assert-True ($line -match '^<!\[LOG\[.*\]LOG\]!><time="\d{2}:\d{2}:\d{2}\.\d{3}\+000" date="\d{2}-\d{2}-\d{4}" component="CloudPKI.CertificateCleanup" context="" type="[123]" thread="\d+" file="Clear-CloudPkiPublishedCertificates.ps1">$') 'Invalid CMTrace framing.'
        }
    }
    & $Check $s $results $output $caught
    $script:passed++
    Write-Host "PASS $Name"
}

try {
    Invoke-TestCase 'cloud-remove' {} {
        param($s, $r)
        Assert-True ($s.CloudWrites -eq 1 -and $s.ADWrites -eq 0 -and $s.Cloud.UserCertificate.Count -eq 0) 'Cloud removal failed.'
        Assert-True ($r[0].status -eq 'removedCloudVerified') 'Cloud result not verified.'
        $backup = [System.Management.Automation.PSSerializer]::Deserialize([System.IO.File]::ReadAllText($r[0].backup))
        Assert-True ($backup.attributesBase64.UserCertificate[0] -ceq [Convert]::ToBase64String($targetBytes)) 'Backup differs from original bytes.'
    }
    Invoke-TestCase 'cloud-whatif' {} {
        param($s, $r)
        Assert-True ($s.CloudWrites -eq 0 -and $s.ADWrites -eq 0 -and $r[0].status -eq 'whatif') 'WhatIf wrote directory.'
        Assert-True (Test-Path -LiteralPath $r[0].backup) 'WhatIf backup missing.'
    } -Preview
    Invoke-TestCase 'preserve-other-certificates' {
        $global:CleanupOfflineState.Cloud.UserCertificate += ,$otherBytes
    } {
        param($s)
        Assert-True ($s.Cloud.UserCertificate.Count -eq 1) 'Unrelated certificate not preserved.'
        Assert-True ([Convert]::ToBase64String($s.Cloud.UserCertificate[0]) -ceq [Convert]::ToBase64String($otherBytes)) 'Wrong value preserved.'
    }
    Invoke-TestCase 'already-absent' { $global:CleanupOfflineState.Cloud.UserCertificate = @() } {
        param($s, $r)
        Assert-True ($s.CloudWrites -eq 0 -and $r[0].status -eq 'alreadyAbsent') 'Absent cert caused write.'
    }
    Invoke-TestCase 'synced-ad-only' { $global:CleanupOfflineState.Cloud.IsDirSynced = $true } {
        param($s, $r)
        Assert-True ($s.ADWrites -eq 1 -and $s.CloudWrites -eq 0 -and $s.AD.UserCertificate.Count -eq 0) 'Synchronized user write path wrong.'
        Assert-True ($r[0].status -eq 'ADCleanCloudPendingSync' -and $s.Cloud.UserCertificate.Count -eq 1) 'Cloud sync incorrectly reported complete.'
    }
    Invoke-TestCase 'synced-whatif' { $global:CleanupOfflineState.Cloud.IsDirSynced = $true } {
        param($s, $r)
        Assert-True ($s.ADWrites -eq 0 -and $s.CloudWrites -eq 0 -and $r[0].status -eq 'whatif') 'Hybrid WhatIf wrote directory.'
    } -Preview
    Invoke-TestCase 'synced-no-mapping' {
        $global:CleanupOfflineState.Cloud.IsDirSynced = $true; $global:CleanupOfflineState.NoMapping = $true
    } { param($s) Assert-True ($s.ADWrites -eq 0 -and $s.CloudWrites -eq 0) 'Unmapped synced user mutated.' } -ExpectError
    Invoke-TestCase 'synced-wrong-mapping' {
        $global:CleanupOfflineState.Cloud.IsDirSynced = $true; $global:CleanupOfflineState.WrongMapping = $true
    } { param($s) Assert-True ($s.ADWrites -eq 0 -and $s.CloudWrites -eq 0) 'Wrong mapping accepted.' } -ExpectError
    Invoke-TestCase 'synced-wrong-upn' {
        $global:CleanupOfflineState.Cloud.IsDirSynced = $true; $global:CleanupOfflineState.AD.UserPrincipalName = 'other@example.invalid'
    } { param($s) Assert-True ($s.ADWrites -eq 0) 'Wrong AD user accepted.' } -ExpectError
    Invoke-TestCase 'synced-cloud-already-clean' {
        $global:CleanupOfflineState.Cloud.IsDirSynced = $true; $global:CleanupOfflineState.Cloud.UserCertificate = @()
    } { param($s, $r) Assert-True ($s.ADWrites -eq 1 -and $r[0].status -eq 'ADCleanCloudVerified') 'Clean cloud not verified.' }
    Invoke-TestCase 'synced-ad-clean-cloud-pending' {
        $global:CleanupOfflineState.Cloud.IsDirSynced = $true; $global:CleanupOfflineState.AD.UserCertificate = @()
    } { param($s, $r) Assert-True ($s.ADWrites -eq 0 -and $r[0].status -eq 'ADCleanCloudPendingSync') 'Pending sync not detected.' }
    Invoke-TestCase 'graph-tenant-mismatch' { $global:CleanupOfflineState.GraphTenant = $ca } {
        param($s) Assert-True ($s.CloudWrites -eq 0 -and $s.ADWrites -eq 0) 'Wrong Graph tenant accepted.'
    } -ExpectError
    Invoke-TestCase 'exchange-tenant-mismatch' { $global:CleanupOfflineState.ExchangeTenant = $ca } {
        param($s) Assert-True ($s.CloudWrites -eq 0 -and $s.ADWrites -eq 0) 'Wrong Exchange tenant accepted.'
    } -ExpectError
    Invoke-TestCase 'not-revoked' { $global:CleanupOfflineState.CertificateStatus = 'active' } {
        param($s) Assert-True ($s.CloudWrites -eq 0 -and $s.ADWrites -eq 0) 'Active certificate cleaned.'
    } -ExpectError
    Invoke-TestCase 'unverified-csv' { $global:CleanupOfflineState.RowStatus = 'unverified' } {
        param($s) Assert-True ($s.CloudWrites -eq 0) 'Unverified CSV row accepted.'
    } -ExpectError
    Invoke-TestCase 'pkcs7-with-ca' { $global:CleanupOfflineState.Cloud.UserSMimeCertificate = [object[]]@(,$bundle) } {
        param($s) Assert-True ($s.Cloud.UserCertificate.Count -eq 0 -and $s.Cloud.UserSMimeCertificate.Count -eq 0) 'Approved PKCS7 bundle not removed.'
    }
    Invoke-TestCase 'pkcs7-with-other-leaf' { $global:CleanupOfflineState.Cloud.UserSMimeCertificate = [object[]]@(,$mixedBundle) } {
        param($s) Assert-True ($s.CloudWrites -eq 0) 'Mixed bundle removed.'
    } -ExpectError
    Invoke-TestCase 'malformed-attribute' { $global:CleanupOfflineState.Cloud.UserSMimeCertificate = [object[]]@(,[byte[]]@(1, 2, 3)) } {
        param($s) Assert-True ($s.CloudWrites -eq 0) 'Malformed value ignored.'
    } -ExpectError
    Invoke-TestCase 'non-smime-blocked' {
        $global:CleanupOfflineState.Cloud.UserCertificate = [object[]]@(,$nonSmime.Export($publicType))
        $global:CleanupOfflineState.Thumbprint = $nonSmime.Thumbprint
    } { param($s) Assert-True ($s.CloudWrites -eq 0) 'Non-SMIME certificate removed.' } -ExpectError
    Invoke-TestCase 'base64-values' { $global:CleanupOfflineState.Cloud.UserCertificate = @([Convert]::ToBase64String($targetBytes)) } {
        param($s) Assert-True ($s.CloudWrites -eq 1 -and $s.Cloud.UserCertificate.Count -eq 0) 'Base64 representation not supported.'
    }
    Invoke-TestCase 'concurrent-update' { $global:CleanupOfflineState.Concurrent = $true } {
        param($s) Assert-True ($s.CloudWrites -eq 0) 'Concurrent attribute change overwritten.'
    } -ExpectError
    Invoke-TestCase 'write-fails' { $global:CleanupOfflineState.WriteFails = $true } {
        param($s, $r) Assert-True ($r[0].status -eq 'writeFailedOrUnverified') 'Write failure reported as success.'
    } -ExpectError
    Invoke-TestCase 'write-not-reflected' { $global:CleanupOfflineState.WriteNoOp = $true } {
        param($s, $r) Assert-True ($r[0].status -eq 'writeFailedOrUnverified') 'Unverified write reported as success.'
    } -ExpectError
    Invoke-TestCase 'mailuser' { $global:CleanupOfflineState.Kind = 'MailUser' } {
        param($s, $r) Assert-True ($s.CloudWrites -eq 1 -and $r[0].status -eq 'removedCloudVerified') 'MailUser not supported.'
    }
    Invoke-TestCase 'existing-output' { $global:CleanupOfflineState.ExistingOutput = $true } {
        param($s) Assert-True ($s.CloudWrites -eq 0 -and $s.ADWrites -eq 0) 'Existing output not protected.'
    } -ExpectError
    Invoke-TestCase 'mixed-in-one-run' {
        $global:CleanupOfflineState.Mixed = $true; $global:CleanupOfflineState.Cloud.IsDirSynced = $true
    } {
        param($s, $r)
        Assert-True ($s.ADWrites -eq 1 -and $s.CloudWrites -eq 1 -and $r.Count -eq 2) 'Mixed run did not use both write paths.'
        Assert-True (@($r | Where-Object { $_.status -eq 'removedCloudVerified' }).Count -eq 1) 'Cloud user result missing.'
        Assert-True (@($r | Where-Object { $_.status -eq 'ADCleanCloudPendingSync' }).Count -eq 1) 'Hybrid result missing.'
    }
    Invoke-TestCase 'continue-after-user-failure' {
        $global:CleanupOfflineState.Mixed = $true; $global:CleanupOfflineState.Cloud.IsDirSynced = $true
        $global:CleanupOfflineState.NoMapping = $true
    } {
        param($s, $r)
        Assert-True ($s.ADWrites -eq 0 -and $s.CloudWrites -eq 1 -and $r.Count -eq 2) 'User failure prevented unrelated eligible cleanup.'
        Assert-True (@($r | Where-Object { $_.status -eq 'failed' }).Count -eq 1) 'Partial failure not recorded.'
    } -ExpectError
    Invoke-TestCase 'backup-collision' { $global:CleanupOfflineState.BackupCollision = $true } {
        param($s)
        Assert-True ($s.CloudWrites -eq 0 -and $s.ADWrites -eq 0) 'Cleanup proceeded without a new backup.'
        Assert-True ([System.IO.File]::ReadAllText((Join-Path $s.Output "$user.xml")) -eq 'preserve-backup') 'Existing backup overwritten.'
    } -ExpectError
    Write-Host "All $script:passed offline cleanup tests passed."
} finally {
    $cert.Dispose(); $other.Dispose(); $root.Dispose(); $nonSmime.Dispose()
    Remove-Variable -Name CleanupOfflineState -Scope Global
    foreach ($file in [System.IO.Directory]::GetFiles($temp, '*', [System.IO.SearchOption]::AllDirectories)) {
        [System.IO.File]::Delete($file)
    }
    foreach ($directory in @([System.IO.Directory]::GetDirectories($temp) | Sort-Object -Descending)) {
        [System.IO.Directory]::Delete($directory)
    }
    [System.IO.Directory]::Delete($temp)
}
