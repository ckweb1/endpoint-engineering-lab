# Intune Primary-User Device Group

Unsupported administrative helper for Microsoft Intune and Microsoft Entra ID.
It is not a Microsoft product and comes without warranty.

The PowerShell script reads the transitive user members of one source group,
matches them to the documented `userId` property of Intune managed devices,
resolves the corresponding Entra device object, and adds missing devices to a
static security group. The target group is created when needed.

Synchronization is deliberately additive: the script never removes existing
group members.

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

## Important behavior

- Nested source-group membership is included.
- Disabled users are skipped.
- Intune license filtering is optional and disabled by default.
- A device is included only when its Intune `userId` matches a source-group
  user.
- Duplicate display names for the target group stop execution.
- Dynamic groups and mail-enabled groups are rejected as targets.
- Existing target members are retained.
- Credentials and access tokens are never written to the log.

For unattended operation, replace delegated sign-in with a reviewed
certificate-based app registration or managed identity rather than storing a
client secret in the script.

## Validation

The non-invasive Pester tests parse the script, verify its additive safety
boundary, and validate CMTrace formatting without connecting to Microsoft
Graph:

```powershell
Invoke-Pester .\tests -Output Detailed
```

A live tenant run is intentionally not part of the test suite. Always perform
the first tenant-specific run with `-WhatIf`.
