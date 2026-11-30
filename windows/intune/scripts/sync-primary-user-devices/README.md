# Intune Primary-User Device Group

Unsupported administrative helper for Microsoft Intune and Microsoft Entra ID.
It is not a Microsoft product and comes without warranty.

The PowerShell script reads the transitive user members of one source group,
matches them to the documented `userId` property of Intune managed devices,
resolves the corresponding Entra device object, and adds missing devices to a
static security group. The target group is created when needed.

Synchronization is additive by default. The opt-in [lifecycle mode](#controlled-lifecycle)
maintains recorded memberships and attributes, with explicit removal limits.

Optional device extension-attribute marking is additive too: it only fills an
empty attribute on devices resolved from the source users in the current run.
It does not change primary users or mark all existing target-group members.
Optional per-device groups follow `{Status}Device{User}{DeviceName}`; these are
static security groups, not user/device mixed dynamic rules.

## Requirements

- PowerShell 7.2 or later
- Microsoft Graph PowerShell authentication module:

  ```powershell
  Install-Module Microsoft.Graph.Authentication -Scope CurrentUser
  ```

- An account allowed to consent to and use:
  - `Device.Read.All`
  - `DeviceManagementManagedDevices.Read.All`
  - `Group.ReadWrite.All`
  - `GroupMember.ReadWrite.All`
  - `User.Read.All`
  - `LicenseAssignment.Read.All` when `-RequireIntuneLicense` is used
  - `Directory.AccessAsUser.All` **only when delegated attribute marking is requested**,
    including preview. This is the documented delegated permission for
    [device updates](https://learn.microsoft.com/en-us/graph/api/device-update?view=graph-rest-1.0).
    It is powerful and requires appropriate admin consent and a supported Entra
    role; Microsoft documents Intune Administrator as the least privileged role.
    Cloud Device Administrator alone does not authorize arbitrary device updates.
  - `DeviceManagementServiceConfig.Read.All` **only for either Autopilot mode**
- Intune licensing and permission to read managed devices

## Preview

Always start with `-WhatIf`:

```powershell
.\Sync-IntunePrimaryUserDevices.ps1 `
  -SourceUserGroupId "11111111-1111-1111-1111-111111111111" `
  -TargetDeviceGroupDisplayName "Intune - Primary Devices - Finance" `
  -TenantId "contoso.onmicrosoft.com" `
  -WhatIf
```

Review the timestamped log beside the script. Remove `-WhatIf` only after the
resolved users and devices are correct.

Use `-UseDeviceCode` on a host without a suitable interactive browser.

Logs use the CMTrace format and can be opened directly with CMTrace-compatible
viewers.

Add `-RequireIntuneLicense` when source users without an effective Intune
service plan must be excluded. The script does not use the broad
`assignedLicenses/$count ne 0` test because that only proves that some license
is assigned. Instead, it discovers the tenant's subscribed SKUs, identifies
their `INTUNE*` service plans, and checks that at least one such plan is enabled
for the user.

## Optional extension attributes

Keep the normal source user group and target device group parameters. Add
exactly one of these three modes, always starting with `-WhatIf`:

```powershell
$sync = @{
  SourceUserGroupId = "11111111-1111-1111-1111-111111111111"
  TargetDeviceGroupDisplayName = "Intune - Primary Devices - Pilot"
  TenantId = "contoso.onmicrosoft.com"
}

# Fixed value on each device selected from these primary users
.\Sync-IntunePrimaryUserDevices.ps1 @sync `
  -ExtensionAttribute extensionAttribute7 -ExtensionAttributeValue "Pilot" -WhatIf

# Copy the linked Autopilot group tag unchanged
.\Sync-IntunePrimaryUserDevices.ps1 @sync `
  -ExtensionAttribute extensionAttribute7 -UseAutopilotGroupTag -WhatIf

# Translate exact tags to explicitly approved values
.\Sync-IntunePrimaryUserDevices.ps1 @sync `
  -ExtensionAttribute extensionAttribute7 `
  -AutopilotGroupTagMap @{ "AP-Pilot" = "Pilot"; "AP-Standard" = "Production" } `
  -WhatIf
```

- `extensionAttribute1` through `extensionAttribute15` are supported.
  This is the Entra device's `extensionAttributes` property, not a user,
  Autopilot or Intune managed-device attribute.
- No new options means no additional directory-write scope, no Autopilot
  reads, and no attribute changes. Group creation/additions remain available.
- Devices already in the target group are still eligible for marking **if
  they were resolved from the source primary users in this run**.
- Fixed mode works without an Autopilot record. Autopilot modes require exactly
  one linked record per selected device. Matching uses the Intune Entra
  `azureADDeviceId` and Autopilot `azureActiveDirectoryDeviceId`, resolved to
  the Entra object ID; never display names, serial numbers or substring matches.
- Map keys use case-insensitive exact comparison. Values preserve case.
  Copy mode preserves the tag, including surrounding spaces. Blank tags, missing
  map entries, invalid IDs and ambiguous mappings fail explicitly for that
  selected device; they do not expand selection or fall back to another value.
  Unprovisioned unrelated Autopilot records with no usable mapping are counted
  and logged, not guessed. The v1.0 Autopilot mapping property is deprecated;
  a missing usable mapping requires investigation, not a name-based fallback.
- Values must be non-whitespace strings of at most 1024 characters.
- Only null or an empty string can be filled. An exactly identical value is a
  no-op. **Any other nonempty value, including whitespace or different casing,
  is a conflict by default.** Controlled lifecycle transitions require matching
  ownership or an explicitly expected previous value on one selected device.
- Only the requested attribute is sent in the PATCH. Before writing, the script
  re-reads the managed-device primary-user mapping, the Autopilot tag/mapping
  when applicable, and all 15 extension attributes. It checks tenant/account
  continuity and verifies the requested value and unchanged other attributes
  after PATCH.
- The source group is a run-start snapshot. Reads and PATCH are not an atomic
  compare-and-set; another actor can still change state between requests.
  Coordinate writers rather than relying on this script as a concurrency lock.
- **Group and attribute writes are independent, not transactional.** Group
  membership can already have been added when an attribute conflict occurs.
  Attribute failures are logged per device, other selected devices continue,
  and the run throws at the end if any failed. A failed/unverified PATCH can
  already have changed the device; inspect state before retrying.
- Labels such as Pilot, Production or PAW do **not** attest hardening,
  compliance or privileged-device trust. Review dependent dynamic groups,
  assignments and Conditional Access behavior before applying a marker.

### Backup and recovery

Before each attempted PATCH, the script appends the tenant/object identity,
attribute name, original value and desired value to
`<LogPath>.extension-attributes.jsonl`. CMTrace logs include outcome and errors.
Both are local, **not anonymized**, and may contain customer identities or tags.
Use a secured output directory outside the checkout; never commit them.
`-WhatIf` still authenticates, reads Graph and writes the local log, but does
not create groups, add members, PATCH attributes or create attribute backups.

For manual rollback, verify tenant/object identity and that the current value
is still the value applied by this run. Restore only the recorded attribute,
using JSON null for an originally null value and preserving unrelated
attributes. Review downstream policy effects first. There is no automatic
rollback. Attribute clearing, owned membership reconciliation and created-group
deletion are separate opt-in lifecycle operations, described below.

## Important behavior

- Nested source-group membership is included.
- Disabled users are skipped.
- Intune license filtering is optional and disabled by default.
- A device is included only when its Intune `userId` matches a source-group
  user.
- Duplicate display names for the target group stop execution.
- Dynamic groups and mail-enabled groups are rejected as targets.
- Existing target members are retained by default; reconciliation removes only
  memberships recorded as added by this state owner.
- Credentials and access tokens are never written to the log.

## Controlled lifecycle

Keep all three PowerShell files in this directory together. Normal calls without
the new options retain additive behavior. Use one persistent, absolute
`StatePath` per tenant/source/base-group job, outside the checkout.

The state records group IDs, a management marker, created-versus-existing groups,
memberships actually added by this job, and attributes actually written by it.
Existing matching members/values are **not adopted**. Missing/corrupt state,
missing recorded groups, changed group IDs and external value changes need
operator review, not guessed ownership.

Lifecycle operations:

- `-ManagedDeviceId`: exact Intune managed-device IDs, not device names. Each
  requested ID must resolve for an eligible source user. This prevents a second
  device belonging to the same primary user from being included accidentally.
- `-Reconcile`: remove no-longer-selected **recorded** memberships and update
  matching owned attribute values. Foreign/preexisting memberships stay intact.
- `-PrimaryUserAttribute extensionAttribute8`: maintain a separate device
  attribute containing the primary user's UPN; `-PrimaryUserValue ObjectId`
  uses the stable user ID instead. With `-Reconcile`, owned projections in this
  configured slot are cleared when their primary user leaves selection.
  A missing Intune record requires manual identity review before attribute cleanup.
- `-ExpectedExtensionAttributeValue`: authorize an exact previous value for one
  `ManagedDeviceId`. This allows reviewed transitions without a blanket force.
- `-ClearExtensionAttribute`: write **JSON null**, never the string `"null"`.
  Requires exactly one `ManagedDeviceId`, and ownership plus `-Reconcile` or an
  explicitly matching expected previous value when occupied.
- `-MaxRemovals`: explicit budget for planned membership removals and stale
  primary-user clears. Default `0` blocks removals. A budget violation aborts
  before group creation, membership/attribute mutation or renaming.
- `-AllowEmptySource`: separately acknowledge an empty eligible user set.
  Do not enable this casually on a nightly job.

Full pagination, identity resolution, status validation, ownership checks and
attribute preflight must succeed before mutations. The state file is held under
an exclusive local lock. Local state commits use file replacement and retain
one `.previous` revision; this is **not** a transaction with Graph or proof of
power-loss durability. Keep a separate protected backup of state and journals.
Do not delete/recreate state to work around an ownership conflict.

### Device status and per-device groups

`-StatusAttribute extensionAttribute7` interprets:

- null or empty: Production, without writing a value into the existing fleet;
- `Production`, `Pilot`, `Test`, `Dev`: the respective status, case-insensitive;
- anything else, including whitespace: explicit failure, not Production.

With `-PerDeviceGroups`, only **explicitly marked** devices get a singleton group.
For example, `Test` + given name `Alex` + device name `LAB-NB001` becomes
`TestDeviceAlexLAB-NB001`. The default template is
`{Status}Device{User}{DeviceName}`. All three placeholders are required.

The default user field is Entra `givenName`. Missing given names produce a logged
UPN fallback; `-GroupNameUserProperty UserPrincipalName` explicitly chooses UPN.
Collisions and names longer than 256 characters fail rather than being truncated.
The source group remains authoritative for eligibility.

The per-device group's identity is bound to the Entra device object ID in state,
not to its display name. Changes to status, primary user's name or device name
rename the **same group ID**. Existing group assignments remain in effect:
**renaming a Test group to Production does not switch policy assignments.**
Per-device groups reject foreign members and unowned namesakes.

Clearing status back to null creates no Production singleton. The next
`-PerDeviceGroups -Reconcile` run removes the recorded singleton membership and
keeps that group empty. Group objects are deleted only through the separate
explicit deletion action. Other existing assignments are unaffected.

### Optional aggregate status groups

Use the following alongside or instead of per-device groups:

```powershell
$statusGroups = @{
  Production = "Devices - Production"
  Pilot      = "Devices - Pilot"
  Test       = "Devices - Test"
  Dev        = "Devices - Dev"
}
```

Pass `-StatusAttribute extensionAttribute7 -StatusGroupNames $statusGroups`.
Production/Pilot/Test entries are required; Dev is required if Dev is encountered.
These are static groups maintained from the selected primary-user devices.
Reconciliation adds desired memberships before removing recorded old ones;
temporary overlap is possible. External memberships are not removed, so audit
them if exclusive status targeting is required.

Alternatively, manually configured dynamic device groups can use
`device.extensionAttribute7 -eq "Test"` or
`(device.extensionAttribute7 -eq null) -or (device.extensionAttribute7 -eq "Production")`.
Scope those rules to the approved device population: the null rule alone would
include every unmarked device in the tenant. A copied primary-user attribute can
also be matched as a device property, but there is no live join to user attributes
or Intune primary-user membership. See
[Microsoft's dynamic membership rules](https://learn.microsoft.com/en-us/entra/identity/users/groups-dynamic-membership).
The script does not create, modify or delete dynamic groups.

### Examples: preview, switch, clear and reconcile

All identities below are synthetic. Store real configuration outside the checkout.
Use a reviewed delegated Graph session for manual work. `ExistingSession` avoids
another `Connect-MgGraph` call and fails instead of connecting when the context
does not match. This includes SDK `UserProvidedAccessToken` sessions with a
nonempty delegated account and all required scopes. Such tokens are not accepted
for `-Unattended`; their acquisition and lifetime remain the caller's responsibility.
Delegated SDK token renewal remains subject to tenant policies;
use app-only authentication for unattended execution.

```powershell
$job = @{
  SourceUserGroupId           = "11111111-1111-1111-1111-111111111111"
  TargetDeviceGroupDisplayName = "Devices - Primary Users"
  TenantId                   = "99999999-9999-9999-9999-999999999999"
  AuthenticationMode         = "ExistingSession"
  StatePath                  = "C:\ProgramData\EndpointEngineeringLab\Devices.state.json"
  LogPath                    = "C:\ProgramData\EndpointEngineeringLab\manual-$([guid]::NewGuid().ToString('N')).log"
}
$device = "66666666-6666-6666-6666-666666666666" # Intune managedDevice.id

# First mark one empty slot. Neither the primary user nor their other devices change.
.\Sync-IntunePrimaryUserDevices.ps1 @job -ManagedDeviceId $device `
  -ExtensionAttribute extensionAttribute7 -ExtensionAttributeValue Test -WhatIf

# Reviewed Test -> Dev transition; a different nonempty current value stops the run.
.\Sync-IntunePrimaryUserDevices.ps1 @job -ManagedDeviceId $device `
  -ExtensionAttribute extensionAttribute7 -ExtensionAttributeValue Dev `
  -ExpectedExtensionAttributeValue Test -WhatIf

# Clear Dev -> null, which means Production; do not write the text "null".
.\Sync-IntunePrimaryUserDevices.ps1 @job -ManagedDeviceId $device `
  -ExtensionAttribute extensionAttribute7 -ClearExtensionAttribute `
  -ExpectedExtensionAttributeValue Dev -WhatIf

# Read the live status, maintain user projection and per-device group names/members.
.\Sync-IntunePrimaryUserDevices.ps1 @job -Reconcile -MaxRemovals 10 `
  -PrimaryUserAttribute extensionAttribute8 -StatusAttribute extensionAttribute7 `
  -PerDeviceGroups -WhatIf
```

These are separate scenarios, not a sequence that changes anything while
`-WhatIf` is present. Review each preview before removing `-WhatIf`. Perform status
writes separately from status-group reconciliation so grouping uses verified
live values. Manual status changes stay authoritative if the nightly job does
not also specify a fixed or Autopilot-derived value for the same slot.

### Unattended nightly execution

Supported modes:

- `Certificate`: app registration, exact tenant GUID, client ID and certificate
  thumbprint. The execution identity must have access to the private key.
- `ManagedIdentity`: supported Azure host, exact expected tenant GUID, optional
  user-assigned identity client ID. This is not a normal Windows workstation login.
- `ExistingSession -Unattended`: matching app-only/managed-identity context only.
  Delegated contexts are rejected; there is no interactive fallback.

`-Unattended` rejects interactive/browser/device-code mode. Certificate and
managed identity use Graph application permissions, not delegated scopes:

- `Group.ReadWrite.All`, `User.Read.All`;
- `Device.Read.All`, or `Device.ReadWrite.All` when maintaining attributes;
- `DeviceManagementManagedDevices.Read.All`;
- `DeviceManagementServiceConfig.Read.All` only for Autopilot-derived values;
- `LicenseAssignment.Read.All` only with the optional license filter.

Grant/admin-consent the reviewed application permissions separately. For
device attribute updates see [Microsoft Graph permissions](https://learn.microsoft.com/en-us/graph/api/device-update?view=graph-rest-1.0).
Group-deletion-only mode requires `Group.ReadWrite.All`.

For example, save a reviewed wrapper **outside the repository**, replacing the
synthetic IDs and certificate thumbprint:

```powershell
[CmdletBinding(SupportsShouldProcess)]
param()
$ErrorActionPreference = "Stop"
& "C:\Automation\PrimaryUserDevices\Sync-IntunePrimaryUserDevices.ps1" `
  -SourceUserGroupId "11111111-1111-1111-1111-111111111111" `
  -TargetDeviceGroupDisplayName "Devices - Primary Users" `
  -TenantId "99999999-9999-9999-9999-999999999999" `
  -AuthenticationMode Certificate `
  -ClientId "88888888-8888-8888-8888-888888888888" `
  -CertificateThumbprint "<reviewed certificate thumbprint>" -Unattended `
  -StatePath "C:\ProgramData\EndpointEngineeringLab\Devices.state.json" `
  -LogPath ("C:\ProgramData\EndpointEngineeringLab\nightly-{0:yyyyMMdd-HHmmss}-{1}.log" -f (Get-Date), [guid]::NewGuid().ToString("N")) `
  -PrimaryUserAttribute extensionAttribute8 -StatusAttribute extensionAttribute7 `
  -PerDeviceGroups -Reconcile -MaxRemovals 10 -Confirm:$false -WhatIf:$WhatIfPreference
```

Validate that wrapper with `-WhatIf` first. A Windows scheduled task can then run
`pwsh.exe -NoLogo -NoProfile -NonInteractive -File "C:\Automation\Run-DeviceSync.ps1"`
nightly, for example at 02:00, with **Do not start a new instance** enabled.
Use a dedicated execution identity, restricted ACLs and certificate access.
Uncaught failures produce a failed PowerShell task; monitor task results and logs.
No scheduled task, role grant or tenant change is installed by these examples.

Use a persistent local filesystem that supports exclusive locks/file replacement.
One host/job owns a state path. An Azure VM/Hybrid Worker with protected persistent
storage can use managed identity; ephemeral cloud runners without such storage
are not supported by this local-state implementation.

### Delete only groups created by this job

Review the IDs/Created flags in the state first. This operation never deletes
Intune devices, Entra devices or user accounts; membership removal uses `/$ref`.

```powershell
.\Sync-IntunePrimaryUserDevices.ps1 @job `
  -Action RemoveManagedGroups `
  -GroupIdsToDelete "22222222-2222-2222-2222-222222222222" `
  -AcknowledgeGroupDeletion -WhatIf
```

The group must be recorded as created, retain the exact management marker/name,
be a non-role-assignable static security group, and contain no unowned members.
Every requested group is preflighted; group metadata/membership is rechecked
before deletion. Existing/adopted groups and dynamic groups cannot be deleted.
After a successful DELETE, an exact group lookup must return HTTP 404 before
ownership state is removed. HTTP 200, authorization failures and other statuses
leave deletion unverified and preserve state for manual review.
Removing `-WhatIf` can prompt for confirmation. Group deletion is not performed
automatically by nightly reconciliation.

Changing aggregate group names is a separate migration: old aggregate groups
are not automatically renamed, emptied or deleted just because their configured
names were replaced. Stable-ID automatic renaming applies to per-device groups.

**Deletion can break policy/application assignments.** The script does not repair
those references, and a recreated group gets a different ID. Do not rely on
directory soft deletion or automatic recovery.

### Journals, recovery and operational limits

CMTrace logs, state/previous state, `<LogPath>.extension-attributes.jsonl` and
`<LogPath>.groups.jsonl` are private operational data. Restrict access, retain
them outside Git and back them up. Journals record pre-change values or group/
membership operations before mutations; state advances after verified changes.
`WhatIf` creates logs and may create the parent/lock file, but no Graph mutation,
ownership-state commit or mutation journal.

Rollback is manual: verify the current tenant/object/value, restore just the
recorded attribute, reverse a reviewed membership operation using `/$ref`, or
restore the recorded group display name. Group deletion cannot preserve IDs.
Do not restore an old state file blindly: Graph might already have changed.

This is not a transactional or instant synchronization engine. Failures after
earlier verified writes can leave partial changes. A lost response/readback
failure or state-commit failure needs operator review before retrying.
Re-reading narrows but cannot eliminate concurrent-write races. Coordinate
attribute/group writers, validate app visibility/RBAC and test in a lab before
enabling production reconciliation. Nightly changes and downstream Intune/
dynamic-group processing are not immediate.

## Validation

The non-invasive Pester tests parse the script, verify group-only behavior,
all three marking modes, conflicts, preview, mapping/concurrency failures,
readback and CMTrace formatting. Graph calls are mocked; if no Graph module
is loaded, tests use a temporary in-memory command stub. No Graph module,
tenant connection, elevation or device writes are needed for testing.
Use the repository's Pester 6.1.0 or later:

```powershell
Import-Module Pester -MinimumVersion 6.1.0
Invoke-Pester .\tests -Output Detailed
```

A live tenant run is intentionally not part of the test suite. Always perform
the first tenant-specific run with `-WhatIf`.

A manual demo-tenant run also verified the real entry point: creation of uniquely
named base/single-device groups, an unchanged second run, same-ID status renames,
null-status membership cleanup, deletion preview and deletion of the created
groups. The status was restored afterward and the other 14 attributes preserved.
This does not qualify unattended authentication, optional primary-user projection
or downstream Intune assignments; those need their own environment-specific tests.
