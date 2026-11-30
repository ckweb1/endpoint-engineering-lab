#Requires -Version 5.1
# Synthetic fixtures only. Graph, installation, authentication and prompts are mocked.
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$target = Join-Path (Split-Path $PSScriptRoot -Parent) 'Set-AutopilotPawExtensionAttribute.ps1'
$tokens = $null
$errors = $null
$null = [System.Management.Automation.Language.Parser]::ParseFile($target, [ref]$tokens, [ref]$errors)
if ($errors.Count -gt 0) { throw ($errors | Out-String) }
$temp = Join-Path ([System.IO.Path]::GetTempPath()) "AutopilotPawTests-$([guid]::NewGuid().ToString('N'))"
$null = [System.IO.Directory]::CreateDirectory($temp)
$tenant = '11111111-1111-1111-1111-111111111111'
$autopilotId = '22222222-2222-2222-2222-222222222222'
$deviceId = '33333333-3333-3333-3333-333333333333'
$objectId = '44444444-4444-4444-4444-444444444444'
$secondAutopilot = '66666666-6666-6666-6666-666666666666'
$secondDevice = '77777777-7777-7777-7777-777777777777'
$secondObject = '88888888-8888-8888-8888-888888888888'
$base = 'https://graph.microsoft.com/v1.0'
$passed = 0

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}
function Get-Command {
    [CmdletBinding()]param([string]$Name, [string]$Module)
    if ($Module -eq 'Microsoft.Graph.Authentication') {
        return Microsoft.PowerShell.Core\Get-Command -Name $Name -CommandType Function -ErrorAction Stop
    }
    Microsoft.PowerShell.Core\Get-Command @PSBoundParameters
}
function Get-Module {
    param([string]$Name, [switch]$ListAvailable)
    if ($Name -ne 'Microsoft.Graph.Authentication') { throw 'Unexpected module.' }
    if ($ListAvailable) {
        foreach ($version in $global:PawOfflineState.Installed) { [pscustomobject]@{ Version = $version } }
    } elseif ($null -ne $global:PawOfflineState.Loaded) {
        [pscustomobject]@{ Version = $global:PawOfflineState.Loaded }
    }
}
function Import-Module {
    [CmdletBinding()]param([string]$Name, [string]$RequiredVersion)
    if ($Name -ne 'Microsoft.Graph.Authentication') { throw 'Unexpected module import.' }
    $global:PawOfflineState.Imports++
    $global:PawOfflineState.Loaded = [version]$RequiredVersion
}
function Find-Module {
    [CmdletBinding()]param($Name, $Repository)
    if ($Name -ne 'Microsoft.Graph.Authentication' -or $Repository -ne 'PSGallery') { throw 'Unexpected source.' }
    $global:PawOfflineState.Finds++
    [pscustomobject]@{ Name = $Name; Version = '2.41.2' }
}
function Install-Module {
    [CmdletBinding()]param($Name, $Repository, $Scope, $RequiredVersion)
    if ($Name -ne 'Microsoft.Graph.Authentication' -or $Repository -ne 'PSGallery' -or $Scope -ne 'CurrentUser') {
        throw 'Unexpected install package/source/scope.'
    }
    $global:PawOfflineState.Installs++
    $global:PawOfflineState.Installed += [version]$RequiredVersion
}
function Read-Host {
    param($Prompt)
    $global:PawOfflineState.Prompts++
    $global:PawOfflineState.Answer
}
function Get-MgContext { $global:PawOfflineState.Context }
function Connect-MgGraph {
    param($Scopes, $TenantId, $Environment, $ContextScope, [switch]$NoWelcome)
    $global:PawOfflineState.Connects++
    $global:PawOfflineState.RequestedTenant = $TenantId
    if (-not $global:PawOfflineState.BadConnection) {
        if (-not $TenantId) { $TenantId = $tenant }
        $global:PawOfflineState.Context = @{
            TenantId = $TenantId; Scopes = $Scopes; AuthType = 'Delegated'; Environment = $Environment
        }
    }
}
function Invoke-MgGraphRequest {
    param($Method, $Uri, $OutputType, $Body, $ContentType)
    $s = $global:PawOfflineState
    if ($Method -eq 'PATCH') {
        if ($Uri -eq "$base/devices/$secondObject" -and $s.Multiple) {
            $targetAttributes = $s.SecondAttributes
        } elseif ($Uri -eq "$base/devices/$objectId") {
            $targetAttributes = $s.Attributes
        } else { throw 'Unexpected mutation target.' }
        if ($ContentType -ne 'application/json') {
            throw 'Unexpected mutation target or content type.'
        }
        $payload = $Body | ConvertFrom-Json
        if (@($payload.PSObject.Properties).Count -ne 1 -or
            @($payload.extensionAttributes.PSObject.Properties).Count -ne 1 -or
            $payload.extensionAttributes.extensionAttribute1 -cne 'PAW') {
            throw 'PATCH modified more than extensionAttribute1=PAW.'
        }
        $s.Patches++
        if ($s.PatchFails) { throw 'Simulated HTTP 403.' }
        if (-not $s.PatchNoOp) {
            $targetAttributes.extensionAttribute1 = 'PAW'
            if ($s.NullAttributes) { $s.Attributes = @{ extensionAttribute1 = 'PAW' }; $s.NullAttributes = $false }
        }
        if ($s.OtherChanged) { $s.Attributes.extensionAttribute2 = 'concurrently-changed' }
        return
    }
    if ($Method -ne 'GET' -or $OutputType -ne 'Hashtable') { throw "Unexpected request: $Method $Uri" }
    if ($Uri -eq "$base/deviceManagement/windowsAutopilotDeviceIdentities") {
        if ($s.Page) {
            return @{ value = @(); '@odata.nextLink' = "$base/deviceManagement/windowsAutopilotDeviceIdentities?`$skiptoken=page2" }
        }
        if ($s.BadNext) { return @{ value = @(); '@odata.nextLink' = 'https://example.invalid/collect' } }
        return @{ value = @($s.Inventory) }
    }
    if ($Uri -eq "$base/deviceManagement/windowsAutopilotDeviceIdentities?`$skiptoken=page2") {
        return @{ value = @($s.Inventory) }
    }
    if ($Uri -eq "$base/deviceManagement/windowsAutopilotDeviceIdentities/$($s.PrimaryAutopilotId)") {
        $s.SourceReads++
        if ($s.BackupCollision) {
            [System.IO.File]::WriteAllText((Join-Path $s.Output "$autopilotId.json"), 'preserve-backup')
        }
        $record = $s.Inventory[0].Clone()
        if ($s.TagChanged -and $s.SourceReads -gt 1) { $record.groupTag = 'other-tag' }
        if ($s.MappingChanged -and $s.SourceReads -gt 1) { $record.azureActiveDirectoryDeviceId = $tenant }
        return $record
    }
    if ($Uri -eq "$base/deviceManagement/windowsAutopilotDeviceIdentities/$secondAutopilot" -and $s.Multiple) {
        return $s.Inventory[1].Clone()
    }
    if ($Uri -eq "$base/devices(deviceId='$secondDevice')?`$select=id,deviceId,displayName,extensionAttributes" -and $s.Multiple) {
        return @{
            id = $secondObject; deviceId = $secondDevice; displayName = 'Synthetic second workstation'
            extensionAttributes = $s.SecondAttributes.Clone()
        }
    }
    if ($Uri -eq "$base/devices(deviceId='$deviceId')?`$select=id,deviceId,displayName,extensionAttributes") {
        $s.DeviceReads++
        if ($s.DeviceMissing) { throw 'Simulated device not found (404).' }
        if ($s.Concurrent -and $s.DeviceReads -eq 2) { $s.Attributes.extensionAttribute1 = 'other-value' }
        $returnedObject = if ($s.WrongObject) { $tenant } else { $objectId }
        $returnedDevice = if ($s.WrongDevice) { $tenant } else { $deviceId }
        $response = @{ id = $returnedObject; deviceId = $returnedDevice; displayName = 'Synthetic workstation' }
        if (-not $s.OmitAttributes) {
            $response.extensionAttributes = if ($s.NullAttributes) { $null } else { $s.Attributes.Clone() }
        }
        return $response
    }
    throw "Unexpected GET: $Uri"
}

