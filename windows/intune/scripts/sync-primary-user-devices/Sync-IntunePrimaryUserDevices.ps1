#requires -Version 7.2
#requires -Modules Microsoft.Graph.Authentication

<#
.SYNOPSIS
Adds Intune devices to a static Microsoft Entra ID group when a member of a
source user group is registered as the device's Intune primary user.

.DESCRIPTION
This unsupported administrative helper uses Microsoft Graph only. It reads the
transitive user membership of a source group, matches those users to the
documented userId property of Intune managed devices, resolves the matching
Microsoft Entra device object, creates the target security group when needed,
and adds missing device members.

The default synchronization is additive. Opt-in lifecycle reconciliation removes
only recorded script-owned memberships and clears owned primary-user projections.
Use -WhatIf before the first live run and review the log file.
Optional extension-attribute marking applies only to devices resolved in this
run, including devices already in the target group. Other nonempty values
are conflicts unless explicitly authorized by matching ownership or an expected
previous value. Group and attribute
operations are independent and are not transactional.

The script is provided without warranty. Test it in a non-production tenant,
use least-privilege administration, and review Microsoft Graph audit logs.

.PARAMETER SourceUserGroupId
Object ID of the Microsoft Entra ID group whose transitive user members are
used as the source.

.PARAMETER TargetDeviceGroupDisplayName
Display name of the static Microsoft Entra ID security group that receives the
resolved device objects. The group is created when no exact match exists.

.PARAMETER TenantId
Optional tenant ID or verified tenant domain used during Microsoft Graph sign-in.

.PARAMETER LogPath
Path to the UTF-8 log file.

.PARAMETER UseDeviceCode
Uses device-code authentication instead of the default interactive browser.

.PARAMETER RequireIntuneLicense
Includes only users with an assigned SKU containing at least one enabled
INTUNE service plan. This is stricter than checking whether a user has any
Microsoft 365 license.

.PARAMETER ExtensionAttribute
Optional extensionAttribute1 through extensionAttribute15 on the Entra device.
Requires ExtensionAttributeValue, UseAutopilotGroupTag, AutopilotGroupTagMap
or ClearExtensionAttribute. Additional directory-write permission is required.
.PARAMETER ExtensionAttributeValue
Fixed value such as Pilot or Production for all devices selected in this run.
.PARAMETER UseAutopilotGroupTag
Use the exact linked Autopilot group tag as the value, without trimming.
.PARAMETER AutopilotGroupTagMap
Case-insensitive exact group-tag to attribute-value mapping. Missing, empty
or ambiguous Autopilot mappings fail explicitly; no name/serial fallback.
.PARAMETER ClearExtensionAttribute
Write JSON null for one explicitly selected managed device. Requires StatePath.
.PARAMETER ManagedDeviceId
Optional exact Intune managed-device IDs, never display names.
.PARAMETER AuthenticationMode
Interactive (default), ExistingSession, Certificate or ManagedIdentity.
.PARAMETER ClientId
App registration ID, or optional user-assigned managed identity client ID.
.PARAMETER CertificateThumbprint
Certificate accessible to the execution identity. No password/client secret.
.PARAMETER Unattended
Reject delegated/browser/device-code authentication. Requires an exact tenant GUID.
.PARAMETER StatePath
Absolute private ownership-state path outside the checkout. Keep it across runs.
.PARAMETER Reconcile
Update matching owned values and remove recorded memberships no longer selected.
.PARAMETER MaxRemovals
Maximum planned membership removals and stale primary-user clears; default zero.
.PARAMETER AllowEmptySource
Explicitly permit reconciliation after the eligible source-user set becomes empty.
.PARAMETER PrimaryUserAttribute
Separate device attribute for a maintained copy of the Intune primary user.
.PARAMETER PrimaryUserValue
UserPrincipalName (default) or stable user ObjectId.
.PARAMETER StatusAttribute
Device status: null/empty or Production, Pilot, Test, Dev. Unknown values fail.
.PARAMETER StatusGroupNames
Optional static aggregate groups: Production, Pilot, Test and optionally Dev.
.PARAMETER PerDeviceGroups
Create a static singleton group per marked device. Null/empty creates no new
singleton group; reconciliation empties an existing one without deleting it.
.PARAMETER DeviceGroupNameTemplate
Default {Status}Device{User}{DeviceName}. Rename preserves the group's ID and assignments.
.PARAMETER GroupNameUserProperty
GivenName (default, with logged UPN fallback) or UserPrincipalName.
.PARAMETER ExpectedExtensionAttributeValue
Authorize replacing exactly this previous value on one ManagedDeviceId.
.PARAMETER Action
Sync (default) or RemoveManagedGroups. Never deletes user or device objects.
.PARAMETER GroupIdsToDelete
Explicit IDs of groups recorded as created by this ownership state.
.PARAMETER AcknowledgeGroupDeletion
Acknowledge that deletion can break assignments and cannot preserve the old group ID.
.EXAMPLE
.\Sync-IntunePrimaryUserDevices.ps1 `
  -SourceUserGroupId "11111111-1111-1111-1111-111111111111" `
  -TargetDeviceGroupDisplayName "Intune - Primary Devices - Finance" `
  -TenantId "contoso.onmicrosoft.com" `
  -WhatIf
