BeforeAll {
  $topicRoot = Split-Path -Parent $PSScriptRoot
  $helperPath = Join-Path (
    $topicRoot
  ) "Sync-IntunePrimaryUserDevices.Helpers.psm1"
  Import-Module $helperPath -Force
  $script:createdGraphStub = -not (Get-Module Microsoft.Graph.Authentication)
  if ($script:createdGraphStub) {
    New-Module -Name Microsoft.Graph.Authentication -ScriptBlock {
      function Connect-MgGraph {
        param($Scopes, $TenantId, [switch]$NoWelcome, [switch]$UseDeviceAuthentication,
          $ClientId, $CertificateThumbprint, [switch]$Identity, $ContextScope, $Environment)
        throw "Unmocked Connect-MgGraph is forbidden in offline tests."
      }
      function Get-MgContext { throw "Unmocked Get-MgContext is forbidden in offline tests." }
      function Invoke-MgGraphRequest {
        param($Method, $Uri, $Body, $ContentType, $OutputType, [switch]$SkipHttpErrorCheck)
        throw "Unmocked Graph request is forbidden in offline tests."
      }
      Export-ModuleMember -Function Connect-MgGraph, Get-MgContext, Invoke-MgGraphRequest
    } | Import-Module -Global
  }
}

AfterAll {
  if ($script:createdGraphStub) { Remove-Module Microsoft.Graph.Authentication }
}