function Invoke-TestCase {
    param(
        [string]$Name, [scriptblock]$Arrange, [scriptblock]$Check,
        [switch]$Preview, [switch]$ExpectError, [switch]$AutoTenant
    )
    $global:PawOfflineState = @{
        Loaded = [version]'2.4.0'; Installed = @([version]'2.4.0')
        PrimaryAutopilotId = $autopilotId
        Imports = 0; Finds = 0; Installs = 0; Prompts = 0; Answer = 'n'
        Connects = 0; BadConnection = $false; RequestedTenant = $null
        Context = @{
            TenantId = $tenant; AuthType = 'Delegated'; Environment = 'Global'
            Scopes = @('DeviceManagementServiceConfig.Read.All', 'Directory.AccessAsUser.All')
        }
        Inventory = @(@{
            id = $autopilotId; groupTag = 'Synthetic-PAW'; serialNumber = 'TEST-SERIAL'
            azureActiveDirectoryDeviceId = $deviceId
        })
        Attributes = @{ extensionAttribute1 = $null; extensionAttribute2 = 'preserve-me' }
        Patches = 0; PatchFails = $false; PatchNoOp = $false; OtherChanged = $false
        SourceReads = 0; DeviceReads = 0; DeviceMissing = $false
        WrongObject = $false; WrongDevice = $false; OmitAttributes = $false; NullAttributes = $false
        Page = $false; BadNext = $false; TagChanged = $false; MappingChanged = $false
        Concurrent = $false; ExistingOutput = $false; BackupCollision = $false
        Output = ''; Multiple = $false; SecondAttributes = @{ extensionAttribute1 = $null }
    }
    & $Arrange
    $s = $global:PawOfflineState
    $out = Join-Path $temp $Name
    $s.Output = $out
    if ($s.Multiple) {
        $s.Inventory += @{
            id = $secondAutopilot; groupTag = 'Synthetic-PAW'; serialNumber = 'TEST-SECOND'
            azureActiveDirectoryDeviceId = $secondDevice
        }
    }
    if ($s.ExistingOutput) { $null = [System.IO.Directory]::CreateDirectory($out) }
    $args = @{ GroupTag = 'Synthetic-PAW'; OutputDirectory = $out; Confirm = $false; WhatIf = [bool]$Preview }
    if (-not $AutoTenant) { $args.TenantId = $tenant }
    $caught = $null
    try { & $target @args } catch { $caught = $_ }
    if ($ExpectError) { Assert-True ($null -ne $caught) "$Name should fail." }
    elseif ($null -ne $caught) { throw "$Name failed: $caught at $($caught.ScriptStackTrace)" }
    $rows = @()
    if (Test-Path -LiteralPath (Join-Path $out 'results.csv')) { $rows = @(Import-Csv -LiteralPath (Join-Path $out 'results.csv')) }
    if (-not $s.ExistingOutput) {
        $entries = [System.IO.File]::ReadAllLines((Join-Path $out 'autopilot-paw.log'))
        foreach ($entry in $entries) {
            Assert-True ($entry -match '^<!\[LOG\[.*\]LOG\]!><time="\d{2}:\d{2}:\d{2}\.\d{3}\+000" date="\d{2}-\d{2}-\d{4}" component="Autopilot.PAW" context="" type="[123]" thread="\d+" file="Set-AutopilotPawExtensionAttribute.ps1">$') 'Invalid CMTrace entry.'
        }
        if ($ExpectError) { Assert-True (($entries -match 'Run stopped:').Count -gt 0) 'Fatal error not logged.' }
        else { Assert-True ($entries[-1] -match 'Run completed\.') 'Completion not logged.' }
    }
    & $Check $s $rows $out $caught
    $script:passed++
    Write-Host "PASS $Name"
}