#>

[CmdletBinding(SupportsShouldProcess, ConfirmImpact = "Medium", DefaultParameterSetName = "GroupOnly")]
param(
  [Parameter(Mandatory)]
  [ValidatePattern(
    "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"
  )]
  [string]$SourceUserGroupId,

  [Parameter(Mandatory)]
  [ValidateNotNullOrEmpty()]
  [string]$TargetDeviceGroupDisplayName,

  [string]$TenantId,

  [string]$LogPath = (
    Join-Path $PSScriptRoot (
      "Sync-IntunePrimaryUserDevices-{0:yyyyMMdd-HHmmss}.log" -f (Get-Date)
    )
  ),

  [switch]$RequireIntuneLicense,

  [switch]$UseDeviceCode,

  [Parameter(Mandatory, ParameterSetName = "FixedAttribute")]
  [Parameter(Mandatory, ParameterSetName = "AutopilotTag")]
  [Parameter(Mandatory, ParameterSetName = "AutopilotMap")]
  [Parameter(Mandatory, ParameterSetName = "ClearAttribute")]
  [ValidatePattern("^extensionAttribute([1-9]|1[0-5])$")]
  [string]$ExtensionAttribute,

  [Parameter(Mandatory, ParameterSetName = "FixedAttribute")]
  [ValidateNotNullOrEmpty()]
  [ValidateLength(1, 1024)]
  [string]$ExtensionAttributeValue,

  [Parameter(Mandatory, ParameterSetName = "AutopilotTag")]
  [switch]$UseAutopilotGroupTag,

  [Parameter(Mandatory, ParameterSetName = "AutopilotMap")]
  [ValidateNotNullOrEmpty()]
  [hashtable]$AutopilotGroupTagMap,

  [Parameter(Mandatory, ParameterSetName = "ClearAttribute")]
  [switch]$ClearExtensionAttribute,

  [guid[]]$ManagedDeviceId = @(),

  [ValidateSet("Interactive", "ExistingSession", "Certificate", "ManagedIdentity")]
  [string]$AuthenticationMode = "Interactive",
  [string]$ClientId,
  [string]$CertificateThumbprint,
  [switch]$Unattended,

  [string]$StatePath,
  [switch]$Reconcile,
  [switch]$AllowEmptySource,
  [ValidateRange(0, 1000000)][int]$MaxRemovals = 0,

  [ValidatePattern("^extensionAttribute([1-9]|1[0-5])$")]
  [string]$PrimaryUserAttribute,
  [ValidateSet("UserPrincipalName", "ObjectId")]
  [string]$PrimaryUserValue = "UserPrincipalName",

  [ValidatePattern("^extensionAttribute([1-9]|1[0-5])$")]
  [string]$StatusAttribute,
  [hashtable]$StatusGroupNames,
  [switch]$PerDeviceGroups,
  [string]$DeviceGroupNameTemplate = "{Status}Device{User}{DeviceName}",
  [ValidateSet("GivenName", "UserPrincipalName")][string]$GroupNameUserProperty = "GivenName",

  [AllowNull()][AllowEmptyString()][string]$ExpectedExtensionAttributeValue,
  [ValidateSet("Sync", "RemoveManagedGroups")][string]$Action = "Sync",
  [guid[]]$GroupIdsToDelete = @(),
  [switch]$AcknowledgeGroupDeletion
)