Describe "Sync-IntunePrimaryUserDevices script quality" {
  It "parses without syntax errors" {
    $scriptPath = Join-Path (
      (Split-Path -Parent $PSScriptRoot)
    ) "Sync-IntunePrimaryUserDevices.ps1"
    $tokens = $null
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile(
      $scriptPath,
      [ref]$tokens,
      [ref]$errors
    )

    $errors | Should -BeNullOrEmpty
  }

  It "declares SupportsShouldProcess" {
    $scriptPath = Join-Path (
      (Split-Path -Parent $PSScriptRoot)
    ) "Sync-IntunePrimaryUserDevices.ps1"
    $content = Get-Content -LiteralPath $scriptPath -Raw

    $content | Should -Match (
      '\[CmdletBinding\(SupportsShouldProcess,\s*ConfirmImpact\s*=\s*"Medium"'
    )
  }

  Describe "Optional device extension attributes (mocked Graph only)" {
    BeforeAll {
      $script:syncPath = Join-Path (Split-Path -Parent $PSScriptRoot) "Sync-IntunePrimaryUserDevices.ps1"
      $global:PrimaryUserOfflineIds = @{
        Source = "11111111-1111-1111-1111-111111111111"
        Group = "22222222-2222-2222-2222-222222222222"
        User = "33333333-3333-3333-3333-333333333333"
        Device = "44444444-4444-4444-4444-444444444444"
        Object = "55555555-5555-5555-5555-555555555555"
        Managed = "66666666-6666-6666-6666-666666666666"
        Autopilot = "77777777-7777-7777-7777-777777777777"
        Other = "88888888-8888-8888-8888-888888888888"
        Tenant = "99999999-9999-9999-9999-999999999999"
      }
    }

    BeforeEach {
      $global:PrimaryUserOfflineState = @{
        Attributes = @{ extensionAttribute2 = "Preserve" }
        AttributeReads = 0; ContextReads = 0; ContextChangeAt = 0
        ExistingMember = $true; ExistingGroup = $true
        ConcurrentChange = $false; ChangedTag = $false; ChangedPrimary = $false
        OmitAttributes = $false; PatchFails = $false; PatchNoOp = $false
        ChangeOtherAttribute = $false
        Connected = $false
        Tag = "AP-Pilot"; DuplicateSource = $false; MissingSource = $false
        Requests = [System.Collections.Generic.List[object]]::new()
      }
      $script:parameters = @{
        SourceUserGroupId = $global:PrimaryUserOfflineIds.Source
        TargetDeviceGroupDisplayName = "Synthetic device group"
        TenantId = $global:PrimaryUserOfflineIds.Tenant
        LogPath = Join-Path $TestDrive "sync-$([guid]::NewGuid().ToString('N')).log"
        Confirm = $false
      }
      Mock Connect-MgGraph { $global:PrimaryUserOfflineState.Connected = $true }
      Mock Write-Information { }
      Mock Get-MgContext {
        $global:PrimaryUserOfflineState.ContextReads++
        if (-not $global:PrimaryUserOfflineState.Connected) { return $null }
        $tenant = $global:PrimaryUserOfflineIds.Tenant
        if ($global:PrimaryUserOfflineState.ContextChangeAt -and $global:PrimaryUserOfflineState.ContextReads -ge $global:PrimaryUserOfflineState.ContextChangeAt) {
          $tenant = $global:PrimaryUserOfflineIds.Other
        }
        return @{
          TenantId = $tenant
          Account = $(if (-not $global:PrimaryUserOfflineState.MissingTokenAccount) { "admin@example.invalid" })
          AuthType = $(if ($global:PrimaryUserOfflineState.ProvidedToken) { "UserProvidedAccessToken" } elseif ($global:PrimaryUserOfflineState.AppOnly) { "AppOnly" } else { "Delegated" })
          TokenCredentialType = $(if ($global:PrimaryUserOfflineState.ProvidedToken) { "UserProvidedAccessToken" })
          ClientId = $(if ($global:PrimaryUserOfflineState.AppOnly) { $global:PrimaryUserOfflineIds.Other } else { $null })
          Environment = "Global"
          Scopes = @("Device.Read.All", "DeviceManagementManagedDevices.Read.All",
            "Group.ReadWrite.All", "GroupMember.ReadWrite.All", "User.Read.All",
            "Device.ReadWrite.All", "DeviceManagementServiceConfig.Read.All") +
            @($(if (-not $global:PrimaryUserOfflineState.AppOnly) { "Directory.AccessAsUser.All" }))
        }
      }
      Mock Invoke-MgGraphRequest {
        param($Method, $Uri, $Body, $ContentType, $OutputType, [switch]$SkipHttpErrorCheck)
        $s = $global:PrimaryUserOfflineState
        $id = $global:PrimaryUserOfflineIds
        $Uri = [string]$Uri
        $s.Requests.Add(@{ Method = $Method; Uri = $Uri; Body = $Body })
        if ($s.Lifecycle) {
          if ($Uri.StartsWith("/v1.0/groups?")) {
            $decoded = [uri]::UnescapeDataString($Uri)
            $groups = @()
            if ($decoded -match "displayName eq '([^']+)'") {
              $groups = @($s.Groups.Values | Where-Object displayName -eq $Matches[1])
            } elseif ($decoded -match "id eq '([^']+)'") {
              $groups = @($s.Groups.Values | Where-Object id -eq $Matches[1])
              if ($s.DeletedCollection404 -and -not $groups.Count) { throw "Synthetic filtered-collection HTTP 404" }
            } else { throw "Unexpected group query $decoded" }
            return @{ value = $groups }
          }
          if ($Method -eq "POST" -and $Uri -eq "/v1.0/groups") {
            $g = $Body | ConvertFrom-Json -AsHashtable
            $g.id = [guid]::NewGuid().ToString()
            $g.Members = @{}
            $s.Groups[$g.displayName] = $g
            return $g.Clone()
          }
          if ($Uri -match "^/v1.0/groups/([0-9a-f-]{36})(.*)$" -and $Matches[1] -ne $id.Source) {
            $groupId = $Matches[1]; $suffix = $Matches[2]
            $g = @($s.Groups.Values | Where-Object id -eq $groupId)[0]
            if ($Method -eq "GET" -and $suffix.StartsWith("?") -and $OutputType -eq "HttpResponseMessage") {
              $code = if ($s.DeleteReadbackStatus) { $s.DeleteReadbackStatus } elseif ($g) { 200 } else { 404 }
              return [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]$code)
            }
            if (-not $g) { throw "Unknown group $groupId" }
            if ($Method -eq "GET" -and $suffix.StartsWith("?")) { return $g.Clone() }
            if ($Method -eq "PATCH" -and -not $suffix) {
              $payload = $Body | ConvertFrom-Json -AsHashtable
              $payload.Keys.Count | Should -Be 1
              $s.Groups.Remove($g.displayName)
              $g.displayName = $payload.displayName
              $s.Groups[$g.displayName] = $g
              return
            }
            if ($Method -eq "GET" -and $suffix.StartsWith("/members")) {
              if ($s.FailMemberRead) { throw "Synthetic membership read failure" }
              return @{ value = @($g.Members.Keys | ForEach-Object { @{ id = $_ } }) }
            }
            if ($Method -eq "POST" -and $suffix -eq '/members/$ref') {
              $ref = ($Body | ConvertFrom-Json -AsHashtable).'@odata.id'
              $g.Members[$ref.Split("/")[-1]] = $true
              return
            }
            if ($Method -eq "DELETE" -and $suffix -match '^/members/([0-9a-f-]{36})/\$ref$') {
              $g.Members.Remove($Matches[1]); return
            }
            if ($Method -eq "DELETE" -and -not $suffix) { $s.Groups.Remove($g.displayName); return }
            throw "Unexpected group operation $Method $Uri"
          }
          if ($Uri -like "/v1.0/groups/$($id.Source)/transitiveMembers/*") {
            $users = @()
            if (-not $s.EmptySource) {
              $users = @(@{ id = $id.User; givenName = $s.SourceGivenName; accountEnabled = $true; userPrincipalName = $s.SourceUpn })
            }
            return @{ value = $users }
          }
          if ($Uri.StartsWith("/v1.0/deviceManagement/managedDevices?") -and $s.FailInventory) {
            throw "Synthetic inventory page failure"
          }
        }
        if ($Method -eq "PATCH") {
          $Uri | Should -Be "/v1.0/devices/$($id.Object)"
          if ($s.PatchFails) { throw "Synthetic HTTP 403" }
          $payload = $Body | ConvertFrom-Json -AsHashtable
          $payload.Keys.Count | Should -Be 1
          $payload.extensionAttributes.Keys.Count | Should -Be 1
          @($payload.extensionAttributes.Keys)[0] | Should -MatchExactly "^extensionAttribute([1-9]|1[0-5])$"
          if (-not $s.PatchNoOp) {
            foreach ($key in $payload.extensionAttributes.Keys) {
              $s.Attributes[$key] = $payload.extensionAttributes[$key]
            }
          }
          if ($s.ChangeOtherAttribute) { $s.Attributes.extensionAttribute2 = "Changed" }
          return
        }
        if ($Method -eq "POST") {
          if ($Uri -eq "/v1.0/groups") { return @{ id = $id.Group; displayName = "Synthetic device group" } }
          if ($Uri -eq "/v1.0/groups/$($id.Group)/members/`$ref") { return }
          throw "Unexpected POST: $Uri"
        }
        if ($Method -ne "GET") { throw "Unexpected method: $Method" }
        if ($Uri -like "/v1.0/groups/$($id.Source)/transitiveMembers/*") {
          return @{ value = @(
            @{ id = $id.User; accountEnabled = $true; userPrincipalName = "user@example.invalid" },
            @{ id = $id.Other; accountEnabled = $false; userPrincipalName = "disabled@example.invalid" }
          ) }
        }
        if ($Uri -like "/v1.0/groups/$($id.Source)?*") {
          return @{ id = $id.Source; displayName = "Synthetic source" }
        }
        if ($Uri.StartsWith("/v1.0/groups?")) {
          $groups = @()
          if ($s.ExistingGroup) {
            $groups += @{ id = $id.Group; displayName = "Synthetic device group"; securityEnabled = $true; mailEnabled = $false; groupTypes = @() }
          }
          return @{ value = $groups }
        }
        if ($Uri -like "/v1.0/groups/$($id.Group)/members/*") {
          $members = @()
          if ($s.ExistingMember) { $members += @{ id = $id.Object } }
          return @{ value = $members }
        }
        if ($Uri.StartsWith("/v1.0/deviceManagement/managedDevices?")) {
          return @{ value = @(
            @{ id = $id.Managed; userId = $(if($s.Lifecycle){$s.CurrentUserId}else{$id.User}); azureADDeviceId = $id.Device; deviceName = "Selected" },
            @{ id = $id.Other; userId = $(if($s.SecondDeviceSameUser){$id.User}else{$id.Other}); azureADDeviceId = $id.Other; deviceName = $(if($s.SecondDeviceName){$s.SecondDeviceName}else{"Unselected"}) }
          ) }
        }
        if ($Uri -like "/v1.0/deviceManagement/managedDevices/$($id.Managed)?*") {
          $user = if ($s.ChangedPrimary) { $id.Other } elseif ($s.Lifecycle) { $s.CurrentUserId } else { $id.User }
          return @{ id = $id.Managed; userId = $user; azureADDeviceId = $id.Device }
        }
        if ($Uri.StartsWith("/v1.0/devices?")) {
          if ($s.Lifecycle -and $Uri.Contains($id.Other)) {
            return @{ value = @(@{ id = $id.Other; deviceId = $id.Other; displayName = "Unselected" }) }
          }
          return @{ value = @(@{ id = $id.Object; deviceId = $id.Device; displayName = "Selected" }) }
        }
        if ($Uri -like "/v1.0/devices/$($id.Object)?*") {
          $s.AttributeReads++
          if ($s.ConcurrentChange -and $s.AttributeReads -eq 2) {
            $s.Attributes.extensionAttribute7 = "OtherWriter"
          }
          $device = @{ id = $id.Object; deviceId = $id.Device }
          if (-not $s.OmitAttributes) { $device.extensionAttributes = $s.Attributes.Clone() }
          return $device
        }
        if ($Uri -eq "/v1.0/deviceManagement/windowsAutopilotDeviceIdentities") {
          $inventory = @(@{ id = $id.Other; azureActiveDirectoryDeviceId = $id.Other; groupTag = "AP-Production" })
          if (-not $s.MissingSource) {
            $inventory += @{ id = $id.Autopilot; azureActiveDirectoryDeviceId = $id.Device; groupTag = $s.Tag }
          }
          if ($s.DuplicateSource) {
            $inventory += @{ id = $id.Other; azureActiveDirectoryDeviceId = $id.Device; groupTag = $s.Tag }
          }
          return @{ value = $inventory }
        }
        if ($Uri -eq "/v1.0/deviceManagement/windowsAutopilotDeviceIdentities/$($id.Autopilot)") {
          $tag = if ($s.ChangedTag) { "Changed" } else { $s.Tag }
          return @{ id = $id.Autopilot; azureActiveDirectoryDeviceId = $id.Device; groupTag = $tag }
        }
        throw "Unexpected GET: $Uri"
      }
    }

    AfterAll {
      Remove-Variable PrimaryUserOfflineState, PrimaryUserOfflineIds -Scope Global
    }

    It "keeps group-only behavior and requests no additional permissions" {
      $global:PrimaryUserOfflineState.ExistingMember = $false
      & $script:syncPath @script:parameters
      @($global:PrimaryUserOfflineState.Requests | Where-Object Method -eq POST).Count | Should -Be 1
      @($global:PrimaryUserOfflineState.Requests | Where-Object Method -eq PATCH).Count | Should -Be 0
      $global:PrimaryUserOfflineState.AttributeReads | Should -Be 0
      Should -Invoke Connect-MgGraph -Times 1 -Exactly -ParameterFilter {
        "Directory.AccessAsUser.All" -notin $Scopes -and "DeviceManagementServiceConfig.Read.All" -notin $Scopes
      }
    }

    It "marks only selected devices, even when already in the group, preserving other attributes" {
      & $script:syncPath @script:parameters -ExtensionAttribute extensionAttribute7 -ExtensionAttributeValue Pilot
      $global:PrimaryUserOfflineState.Attributes.extensionAttribute7 | Should -BeExactly "Pilot"
      $global:PrimaryUserOfflineState.Attributes.extensionAttribute2 | Should -BeExactly "Preserve"
      @($global:PrimaryUserOfflineState.Requests | Where-Object Method -eq POST).Count | Should -Be 0
      @($global:PrimaryUserOfflineState.Requests | Where-Object Method -eq PATCH).Count | Should -Be 1
      @($global:PrimaryUserOfflineState.Requests | Where-Object Uri -like "*windowsAutopilot*").Count | Should -Be 0
      $backup = Get-Content "$($script:parameters.LogPath).extension-attributes.jsonl" | ConvertFrom-Json
      $backup.attribute | Should -BeExactly "extensionAttribute7"
      $backup.previousValue | Should -BeNullOrEmpty
      Should -Invoke Connect-MgGraph -Times 1 -Exactly -ParameterFilter {
        "Directory.AccessAsUser.All" -in $Scopes -and "DeviceManagementServiceConfig.Read.All" -notin $Scopes
      }
    }

    It "resolves an explicit managed device before marking in additive mode" {
      & $script:syncPath @script:parameters -ManagedDeviceId $global:PrimaryUserOfflineIds.Managed `
        -ExtensionAttribute extensionAttribute7 -ExtensionAttributeValue Pilot
      $global:PrimaryUserOfflineState.Attributes.extensionAttribute7 | Should -BeExactly "Pilot"
      @($global:PrimaryUserOfflineState.Requests | Where-Object Method -eq PATCH).Count | Should -Be 1
    }

    It "rejects an ineligible explicit device before target creation in additive mode" {
      $s = $global:PrimaryUserOfflineState; $s.ExistingGroup = $false
      { & $script:syncPath @script:parameters -ManagedDeviceId $global:PrimaryUserOfflineIds.Other } |
        Should -Throw "*Every explicitly selected managed device must resolve*"
      @($s.Requests | Where-Object Method -ne GET).Count | Should -Be 0
    }

    It "copies the linked Autopilot group tag unchanged" {
      $global:PrimaryUserOfflineState.Tag = " AP-Pilot "
      & $script:syncPath @script:parameters -ExtensionAttribute extensionAttribute15 -UseAutopilotGroupTag
      $global:PrimaryUserOfflineState.Attributes.extensionAttribute15 | Should -BeExactly " AP-Pilot "
      Should -Invoke Connect-MgGraph -Times 1 -Exactly -ParameterFilter {
        "DeviceManagementServiceConfig.Read.All" -in $Scopes
      }
    }

    It "maps an exact group tag case-insensitively without marking unrelated Autopilot devices" {
      & $script:syncPath @script:parameters -ExtensionAttribute extensionAttribute1 -AutopilotGroupTagMap @{ "ap-pilot" = "Pilot" }
      $global:PrimaryUserOfflineState.Attributes.extensionAttribute1 | Should -BeExactly "Pilot"
      @($global:PrimaryUserOfflineState.Requests | Where-Object Method -eq PATCH).Count | Should -Be 1
    }

    It "rejects a partial/unmapped tag instead of using a fallback value" {
      { & $script:syncPath @script:parameters -ExtensionAttribute extensionAttribute1 -AutopilotGroupTagMap @{ "AP" = "Pilot" } } |
        Should -Throw "*attribute operation*failed*"
      Get-Content $script:parameters.LogPath -Raw | Should -Match "No explicit mapping"
      @($global:PrimaryUserOfflineState.Requests | Where-Object Method -eq PATCH).Count | Should -Be 0
    }

    It "does not overwrite occupied values, including whitespace and differently cased text" -ForEach @(
      @{ Existing = "Production" }, @{ Existing = "pilot" }, @{ Existing = " " }
    ) {
      $global:PrimaryUserOfflineState.Attributes.extensionAttribute7 = $Existing
      { & $script:syncPath @script:parameters -ExtensionAttribute extensionAttribute7 -ExtensionAttributeValue Pilot } |
        Should -Throw "*attribute operation*failed*"
      $global:PrimaryUserOfflineState.Attributes.extensionAttribute7 | Should -BeExactly $Existing
      @($global:PrimaryUserOfflineState.Requests | Where-Object Method -eq PATCH).Count | Should -Be 0
    }

    It "treats an identical value as a no-op" {
      $global:PrimaryUserOfflineState.Attributes.extensionAttribute7 = "Pilot"
      & $script:syncPath @script:parameters -ExtensionAttribute extensionAttribute7 -ExtensionAttributeValue Pilot
      @($global:PrimaryUserOfflineState.Requests | Where-Object Method -eq PATCH).Count | Should -Be 0
      Test-Path "$($script:parameters.LogPath).extension-attributes.jsonl" | Should -BeFalse
    }

    It "previews new group, membership and attribute without any Graph write" {
      $global:PrimaryUserOfflineState.ExistingGroup = $false
      & $script:syncPath @script:parameters -ExtensionAttribute extensionAttribute7 -ExtensionAttributeValue Pilot -WhatIf
      @($global:PrimaryUserOfflineState.Requests | Where-Object Method -in @("POST", "PATCH", "DELETE")).Count | Should -Be 0
      Get-Content $script:parameters.LogPath -Raw | Should -Match "Attribute skipped/preview"
      Test-Path "$($script:parameters.LogPath).extension-attributes.jsonl" | Should -BeFalse
    }

    It "fails safely on missing or ambiguous Autopilot records" -ForEach @(
      @{ Flag = "MissingSource" }, @{ Flag = "DuplicateSource" }
    ) {
      $global:PrimaryUserOfflineState[$Flag] = $true
      { & $script:syncPath @script:parameters -ExtensionAttribute extensionAttribute7 -UseAutopilotGroupTag } |
        Should -Throw "*attribute operation*failed*"
      @($global:PrimaryUserOfflineState.Requests | Where-Object Method -eq PATCH).Count | Should -Be 0
      $expectedCount = if ($Flag -eq "MissingSource") { 0 } else { 2 }
      Get-Content $script:parameters.LogPath -Raw | Should -Match "found $expectedCount"
    }

    It "refuses missing attribute data rather than assuming it is empty" {
      $global:PrimaryUserOfflineState.OmitAttributes = $true
      { & $script:syncPath @script:parameters -ExtensionAttribute extensionAttribute7 -ExtensionAttributeValue Pilot } |
        Should -Throw "*attribute operation*failed*"
      Get-Content $script:parameters.LogPath -Raw | Should -Match "Graph omitted extensionAttributes"
      @($global:PrimaryUserOfflineState.Requests | Where-Object Method -eq PATCH).Count | Should -Be 0
    }

    It "detects a concurrent value change before PATCH" {
      $global:PrimaryUserOfflineState.ConcurrentChange = $true
      { & $script:syncPath @script:parameters -ExtensionAttribute extensionAttribute7 -ExtensionAttributeValue Pilot } |
        Should -Throw "*attribute operation*failed*"
      $global:PrimaryUserOfflineState.Attributes.extensionAttribute7 | Should -BeExactly "OtherWriter"
      @($global:PrimaryUserOfflineState.Requests | Where-Object Method -eq PATCH).Count | Should -Be 0
    }

    It "detects changed primary-user or tag mappings before PATCH" -ForEach @(
      @{ Flag = "ChangedPrimary" }, @{ Flag = "ChangedTag" }
    ) {
      $global:PrimaryUserOfflineState[$Flag] = $true
      { & $script:syncPath @script:parameters -ExtensionAttribute extensionAttribute7 -UseAutopilotGroupTag } |
        Should -Throw "*attribute operation*failed*"
      @($global:PrimaryUserOfflineState.Requests | Where-Object Method -eq PATCH).Count | Should -Be 0
    }

    It "detects a changed tenant context before PATCH" {
      $global:PrimaryUserOfflineState.ContextChangeAt = 4
      { & $script:syncPath @script:parameters -ExtensionAttribute extensionAttribute7 -ExtensionAttributeValue Pilot } |
        Should -Throw "*attribute operation*failed*"
      @($global:PrimaryUserOfflineState.Requests | Where-Object Method -eq PATCH).Count | Should -Be 0
    }

    It "reports failed or unverified writes, not success" -ForEach @(
      @{ Flag = "PatchFails" }, @{ Flag = "PatchNoOp" }, @{ Flag = "ChangeOtherAttribute" }
    ) {
      $global:PrimaryUserOfflineState[$Flag] = $true
      { & $script:syncPath @script:parameters -ExtensionAttribute extensionAttribute7 -ExtensionAttributeValue Pilot } |
        Should -Throw "*attribute operation*failed*"
      Get-Content $script:parameters.LogPath -Raw | Should -Match "A change may have occurred"
      Test-Path "$($script:parameters.LogPath).extension-attributes.jsonl" | Should -BeTrue
    }

    It "validates malformed mapping values before authenticating or writing" {
      { & $script:syncPath @script:parameters -ExtensionAttribute extensionAttribute7 -AutopilotGroupTagMap @{ "AP-Pilot" = 123 } } |
        Should -Throw "*Map keys*"
      Should -Invoke Connect-MgGraph -Times 0
      $global:PrimaryUserOfflineState.Requests.Count | Should -Be 0
    }

    It "canonicalizes attribute names before sending the Graph property" {
      & $script:syncPath @script:parameters -ExtensionAttribute EXTENSIONATTRIBUTE7 -ExtensionAttributeValue Production
      $patch = @($global:PrimaryUserOfflineState.Requests | Where-Object Method -eq PATCH)[0]
      @((ConvertFrom-Json -AsHashtable $patch.Body).extensionAttributes.Keys)[0] |
        Should -BeExactly "extensionAttribute7"
    }

    It "rejects out-of-range attribute names without connecting" {
      { & $script:syncPath @script:parameters -ExtensionAttribute extensionAttribute16 -ExtensionAttributeValue Pilot } |
        Should -Throw
      Should -Invoke Connect-MgGraph -Times 0
      $global:PrimaryUserOfflineState.Requests.Count | Should -Be 0
    }

    It "rejects mixed value modes without connecting" {
      { & $script:syncPath @script:parameters -ExtensionAttribute extensionAttribute7 -ExtensionAttributeValue Pilot -UseAutopilotGroupTag } |
        Should -Throw
      Should -Invoke Connect-MgGraph -Times 0
      $global:PrimaryUserOfflineState.Requests.Count | Should -Be 0
    }

    Describe "Controlled lifecycle" {
      BeforeEach {
        $s = $global:PrimaryUserOfflineState
        $id = $global:PrimaryUserOfflineIds
        $s.Lifecycle = $true
        $s.SourceUpn = "user@example.invalid"
        $s.SourceGivenName = "Alex"
        $s.CurrentUserId = $id.User
        $s.Groups = @{
          "Synthetic device group" = @{
            id = $id.Group; displayName = "Synthetic device group"; description = ""
            groupTypes = @(); securityEnabled = $true; mailEnabled = $false; Members = @{}
          }
        }
        $script:life = $script:parameters.Clone()
        $script:life.StatePath = Join-Path $TestDrive "state-$([guid]::NewGuid().ToString('N')).json"
        $script:night = @{
          Reconcile = $true; MaxRemovals = 10
          PrimaryUserAttribute = "extensionAttribute8"; StatusAttribute = "extensionAttribute7"
          StatusGroupNames = @{ Production = "Devices Production"; Pilot = "Devices Pilot"; Test = "Devices Test" }
        }
      }

      It "previews initial lifecycle without Graph writes, state or backups" {
        $global:PrimaryUserOfflineState.Groups.Clear()
        & $script:syncPath @script:life @script:night -WhatIf
        @($global:PrimaryUserOfflineState.Requests | Where-Object Method -ne GET).Count | Should -Be 0
        Test-Path $script:life.StatePath | Should -BeFalse
        Test-Path "$($script:life.LogPath).extension-attributes.jsonl" | Should -BeFalse
      }

      It "treats null as Production and reconciles Pilot, Test and back to null" {
        $s = $global:PrimaryUserOfflineState; $id = $global:PrimaryUserOfflineIds
        & $script:syncPath @script:life @script:night
        $s.Groups["Devices Production"].Members.ContainsKey($id.Object) | Should -BeTrue
        $s.Attributes.extensionAttribute8 | Should -BeExactly "user@example.invalid"
        foreach ($status in @("Pilot", "Test", $null)) {
          $s.Attributes.extensionAttribute7 = $status
          & $script:syncPath @script:life @script:night
          $expected = if ($null -eq $status) { "Production" } else { $status }
          foreach ($name in @("Production", "Pilot", "Test")) {
            $s.Groups["Devices $name"].Members.ContainsKey($id.Object) | Should -Be ($name -eq $expected)
          }
        }
        $deletes = @($s.Requests | Where-Object Method -eq DELETE)
        $deletes.Count | Should -Be 3
        @($deletes | Where-Object Uri -notlike '*/$ref').Count | Should -Be 0
      }

      It "changes an explicitly expected value and clears it using JSON null" {
        $s = $global:PrimaryUserOfflineState; $id = $global:PrimaryUserOfflineIds
        $s.Attributes.extensionAttribute7 = "Production"
        & $script:syncPath @script:life -ManagedDeviceId $id.Managed -ExtensionAttribute extensionAttribute7 -ExtensionAttributeValue Pilot -ExpectedExtensionAttributeValue Production
        $s.Attributes.extensionAttribute7 | Should -BeExactly "Pilot"
        & $script:syncPath @script:life -ManagedDeviceId $id.Managed -ExtensionAttribute extensionAttribute7 -ClearExtensionAttribute -ExpectedExtensionAttributeValue Pilot
        $s.Attributes.extensionAttribute7 | Should -BeNullOrEmpty
        $last = @($s.Requests | Where-Object Method -eq PATCH)[-1].Body | ConvertFrom-Json -AsHashtable
        $last.extensionAttributes.ContainsKey("extensionAttribute7") | Should -BeTrue
        ($null -eq $last.extensionAttributes.extensionAttribute7) | Should -BeTrue
      }

      It "rejects unexpected values and unknown status before any writes" {
        $s = $global:PrimaryUserOfflineState
        $s.Groups.Clear(); $s.Attributes.extensionAttribute7 = "Typo"
        { & $script:syncPath @script:life @script:night } | Should -Throw "*Unknown device status*"
        @($s.Requests | Where-Object Method -ne GET).Count | Should -Be 0
        { & $script:syncPath @script:life -ManagedDeviceId $global:PrimaryUserOfflineIds.Managed -ExtensionAttribute extensionAttribute7 -ExtensionAttributeValue Pilot -ExpectedExtensionAttributeValue Production } |
          Should -Throw "*Expected previous value*"
        @($s.Requests | Where-Object Method -ne GET).Count | Should -Be 0
      }

      It "updates owned user projection and clears it when primary user disappears" {
        $s = $global:PrimaryUserOfflineState; $id = $global:PrimaryUserOfflineIds
        & $script:syncPath @script:life @script:night
        $s.SourceUpn = "renamed@example.invalid"
        & $script:syncPath @script:life @script:night
        $s.Attributes.extensionAttribute8 | Should -BeExactly "renamed@example.invalid"
        $s.CurrentUserId = ""
        & $script:syncPath @script:life @script:night
        $s.Attributes.extensionAttribute8 | Should -BeNullOrEmpty
        $s.Groups["Synthetic device group"].Members.ContainsKey($id.Object) | Should -BeFalse
        $state = Get-Content $script:life.StatePath -Raw | ConvertFrom-Json -AsHashtable
        $state.Attributes.Count | Should -Be 0
      }

      It "does not adopt or remove preexisting group memberships" {
        $s = $global:PrimaryUserOfflineState; $id = $global:PrimaryUserOfflineIds
        $s.Groups["Synthetic device group"].Members[$id.Object] = $true
        & $script:syncPath @script:life -Reconcile
        $s.CurrentUserId = $id.Other
        & $script:syncPath @script:life -Reconcile
        $s.Groups["Synthetic device group"].Members.ContainsKey($id.Object) | Should -BeTrue
        @($s.Requests | Where-Object Method -eq DELETE).Count | Should -Be 0
      }

      It "does not overwrite a foreign projection or an externally changed owned value" {
        $s = $global:PrimaryUserOfflineState
        $s.Groups.Clear(); $s.Attributes.extensionAttribute8 = "foreign@example.invalid"
        { & $script:syncPath @script:life @script:night } | Should -Throw "*Conflict*"
        @($s.Requests | Where-Object Method -ne GET).Count | Should -Be 0
        $s.Attributes.extensionAttribute8 = $null
        & $script:syncPath @script:life @script:night
        $s.Attributes.extensionAttribute8 = "external@example.invalid"; $s.Requests.Clear()
        { & $script:syncPath @script:life @script:night } | Should -Throw "*Conflict*"
        @($s.Requests | Where-Object Method -ne GET).Count | Should -Be 0
      }

      It "requires explicit empty-source approval and enforces the removal budget" {
        $s = $global:PrimaryUserOfflineState
        & $script:syncPath @script:life @script:night
        $s.EmptySource = $true; $s.Requests.Clear()
        { & $script:syncPath @script:life @script:night } | Should -Throw "*Empty eligible source*"
        $limited = $script:night.Clone(); $limited.MaxRemovals = 2
        { & $script:syncPath @script:life @limited -AllowEmptySource } | Should -Throw "*Planned removals=3*"
        @($s.Requests | Where-Object Method -ne GET).Count | Should -Be 0
        & $script:syncPath @script:life @script:night -AllowEmptySource
        $s.Attributes.extensionAttribute8 | Should -BeNullOrEmpty
      }

      It "does not change Graph when inventory or membership reads fail" -ForEach @(
        @{ Flag = "FailInventory" }, @{ Flag = "FailMemberRead" }
      ) {
        $s = $global:PrimaryUserOfflineState; $s[$Flag] = $true
        { & $script:syncPath @script:life @script:night } | Should -Throw "*Synthetic*failure*"
        @($s.Requests | Where-Object Method -ne GET).Count | Should -Be 0
      }

      It "rejects incomplete or unsafe pagination before any mutation" -ForEach @(
        @{ Mode = "FailedPage"; Expected = "*second page failed*" },
        @{ Mode = "Cycle"; Expected = "*repeated a pagination link*" },
        @{ Mode = "Origin"; Expected = "*pagination origin*" }
      ) {
        $global:PrimaryUserOfflineState.PagingMode = $Mode
        Mock Invoke-MgGraphRequest -ParameterFilter {
          $Method -eq "GET" -and ([string]$Uri).StartsWith("/v1.0/deviceManagement/managedDevices?")
        } {
          $next = switch ($global:PrimaryUserOfflineState.PagingMode) {
            "Cycle" { [string]$Uri }
            "Origin" { "https://example.invalid/next-page" }
            default { "/v1.0/deviceManagement/managedDevices/next-page" }
          }
          return @{ value = @(@{
            id = $global:PrimaryUserOfflineIds.Managed
            userId = $global:PrimaryUserOfflineIds.User
            azureADDeviceId = $global:PrimaryUserOfflineIds.Device
          }); "@odata.nextLink" = $next }
        }
        Mock Invoke-MgGraphRequest -ParameterFilter {
          $Method -eq "GET" -and ([string]$Uri) -eq "/v1.0/deviceManagement/managedDevices/next-page"
        } { throw "Synthetic second page failed" }
        { & $script:syncPath @script:life @script:night } | Should -Throw $Expected
        @($global:PrimaryUserOfflineState.Requests | Where-Object Method -ne GET).Count | Should -Be 0
        Test-Path $script:life.StatePath | Should -BeFalse
      }

      It "rejects a parallel run sharing the state file" {
        $lock = [IO.File]::Open("$($script:life.StatePath).lock", [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        try { { & $script:syncPath @script:life @script:night } | Should -Throw }
        finally { $lock.Dispose() }
        @($global:PrimaryUserOfflineState.Requests | Where-Object Method -ne GET).Count | Should -Be 0
      }

      It "rejects a device outside the source selection without changes" {
        { & $script:syncPath @script:life -ManagedDeviceId $global:PrimaryUserOfflineIds.Other } |
          Should -Throw "*Every selected*"
        @($global:PrimaryUserOfflineState.Requests | Where-Object Method -ne GET).Count | Should -Be 0
      }

      It "restricts a user with two devices to the explicitly selected managed-device ID" {
        $s = $global:PrimaryUserOfflineState; $s.SecondDeviceSameUser = $true
        & $script:syncPath @script:life -ManagedDeviceId $global:PrimaryUserOfflineIds.Managed -PrimaryUserAttribute extensionAttribute8
        @($s.Requests | Where-Object Method -eq PATCH).Count | Should -Be 1
        @($s.Requests | Where-Object { $_.Method -eq "PATCH" -and $_.Uri -ne "/v1.0/devices/$($global:PrimaryUserOfflineIds.Object)" }).Count | Should -Be 0
      }

      It "can project stable user object IDs instead of mutable UPNs" {
        & $script:syncPath @script:life -PrimaryUserAttribute extensionAttribute8 -PrimaryUserValue ObjectId
        $global:PrimaryUserOfflineState.Attributes.extensionAttribute8 | Should -BeExactly $global:PrimaryUserOfflineIds.User
      }

      It "creates one group per marked device and renames it without changing group ID" {
        $s = $global:PrimaryUserOfflineState; $id = $global:PrimaryUserOfflineIds
        $s.Attributes.extensionAttribute7 = "Test"
        $single = @{ Reconcile = $true; MaxRemovals = 10; StatusAttribute = "extensionAttribute7"; PerDeviceGroups = $true }
        & $script:syncPath @script:life @single
        $createdId = $s.Groups["TestDeviceAlexSelected"].id
        $s.Groups["TestDeviceAlexSelected"].Members.Count | Should -Be 1
        $s.Attributes.extensionAttribute7 = "Dev"; $s.SourceGivenName = "Jamie"
        & $script:syncPath @script:life @single
        $s.Groups["DevDeviceJamieSelected"].id | Should -BeExactly $createdId
        $s.Groups.ContainsKey("TestDeviceAlexSelected") | Should -BeFalse
        $s.Groups["DevDeviceJamieSelected"].Members.ContainsKey($id.Object) | Should -BeTrue
        $s.Attributes.extensionAttribute7 = $null
        & $script:syncPath @script:life @single
        $s.Groups["DevDeviceJamieSelected"].Members.Count | Should -Be 0
        @($s.Groups.Keys | Where-Object { $_ -like "ProductionDevice*" }).Count | Should -Be 0
        @($s.Requests | Where-Object { $_.Method -eq "DELETE" -and $_.Uri -notlike '*/$ref' }).Count | Should -Be 0
      }

      It "does not create per-device groups for unmarked inventory" {
        & $script:syncPath @script:life -PerDeviceGroups -StatusAttribute extensionAttribute7
        $global:PrimaryUserOfflineState.Groups.Count | Should -Be 1
      }

      It "keeps singleton membership during a separate targeted status-change run" {
        $s = $global:PrimaryUserOfflineState; $s.Attributes.extensionAttribute7 = "Test"
        & $script:syncPath @script:life -PerDeviceGroups -StatusAttribute extensionAttribute7 -Reconcile -MaxRemovals 10
        $createdId = $s.Groups["TestDeviceAlexSelected"].id
        & $script:syncPath @script:life -ManagedDeviceId $global:PrimaryUserOfflineIds.Managed `
          -ExtensionAttribute extensionAttribute7 -ExtensionAttributeValue Dev `
          -ExpectedExtensionAttributeValue Test -Reconcile
        $s.Groups["TestDeviceAlexSelected"].id | Should -BeExactly $createdId
        $s.Groups["TestDeviceAlexSelected"].Members.Count | Should -Be 1
      }

      It "can use UPN in the name and refuses adoption of a foreign namesake" {
        $s = $global:PrimaryUserOfflineState
        $s.Attributes.extensionAttribute7 = "Pilot"
        & $script:syncPath @script:life -PerDeviceGroups -StatusAttribute extensionAttribute7 -GroupNameUserProperty UserPrincipalName
        $s.Groups.ContainsKey("PilotDeviceuser@example.invalidSelected") | Should -BeTrue
        $otherLife = $script:life.Clone()
        $otherLife.StatePath = Join-Path $TestDrive "other-owner.json"
        $s.Requests.Clear()
        { & $script:syncPath @otherLife -PerDeviceGroups -StatusAttribute extensionAttribute7 -GroupNameUserProperty UserPrincipalName } |
          Should -Throw "*not owned*"
        @($s.Requests | Where-Object Method -ne GET).Count | Should -Be 0
      }

      It "rejects colliding per-device names before creating or modifying groups" {
        $s = $global:PrimaryUserOfflineState
        $s.SecondDeviceSameUser = $true; $s.SecondDeviceName = "Selected"
        $s.Attributes.extensionAttribute7 = "Test"
        Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq "GET" -and ([string]$Uri) -like "/v1.0/devices/$($global:PrimaryUserOfflineIds.Other)?*" } {
          return @{
            id = $global:PrimaryUserOfflineIds.Other; deviceId = $global:PrimaryUserOfflineIds.Other
            extensionAttributes = @{ extensionAttribute7 = "Test" }
          }
        }
        { & $script:syncPath @script:life -PerDeviceGroups -StatusAttribute extensionAttribute7 } | Should -Throw "*names collide*"
        @($s.Requests | Where-Object Method -ne GET).Count | Should -Be 0
      }

      It "preserves existing state and canonicalizes attribute names in WhatIf" {
        & $script:syncPath @script:life
        $before = Get-Content $script:life.StatePath -Raw
        & $script:syncPath @script:life -PrimaryUserAttribute EXTENSIONATTRIBUTE8 -WhatIf
        Get-Content $script:life.LogPath -Raw | Should -Match "extensionAttribute8=user@example.invalid"
        Get-Content $script:life.StatePath -Raw | Should -BeExactly $before
        @($global:PrimaryUserOfflineState.Requests | Where-Object Method -eq PATCH).Count | Should -Be 0
      }

      It "releases ownership when a membership was removed externally" {
        $s = $global:PrimaryUserOfflineState; $id = $global:PrimaryUserOfflineIds
        & $script:syncPath @script:life
        $s.Groups["Synthetic device group"].Members.Remove($id.Object)
        $s.CurrentUserId = $id.Other
        & $script:syncPath @script:life -Reconcile
        $s.Groups["Synthetic device group"].Members[$id.Object] = $true
        & $script:syncPath @script:life -Reconcile
        $s.Groups["Synthetic device group"].Members.ContainsKey($id.Object) | Should -BeTrue
        @($s.Requests | Where-Object Method -eq DELETE).Count | Should -Be 0
      }

      It "refuses state from another tenant and releases the lock on failure" {
        & $script:syncPath @script:life
        $before = Get-Content $script:life.StatePath -Raw
        $state = $before | ConvertFrom-Json -AsHashtable
        $state.TenantId = $global:PrimaryUserOfflineIds.Other
        $state | ConvertTo-Json -Depth 20 | Set-Content $script:life.StatePath
        $global:PrimaryUserOfflineState.Requests.Clear()
        { & $script:syncPath @script:life } | Should -Throw "*Invalid state*"
        @($global:PrimaryUserOfflineState.Requests | Where-Object Method -ne GET).Count | Should -Be 0
        Set-Content -LiteralPath $script:life.StatePath -Value $before
        & $script:syncPath @script:life
      }

      It "supports certificate unattended authentication without delegated scopes" {
        $s = $global:PrimaryUserOfflineState; $s.AppOnly = $true
        & $script:syncPath @script:life @script:night -AuthenticationMode Certificate -ClientId $global:PrimaryUserOfflineIds.Other -CertificateThumbprint "SYNTHETIC" -Unattended
        Should -Invoke Connect-MgGraph -Times 1 -Exactly -ParameterFilter {
          $CertificateThumbprint -eq "SYNTHETIC" -and -not $Scopes -and -not $UseDeviceAuthentication
        }
      }

      It "supports managed identity without browser or delegated scopes" {
        $s = $global:PrimaryUserOfflineState; $s.AppOnly = $true
        & $script:syncPath @script:life -AuthenticationMode ManagedIdentity -Unattended
        Should -Invoke Connect-MgGraph -Times 1 -Exactly -ParameterFilter { $Identity -and -not $Scopes -and -not $UseDeviceAuthentication }
      }

      It "reuses a matching session and never falls back from ExistingSession" {
        $s = $global:PrimaryUserOfflineState; $s.Connected = $true
        & $script:syncPath @script:life -AuthenticationMode ExistingSession
        Should -Invoke Connect-MgGraph -Times 0
        $s.Connected = $false
        { & $script:syncPath @script:life -AuthenticationMode ExistingSession } | Should -Throw "*No interactive fallback*"
        Should -Invoke Connect-MgGraph -Times 0
      }

      It "accepts existing unattended app permissions without delegated directory scope" {
        $s = $global:PrimaryUserOfflineState; $s.AppOnly = $true; $s.Connected = $true
        & $script:syncPath @script:life -PrimaryUserAttribute extensionAttribute8 -AuthenticationMode ExistingSession -Unattended
        Should -Invoke Connect-MgGraph -Times 0
        $s.Attributes.extensionAttribute8 | Should -BeExactly "user@example.invalid"
      }

      It "reuses a delegated provided-token session without reconnecting" {
        $s = $global:PrimaryUserOfflineState; $s.Connected = $true; $s.ProvidedToken = $true
        & $script:syncPath @script:life -AuthenticationMode ExistingSession `
          -ExtensionAttribute extensionAttribute7 -ExtensionAttributeValue TEST
        Should -Invoke Connect-MgGraph -Times 0
        $s.Attributes.extensionAttribute7 | Should -BeExactly "TEST"
      }

      It "rejects a provided-token session without a delegated account" {
        $s = $global:PrimaryUserOfflineState; $s.Connected = $true
        $s.ProvidedToken = $true; $s.MissingTokenAccount = $true
        { & $script:syncPath @script:life -AuthenticationMode ExistingSession } |
          Should -Throw "*No interactive fallback*"
        Should -Invoke Connect-MgGraph -Times 0
        $s.Requests.Count | Should -Be 0
      }

      It "does not accept a delegated provided-token session for unattended execution" {
        $s = $global:PrimaryUserOfflineState; $s.Connected = $true; $s.ProvidedToken = $true
        { & $script:syncPath @script:life -AuthenticationMode ExistingSession -Unattended } |
          Should -Throw "*No interactive fallback*"
        Should -Invoke Connect-MgGraph -Times 0
        $s.Requests.Count | Should -Be 0
      }

      It "rejects unattended interactive authentication before connecting" {
        { & $script:syncPath @script:life -Unattended } | Should -Throw "*Unattended requires*"
        Should -Invoke Connect-MgGraph -Times 0
      }

      It "previews and deletes only a recorded script-created group" {
        $s = $global:PrimaryUserOfflineState; $s.Groups.Clear()
        & $script:syncPath @script:life
        $createdId = $s.Groups["Synthetic device group"].id
        $before = Get-Content $script:life.StatePath -Raw
        & $script:syncPath @script:life -Action RemoveManagedGroups -GroupIdsToDelete $createdId -AcknowledgeGroupDeletion -WhatIf
        @($s.Requests | Where-Object Method -eq DELETE).Count | Should -Be 0
        Get-Content $script:life.StatePath -Raw | Should -BeExactly $before
        $s.DeletedCollection404 = $true
        & $script:syncPath @script:life -Action RemoveManagedGroups -GroupIdsToDelete $createdId -AcknowledgeGroupDeletion
        $s.Groups.Count | Should -Be 0
        @($s.Requests | Where-Object Method -eq DELETE)[0].Uri | Should -Be "/v1.0/groups/$createdId"
      }

      It "retains ownership state when deletion readback is HTTP <Status>" -ForEach @(
        @{ Status = 200 }, @{ Status = 403 }
      ) {
        $s = $global:PrimaryUserOfflineState; $s.Groups.Clear()
        & $script:syncPath @script:life
        $createdId = $s.Groups["Synthetic device group"].id
        $s.DeleteReadbackStatus = $Status
        { & $script:syncPath @script:life -Action RemoveManagedGroups -GroupIdsToDelete $createdId -AcknowledgeGroupDeletion } |
          Should -Throw "*Group deletion is unverified*HTTP $Status*"
        $state = Get-Content -LiteralPath $script:life.StatePath -Raw | ConvertFrom-Json -AsHashtable
        $state.Groups["Synthetic device group"].Id | Should -Be $createdId
      }

      It "refuses deletion of existing or tampered groups and groups with foreign members" -ForEach @(
        @{ Case = "Existing" }, @{ Case = "Marker" }, @{ Case = "Members" }
      ) {
        $s = $global:PrimaryUserOfflineState; $id = $global:PrimaryUserOfflineIds
        if ($Case -ne "Existing") { $s.Groups.Clear() }
        & $script:syncPath @script:life
        $g = $s.Groups["Synthetic device group"]
        if ($Case -eq "Marker") { $g.description = "External" }
        if ($Case -eq "Members") { $g.Members[$id.Other] = $true }
        { & $script:syncPath @script:life -Action RemoveManagedGroups -GroupIdsToDelete $g.id -AcknowledgeGroupDeletion } | Should -Throw
        @($s.Requests | Where-Object Method -eq DELETE).Count | Should -Be 0
      }
    }
  }

}

Describe "CMTrace logging" {
  It "formats information messages as CMTrace type 1" {
    $timestamp = [datetimeoffset]::Parse(
      "2026-10-14T20:15:16.123+02:00"
    )

    $line = Format-CMTraceLogLine `
      -Level INFO `
      -Message "Completed." `
      -Timestamp $timestamp

    $line | Should -Match '^<!\[LOG\[Completed\.\]LOG\]!>'
    $line | Should -Match 'time="20:15:16\.123\+120"'
    $line | Should -Match 'date="10-14-2026"'
    $line | Should -Match 'type="1"'
  }

  It "maps errors to CMTrace type 3 and removes line breaks" {
    $line = Format-CMTraceLogLine `
      -Level ERROR `
      -Message "First`r`nSecond"

    $line | Should -Match 'type="3"'
    $line | Should -Match 'First  Second'
    $line | Should -Not -Match "`r|`n"
  }
}
