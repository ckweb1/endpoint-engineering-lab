# Mark Autopilot-linked Entra devices as PAW

Version **1.0.0**. [Standalone script](Set-AutopilotPawExtensionAttribute.ps1).

> **Unsupported administrative sample.** Tests are offline only; validate
> authorization and actual device updates in a non-production tenant.

Select all Windows Autopilot records with an exact group tag and set the linked Entra device's **`extensionAttributes.extensionAttribute1` to `PAW`**.

The tag is supplied at runtime; it need not itself be named PAW. Matching is case-insensitive equality, not a wildcard or substring search.

## Safety boundary

- **PAW is a marker, not a hardening or compliance attestation.** Review any dependent dynamic groups, policies and Conditional Access filters before applying it. A directory label alone must not establish privileged-device trust.
- Only an empty attribute is changed. Existing exact `PAW` values are no-ops. Other nonempty values, including differently cased text, are conflicts and are never overwritten.
- Only `extensionAttribute1` is sent in the PATCH. Other attributes are read before and after the operation to detect unexpected changes.
- Autopilot and Intune records are read-only. No group memberships, access policies, device names, user objects or certificate configuration are modified.
- A group tag is not unique. The script processes every matching Autopilot record and reports each result.
- Devices are mapped using the Autopilot Entra `deviceId`, then resolved to the Entra object `id`. There is no matching by display name or serial number.
- Missing, invalid or shared mappings are errors. An unprovisioned device may have no usable mapping yet; the script never invents or creates a replacement device.
- Re-reads before PATCH detect changed tags, mapping or target attributes. Operations are not transactional; inspect the report after any failure.
- A failure on one device does not prevent other valid selected devices from being processed, but produces a terminating error at the end.

## Dependencies and permissions

Windows PowerShell 5.1 with .NET Framework 4.7.2 or later, or PowerShell 7, and Microsoft.Graph.Authentication **2.4.0 or later**.

When no suitable module is installed, the script requests explicit consent to install the latest stable PSGallery release for `CurrentUser`. It does not elevate, change repository trust or execution policy, or silently install PowerShellGet prerequisites. `-WhatIf` never installs modules. Already loaded older Graph assemblies require a fresh PowerShell process.

Delegated authentication in the Global cloud requests:

- `DeviceManagementServiceConfig.Read.All` to read Autopilot inventory.
- `Directory.AccessAsUser.All` for delegated device updates, as documented by Microsoft.

These are powerful permissions and require appropriate consent and an authorized Entra role. Microsoft currently documents Intune Administrator as the least privileged supported role for the delegated update operation; Cloud Device Administrator alone is not sufficient for arbitrary property updates. Local administrator rights do not grant directory access.

The script uses Graph **v1.0** with `Invoke-MgGraphRequest`. It does not require the full SDK, generated beta modules or the legacy `Select-MgProfile` command.

## Preview first

```powershell
$tag = Read-Host 'Exact Autopilot group tag to select'
.\Set-AutopilotPawExtensionAttribute.ps1 -GroupTag $tag -WhatIf
```

Reuse a suitable current Graph context, or sign in interactively. To select a customer tenant explicitly, especially when using a guest account:

```powershell
$tenantId = Read-Host 'Intended tenant GUID'
.\Set-AutopilotPawExtensionAttribute.ps1 -GroupTag $tag -TenantId $tenantId -WhatIf
```

Review the selected targets and report, then run without `-WhatIf` to write the marker. Normal high-impact confirmations remain active. `-WhatIf` still authenticates, reads Graph and writes local outputs.

## Logging, backups and recovery

`-OutputDirectory` may specify a new folder under an existing secured parent. The default name starts with `Autopilot-PAW-`. Existing folders and files are never overwritten.

The folder contains:

- `autopilot-paw.log`: CMTrace-compatible UTC log with severity 1, 2 and 3.
- `results.csv`: device identity, previous value, desired value, status and error.
- Per-device JSON backups: tenant, Autopilot ID, device ID, Entra object ID and original extension attribute values.

`updatedVerified` means the follow-up read observed `PAW` and unchanged other attributes. `writeFailedOrUnverified` requires inspection; do not assume that a failed or unverified operation made no changes. Eventual consistency may delay a successful write appearing in reads.

For rollback, verify the original tenant/object identity and the current value first. Only if the current value is still the marker this run applied, restore the backed-up **extensionAttribute1 only**, preserving all other attributes. Restore a null original value as JSON null, not the string `"null"`. Review downstream policy effects first; no automatic rollback is performed.

Logs and reports are **not anonymized**. They may include tenant/device IDs, group tags, names, serial numbers, paths and errors. The code contains no embedded real customer data or internal implementation-guide content. Never commit generated output, credentials or unredacted screenshots. Exclude custom output paths before committing.

## Validation and limitations

[Offline tests](tests/Test-SetAutopilotPawExtensionAttribute.ps1) mock Graph, module installation, authentication and prompts. They exercise preview, exact group-tag selection, multiple devices, idempotence, conflicts, pagination, mapping validation, backups, tenant checks, concurrent changes and failed/unverified writes.

Run them without any tenant connection:

```powershell
pwsh -NoProfile -File .\tests\Test-SetAutopilotPawExtensionAttribute.ps1
powershell.exe -NoProfile -File .\tests\Test-SetAutopilotPawExtensionAttribute.ps1
```

The test fixtures are synthetic. Actual authorization, module installation, enrollment mapping and directory writes still require non-production tenant validation.

The original dependency-free assertion harness is retained rather than rewritten
as Pester tests. Run it in a fresh process; it mocks module operations and cleans
up its temporary files. No tenant connection or local elevation is required.
The owner approved redistribution; no internal PAW implementation guide is
included. A suitable existing Graph context is reused; explicitly disconnect a
session you opened when finished.

The v1.0 Autopilot `azureActiveDirectoryDeviceId` property is marked for deprecation. If Graph no longer supplies a usable value, the script fails safely; it does not switch silently to names or guessed IDs.

This is a one-time labeling operation, not a synchronization service. Removing/changing a group tag later does not automatically remove an existing PAW marker. A new Entra device object created after reenrollment may require a new run.

Provided AS IS, without warranties. This is not a Microsoft support statement or supported Microsoft product.

## References

- [Device extension attributes with PowerShell, Daniel Bradley](https://ourcloudnetwork.com/configure-device-extension-attributes-in-azure-ad-with-powershell/) - conceptual background; this implementation is independently written and uses v1.0 and explicit targeting.
- [Autopilot device resource](https://learn.microsoft.com/en-us/graph/api/resources/intune-enrollment-windowsautopilotdeviceidentity?view=graph-rest-1.0)
- [List Autopilot devices](https://learn.microsoft.com/en-us/graph/api/intune-enrollment-windowsautopilotdeviceidentity-list?view=graph-rest-1.0)
- [Update Entra device, including extension attributes](https://learn.microsoft.com/en-us/graph/api/device-update?view=graph-rest-1.0)
