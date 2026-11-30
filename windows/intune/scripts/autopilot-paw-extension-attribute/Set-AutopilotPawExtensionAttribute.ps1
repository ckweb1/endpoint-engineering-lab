#Requires -Version 5.1
<#
.SYNOPSIS
Set extensionAttribute1=PAW on Entra devices linked to an exact Autopilot group tag.
.DESCRIPTION
Version 1.0.0. Selects ALL Autopilot records with the supplied group tag
(ordinal, case-insensitive equality; no wildcard/substring matching).
Resolves the Entra device by deviceId, never by name or serial number.
Uses Graph v1.0. No Intune, Autopilot, CA or user objects are modified.

Only an empty extensionAttribute1 is changed. Existing exact PAW values are
no-ops; other nonempty values are conflicts and are never overwritten.
Source mapping, tag and target value are re-read before each PATCH.
Other extension attributes are omitted from the PATCH and verified afterwards.

The PAW marker is NOT evidence that a device is hardened, compliant or trusted.
Review dependent dynamic groups and access policies before applying this marker.
WhatIf still authenticates, reads Graph and writes local CMTrace/CSV output.
It never installs modules or writes Graph data. No elevation is performed.
.PARAMETER GroupTag
Exact Autopilot group tag selecting all matching devices. Required at runtime.
.PARAMETER TenantId
Optional tenant GUID. Otherwise reuse the current delegated Global context or
obtain the tenant ID after interactive sign-in. Specify it for guest scenarios.
.PARAMETER OutputDirectory
New output folder under an existing parent. Existing folders are never reused.
Restrict parent permissions first; logs and reports are not anonymized.
.EXAMPLE
$tag = Read-Host 'Autopilot group tag'
.\Set-AutopilotPawExtensionAttribute.ps1 -GroupTag $tag -WhatIf
.EXAMPLE
.\Set-AutopilotPawExtensionAttribute.ps1 -GroupTag $tag -TenantId $tenantId
.NOTES
Requires Microsoft.Graph.Authentication >= 2.4.0.
If missing or too old, offers the latest stable PSGallery release for
CurrentUser only, with explicit consent. WhatIf never installs dependencies.
Already loaded older assemblies require a fresh PowerShell process.
PowerShellGet and its normal prerequisites must already be available.

Delegated scopes: DeviceManagementServiceConfig.Read.All,
Directory.AccessAsUser.All. These are powerful permissions; obtain admin
consent and use an authorized Entra role (see Microsoft Graph device-update
documentation). Local administrator rights do not grant directory permissions.
Windows PowerShell additionally requires .NET Framework 4.7.2 or later.

The v1.0 Autopilot azureActiveDirectoryDeviceId property is marked for
deprecation. Empty/invalid/missing mappings fail safely; no name-based fallback.
No internal implementation-guide content, customer names, tenant IDs, group
tags, credentials or user-specific paths are embedded in this generic source.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()][string]$GroupTag,
    [guid]$TenantId = [guid]::Empty,
    [ValidateNotNullOrEmpty()]
    [string]$OutputDirectory = ".\Autopilot-PAW-$((Get-Date).ToString('yyyyMMdd-HHmmss-fff'))-$([guid]::NewGuid().ToString('N'))"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$scriptVersion = '1.0.0'
$moduleName = 'Microsoft.Graph.Authentication'
$minimumVersion = [version]'2.4.0'
$attribute = 'extensionAttribute1'
$desiredValue = 'PAW'
$logInitialized = $false

function Write-NewFile {
    param([string]$Path, [string]$Text)
    $stream = [System.IO.File]::Open($Path, 'CreateNew', 'Write', 'Read')
    try {
        $bytes = (New-Object System.Text.UTF8Encoding($true)).GetBytes($Text)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush()
    } finally { $stream.Dispose() }
}

function Write-PawLog {
    param([string]$Message, [ValidateRange(1, 3)][int]$Severity = 1)
    $now = [DateTimeOffset]::UtcNow
    $culture = [System.Globalization.CultureInfo]::InvariantCulture
    $safe = ($Message -replace '[\r\n]+', ' ').Replace(']LOG]!>', ']LOG] !>')
    $line = '<![LOG[{0}]LOG]!><time="{1}+000" date="{2}" component="Autopilot.PAW" context="" type="{3}" thread="{4}" file="Set-AutopilotPawExtensionAttribute.ps1">' -f
        $safe, $now.ToString('HH:mm:ss.fff', $culture), $now.ToString('MM-dd-yyyy', $culture),
        $Severity, [System.Threading.Thread]::CurrentThread.ManagedThreadId
    [System.IO.File]::AppendAllText($logPath, $line + [Environment]::NewLine,
        (New-Object System.Text.UTF8Encoding($true)))
}

