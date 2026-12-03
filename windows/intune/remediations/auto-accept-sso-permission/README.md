# Auto-accept SSO permission

This pair deploys Microsoft's supported
[Admin control for SSO prompts](https://learn.microsoft.com/en-us/entra/identity/devices/sso-admin-control)
registry policy. The policy can also be deployed through Group Policy (GPO),
Intune/MDM or Configuration Manager.

The pair enforces only
`HKLM:\SOFTWARE\Policies\Microsoft\Windows\AAD\AutoAcceptSsoPermission`
as **REG_DWORD = 1**. Other values are not changed.

| File | Version | Purpose |
| --- | --- | --- |
| [Detect-AutoAcceptSsoPermission.ps1](Detect-AutoAcceptSsoPermission.ps1) | 1.1.0 | Read registry type/value; never changes the registry |
| [Remediate-AutoAcceptSsoPermission.ps1](Remediate-AutoAcceptSsoPermission.ps1) | 1.2.0 | Create the key if absent, set the value and verify it |
| [Offline Pester tests](tests/AutoAcceptSsoPermission.Tests.ps1) | | Mock all registry operations |

## Prerequisites and Intune settings

- Managed Windows 11, version 24H2 or 25H2, with the July 2026 security update
  (KB5101650) or a later cumulative update, and Microsoft Entra ID accounts.
  The policy does not apply to personal Microsoft accounts or unmanaged devices.
- Execution host: 64-bit Windows PowerShell 5.1 or PowerShell 7.
- Run remediation as **SYSTEM** or another authorized account with the necessary
  HKLM rights; local interactive tests of real writes require those rights.
- In Intune Remediations, **Run this script using the logged-on credentials: No**;
  **Run script in 64-bit PowerShell: Yes**.
- Assign only to explicitly approved pilot device groups. Choose a suitable
  detection schedule and observe the normal Intune execution timeout; these
  scripts have no custom timeout, retries, downloads or external dependencies.
- No reboot or service restart is initiated. Actual SSO behavior, policy
  refresh/session requirements and conflicting policy sources must be tested
  in the target environment.

## Results and logging

Detection exits `0` only for the expected DWORD/value; `1` means remediation is
required **or detection failed**. Read the output/log before treating errors as
ordinary drift. Remediation exits `0` after verification, or for an explicitly
reported preview/skipped action; `1` means an operation or logging failure.

Both scripts append UTC CMTrace records under
`%ProgramData%\Microsoft\IntuneManagementExtension\Logs` by default.
`-LogDirectory` accepts an alternative controlled location. Detection creates
the log directory and writes logs but does not mutate policy state. Logging
failure is surfaced as exit `1`; a final logging failure does not roll back a
registry write that already completed. Do not upload logs to this repository.

Preview outside Intune:

```powershell
.\Remediate-AutoAcceptSsoPermission.ps1 -WhatIf -LogDirectory $env:TEMP
```

`-WhatIf` still writes local logs but performs no registry changes. Normal
Intune invocation needs no parameters or interactive confirmation. Repeated
execution converges to the same desired registry state.

## Rollback

Before deployment, record whether the value existed and its original type/value
in a secured change record. To roll back, first remove the assignment or other
enforcing source, then restore **only this value** to its reviewed original
type/value. If originally absent, remove only `AutoAcceptSsoPermission`, not the
whole AAD key. Setting `0` is not necessarily equivalent to restoring absence.
There is no automatic backup or rollback in these scripts.

## Validation

```powershell
Import-Module Pester -MinimumVersion 5.0
Invoke-Pester .\tests\AutoAcceptSsoPermission.Tests.ps1 -Output Detailed
```

Run in both PowerShell hosts. Tests use temporary log directories and mock
registry reads/writes; they do not require elevation, change the test host
registry or contact Intune. They cover missing keys/values, wrong types,
repeatability, exact write/readback, preview and registry/logging failures.
Actual Windows SSO consent behavior and tenant deployment remain unverified.

The owner approved redistribution. This is a generic implementation of the
requested registry contract; no customer template, environment values or
downloaded package is included. See the [repository disclaimer](../../../../DISCLAIMER.md).
