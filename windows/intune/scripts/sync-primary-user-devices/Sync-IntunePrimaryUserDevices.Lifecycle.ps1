$script:lifecycleState = $null

function Assert-SyncDistinctGroupNames {
  param([object[]]$Names)
  $unique = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
  foreach ($name in $Names) {
    if ($name -isnot [string] -or [string]::IsNullOrWhiteSpace($name) -or -not $unique.Add($name)) {
      throw "Group names collide or are empty/invalid."
    }
  }
}

function Assert-SyncParameters {
  if ($Unattended -and $AuthenticationMode -eq "Interactive") {
    throw "Unattended requires Certificate, ManagedIdentity or an existing app-only session."
  }
  if ($AuthenticationMode -ne "Interactive" -and $UseDeviceCode) {
    throw "Device-code authentication is interactive and cannot be combined with this authentication mode."
  }
  if ($AuthenticationMode -in @("Certificate", "ManagedIdentity", "ExistingSession")) {
    $tenantGuid = [guid]::Empty
    if (-not [guid]::TryParse($TenantId, [ref]$tenantGuid) -or $tenantGuid -eq [guid]::Empty) {
      throw "Noninteractive authentication requires the exact TenantId GUID."
    }
  }
  if ($AuthenticationMode -eq "Certificate" -and (-not $ClientId -or -not $CertificateThumbprint)) {
    throw "Certificate authentication requires ClientId and CertificateThumbprint."
  }
  if ($lifecycleRequested -and (-not $StatePath -or -not [IO.Path]::IsPathFullyQualified($StatePath))) {
    throw "Lifecycle operations require an absolute StatePath in a private directory outside the checkout."
  }
  if ($StatePath) {
    $ancestor = [IO.DirectoryInfo]::new($PSScriptRoot)
    while ($null -ne $ancestor) {
      if (Test-Path -LiteralPath (Join-Path $ancestor.FullName ".git")) {
        if ([IO.Path]::GetFullPath($StatePath).StartsWith(
            $ancestor.FullName + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
          throw "StatePath must be outside the repository."
        }
        if ([IO.Path]::GetFullPath($LogPath).StartsWith(
            $ancestor.FullName + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
          throw "Lifecycle LogPath must be outside the repository."
        }
        break
      }
      $ancestor = $ancestor.Parent
    }
  }
  if ($PrimaryUserAttribute -and $PrimaryUserAttribute -in @($ExtensionAttribute, $StatusAttribute)) {
    throw "PrimaryUserAttribute must be separate from value/status attributes."
  }
  if ($ClearExtensionAttribute -and $ManagedDeviceId.Count -ne 1) {
    throw "Clearing an attribute requires exactly one ManagedDeviceId."
  }
  if ($hasExpectedAttribute -and ($ManagedDeviceId.Count -ne 1 -or -not $markAttributes)) {
    throw "ExpectedExtensionAttributeValue requires an attribute operation and exactly one ManagedDeviceId."
  }
  if (@($ManagedDeviceId | Select-Object -Unique).Count -ne $ManagedDeviceId.Count -or
      [guid]::Empty -in $ManagedDeviceId) { throw "ManagedDeviceId values must be unique and nonempty." }
  if ($StatusGroupNames) {
    if (-not $StatusAttribute -or $StatusGroupNames.Count -notin @(3, 4) -or
        @(@("Production", "Pilot", "Test") | Where-Object { -not $StatusGroupNames.ContainsKey($_) }).Count -or
        @($StatusGroupNames.Keys | Where-Object { $_ -notin @("Production", "Pilot", "Test", "Dev") }).Count) {
      throw "StatusGroupNames requires StatusAttribute, Production/Pilot/Test and optionally Dev."
    }
    $names = @($TargetDeviceGroupDisplayName) + @($StatusGroupNames.Values)
    Assert-SyncDistinctGroupNames $names
    if ($PerDeviceGroups) {
      if (-not $StatusAttribute) { throw "PerDeviceGroups requires StatusAttribute." }
      foreach ($placeholder in @("{Status}", "{User}", "{DeviceName}")) {
        if (-not $DeviceGroupNameTemplate.Contains($placeholder)) { throw "DeviceGroupNameTemplate requires $placeholder." }
      }
      if (($DeviceGroupNameTemplate -replace '\{(Status|User|DeviceName)\}', "") -match "[{}]") {
        throw "DeviceGroupNameTemplate contains unknown placeholders."
      }
    }
  }
  if ($Action -eq "RemoveManagedGroups") {
    if (-not $AcknowledgeGroupDeletion -or -not $GroupIdsToDelete.Count -or $Reconcile -or
        $ManagedDeviceId.Count -or $markAttributes -or $PrimaryUserAttribute -or $StatusGroupNames -or $PerDeviceGroups) {
      throw "Group deletion requires explicit GroupIdsToDelete and AcknowledgeGroupDeletion, without sync options."
    }
    if (@($GroupIdsToDelete | Select-Object -Unique).Count -ne $GroupIdsToDelete.Count -or
        [guid]::Empty -in $GroupIdsToDelete) { throw "GroupIdsToDelete must be unique nonempty GUIDs." }
  } elseif ($GroupIdsToDelete.Count -or $AcknowledgeGroupDeletion) {
    throw "Group deletion options require Action RemoveManagedGroups."
  }
}

function Test-SyncPermissions {
  param($Candidate)
  if ($Candidate.AuthType -eq "UserProvidedAccessToken" -and
      ($Candidate.TokenCredentialType -ne "UserProvidedAccessToken" -or
       [string]::IsNullOrWhiteSpace([string]$Candidate.Account))) {
    return $false
  }
  $available = @($Candidate.Scopes | ForEach-Object { $_ -replace "^https://graph.microsoft.com/", "" })
  foreach ($permission in $requiredScopes) {
    if ($permission -in $available) { continue }
    if ($permission -eq "Device.Read.All" -and "Device.ReadWrite.All" -in $available) { continue }
    if ($permission -eq "GroupMember.ReadWrite.All" -and "Group.ReadWrite.All" -in $available) { continue }
    return $false
  }
  return $true
}

function Connect-SyncGraph {
  $candidate = Get-MgContext
  if ($AuthenticationMode -eq "ExistingSession" -and $candidate.AuthType -in @("AppOnly", "ManagedIdentity")) {
    $script:requiredScopes = @($requiredScopes | Where-Object { $_ -ne "Directory.AccessAsUser.All" })
    if ($markAttributes -or $PrimaryUserAttribute) { $script:requiredScopes += "Device.ReadWrite.All" }
  }
  $expectedType = if ($AuthenticationMode -in @("Certificate", "ManagedIdentity")) {
    @("AppOnly", "ManagedIdentity")
  } elseif ($AuthenticationMode -eq "ExistingSession") {
    @("Delegated", "AppOnly", "ManagedIdentity", "UserProvidedAccessToken")
  } else { @("Delegated") }
  if ($Unattended) { $expectedType = @("AppOnly", "ManagedIdentity") }
  $reusable = $candidate -and $candidate.Environment -eq "Global" -and
    $candidate.AuthType -in $expectedType -and (Test-SyncPermissions $candidate) -and
    (-not $TenantId -or $candidate.TenantId -eq $TenantId) -and
    (-not $ClientId -or $candidate.ClientId -eq $ClientId)
  if ($AuthenticationMode -eq "ManagedIdentity") { $reusable = $false }
  if ($AuthenticationMode -eq "Certificate" -and
      ($candidate.TokenCredentialType -ne "ClientCertificate" -or $candidate.CertificateThumbprint -ne $CertificateThumbprint)) {
    $reusable = $false
  }
  if (-not $reusable) {
    if ($AuthenticationMode -eq "ExistingSession") {
      throw "No matching Graph session with the required tenant, identity and permissions. No interactive fallback."
    }
    $connect = @{ NoWelcome = $true; ContextScope = "Process"; Environment = "Global" }
    switch ($AuthenticationMode) {
      "Certificate" {
        $connect.TenantId = $TenantId
        $connect.ClientId = $ClientId
        $connect.CertificateThumbprint = $CertificateThumbprint
      }
      "ManagedIdentity" {
        $connect.Identity = $true
        if ($ClientId) { $connect.ClientId = $ClientId }
      }
      "Interactive" {
        $connect.Scopes = $requiredScopes
        if ($TenantId) { $connect.TenantId = $TenantId }
        if ($UseDeviceCode) { $connect.UseDeviceAuthentication = $true }
      }
    }
    Connect-MgGraph @connect | Out-Null
    $candidate = Get-MgContext
  }
  $tenantGuid = [guid]::Empty
  $exactTenant = [guid]::TryParse($TenantId, [ref]$tenantGuid)
  if (-not $candidate -or $candidate.Environment -ne "Global" -or
      $candidate.AuthType -notin $expectedType -or -not (Test-SyncPermissions $candidate) -or
      ($exactTenant -and $candidate.TenantId -ne $tenantGuid.ToString()) -or
      ($ClientId -and $candidate.ClientId -ne $ClientId)) {
    throw "Graph authentication returned an unexpected tenant, identity, type or permission set."
  }
  return $candidate
}

function Assert-SyncGraphContext {
  $current = Get-MgContext
  if (-not $current -or $current.TenantId -ne $context.TenantId -or
      $current.Account -cne $context.Account -or $current.ClientId -ne $context.ClientId -or
      $current.AuthType -ne $context.AuthType -or $current.Environment -ne "Global" -or
      -not (Test-SyncPermissions $current)) {
    throw "Graph tenant/account/client/type or required permissions changed; no further writes."
  }
}

function Save-SyncState {
  if ($null -eq $script:lifecycleState -or $WhatIfPreference) { return }
  $temporary = "$StatePath.$([guid]::NewGuid().ToString('N')).tmp"
  try {
    [IO.File]::WriteAllText($temporary, ($script:lifecycleState | ConvertTo-Json -Depth 30))
    if (Test-Path -LiteralPath $StatePath) {
      [IO.File]::Replace($temporary, $StatePath, "$StatePath.previous")
    } else {
      [IO.File]::Move($temporary, $StatePath)
    }
  } finally {
    if (Test-Path -LiteralPath $temporary) { [IO.File]::Delete($temporary) }
  }
}

function Get-SyncStatus {
  param([AllowNull()][object]$Value)
  if ($null -eq $Value -or $Value -ceq "") { return "Production" }
  foreach ($status in @("Production", "Pilot", "Test", "Dev")) {
    if ($Value -ieq $status) { return $status }
  }
  throw "Unknown device status '$Value'; refusing to treat it as Production."
}

function Write-SyncGroupJournal {
  param([string]$Operation, [string]$GroupId, [string]$MemberId, $Before)
  @{
    timestamp = [datetime]::UtcNow.ToString("o"); tenantId = $context.TenantId
    operation = $Operation; groupId = $GroupId; memberId = $MemberId; before = $Before
  } | ConvertTo-Json -Depth 20 -Compress |
    Add-Content -LiteralPath "$LogPath.groups.jsonl" -Encoding utf8 -WhatIf:$false
}

function Assert-SyncManagedSnapshot {
  param($Device, $Entry)
  $fresh = Invoke-MgGraphRequest -Method GET -Uri (
    "/v1.0/deviceManagement/managedDevices/$($Device.id)?`$select=id,userId,azureADDeviceId"
  )
  if ($fresh.id -ne $Device.id -or $fresh.userId -ne $Device.userId -or
      [guid]$fresh.azureADDeviceId -ne [guid]$Device.azureADDeviceId) {
    throw "Managed-device primary user or Entra mapping changed; rerun selection."
  }
  if ($Entry -and $Entry.ContainsKey("StatusSnapshot")) {
    $attributes = Get-SyncDeviceAttributeState -Device (
      Invoke-MgGraphRequest -Method GET -Uri "/v1.0/devices/$($Entry.EntraDevice.id)?`$select=id,deviceId,extensionAttributes" -OutputType Hashtable
    ) -ObjectId $Entry.EntraDevice.id -DeviceId $Device.azureADDeviceId
    if ($attributes[$StatusAttribute] -cne $Entry.StatusSnapshot) {
      throw "Device status changed after group planning; no further membership writes."
    }
  }
}

function Set-SyncDeviceAttribute {
  [CmdletBinding(SupportsShouldProcess)]
  param(
    [Parameter(Mandatory)]$Entry,
    [Parameter(Mandatory)][string]$Attribute,
    [AllowNull()][object]$Value,
    $AutopilotRecord,
    [ValidateSet("Value", "PrimaryUser")][string]$Purpose = "Value",
    [switch]$ValidateOnly
  )
  Assert-SyncGraphContext
  $objectId = [guid]$Entry.EntraDevice.id
  $deviceId = [guid]$Entry.ManagedDevice.azureADDeviceId
  $uri = "/v1.0/devices/$objectId"
  $readUri = "$uri`?`$select=id,deviceId,extensionAttributes"
  $before = Get-SyncDeviceAttributeState -Device (
    Invoke-MgGraphRequest -Method GET -Uri $readUri -OutputType Hashtable
  ) -ObjectId $objectId -DeviceId $deviceId
  $key = "$objectId/$Attribute"
  if ($before[$Attribute] -ceq $Value) {
    if ($null -eq $Value -and $null -ne $script:lifecycleState -and -not $ValidateOnly) {
      $script:lifecycleState.Attributes.Remove($key)
      Save-SyncState
    } elseif ($null -ne $script:lifecycleState -and $script:lifecycleState.Attributes.ContainsKey($key) -and
        $script:lifecycleState.Attributes[$key].Value -ceq $Value -and -not $ValidateOnly) {
      if ($script:lifecycleState.Attributes[$key].ManagedDeviceId -ne [string]$Entry.ManagedDevice.id -or
          $script:lifecycleState.Attributes[$key].Purpose -ne $Purpose) {
        $script:lifecycleState.Attributes[$key].ManagedDeviceId = [string]$Entry.ManagedDevice.id
        $script:lifecycleState.Attributes[$key].Purpose = $Purpose
        Save-SyncState
      }
    }
    Write-SyncLog -Level INFO -Message "Attribute already matches: object=$objectId; $Attribute."
    return "AlreadySet"
  }
  $owned = $null -ne $script:lifecycleState -and $script:lifecycleState.Attributes.ContainsKey($key) -and
    $script:lifecycleState.Attributes[$key].Value -ceq $before[$Attribute]
  $expected = $hasExpectedAttribute -and $Attribute -eq $ExtensionAttribute -and
    $before[$Attribute] -ceq $ExpectedExtensionAttributeValue
  if ($hasExpectedAttribute -and $Attribute -eq $ExtensionAttribute -and -not $expected) {
    throw "Expected previous value does not match $Attribute on object=$objectId."
  }
  if (-not [string]::IsNullOrEmpty($before[$Attribute]) -and -not $expected -and -not ($Reconcile -and $owned)) {
    throw "Conflict: object=$objectId; $Attribute is already occupied. No overwrite permitted without matching ownership or expected value."
  }
  if ($ValidateOnly) { return "Validated" }
  if (-not $PSCmdlet.ShouldProcess("Entra object $objectId in tenant $($context.TenantId)", "Set $Attribute=$(if ($null -eq $Value) { '<null>' } else { $Value })")) {
    Write-SyncLog -Level INFO -Message "Attribute skipped/preview: object=$objectId; $Attribute=$Value."
    return "Skipped"
  }
  Assert-SyncGraphContext
  Assert-SyncManagedSnapshot -Device $Entry.ManagedDevice
  if ($AutopilotRecord) {
    $fresh = Invoke-MgGraphRequest -Method GET -Uri "/v1.0/deviceManagement/windowsAutopilotDeviceIdentities/$($AutopilotRecord.id)"
    if ($fresh.id -ne $AutopilotRecord.id -or [guid]$fresh.azureActiveDirectoryDeviceId -ne $deviceId -or
        [string]$fresh.groupTag -cne [string]$AutopilotRecord.groupTag) {
      throw "Autopilot group tag or device mapping changed; rerun selection."
    }
  }
  $current = Get-SyncDeviceAttributeState -Device (
    Invoke-MgGraphRequest -Method GET -Uri $readUri -OutputType Hashtable
  ) -ObjectId $objectId -DeviceId $deviceId
  foreach ($name in $before.Keys) {
    if ($current[$name] -cne $before[$name]) { throw "Concurrent change to $name; no PATCH attempted." }
  }
  @{
    timestamp = [datetime]::UtcNow.ToString("o"); tenantId = $context.TenantId
    objectId = $objectId.ToString(); deviceId = $deviceId.ToString()
    attribute = $Attribute; previousValue = $before[$Attribute]; desiredValue = $Value
  } | ConvertTo-Json -Compress | Add-Content -LiteralPath "$LogPath.extension-attributes.jsonl" -Encoding utf8 -WhatIf:$false
  try {
    Invoke-MgGraphRequest -Method PATCH -Uri $uri -Body (
      @{ extensionAttributes = @{ $Attribute = $Value } } | ConvertTo-Json -Depth 3
    ) -ContentType "application/json" | Out-Null
    $after = Get-SyncDeviceAttributeState -Device (
      Invoke-MgGraphRequest -Method GET -Uri $readUri -OutputType Hashtable
    ) -ObjectId $objectId -DeviceId $deviceId
    foreach ($name in $before.Keys) {
      $wanted = if ($name -eq $Attribute) { $Value } else { $before[$name] }
      if ($after[$name] -cne $wanted) { throw "Readback mismatch for $name." }
    }
  } catch {
    throw "Attribute write failed or is unverified for object=$objectId. A change may have occurred; inspect backup/current state before retrying. $($_.Exception.Message)"
  }
  if ($null -ne $script:lifecycleState) {
    if ($null -eq $Value) { $script:lifecycleState.Attributes.Remove($key) }
    else {
      $script:lifecycleState.Attributes[$key] = @{
        ObjectId = $objectId.ToString(); DeviceId = $deviceId.ToString()
        ManagedDeviceId = [string]$Entry.ManagedDevice.id; Attribute = $Attribute
        Value = $Value; Purpose = $Purpose
      }
    }
    Save-SyncState
  }
  Write-SyncLog -Level INFO -Message "Attribute updated and verified: object=$objectId; $Attribute."
  return "Updated"
}

function Get-LifecycleGroup {
  [CmdletBinding(SupportsShouldProcess)]
  param([string]$Name, [string]$Key = $Name, [string]$BoundDeviceObjectId, [string]$BoundManagedDeviceId, [switch]$PlanOnly)
  $record = $script:lifecycleState.Groups[$Key]
  $escaped = [uri]::EscapeDataString("displayName eq '$(ConvertTo-ODataStringLiteral $Name)'")
  $matches = @(Invoke-GraphCollection -Uri "/v1.0/groups?`$filter=$escaped&`$select=id,displayName,description,groupTypes,mailEnabled,securityEnabled,isAssignableToRole")
  if ($matches.Count -gt 1) { throw "Duplicate target group display name '$Name'." }
  if ($BoundDeviceObjectId) {
    if ($record) {
      if (-not $record.Created -or $record.BoundDeviceObjectId -ne $BoundDeviceObjectId -or
          ($matches.Count -and $matches[0].id -ne $record.Id)) { throw "Per-device group ownership or name collision for '$Name'." }
      $matches = @(Invoke-MgGraphRequest -Method GET -Uri "/v1.0/groups/$($record.Id)?`$select=id,displayName,description,groupTypes,mailEnabled,securityEnabled,isAssignableToRole")
      if ($matches[0].displayName -cne $record.Name -or
          $matches[0].description -cne "IntunePrimaryUserSync:$($script:lifecycleState.ManagementId); source=$SourceUserGroupId") {
        throw "Per-device group was changed externally; refusing rename or adoption."
      }
    } elseif ($matches.Count) { throw "Existing per-device group '$Name' is not owned by this state." }
  }
  if ($matches.Count -eq 1) {
    $group = $matches[0]
    if ($record -and $record.Id -ne $group.id) { throw "Target group ID changed for '$Name'; refusing adoption." }
    if (-not $group.securityEnabled -or $group.mailEnabled -or $group.isAssignableToRole -or
        "DynamicMembership" -in @($group.groupTypes) -or $group.id -eq $SourceUserGroupId) {
      throw "Target '$Name' must be a non-role-assignable static security group, distinct from the source."
    }
    if (-not $record) {
      $record = @{ Id = [string]$group.id; Name = $Name; Key = $Key; Created = $false; Members = @{} }
      $script:lifecycleState.Groups[$Key] = $record
    }
    if ($BoundDeviceObjectId) { $record.BoundManagedDeviceId = $BoundManagedDeviceId }
    return $record
  }
  if ($record) { throw "Recorded group '$Name' is missing; refusing automatic recreation." }
  if ($PlanOnly) { return @{ Id = $null; Name = $Name; Key = $Key; Created = $false; Members = @{} } }
  if (-not $PSCmdlet.ShouldProcess($Name, "Create managed static security group")) {
    return @{ Id = $null; Name = $Name; Key = $Key; Created = $false; Members = @{} }
  }
  Assert-SyncGraphContext
  $marker = "IntunePrimaryUserSync:$($script:lifecycleState.ManagementId)"
  $body = @{
    displayName = $Name; description = "$marker; source=$SourceUserGroupId"
    groupTypes = @(); mailEnabled = $false; securityEnabled = $true
    mailNickname = "primary-devices-$([guid]::NewGuid().ToString('N'))"
  }
  Write-SyncGroupJournal -Operation Create -Before $body
  $group = Invoke-MgGraphRequest -Method POST -Uri "/v1.0/groups" -Body (
    $body | ConvertTo-Json -Depth 4
  ) -ContentType "application/json"
  if (-not $group.id) { throw "Group creation returned no ID; inspect audit logs before retrying." }
  $record = @{
    Id = [string]$group.id; Name = $Name; Key = $Key; Created = $true; Members = @{}
    BoundDeviceObjectId = $BoundDeviceObjectId; BoundManagedDeviceId = $BoundManagedDeviceId
  }
  $script:lifecycleState.Groups[$Key] = $record
  Save-SyncState
  Write-SyncLog -Level INFO -Message "Created managed group '$Name' ($($record.Id))."
  return $record
}

function Remove-LifecycleGroups {
  [CmdletBinding(SupportsShouldProcess, ConfirmImpact = "High")]
  param()
  $plans = @()
  foreach ($id in $GroupIdsToDelete) {
    $records = @($script:lifecycleState.Groups.Values | Where-Object { $_.Id -eq $id.ToString() })
    if ($records.Count -ne 1 -or -not $records[0].Created) { throw "Group $id was not created by this state owner." }
    $record = $records[0]
    $group = Invoke-MgGraphRequest -Method GET -Uri "/v1.0/groups/$id`?`$select=id,displayName,description,groupTypes,mailEnabled,securityEnabled,isAssignableToRole"
    $marker = "IntunePrimaryUserSync:$($script:lifecycleState.ManagementId); source=$SourceUserGroupId"
    if ($group.id -ne $id.ToString() -or $group.description -cne $marker -or
        $group.displayName -cne $record.Name -or -not $group.securityEnabled -or
        $group.mailEnabled -or $group.isAssignableToRole -or "DynamicMembership" -in @($group.groupTypes) -or
        $group.id -eq $SourceUserGroupId) { throw "Group $id failed ownership/type/source protection." }
    $members = @(Invoke-GraphCollection -Uri "/v1.0/groups/$id/members?`$select=id")
    if (@($members | Where-Object { -not $record.Members.ContainsKey([string]$_.id) }).Count) {
      throw "Group $id contains unowned members; refusing deletion."
    }
    $plans += @{ Record = $record; Group = $group; Members = $members }
  }
  foreach ($plan in $plans) {
    $id = $plan.Record.Id
    if ($PSCmdlet.ShouldProcess("Group $id ($($plan.Record.Name))", "Delete script-created group; existing policy references will not be repaired")) {
      Assert-SyncGraphContext
      $fresh = Invoke-MgGraphRequest -Method GET -Uri "/v1.0/groups/$id`?`$select=id,displayName,description,groupTypes,mailEnabled,securityEnabled,isAssignableToRole"
      $freshMembers = @(Invoke-GraphCollection -Uri "/v1.0/groups/$id/members?`$select=id")
      if ($fresh.description -cne $plan.Group.description -or $fresh.displayName -cne $plan.Group.displayName -or
          -not $fresh.securityEnabled -or $fresh.mailEnabled -or $fresh.isAssignableToRole -or
          "DynamicMembership" -in @($fresh.groupTypes) -or
          @($freshMembers | Where-Object { -not $plan.Record.Members.ContainsKey([string]$_.id) }).Count) {
        throw "Group $id changed after deletion planning; refusing deletion."
      }
      Write-SyncGroupJournal -Operation DeleteGroup -GroupId $id -Before @{ Group = $fresh; Members = $freshMembers }
      Invoke-MgGraphRequest -Method DELETE -Uri "/v1.0/groups/$id" | Out-Null
      $readback = Invoke-MgGraphRequest -Method GET -Uri "/v1.0/groups/$id`?`$select=id" `
        -OutputType HttpResponseMessage -SkipHttpErrorCheck
      try {
        if ([int]$readback.StatusCode -ne 404) {
          throw "Group deletion is unverified for $id (HTTP $([int]$readback.StatusCode)); inspect state before retrying."
        }
      } finally { $readback.Dispose() }
      $script:lifecycleState.Groups.Remove($plan.Record.Key)
      Save-SyncState
    }
  }
}

function Invoke-SyncLifecycle {
  [CmdletBinding(SupportsShouldProcess)]
  param()
  $parent = Split-Path -Parent $StatePath
  $null = [IO.Directory]::CreateDirectory($parent)
  $lock = [IO.File]::Open("$StatePath.lock", [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
  try {
    if (Test-Path -LiteralPath $StatePath) {
      $script:lifecycleState = Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json -AsHashtable
      if ($script:lifecycleState.Version -ne 1 -or $script:lifecycleState.TenantId -ne $context.TenantId -or
          $script:lifecycleState.SourceGroupId -ne $SourceUserGroupId -or
          $script:lifecycleState.BaseGroupName -cne $TargetDeviceGroupDisplayName -or
          -not ($script:lifecycleState.Groups -is [hashtable]) -or
          -not ($script:lifecycleState.Attributes -is [hashtable]) -or
          -not [guid]::TryParse([string]$script:lifecycleState.ManagementId, [ref][guid]::Empty)) {
        throw "Invalid state or changed tenant/source/base group; refusing to run."
      }
      foreach ($stateKey in $script:lifecycleState.Groups.Keys) {
        $record = $script:lifecycleState.Groups[$stateKey]
        if (-not $record.ContainsKey("Key")) { $record.Key = $stateKey }
        if (-not ($record.Members -is [hashtable]) -or $record.Created -isnot [bool] -or
            $record.Key -cne $stateKey -or
            -not [guid]::TryParse([string]$record.Id, [ref][guid]::Empty)) { throw "Invalid group ownership state." }
      }
      foreach ($record in $script:lifecycleState.Attributes.Values) {
        if ($record.Purpose -notin @("Value", "PrimaryUser") -or $record.Value -isnot [string] -or
            $record.Attribute -cnotmatch "^extensionAttribute([1-9]|1[0-5])$" -or
            -not [guid]::TryParse([string]$record.ObjectId, [ref][guid]::Empty) -or
            -not [guid]::TryParse([string]$record.DeviceId, [ref][guid]::Empty) -or
            -not [guid]::TryParse([string]$record.ManagedDeviceId, [ref][guid]::Empty)) {
          throw "Invalid attribute ownership state."
        }
      }
    } else {
      if ($Action -ne "Sync") { throw "Cannot delete groups without an existing ownership state." }
      $script:lifecycleState = @{
        Version = 1; TenantId = [string]$context.TenantId; SourceGroupId = $SourceUserGroupId
        BaseGroupName = $TargetDeviceGroupDisplayName; ManagementId = [guid]::NewGuid().ToString()
        Groups = @{}; Attributes = @{}
      }
    }
    if ($Action -eq "RemoveManagedGroups") { Remove-LifecycleGroups; return }
    Assert-SyncGraphContext
    $source = Invoke-MgGraphRequest -Method GET -Uri "/v1.0/groups/${SourceUserGroupId}?`$select=id,displayName"
    if ($source.id -ne $SourceUserGroupId) { throw "Source group identity mismatch." }
    $users = @(Invoke-GraphCollection -Uri "/v1.0/groups/$SourceUserGroupId/transitiveMembers/microsoft.graph.user?`$select=id,givenName,userPrincipalName,accountEnabled,assignedLicenses")
    $usersById = @{}
    $skuMap = if ($RequireIntuneLicense) { Get-IntuneSkuPlanMap } else { $null }
    foreach ($user in $users) {
      if ($user.accountEnabled -isnot [bool]) { throw "Graph omitted the source user's accountEnabled state." }
      if (-not $user.accountEnabled) { continue }
      if ($RequireIntuneLicense -and -not (Test-UserHasIntuneLicense -User $user -SkuPlanMap $skuMap)) { continue }
      if (-not $user.id -or -not $user.userPrincipalName) { throw "Incomplete eligible source user." }
      $usersById[[string]$user.id] = $user
    }
    if ($Reconcile -and -not $usersById.Count -and -not $AllowEmptySource) {
      throw "Empty eligible source; reconciliation requires AllowEmptySource."
    }
    $inventory = @(Invoke-GraphCollection -Uri "/v1.0/deviceManagement/managedDevices?`$select=id,userId,deviceName,azureADDeviceId,operatingSystem,lastSyncDateTime")
    $inventoryById = @{}
    $entries = @{}
    foreach ($device in $inventory) {
      if ($inventoryById.ContainsKey([string]$device.id)) { throw "Duplicate managed-device ID." }
      $inventoryById[[string]$device.id] = $device
      if ($ManagedDeviceId.Count -and [guid]$device.id -notin $ManagedDeviceId) { continue }
      if (-not $usersById.ContainsKey([string]$device.userId)) { continue }
      if (-not $device.azureADDeviceId) { throw "Eligible device has no Entra device ID; no reconciliation." }
      $entra = Get-EntraDevice -AzureAdDeviceId $device.azureADDeviceId
      if (-not $entra -or $entries.ContainsKey([string]$entra.id)) {
        throw "Missing or ambiguous Entra mapping; no reconciliation."
      }
      $entries[[string]$entra.id] = @{ EntraDevice = $entra; ManagedDevice = $device; PrimaryUser = $usersById[[string]$device.userId] }
    }
    if ($ManagedDeviceId.Count -and $entries.Count -ne $ManagedDeviceId.Count) {
      throw "Every selected ManagedDeviceId must resolve for an eligible source user."
    }
    $autopilotByDeviceId = @{}
    if ($attributeMode -in @("AutopilotTag", "AutopilotMap")) {
      foreach ($record in @(Invoke-GraphCollection -Uri "/v1.0/deviceManagement/windowsAutopilotDeviceIdentities")) {
        $key = [string]$record.azureActiveDirectoryDeviceId
        if ($key -and $key -ne [guid]::Empty.ToString()) {
          $autopilotByDeviceId[$key] = @($autopilotByDeviceId[$key] | Where-Object { $null -ne $_ }) + @($record)
        }
      }
    }
    $desiredGroups = @{ $TargetDeviceGroupDisplayName = $entries }
    $groupNames = @{ $TargetDeviceGroupDisplayName = $TargetDeviceGroupDisplayName }
    $groupBindings = @{}
    if ($StatusGroupNames -or $PerDeviceGroups) {
      foreach ($name in $StatusGroupNames.Values) { $desiredGroups[$name] = @{} }
      foreach ($entry in $entries.Values) {
        $attributes = Get-SyncDeviceAttributeState -Device (
          Invoke-MgGraphRequest -Method GET -Uri "/v1.0/devices/$($entry.EntraDevice.id)?`$select=id,deviceId,extensionAttributes" -OutputType Hashtable
        ) -ObjectId $entry.EntraDevice.id -DeviceId $entry.ManagedDevice.azureADDeviceId
        $status = Get-SyncStatus $attributes[$StatusAttribute]
        $entry.StatusSnapshot = $attributes[$StatusAttribute]
        if ($markAttributes -and $ExtensionAttribute -eq $StatusAttribute) {
          throw "Change status in a separate targeted run, then reconcile groups from verified live attributes."
        }
        if ($StatusGroupNames) {
          if (-not $StatusGroupNames.ContainsKey($status)) { throw "StatusGroupNames has no group for '$status'." }
          $desiredGroups[$StatusGroupNames[$status]][[string]$entry.EntraDevice.id] = $entry
        }
        if ($PerDeviceGroups -and $null -ne $attributes[$StatusAttribute] -and $attributes[$StatusAttribute] -cne "") {
          $userName = if ($GroupNameUserProperty -eq "UserPrincipalName") {
            [string]$entry.PrimaryUser.userPrincipalName
          } else { [string]$entry.PrimaryUser.givenName }
          if ([string]::IsNullOrWhiteSpace($userName)) {
            $userName = [string]$entry.PrimaryUser.userPrincipalName
            Write-SyncLog -Level WARN -Message "GivenName is missing; using UPN for device=$($entry.ManagedDevice.id)."
          }
          $name = $DeviceGroupNameTemplate.Replace("{Status}", $status).Replace("{User}", $userName).Replace("{DeviceName}", [string]$entry.ManagedDevice.deviceName)
          if ($name.Length -gt 256 -or $name -match "[\r\n]" -or [string]::IsNullOrWhiteSpace([string]$entry.ManagedDevice.deviceName)) {
            throw "Per-device group name is invalid or longer than 256 characters."
          }
          $key = "Device:$($entry.EntraDevice.id)"
          $desiredGroups[$key] = @{ ([string]$entry.EntraDevice.id) = $entry }
          $groupNames[$key] = $name
          $groupBindings[$key] = @{
            BoundDeviceObjectId = [string]$entry.EntraDevice.id
            BoundManagedDeviceId = [string]$entry.ManagedDevice.id
          }
        }
      }
    }
    foreach ($name in $StatusGroupNames.Values) { $groupNames[$name] = $name }
    if ($Reconcile -and $PerDeviceGroups) {
      foreach ($record in $script:lifecycleState.Groups.Values) {
        if ($record.BoundDeviceObjectId -and -not $desiredGroups.ContainsKey($record.Key) -and
            (-not $ManagedDeviceId.Count -or [guid]$record.BoundManagedDeviceId -in $ManagedDeviceId)) {
          $desiredGroups[$record.Key] = @{}
          $groupNames[$record.Key] = $record.Name
          $groupBindings[$record.Key] = @{
            BoundDeviceObjectId = $record.BoundDeviceObjectId; BoundManagedDeviceId = $record.BoundManagedDeviceId
          }
        }
      }
    }
    Assert-SyncDistinctGroupNames @($groupNames.Values)
    $plans = @()
    foreach ($name in $desiredGroups.Keys) {
      $binding = if ($groupBindings.ContainsKey($name)) { $groupBindings[$name] } else { @{} }
      $record = Get-LifecycleGroup -Name $groupNames[$name] -Key $name @binding -PlanOnly
      $members = if ($record.Id) {
        $memberPath = if ($binding.Count) { "members" } else { "members/microsoft.graph.device" }
        @(Invoke-GraphCollection -Uri "/v1.0/groups/$($record.Id)/$memberPath`?`$select=id")
      } else { @() }
      if ($binding.Count -and @($members | Where-Object { $_.id -ne $binding.BoundDeviceObjectId }).Count) {
        throw "Per-device group contains another object; refusing changes."
      }
      $actual = @{}
      foreach ($member in $members) { $actual[[string]$member.id] = $true }
      foreach ($id in @($record.Members.Keys)) {
        if (-not $actual.ContainsKey($id)) { $record.Members.Remove($id) }
      }
      $remove = @()
      if ($Reconcile) {
        $remove = @($record.Members.Keys | Where-Object {
          -not $desiredGroups[$name].ContainsKey($_) -and $actual.ContainsKey($_) -and
          (-not $ManagedDeviceId.Count -or [guid]$record.Members[$_].ManagedDeviceId -in $ManagedDeviceId)
        })
      }
      $plans += @{
        Record = $record; Name = $groupNames[$name]; Key = $name; Binding = $binding
        Desired = $desiredGroups[$name]; Actual = $actual; Remove = $remove
      }
    }
    $stale = @()
    if ($Reconcile -and $PrimaryUserAttribute) {
      $stale = @($script:lifecycleState.Attributes.Values | Where-Object {
        $_.Purpose -eq "PrimaryUser" -and $_.Attribute -eq $PrimaryUserAttribute -and -not $entries.ContainsKey($_.ObjectId) -and
        (-not $ManagedDeviceId.Count -or [guid]$_.ManagedDeviceId -in $ManagedDeviceId)
      })
    }
    $removalCount = @($plans | ForEach-Object { $_.Remove }).Count + $stale.Count
    if ($removalCount -gt $MaxRemovals) { throw "Planned removals=$removalCount exceed MaxRemovals=$MaxRemovals; no membership/attribute writes." }
    foreach ($owned in $stale) {
      if (-not $inventoryById.ContainsKey($owned.ManagedDeviceId)) {
        throw "Stale primary-user attribute has no live managed device; manual identity review required."
      }
    }
    $attributePlans = @()
    foreach ($entry in $entries.Values) {
      if ($markAttributes) {
        if ($ClearExtensionAttribute) {
          $attributePlans += @{ Entry = $entry; Attribute = $ExtensionAttribute; Value = $null }
        } else { $attributePlans += Set-SelectedDeviceAttribute -Entry $entry -PlanOnly }
      }
      if ($PrimaryUserAttribute) {
        $value = if ($PrimaryUserValue -eq "ObjectId") { [string]$entry.PrimaryUser.id } else { [string]$entry.PrimaryUser.userPrincipalName }
        $attributePlans += @{ Entry = $entry; Attribute = $PrimaryUserAttribute; Value = $value; Purpose = "PrimaryUser" }
      }
    }
    foreach ($owned in $stale) {
      $device = $inventoryById[$owned.ManagedDeviceId]
      $entry = @{ EntraDevice = @{ id = $owned.ObjectId }; ManagedDevice = $device }
      $attributePlans += @{ Entry = $entry; Attribute = $owned.Attribute; Value = $null; Purpose = "PrimaryUser" }
    }
    foreach ($attributePlan in $attributePlans) { $null = Set-SyncDeviceAttribute @attributePlan -ValidateOnly }
    Save-SyncState
    foreach ($plan in $plans) {
      $binding = $plan.Binding
      if (-not $plan.Record.Id) {
        $plan.Record = Get-LifecycleGroup -Name $plan.Name -Key $plan.Key @binding
      } elseif ($binding.Count -and $plan.Record.Name -cne $plan.Name) {
        if ($PSCmdlet.ShouldProcess($plan.Record.Id, "Rename per-device group '$($plan.Record.Name)' to '$($plan.Name)'; assignments remain unchanged")) {
          Assert-SyncGraphContext
          $null = Get-LifecycleGroup -Name $plan.Name -Key $plan.Key @binding -PlanOnly
          Write-SyncGroupJournal -Operation RenameGroup -GroupId $plan.Record.Id -Before @{ displayName = $plan.Record.Name }
          Invoke-MgGraphRequest -Method PATCH -Uri "/v1.0/groups/$($plan.Record.Id)" -Body (
            @{ displayName = $plan.Name } | ConvertTo-Json
          ) -ContentType "application/json" | Out-Null
          $fresh = Invoke-MgGraphRequest -Method GET -Uri "/v1.0/groups/$($plan.Record.Id)?`$select=id,displayName"
          if ($fresh.id -ne $plan.Record.Id -or $fresh.displayName -cne $plan.Name) { throw "Group rename is unverified." }
          $plan.Record.Name = $plan.Name
          Save-SyncState
        }
      }
    }
    Save-SyncState
    foreach ($attributePlan in $attributePlans) { $null = Set-SyncDeviceAttribute @attributePlan }
    foreach ($plan in $plans) {
      foreach ($id in $plan.Desired.Keys) {
        if ($plan.Actual.ContainsKey($id)) {
          if ($plan.Record.Members.ContainsKey($id) -and
              $plan.Record.Members[$id].ManagedDeviceId -ne [string]$plan.Desired[$id].ManagedDevice.id) {
            $plan.Record.Members[$id].ManagedDeviceId = [string]$plan.Desired[$id].ManagedDevice.id
            Save-SyncState
          }
          continue
        }
        if ($PSCmdlet.ShouldProcess("$id -> $($plan.Record.Name)", "Add device membership")) {
          if (-not $plan.Record.Id) { throw "Target creation was declined; no membership write is possible." }
          Assert-SyncGraphContext
          Assert-SyncManagedSnapshot -Device $plan.Desired[$id].ManagedDevice -Entry $plan.Desired[$id]
          Write-SyncGroupJournal -Operation AddMember -GroupId $plan.Record.Id -MemberId $id
          Invoke-MgGraphRequest -Method POST -Uri "/v1.0/groups/$($plan.Record.Id)/members/`$ref" -Body (
            @{ "@odata.id" = "https://graph.microsoft.com/v1.0/directoryObjects/$id" } | ConvertTo-Json
          ) -ContentType "application/json" | Out-Null
          $verified = @(Invoke-GraphCollection -Uri "/v1.0/groups/$($plan.Record.Id)/members/microsoft.graph.device?`$select=id")
          if ($id -notin @($verified.id)) { throw "Membership add is unverified; inspect audit logs." }
          $plan.Record.Members[$id] = @{ ManagedDeviceId = [string]$plan.Desired[$id].ManagedDevice.id }
          Save-SyncState
        }
      }
    }
    foreach ($plan in $plans) {
      foreach ($id in $plan.Remove) {
        if ($PSCmdlet.ShouldProcess("$id from $($plan.Record.Name)", "Remove owned device membership")) {
          Assert-SyncGraphContext
          $managedId = $plan.Record.Members[$id].ManagedDeviceId
          if ($inventoryById.ContainsKey($managedId)) {
            Assert-SyncManagedSnapshot -Device $inventoryById[$managedId] -Entry $entries[$id]
          }
          Write-SyncGroupJournal -Operation RemoveMember -GroupId $plan.Record.Id -MemberId $id -Before $plan.Record.Members[$id]
          Invoke-MgGraphRequest -Method DELETE -Uri "/v1.0/groups/$($plan.Record.Id)/members/$id/`$ref" | Out-Null
          $verified = @(Invoke-GraphCollection -Uri "/v1.0/groups/$($plan.Record.Id)/members/microsoft.graph.device?`$select=id")
          if ($id -in @($verified.id)) { throw "Membership removal is unverified; inspect audit logs." }
          $plan.Record.Members.Remove($id)
          Save-SyncState
        }
      }
    }
    Write-SyncLog -Level INFO -Message "Lifecycle complete. Eligible users=$($usersById.Count); selected devices=$($entries.Count); planned removals=$removalCount; WhatIf=$WhatIfPreference."
  } finally {
    $lock.Dispose()
    $script:lifecycleState = $null
  }
}