trap {
    $fatal = $_
    if ($logInitialized) {
        try { Write-PawLog -Severity 3 -Message "Run stopped: $($fatal.Exception.Message)" }
        catch [System.IO.IOException], [System.UnauthorizedAccessException] {
            Write-Warning "Cannot log fatal error: $($_.Exception.Message)"
        }
    }
    throw $fatal
}

function ConvertTo-DeviceGuid {
    param([string]$Value)
    $parsed = [guid]::Empty
    if (-not [guid]::TryParse($Value, [ref]$parsed) -or $parsed -eq [guid]::Empty) {
        throw 'Missing or invalid Autopilot/Entra device GUID; no name/serial fallback is permitted.'
    }
    $parsed.ToString()
}

function Get-GraphObject {
    param([string]$Uri)
    $response = Invoke-MgGraphRequest -Method GET -Uri $Uri -OutputType Hashtable
    if ($response -isnot [System.Collections.IDictionary] -or -not $response['id']) {
        throw "Expected one Graph object with an ID from $Uri."
    }
    $response
}

function Get-AutopilotInventory {
    $next = "$base/deviceManagement/windowsAutopilotDeviceIdentities"
    $expectedPath = ([uri]$next).AbsolutePath
    $visited = New-Object 'System.Collections.Generic.HashSet[string]'
    while ($next) {
        $uri = [uri]$next
        if (-not $uri.IsAbsoluteUri -or $uri.Scheme -ne 'https' -or
            $uri.Host -ne 'graph.microsoft.com' -or $uri.Port -ne 443 -or
            $uri.AbsolutePath -ne $expectedPath -or $uri.UserInfo -or $uri.Fragment -or
            -not $visited.Add($next)) {
            throw 'Unexpected or repeated Autopilot pagination URL.'
        }
        $response = Invoke-MgGraphRequest -Method GET -Uri $next -OutputType Hashtable
        if ($response -isnot [System.Collections.IDictionary] -or
            -not $response.Contains('value') -or $response['value'] -isnot [System.Collections.IList]) {
            throw 'Expected an Autopilot collection.'
        }
        foreach ($item in $response['value']) {
            if ($item -isnot [System.Collections.IDictionary]) { throw 'Invalid Autopilot inventory item.' }
            $item
        }
        $next = $null
        if ($response.Contains('@odata.nextLink')) { $next = [string]$response['@odata.nextLink'] }
    }
}

function Get-DeviceAttributes {
    param($Device)
    if (-not $Device.Contains('extensionAttributes')) {
        throw 'Graph omitted extensionAttributes; refusing to assume an empty value.'
    }
    $values = $Device['extensionAttributes']
    if ($null -ne $values -and $values -isnot [System.Collections.IDictionary]) {
        throw 'Unexpected extensionAttributes representation.'
    }
    $normalized = @{}
    for ($number = 1; $number -le 15; $number++) {
        $key = "extensionAttribute$number"
        $value = $null
        if ($null -ne $values -and $values.Contains($key)) { $value = $values[$key] }
        if ($null -ne $value -and $value -isnot [string]) { throw "Non-string $key value." }
        $normalized[$key] = $value
    }
    $normalized
}

function Assert-PawGraphContext {
    $ctx = Get-MgContext
    if (-not $ctx -or $ctx.TenantId -ne $TenantId.ToString() -or
        $ctx.AuthType -ne 'Delegated' -or $ctx.Environment -ne 'Global' -or
        @($scopes | Where-Object { $_ -notin $ctx.Scopes }).Count -gt 0) {
        throw 'Graph context changed or does not match the intended tenant/scopes.'
    }
}

function Assert-AutopilotSource {
    param($Source, [string]$Id, [string]$DeviceId)
    if ((ConvertTo-DeviceGuid $Source['id']) -ne $Id -or
        -not [string]::Equals([string]$Source['groupTag'], $GroupTag, [StringComparison]::OrdinalIgnoreCase) -or
        (ConvertTo-DeviceGuid $Source['azureActiveDirectoryDeviceId']) -ne $DeviceId) {
        throw 'Autopilot ID, group tag or Entra device mapping changed/mismatched.'
    }
}