$ErrorActionPreference = "Stop"
Import-Module (
  Join-Path $PSScriptRoot "Sync-IntunePrimaryUserDevices.Helpers.psm1"
) -Force
. (Join-Path $PSScriptRoot "Sync-IntunePrimaryUserDevices.Lifecycle.ps1")

$requiredScopes = @(
  "Device.Read.All"
  "DeviceManagementManagedDevices.Read.All"
  "Group.ReadWrite.All"
  "GroupMember.ReadWrite.All"
  "User.Read.All"
)
if ($RequireIntuneLicense) {
  $requiredScopes += "LicenseAssignment.Read.All"
}
$attributeMode = $PSCmdlet.ParameterSetName
$markAttributes = $attributeMode -ne "GroupOnly"
if ($markAttributes -or $PrimaryUserAttribute) {
  $requiredScopes += if ($AuthenticationMode -in @("Certificate", "ManagedIdentity")) {
    "Device.ReadWrite.All"
  } else { "Directory.AccessAsUser.All" }
}
if ($markAttributes) {
  $ExtensionAttribute = "extensionAttribute$([int]($ExtensionAttribute -replace '\D', ''))"
}
foreach ($name in @("PrimaryUserAttribute", "StatusAttribute")) {
  if (Get-Variable -Name $name -ValueOnly) {
    Set-Variable -Name $name -Value "extensionAttribute$([int]((Get-Variable -Name $name -ValueOnly) -replace '\D', ''))" -WhatIf:$false
  }
}
$lifecycleRequested = $StatePath -or $Reconcile -or $PrimaryUserAttribute -or $StatusGroupNames -or $PerDeviceGroups -or
  $ClearExtensionAttribute -or $PSBoundParameters.ContainsKey("ExpectedExtensionAttributeValue") -or $Action -ne "Sync"
$hasExpectedAttribute = $PSBoundParameters.ContainsKey("ExpectedExtensionAttributeValue")
if ($Action -eq "RemoveManagedGroups") { $requiredScopes = @("Group.ReadWrite.All") }
if ($attributeMode -in @("AutopilotTag", "AutopilotMap")) {
  $requiredScopes += "DeviceManagementServiceConfig.Read.All"
}

function Write-SyncLog {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)]
    [ValidateSet("DEBUG", "INFO", "WARN", "ERROR")]
    [string]$Level,

    [Parameter(Mandatory)]
    [string]$Message
  )

  Write-CMTraceLog -Path $LogPath -Level $Level -Message $Message
}

function Invoke-GraphCollection {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)]
    [string]$Uri
  )

  $items = [System.Collections.Generic.List[object]]::new()
  $visited = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
  $nextUri = $Uri
  while ($nextUri) {
    if (-not $visited.Add([string]$nextUri)) { throw "Microsoft Graph repeated a pagination link; collection incomplete." }
    if ([uri]::IsWellFormedUriString($nextUri, [UriKind]::Absolute)) {
      $page = [uri]$nextUri
      if ($page.Scheme -ne "https" -or $page.Host -ne "graph.microsoft.com" -or -not $page.IsDefaultPort -or $page.UserInfo) {
        throw "Unexpected Microsoft Graph pagination origin."
      }
    }
    $response = Invoke-MgGraphRequest -Method GET -Uri $nextUri
    if ($null -eq $response.value) {
      throw "Microsoft Graph returned no collection for '$nextUri'."
    }
    foreach ($item in @($response.value)) {
      $items.Add($item)
    }
    $nextUri = $response.'@odata.nextLink'
  }
  return $items.ToArray()
}

function ConvertTo-ODataStringLiteral {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)]
    [string]$Value
  )

  return $Value.Replace("'", "''")
}

function Get-IntuneSkuPlanMap {
  [CmdletBinding()]
  param()

  $skuPlanMap = @{}
  $subscribedSkus = @(
    Invoke-GraphCollection -Uri (
      "/v1.0/subscribedSkus?" +
      "`$select=skuId,skuPartNumber,servicePlans"
    )
  )
  foreach ($sku in $subscribedSkus) {
    $intunePlanIds = @(
      $sku.servicePlans |
        Where-Object { $_.servicePlanName -match "^INTUNE(?:_|$)" } |
        ForEach-Object { [string]$_.servicePlanId }
    )
    if ($intunePlanIds.Count -gt 0) {
      $skuPlanMap[[string]$sku.skuId] = $intunePlanIds
      Write-SyncLog -Level DEBUG -Message (
        "SKU '$($sku.skuPartNumber)' contains {0} Intune service plan(s)." -f (
          $intunePlanIds.Count
        )
      )
    }
  }
  if ($skuPlanMap.Count -eq 0) {
    throw "No subscribed SKU with an INTUNE service plan was found."
  }
  return $skuPlanMap
}