try {
    Invoke-TestCase 'set-empty' {} {
        param($s, $r)
        Assert-True ($s.Patches -eq 1 -and $s.Attributes.extensionAttribute1 -ceq 'PAW') 'PAW not set.'
        Assert-True ($s.Attributes.extensionAttribute2 -ceq 'preserve-me' -and $r[0].status -eq 'updatedVerified') 'Other attribute changed or result unverified.'
        $backup = [System.IO.File]::ReadAllText($r[0].backup) | ConvertFrom-Json
        Assert-True ($backup.objectId -eq $objectId -and $backup.deviceId -eq $deviceId) 'Backup confuses object and device IDs.'
        Assert-True ($null -eq $backup.extensionAttributes.extensionAttribute1) 'Backup did not preserve original value.'
    }
    Invoke-TestCase 'whatif' {} {
        param($s, $r)
        Assert-True ($s.Patches -eq 0 -and $s.Installs -eq 0 -and $r[0].status -eq 'whatif') 'WhatIf mutated data.'
        Assert-True (Test-Path -LiteralPath $r[0].backup) 'WhatIf backup missing.'
    } -Preview
    Invoke-TestCase 'already-paw' { $global:PawOfflineState.Attributes.extensionAttribute1 = 'PAW' } {
        param($s, $r) Assert-True ($s.Patches -eq 0 -and $r[0].status -eq 'alreadyPAW') 'Idempotence failed.'
    }
    Invoke-TestCase 'conflict' { $global:PawOfflineState.Attributes.extensionAttribute1 = 'existing-marker' } {
        param($s) Assert-True ($s.Patches -eq 0 -and $s.Attributes.extensionAttribute1 -ceq 'existing-marker') 'Existing value overwritten.'
    } -ExpectError
    Invoke-TestCase 'exact-tag-only' { $global:PawOfflineState.Inventory[0].groupTag = 'Synthetic-PAW-Suffix' } {
        param($s) Assert-True ($s.Patches -eq 0) 'Substring matched.'
    } -ExpectError
    Invoke-TestCase 'tag-case-insensitive' { $global:PawOfflineState.Inventory[0].groupTag = 'synthetic-paw' } {
        param($s) Assert-True ($s.Patches -eq 1) 'Exact case-insensitive match failed.'
    }
    Invoke-TestCase 'empty-first-page' { $global:PawOfflineState.Page = $true } {
        param($s) Assert-True ($s.Patches -eq 1) 'Pagination lost device.'
    }
    Invoke-TestCase 'bad-nextlink' { $global:PawOfflineState.BadNext = $true } {
        param($s) Assert-True ($s.Patches -eq 0) 'Unexpected nextLink accepted.'
    } -ExpectError
    Invoke-TestCase 'missing-device-id' { $global:PawOfflineState.Inventory[0].azureActiveDirectoryDeviceId = '' } {
        param($s) Assert-True ($s.Patches -eq 0) 'Missing mapping accepted.'
    } -ExpectError
    Invoke-TestCase 'device-not-found' { $global:PawOfflineState.DeviceMissing = $true } {
        param($s) Assert-True ($s.Patches -eq 0) 'Missing device mutated.'
    } -ExpectError
    Invoke-TestCase 'wrong-device-id' { $global:PawOfflineState.WrongDevice = $true } {
        param($s) Assert-True ($s.Patches -eq 0) 'DeviceId mismatch accepted.'
    } -ExpectError
    Invoke-TestCase 'missing-attributes' { $global:PawOfflineState.OmitAttributes = $true } {
        param($s) Assert-True ($s.Patches -eq 0) 'Omitted attributes treated as empty.'
    } -ExpectError
    Invoke-TestCase 'null-attributes' { $global:PawOfflineState.NullAttributes = $true } {
        param($s, $r) Assert-True ($s.Patches -eq 1 -and $r[0].status -eq 'updatedVerified') 'Null extensionAttributes not handled.'
    }
    Invoke-TestCase 'duplicate-device-mapping' {
        $duplicate = $global:PawOfflineState.Inventory[0].Clone()
        $duplicate.id = '55555555-5555-5555-5555-555555555555'
        $duplicate.groupTag = 'other-tag'
        $global:PawOfflineState.Inventory += $duplicate
    } { param($s) Assert-True ($s.Patches -eq 0) 'Shared mapping accepted.' } -ExpectError
    Invoke-TestCase 'source-tag-changed' { $global:PawOfflineState.TagChanged = $true } {
        param($s) Assert-True ($s.Patches -eq 0) 'Changed source tag ignored.'
    } -ExpectError
    Invoke-TestCase 'source-mapping-changed' { $global:PawOfflineState.MappingChanged = $true } {
        param($s) Assert-True ($s.Patches -eq 0) 'Changed source mapping ignored.'
    } -ExpectError
    Invoke-TestCase 'target-changed' { $global:PawOfflineState.Concurrent = $true } {
        param($s) Assert-True ($s.Patches -eq 0) 'Concurrent marker overwritten.'
    } -ExpectError
    Invoke-TestCase 'patch-failed' { $global:PawOfflineState.PatchFails = $true } {
        param($s, $r) Assert-True ($r[0].status -eq 'writeFailedOrUnverified' -and $r[0].error -match '403') 'Failed PATCH reported as success.'
    } -ExpectError
    Invoke-TestCase 'patch-not-reflected' { $global:PawOfflineState.PatchNoOp = $true } {
        param($s, $r) Assert-True ($r[0].status -eq 'writeFailedOrUnverified') 'Unverified PATCH reported as success.'
    } -ExpectError
    Invoke-TestCase 'other-attribute-changed' { $global:PawOfflineState.OtherChanged = $true } {
        param($s, $r) Assert-True ($r[0].status -eq 'writeFailedOrUnverified') 'Unexpected other-attribute change ignored.'
    } -ExpectError
    Invoke-TestCase 'tenant-from-context' {} {
        param($s) Assert-True ($s.Connects -eq 0 -and $s.Patches -eq 1) 'Existing tenant not reused.'
    } -AutoTenant
    Invoke-TestCase 'tenant-from-login' { $global:PawOfflineState.Context = $null } {
        param($s) Assert-True ($s.Connects -eq 1 -and -not $s.RequestedTenant -and $s.Patches -eq 1) 'Login tenant not discovered.'
    } -AutoTenant
    Invoke-TestCase 'wrong-tenant-after-login' {
        $global:PawOfflineState.Context.TenantId = $deviceId; $global:PawOfflineState.BadConnection = $true
    } { param($s) Assert-True ($s.Patches -eq 0) 'Wrong tenant accepted.' } -ExpectError
    Invoke-TestCase 'missing-module-whatif' {
        $global:PawOfflineState.Loaded = $null; $global:PawOfflineState.Installed = @()
    } { param($s) Assert-True ($s.Patches -eq 0 -and $s.Installs -eq 0 -and $s.Prompts -eq 0) 'WhatIf installed module.' } -Preview -ExpectError
    Invoke-TestCase 'install-declined' {
        $global:PawOfflineState.Loaded = $null; $global:PawOfflineState.Installed = @()
    } { param($s) Assert-True ($s.Patches -eq 0 -and $s.Installs -eq 0) 'Declined install proceeded.' } -ExpectError
    Invoke-TestCase 'install-currentuser' {
        $global:PawOfflineState.Loaded = $null; $global:PawOfflineState.Installed = @(); $global:PawOfflineState.Answer = 'y'
    } { param($s) Assert-True ($s.Installs -eq 1 -and $s.Imports -eq 1 -and $s.Patches -eq 1) 'CurrentUser installation not used.' }
    Invoke-TestCase 'old-loaded-restart' {
        $global:PawOfflineState.Loaded = [version]'2.3.0'
    } { param($s) Assert-True ($s.Imports -eq 0 -and $s.Patches -eq 0) 'Old assemblies reloaded.' } -ExpectError
    Invoke-TestCase 'existing-output' { $global:PawOfflineState.ExistingOutput = $true } {
        param($s) Assert-True ($s.Patches -eq 0) 'Existing output not protected.'
    } -ExpectError
    Invoke-TestCase 'all-tagged-devices' { $global:PawOfflineState.Multiple = $true } {
        param($s, $r)
        Assert-True ($s.Patches -eq 2 -and $r.Count -eq 2) 'Not all exact-tag devices processed.'
        Assert-True (@($r | Where-Object { $_.status -eq 'updatedVerified' }).Count -eq 2) 'Multiple-device verification failed.'
    }
    Invoke-TestCase 'continue-after-conflict' {
        $global:PawOfflineState.Multiple = $true; $global:PawOfflineState.Attributes.extensionAttribute1 = 'other-marker'
    } {
        param($s, $r)
        Assert-True ($s.Patches -eq 1 -and $s.SecondAttributes.extensionAttribute1 -ceq 'PAW') 'One conflict blocked the remaining valid device.'
        Assert-True (@($r | Where-Object { $_.status -eq 'failed' }).Count -eq 1) 'Partial failure not recorded.'
    } -ExpectError
    Invoke-TestCase 'backup-collision' { $global:PawOfflineState.BackupCollision = $true } {
        param($s, $r, $out)
        Assert-True ($s.Patches -eq 0) 'Mutation proceeded without a new backup.'
        Assert-True ([System.IO.File]::ReadAllText((Join-Path $out "$autopilotId.json")) -eq 'preserve-backup') 'Backup overwritten.'
    } -ExpectError
    Write-Host "All $script:passed offline PAW tests passed."
} finally {
    Remove-Variable -Name PawOfflineState -Scope Global
    foreach ($file in [System.IO.Directory]::GetFiles($temp, '*', [System.IO.SearchOption]::AllDirectories)) {
        [System.IO.File]::Delete($file)
    }
    foreach ($directory in [System.IO.Directory]::GetDirectories($temp)) { [System.IO.Directory]::Delete($directory) }
    [System.IO.Directory]::Delete($temp)
}