function Assert-EntraDevice {
    param($Device, [string]$DeviceId, [string]$ObjectId)
    if ((ConvertTo-DeviceGuid $Device['deviceId']) -ne $DeviceId -or
        (ConvertTo-DeviceGuid $Device['id']) -ne $ObjectId) {
        throw 'Entra object ID/deviceId mismatch.'
    }
}

if ([string]::IsNullOrWhiteSpace($GroupTag)) { throw 'GroupTag must not be whitespace.' }
if ($PSBoundParameters.ContainsKey('TenantId') -and $TenantId -eq [guid]::Empty) { throw 'TenantId must not be empty.' }
$out = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
if ([System.IO.Directory]::Exists($out) -or [System.IO.File]::Exists($out)) { throw 'OutputDirectory must be new.' }
if (-not [System.IO.Directory]::Exists([System.IO.Path]::GetDirectoryName($out))) { throw 'OutputDirectory parent must exist.' }
$null = [System.IO.Directory]::CreateDirectory($out)
$logPath = Join-Path $out 'autopilot-paw.log'
Write-NewFile $logPath ''
$logInitialized = $true
Write-PawLog "Run started. ScriptVersion=$scriptVersion; groupTag=$GroupTag; desired=$attribute=$desiredValue; WhatIf=$WhatIfPreference."
Write-Host "Autopilot PAW v$scriptVersion; output: $out"
Write-Warning 'PAW is a directory marker, not a hardening/compliance attestation. Review dependent groups/access policies.'
Write-PawLog -Severity 2 -Message 'PAW is a directory marker, not a hardening/compliance attestation.'

$loaded = @(Get-Module -Name $moduleName)
if ($loaded.Count -gt 1) { throw 'Multiple Graph Authentication versions loaded. Start a fresh PowerShell process.' }
if ($loaded.Count -eq 1 -and $loaded[0].Version -ge $minimumVersion) {
    $moduleVersion = $loaded[0].Version
} else {
    $installed = @(Get-Module -ListAvailable -Name $moduleName |
        Where-Object { $_.Version -ge $minimumVersion } | Sort-Object Version -Descending)
    if ($installed.Count -eq 0) {
        if ($WhatIfPreference) { throw "$moduleName >= $minimumVersion is missing. WhatIf does not install modules." }
        foreach ($command in @('Find-Module', 'Install-Module')) {
            if (-not (Get-Command $command -ErrorAction SilentlyContinue)) { throw "Missing $command. Set up PowerShellGet first." }
        }
        Write-PawLog -Severity 2 -Message "Requesting consent to install $moduleName for CurrentUser."
        $answer = Read-Host "Install the latest stable $moduleName from PSGallery for CurrentUser? [y/N]"
        if ($answer -notin @('y', 'yes')) { throw 'Module installation declined.' }
        $package = Find-Module -Name $moduleName -Repository PSGallery -ErrorAction Stop
        $packageVersion = [version]::new()
        if ($package.Name -ne $moduleName -or
            -not [version]::TryParse([string]$package.Version, [ref]$packageVersion) -or $packageVersion -lt $minimumVersion) {
            throw 'PSGallery did not return a supported stable module version.'
        }
        Write-PawLog "Installing $moduleName $packageVersion for CurrentUser."
        Install-Module -Name $moduleName -RequiredVersion $packageVersion.ToString() -Scope CurrentUser -Repository PSGallery -ErrorAction Stop
        $installed = @(Get-Module -ListAvailable -Name $moduleName | Where-Object { $_.Version -eq $packageVersion })
        if ($installed.Count -eq 0) { throw 'Installed module could not be discovered; check PSModulePath.' }
    }
    if ($loaded.Count -gt 0) { throw 'An older Graph assembly is loaded. A suitable version is installed; start a fresh PowerShell process.' }
    $selectedVersion = $installed[0].Version
    Import-Module -Name $moduleName -RequiredVersion $selectedVersion.ToString() -ErrorAction Stop
    $imported = @(Get-Module -Name $moduleName)
    if ($imported.Count -ne 1 -or $imported[0].Version -ne $selectedVersion) { throw 'Selected Graph Authentication version was not loaded.' }
    $moduleVersion = $imported[0].Version
}
Write-PawLog "Using $moduleName $moduleVersion."
foreach ($command in @('Connect-MgGraph', 'Get-MgContext', 'Invoke-MgGraphRequest')) {
    if (-not (Get-Command $command -Module $moduleName -ErrorAction SilentlyContinue)) { throw "Missing Graph command: $command" }
}
$scopes = @('DeviceManagementServiceConfig.Read.All', 'Directory.AccessAsUser.All')
$ctx = Get-MgContext
if ($TenantId -eq [guid]::Empty -and $ctx -and $ctx.Environment -eq 'Global' -and $ctx.AuthType -eq 'Delegated') {
    $TenantId = [guid](ConvertTo-DeviceGuid $ctx.TenantId)
}
if (-not $ctx -or ($TenantId -ne [guid]::Empty -and $ctx.TenantId -ne $TenantId.ToString()) -or
    $ctx.AuthType -ne 'Delegated' -or $ctx.Environment -ne 'Global' -or
    @($scopes | Where-Object { $_ -notin $ctx.Scopes }).Count -gt 0) {
    $connect = @{ Scopes = $scopes; Environment = 'Global'; ContextScope = 'Process'; NoWelcome = $true }
    if ($TenantId -ne [guid]::Empty) { $connect['TenantId'] = $TenantId.ToString() }
    Write-PawLog 'Connecting to Microsoft Graph using delegated authentication.'
    Connect-MgGraph @connect | Out-Null
}
$ctx = Get-MgContext
if (-not $ctx) { throw 'Graph authentication returned no context.' }
if ($TenantId -eq [guid]::Empty) { $TenantId = [guid](ConvertTo-DeviceGuid $ctx.TenantId) }
Assert-PawGraphContext
Write-PawLog "Graph tenant verified: $TenantId."
$base = 'https://graph.microsoft.com/v1.0'