function Test-UserHasIntuneLicense {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)]
    [object]$User,

    [Parameter(Mandatory)]
    [hashtable]$SkuPlanMap
  )

  foreach ($license in @($User.assignedLicenses)) {
    $skuId = [string]$license.skuId
    if (-not $SkuPlanMap.ContainsKey($skuId)) {
      continue
    }
    $disabledPlanIds = [System.Collections.Generic.HashSet[string]]::new(
      [System.StringComparer]::OrdinalIgnoreCase
    )
    foreach ($disabledPlanId in @($license.disabledPlans)) {
      [void]$disabledPlanIds.Add([string]$disabledPlanId)
    }
    foreach ($intunePlanId in $SkuPlanMap[$skuId]) {
      if (-not $disabledPlanIds.Contains([string]$intunePlanId)) {
        return $true
      }
    }
  }
  return $false
}

function Get-TargetDeviceGroup {
  [CmdletBinding(SupportsShouldProcess)]
  param(
    [Parameter(Mandatory)]
    [string]$DisplayName
  )

  $escapedName = ConvertTo-ODataStringLiteral -Value $DisplayName
  $filter = [uri]::EscapeDataString("displayName eq '$escapedName'")
  $uri = (
    "/v1.0/groups?`$filter=$filter&" +
    "`$select=id,displayName,groupTypes,mailEnabled,securityEnabled"
  )
  $groupMatches = @(Invoke-GraphCollection -Uri $uri)
  if ($groupMatches.Count -gt 1) {
    throw "More than one group has the exact display name '$DisplayName'."
  }
  if ($groupMatches.Count -eq 1) {
    $group = $groupMatches[0]
    if (-not $group.securityEnabled -or $group.mailEnabled) {
      throw "Target '$DisplayName' is not a security-only group."
    }
    if (@($group.groupTypes) -contains "DynamicMembership") {
      throw "Target '$DisplayName' uses dynamic membership and cannot be updated."
    }
    Write-SyncLog -Level INFO -Message (
      "Using existing target group '{0}' ({1})." -f $group.displayName, $group.id
    )
    return $group
  }

  if (-not $PSCmdlet.ShouldProcess(
      $DisplayName,
      "Create static Microsoft Entra ID security group"
    )) {
    Write-SyncLog -Level INFO -Message (
      "Preview: target group '$DisplayName' would be created."
    )
    return [pscustomobject]@{
      id = $null
      displayName = $DisplayName
      groupTypes = @()
      mailEnabled = $false
      securityEnabled = $true
    }
  }

  $mailNicknameBase = (
    $DisplayName.ToLowerInvariant() -replace "[^a-z0-9]", "-"
  ).Trim("-")
  if ([string]::IsNullOrWhiteSpace($mailNicknameBase)) {
    $mailNicknameBase = "intune-primary-devices"
  }
  $mailNickname = "{0}-{1}" -f (
    $mailNicknameBase.Substring(0, [Math]::Min(48, $mailNicknameBase.Length))
  ), (Get-Random -Minimum 100000 -Maximum 999999)

  $body = @{
    displayName = $DisplayName
    description = (
      "Devices whose Intune primary users belong to source group " +
      "$SourceUserGroupId. Managed by Sync-IntunePrimaryUserDevices.ps1."
    )
    groupTypes = @()
    mailEnabled = $false
    mailNickname = $mailNickname
    securityEnabled = $true
  }
  $group = Invoke-MgGraphRequest `
    -Method POST `
    -Uri "/v1.0/groups" `
    -Body ($body | ConvertTo-Json -Depth 4) `
    -ContentType "application/json"
  Write-SyncLog -Level INFO -Message (
    "Created target group '{0}' ({1})." -f $group.displayName, $group.id
  )
  return $group
}

