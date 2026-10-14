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

The synchronization is additive. Existing target-group members are never
removed. Use -WhatIf before the first live run and review the log file.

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

.EXAMPLE
.\Sync-IntunePrimaryUserDevices.ps1 `
  -SourceUserGroupId "11111111-1111-1111-1111-111111111111" `
  -TargetDeviceGroupDisplayName "Intune - Primary Devices - Finance" `
  -TenantId "contoso.onmicrosoft.com" `
  -WhatIf
#>

[CmdletBinding(SupportsShouldProcess, ConfirmImpact = "Medium")]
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

  [switch]$UseDeviceCode
)

$ErrorActionPreference = "Stop"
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

function Write-SyncLog {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)]
    [ValidateSet("DEBUG", "INFO", "WARN", "ERROR")]
    [string]$Level,

    [Parameter(Mandatory)]
    [string]$Message
  )

  $line = "{0:yyyy-MM-ddTHH:mm:ss.fffK} [{1}] {2}" -f (
    Get-Date
  ), $Level, $Message
  Add-Content -LiteralPath $LogPath -Value $line -Encoding utf8

  Write-Information $line -InformationAction Continue
}

function Invoke-GraphCollection {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)]
    [string]$Uri
  )

  $items = [System.Collections.Generic.List[object]]::new()
  $nextUri = $Uri
  while ($nextUri) {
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

try {
  $logDirectory = Split-Path -Parent ([System.IO.Path]::GetFullPath($LogPath))
  if (-not (Test-Path -LiteralPath $logDirectory -PathType Container)) {
    New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null
  }

  Write-SyncLog -Level WARN -Message (
    "Unsupported administrative helper. Test with -WhatIf before production use."
  )

  $connectParameters = @{
    Scopes = $requiredScopes
    NoWelcome = $true
  }
  if ($TenantId) {
    $connectParameters.TenantId = $TenantId
  }
  if ($UseDeviceCode) {
    $connectParameters.UseDeviceAuthentication = $true
  }
  Connect-MgGraph @connectParameters | Out-Null

  $context = Get-MgContext
  if (-not $context) {
    throw "Microsoft Graph authentication did not produce an active context."
  }
  Write-SyncLog -Level INFO -Message (
    "Connected to tenant '{0}' as '{1}'." -f (
      $context.TenantId
    ), $context.Account
  )

  $sourceGroup = Invoke-MgGraphRequest `
    -Method GET `
    -Uri (
      "/v1.0/groups/$SourceUserGroupId?" +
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
      "`$select=id,displayName,userPrincipalName,accountEnabled,assignedLicenses"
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

  $addedCount = 0
  $unchangedCount = 0
  foreach ($entry in $resolvedDevices.Values) {
    $device = $entry.EntraDevice
    if ($existingMemberIds.Contains([string]$device.id)) {
      $unchangedCount++
      Write-SyncLog -Level DEBUG -Message (
        "Already present: '$($device.displayName)' ($($device.id))."
      )
      continue
    }

    $action = "Add device for primary user '$($entry.PrimaryUser.userPrincipalName)'"
    if (-not $PSCmdlet.ShouldProcess(
        "'$($device.displayName)' -> '$TargetDeviceGroupDisplayName'",
        $action
      )) {
      Write-SyncLog -Level INFO -Message (
        "Preview: would add '$($device.displayName)' for primary user " +
        "'$($entry.PrimaryUser.userPrincipalName)'."
      )
      continue
    }
    if (-not $targetGroup.id) {
      throw "Target group was not created, so device members cannot be added."
    }

    $reference = @{
      "@odata.id" = (
        "https://graph.microsoft.com/v1.0/directoryObjects/{0}" -f $device.id
      )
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
  }

  Write-SyncLog -Level INFO -Message (
    "Completed. Source users: {0}; resolved devices: {1}; added: {2}; " +
    "already present: {3}." -f (
      $enabledUsers.Count
    ), $resolvedDevices.Count, $addedCount, $unchangedCount
  )
} catch {
  Write-SyncLog -Level ERROR -Message $_.Exception.Message
  throw
}