$inventory = @(Get-AutopilotInventory)
$selected = @($inventory | Where-Object {
    [string]::Equals([string]$_['groupTag'], $GroupTag, [StringComparison]::OrdinalIgnoreCase)
})
if ($selected.Count -eq 0) { throw "No Autopilot records found for exact group tag '$GroupTag'." }
# Refuse ambiguous shared device mappings before making any device changes.
$autopilotIds = New-Object 'System.Collections.Generic.HashSet[string]'
$deviceMappings = @{}
foreach ($record in $inventory) {
    $recordId = ConvertTo-DeviceGuid $record['id']
    if (-not $autopilotIds.Add($recordId)) { throw 'Duplicate Autopilot ID in inventory.' }
    $mapping = [guid]::Empty
    if ([guid]::TryParse([string]$record['azureActiveDirectoryDeviceId'], [ref]$mapping) -and $mapping -ne [guid]::Empty) {
        $key = $mapping.ToString()
        if (-not $deviceMappings.ContainsKey($key)) { $deviceMappings[$key] = 0 }
        $deviceMappings[$key]++
    }
}
Write-Host "Tenant: $TenantId; group tag: $GroupTag; selected Autopilot records: $($selected.Count)"
Write-PawLog "Inventory: total=$($inventory.Count); selected=$($selected.Count)."
$reportPath = Join-Path $out 'results.csv'
$template = [pscustomobject][ordered]@{
    timestamp = ''; scriptVersion = $scriptVersion; tenantId = $TenantId.ToString()
    groupTag = $GroupTag; autopilotId = ''; serialNumber = ''; deviceId = ''
    objectId = ''; displayName = ''; attribute = $attribute; previousValue = $null
    desiredValue = $desiredValue; status = ''; backup = ''; error = ''
}
Write-NewFile $reportPath (@($template | ConvertTo-Csv -NoTypeInformation)[0] + [Environment]::NewLine)
$failed = 0
foreach ($record in $selected) {
    $row = $template.PSObject.Copy()
    $row.timestamp = [DateTimeOffset]::UtcNow.ToString('o')
    $row.autopilotId = [string]$record['id']
    $row.serialNumber = [string]$record['serialNumber']
    try {
        $autopilotId = ConvertTo-DeviceGuid $record['id']
        $deviceId = ConvertTo-DeviceGuid $record['azureActiveDirectoryDeviceId']
        $row.deviceId = $deviceId
        if ($deviceMappings[$deviceId] -ne 1) { throw 'Entra deviceId is shared by multiple Autopilot records; refusing ambiguous mapping.' }
        $autopilotUri = "$base/deviceManagement/windowsAutopilotDeviceIdentities/$autopilotId"
        $source = Get-GraphObject $autopilotUri
        Assert-AutopilotSource $source $autopilotId $deviceId
        $deviceUri = "$base/devices(deviceId='$deviceId')"
        $selectQuery = '?$select=id,deviceId,displayName,extensionAttributes'
        $device = Get-GraphObject ($deviceUri + $selectQuery)
        $objectId = ConvertTo-DeviceGuid $device['id']
        Assert-EntraDevice $device $deviceId $objectId
        $row.objectId = $objectId
        $row.displayName = [string]$device['displayName']
        $before = Get-DeviceAttributes $device
        $row.previousValue = $before[$attribute]
        $row.backup = Join-Path $out "$autopilotId.json"
        Write-NewFile $row.backup (@{
            scriptVersion = $scriptVersion; timestamp = $row.timestamp; tenantId = $TenantId.ToString()
            autopilotId = $autopilotId; deviceId = $deviceId; objectId = $objectId
            groupTag = $GroupTag; extensionAttributes = $before
        } | ConvertTo-Json -Depth 5)
        Write-PawLog "Resolved Autopilot=$autopilotId; deviceId=$deviceId; objectId=$objectId; previous=$($before[$attribute])."
        if ($before[$attribute] -ceq $desiredValue) {
            $row.status = 'alreadyPAW'
        } elseif (-not [string]::IsNullOrEmpty($before[$attribute])) {
            throw "Conflict: $attribute already has a different nonempty value. No overwrite permitted."
        } elseif ($PSCmdlet.ShouldProcess(
                "Tenant=$TenantId; Autopilot=$autopilotId; EntraObject=$objectId; name=$($row.displayName)",
                "Set $attribute=$desiredValue")) {
            Assert-PawGraphContext
            $source = Get-GraphObject $autopilotUri
            Assert-AutopilotSource $source $autopilotId $deviceId
            $current = Get-GraphObject ($deviceUri + $selectQuery)
            Assert-EntraDevice $current $deviceId $objectId
            $currentAttributes = Get-DeviceAttributes $current
            foreach ($key in $before.Keys) {
                if ($currentAttributes[$key] -cne $before[$key]) { throw "Concurrent change to $key; refresh inventory before retrying." }
            }
            Write-PawLog "PATCH planned: objectId=$objectId; $attribute=$desiredValue."
            $row.status = 'writeAttempted'
            $body = @{ extensionAttributes = @{ extensionAttribute1 = $desiredValue } } | ConvertTo-Json -Depth 3
            Invoke-MgGraphRequest -Method PATCH -Uri "$base/devices/$objectId" -Body $body -ContentType 'application/json' | Out-Null
            $after = Get-GraphObject ($deviceUri + $selectQuery)
            Assert-EntraDevice $after $deviceId $objectId
            $afterAttributes = Get-DeviceAttributes $after
            if ($afterAttributes[$attribute] -cne $desiredValue) { throw 'PATCH completed but PAW value could not be verified; recheck before retrying.' }
            foreach ($key in $before.Keys) {
                if ($key -ne $attribute -and $afterAttributes[$key] -cne $before[$key]) { throw "Unrelated $key changed; inspect backup and current device." }
            }
            $row.status = 'updatedVerified'
        } else {
            $row.status = if ($WhatIfPreference) { 'whatif' } else { 'skipped' }
        }
    } catch {
        $row.error = $_.Exception.Message
        $row.status = if ($row.status -eq 'writeAttempted') { 'writeFailedOrUnverified' } else { 'failed' }
        $failed++
        Write-Warning "Autopilot $($row.autopilotId): $($row.error)"
    }
    $csv = @($row | ConvertTo-Csv -NoTypeInformation)
    [System.IO.File]::AppendAllText($reportPath, $csv[1] + [Environment]::NewLine,
        (New-Object System.Text.UTF8Encoding($true)))
    $severity = if ($row.status -in @('failed', 'writeFailedOrUnverified')) { 3 } else { 1 }
    Write-PawLog -Severity $severity -Message "Autopilot=$($row.autopilotId); objectId=$($row.objectId); status=$($row.status); error=$($row.error)"
}
Write-PawLog "Summary: selected=$($selected.Count); failures=$failed; report=$reportPath."
Write-Host "Finished. Selected=$($selected.Count); failures=$failed; report: $reportPath"
if ($failed -gt 0) { throw "$failed device(s) failed or could not be verified. See $reportPath." }
Write-PawLog 'Run completed.'