function Get-EntraDevice {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)]
    [string]$AzureAdDeviceId
  )

  $escapedId = ConvertTo-ODataStringLiteral -Value $AzureAdDeviceId
  $filter = [uri]::EscapeDataString("deviceId eq '$escapedId'")
  $uri = (
    "/v1.0/devices?`$filter=$filter&" +
    "`$select=id,deviceId,displayName,accountEnabled"
  )
  $deviceMatches = @(Invoke-GraphCollection -Uri $uri)
  if ($deviceMatches.Count -eq 0) {
    Write-SyncLog -Level WARN -Message (
      "No Microsoft Entra device object matches deviceId '$AzureAdDeviceId'."
    )
    return $null
  }
  if ($deviceMatches.Count -gt 1) {
    throw "Multiple Microsoft Entra devices match deviceId '$AzureAdDeviceId'."
  }
  return $deviceMatches[0]
}

function Assert-AttributeGraphContext {
  Assert-SyncGraphContext
}

function Set-SelectedDeviceAttribute {
  [CmdletBinding(SupportsShouldProcess)]
  param([Parameter(Mandatory)][object]$Entry, [switch]$PlanOnly)

  $objectId = [guid]$Entry.EntraDevice.id
  $deviceId = [guid]$Entry.ManagedDevice.azureADDeviceId
  if ($objectId -eq [guid]::Empty -or $deviceId -eq [guid]::Empty) {
    throw "Cannot mark an empty Entra object ID or deviceId."
  }
  $source = $null
  $desiredValue = $ExtensionAttributeValue
  if ($attributeMode -in @("AutopilotTag", "AutopilotMap")) {
    $sources = @()
    if ($autopilotByDeviceId.ContainsKey($deviceId.ToString())) {
      $sources = @($autopilotByDeviceId[$deviceId.ToString()])
    }
    if ($sources.Count -ne 1) {
      throw "Expected one Autopilot record for deviceId '$deviceId'; found $($sources.Count)."
    }
    $source = $sources[0]
    if ([guid]$source.id -eq [guid]::Empty) { throw "Autopilot object ID is empty." }
    $tag = [string]$source.groupTag
    if ([string]::IsNullOrWhiteSpace($tag)) { throw "Linked Autopilot group tag is empty." }
    if ($attributeMode -eq "AutopilotMap") {
      if (-not $tagMap.ContainsKey($tag)) { throw "No explicit mapping for Autopilot group tag '$tag'." }
      $desiredValue = $tagMap[$tag]
    } else {
      $desiredValue = $tag
    }
  }
  if ([string]::IsNullOrWhiteSpace($desiredValue) -or $desiredValue.Length -gt 1024) {
    throw "Extension attribute value must contain 1-1024 characters and must not be whitespace."
  }
  if ($PlanOnly) {
    return @{ Entry = $Entry; Attribute = $ExtensionAttribute; Value = $desiredValue; AutopilotRecord = $source }
  }
  Set-SyncDeviceAttribute -Entry $Entry -Attribute $ExtensionAttribute -Value $desiredValue -AutopilotRecord $source
}

try {
  $logDirectory = Split-Path -Parent ([System.IO.Path]::GetFullPath($LogPath))
  if (-not (Test-Path -LiteralPath $logDirectory -PathType Container)) {
    New-Item -ItemType Directory -Path $logDirectory -Force -WhatIf:$false | Out-Null
  }

  Write-SyncLog -Level WARN -Message (
    "Unsupported administrative helper. Test with -WhatIf before production use."
  )
  Assert-SyncParameters
  if ($attributeMode -eq "FixedAttribute" -and [string]::IsNullOrWhiteSpace($ExtensionAttributeValue)) {
    throw "ExtensionAttributeValue must not be whitespace."
  }
  if ($attributeMode -eq "AutopilotTag" -and -not $UseAutopilotGroupTag) {
    throw "UseAutopilotGroupTag must be enabled in the AutopilotTag parameter set."
  }
  $tagMap = [System.Collections.Generic.Dictionary[string, string]]::new(
    [System.StringComparer]::OrdinalIgnoreCase
  )
  if ($attributeMode -eq "AutopilotMap") {
    if ($AutopilotGroupTagMap.Count -eq 0) { throw "AutopilotGroupTagMap must not be empty." }
    foreach ($key in $AutopilotGroupTagMap.Keys) {
      $value = $AutopilotGroupTagMap[$key]
      if ($key -isnot [string] -or [string]::IsNullOrWhiteSpace($key) -or
          $value -isnot [string] -or [string]::IsNullOrWhiteSpace($value) -or $value.Length -gt 1024) {
        throw "Map keys must be nonempty group tags; values must contain 1-1024 non-whitespace characters."
      }
      $tagMap.Add($key, $value)
    }
  }

  $context = Connect-SyncGraph
  if (-not $context) {
    throw "Microsoft Graph authentication did not produce an active context."
  }
  if ($markAttributes) { Assert-AttributeGraphContext }
  Write-SyncLog -Level INFO -Message (
    "Connected to tenant '{0}' as '{1}'." -f (
      $context.TenantId
    ), $context.Account
  )
  if ($lifecycleRequested) {
    Invoke-SyncLifecycle
    return
  }

  $sourceGroup = Invoke-MgGraphRequest `
    -Method GET `
    -Uri (
      "/v1.0/groups/${SourceUserGroupId}?" +
      "`$select=id,displayName,securityEnabled"
    )
  Write-SyncLog -Level INFO -Message (
    "Reading transitive users from source group '{0}' ({1})." -f (
      $sourceGroup.displayName
    ), $sourceGroup.id
  )

  $sourceUsers = @(
    Invoke-GraphCollection -Uri (
      "/v1.0/groups/$SourceUserGroupId/" +
      "transitiveMembers/microsoft.graph.user?" +
      "`$select=id,displayName,givenName,userPrincipalName,accountEnabled,assignedLicenses"
    )
  )
  $enabledUsers = @($sourceUsers | Where-Object { $_.accountEnabled -ne $false })
  Write-SyncLog -Level INFO -Message (
    "Found {0} enabled users ({1} total transitive users)." -f (
      $enabledUsers.Count
    ), $sourceUsers.Count
  )
  if ($RequireIntuneLicense) {
    $skuPlanMap = Get-IntuneSkuPlanMap
    $licensedUsers = @(
      $enabledUsers |
        Where-Object {
          Test-UserHasIntuneLicense -User $_ -SkuPlanMap $skuPlanMap
        }
    )
    Write-SyncLog -Level INFO -Message (
      "Intune license filter retained {0} of {1} enabled users." -f (
        $licensedUsers.Count
      ), $enabledUsers.Count
    )
    $enabledUsers = $licensedUsers
  }

  $sourceUsersById = @{}
  foreach ($user in $enabledUsers) {
    $sourceUsersById[[string]$user.id] = $user
  }
  $managedDevices = @(
    Invoke-GraphCollection -Uri (
      "/v1.0/deviceManagement/managedDevices?" +
      "`$select=id,userId,deviceName,azureADDeviceId,operatingSystem," +
      "lastSyncDateTime"
    )
  )
  Write-SyncLog -Level INFO -Message (
    "Checking {0} Intune managed devices for matching primary users." -f (
      $managedDevices.Count
    )
  )

  $resolvedDevices = @{}
  foreach ($managedDevice in $managedDevices) {
    if ($ManagedDeviceId.Count -and [guid]$managedDevice.id -notin $ManagedDeviceId) { continue }
    $primaryUserId = [string]$managedDevice.userId
    if ([string]::IsNullOrWhiteSpace($primaryUserId) -or
        -not $sourceUsersById.ContainsKey($primaryUserId)) {
      continue
    }
    $primaryUser = $sourceUsersById[$primaryUserId]

    if ([string]::IsNullOrWhiteSpace($managedDevice.azureADDeviceId)) {
      Write-SyncLog -Level WARN -Message (
        "Managed device '$($managedDevice.deviceName)' for primary user " +
        "'$($primaryUser.userPrincipalName)' has no azureADDeviceId."
      )
      continue
    }

    $entraDevice = Get-EntraDevice `
      -AzureAdDeviceId ([string]$managedDevice.azureADDeviceId)
    if ($null -eq $entraDevice) {
      continue
    }
    $resolvedDevices[[string]$entraDevice.id] = [pscustomobject]@{
      EntraDevice = $entraDevice
      ManagedDevice = $managedDevice
      PrimaryUser = $primaryUser
    }
  }

  if ($ManagedDeviceId.Count -and $resolvedDevices.Count -ne $ManagedDeviceId.Count) {
    throw "Every explicitly selected managed device must resolve to a unique device for an eligible source user."
  }
  $targetGroup = Get-TargetDeviceGroup `
    -DisplayName $TargetDeviceGroupDisplayName
  $existingMemberIds = [System.Collections.Generic.HashSet[string]]::new(
    [System.StringComparer]::OrdinalIgnoreCase
  )
  if ($targetGroup.id) {
    $existingMembers = @(
      Invoke-GraphCollection -Uri (
        "/v1.0/groups/$($targetGroup.id)/" +
        "members/microsoft.graph.device?`$select=id"
      )
    )
    foreach ($member in $existingMembers) {
      [void]$existingMemberIds.Add([string]$member.id)
    }
    Write-SyncLog -Level INFO -Message (
      "Target group currently contains {0} device members." -f (
        $existingMemberIds.Count
      )
    )
  }

  $addedCount = 0
  $unchangedCount = 0
  $attributeResults = @{ Updated = 0; AlreadySet = 0; Skipped = 0; Failed = 0 }
  $autopilotByDeviceId = @{}
  if ($attributeMode -in @("AutopilotTag", "AutopilotMap") -and $resolvedDevices.Count -gt 0) {
    $unmappedCount = 0
    foreach ($source in @(Invoke-GraphCollection -Uri "/v1.0/deviceManagement/windowsAutopilotDeviceIdentities")) {
      $mappedId = [guid]::Empty
      if (-not [guid]::TryParse([string]$source.azureActiveDirectoryDeviceId, [ref]$mappedId) -or
          $mappedId -eq [guid]::Empty) {
        $unmappedCount++
        continue
      }
      $key = $mappedId.ToString()
      $autopilotByDeviceId[$key] = @($autopilotByDeviceId[$key]) + @($source) |
        Where-Object { $null -ne $_ }
    }
    if ($unmappedCount) {
      Write-SyncLog -Level WARN -Message (
        "$unmappedCount Autopilot records have no usable Entra mapping; no name/serial fallback."
      )
    }
  }
  foreach ($entry in $resolvedDevices.Values) {
    $device = $entry.EntraDevice
    if ($existingMemberIds.Contains([string]$device.id)) {
      $unchangedCount++
      Write-SyncLog -Level DEBUG -Message (
        "Already present: '$($device.displayName)' ($($device.id))."
      )
    } else {
      $membershipAction = "Add device for primary user '$($entry.PrimaryUser.userPrincipalName)'"
      if ($PSCmdlet.ShouldProcess(
        "'$($device.displayName)' -> '$TargetDeviceGroupDisplayName'",
        $membershipAction
      )) {
        if (-not $targetGroup.id) {
          throw "Target group was not created, so device members cannot be added."
        }
        $reference = @{
          "@odata.id" = "https://graph.microsoft.com/v1.0/directoryObjects/$($device.id)"
        }
        Invoke-MgGraphRequest `
          -Method POST `
          -Uri "/v1.0/groups/$($targetGroup.id)/members/`$ref" `
          -Body ($reference | ConvertTo-Json) `
          -ContentType "application/json" | Out-Null
        $addedCount++
        Write-SyncLog -Level INFO -Message (
          "Added '$($device.displayName)' for primary user " +
          "'$($entry.PrimaryUser.userPrincipalName)'."
        )
      } else {
        Write-SyncLog -Level INFO -Message (
          "Preview/skipped: add '$($device.displayName)' for primary user " +
          "'$($entry.PrimaryUser.userPrincipalName)'."
        )
      }
    }
    if ($markAttributes) {
      try {
        $result = Set-SelectedDeviceAttribute -Entry $entry
        $attributeResults[$result]++
      } catch {
        $attributeResults.Failed++
        Write-SyncLog -Level ERROR -Message (
          "Attribute failed: object=$($device.id); $($_.Exception.Message)"
        )
      }
    }
  }

  Write-SyncLog -Level INFO -Message (
    "Completed. Source users: {0}; resolved devices: {1}; added: {2}; " +
    "already present: {3}." -f (
      $enabledUsers.Count
    ), $resolvedDevices.Count, $addedCount, $unchangedCount
  )
  if ($markAttributes) {
    Write-SyncLog -Level INFO -Message (
      "Attributes: updated=$($attributeResults.Updated); alreadySet=$($attributeResults.AlreadySet); " +
      "skipped=$($attributeResults.Skipped); failed=$($attributeResults.Failed)."
    )
    if ($attributeResults.Failed) {
      throw "$($attributeResults.Failed) device attribute operation(s) failed. Group updates may already have occurred; inspect the log."
    }
  }
} catch {
  Write-SyncLog -Level ERROR -Message $_.Exception.Message
  throw
}
