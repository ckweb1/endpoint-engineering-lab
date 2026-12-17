# Microsoft 365 Apps activation troubleshooting

Unsupported Windows troubleshooting sample, adapted from a user-supplied
Copilot-generated draft. Includes a manual tool and separate noninteractive
entrypoints for a user-context Win32 app or administrator-triggered Intune
Remediations. Do not configure recurring cache resets. No tenant access is
required by the endpoint scripts.

## Requirements and limits

- Windows PowerShell 5.1 or later, in the affected user's interactive session.
- No elevation required. SYSTEM, service and session-zero execution are rejected.
- Confirm that valid Office licensing exists and that the incident applies.
- The embedded build thresholds are a snapshot for incident MO1588495, not an
  evergreen compatibility list. Confirm them in Microsoft 365 Service health.
  Unknown builds, including newer unlisted branches, are **not** assumed fixed.
- Review the [repository disclaimer](../../../../DISCLAIMER.md) and
  [security guidance](../../../../SECURITY.md) before use. Validate a real repair
  on an isolated pilot before considering wider use.

The supplied build list is also described in these public secondary sources:
[Office Watch](https://office-watch.com/2026/office-keeps-asking-to-sign-in-microsoft-365-outages/)
and [GSMDome](https://www.gsmdome.com/microsoft-rolls-out-fix-for-office-sign-in-bug-with-manual-updates-needed-on-two-builds).
Those articles are not Microsoft support statements; use your tenant's incident
record as the authority.

## Usage

Keep `Fix-M365Activation.ps1` and `M365Activation.Common.ps1` together for manual
use. For deployment, use the self-contained exports described below instead.

```powershell
.\Fix-M365Activation.ps1 -CheckOnly
.\Fix-M365Activation.ps1 -WhatIf
.\Fix-M365Activation.ps1 -TriggerUpdate
.\Fix-M365Activation.ps1
.\Fix-M365Activation.ps1 -Restore
```

An update request does not prove installation. Wait for Office to finish updating,
then rerun the check. The repair refuses to reset caches on an affected or
unclassified build. It never switches channels or pins an Office version.

## Intune deployment

Prefer an **available Win32 app in Company Portal** so the affected user controls
timing. Both routes require an administrator to establish that the specific
incident applies and that resetting caches is warranted. Detection is **not**
an Office activation-health test: it reports deployment completion/readiness.

Generate self-contained scripts outside the repository:

```powershell
.\Export-M365ActivationDeployment.ps1 -OutputDirectory "$env:TEMP\M365Activation-Package"
```

Use a new output directory for each export. Generated scripts embed the shared
implementation; uploading them does not require sibling files on the endpoint.
Never upload just the thin source entrypoint without its common file.

### Win32 app

Package the exported install and uninstall scripts with Microsoft's Win32 Content
Prep Tool. Use `Install-M365Activation.ps1` as the setup file:

```text
Install:   powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\Install-M365Activation.ps1
Uninstall: powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\Uninstall-M365Activation.ps1
```

- Install behavior: **User**, not System. Target only affected, licensed users.
- Custom detection script: exported `Detect-M365ActivationApp.ps1`; run as 64-bit
  on 64-bit clients. Detection succeeds only on exit 0 plus the completion message.
- Return codes: `0` success, `1618` retry (apps still running), `1` failed/manual
  review. No soft/hard reboot codes are returned.
- Tell the user to close **Office, Teams and OneDrive** before selecting Install.
  The deployment never closes applications, prompts, forces sign-out or reboots.
- Office must already be on a listed fixed build. Unknown/affected builds block
  the operation; deploy the Office update separately.
- Uninstall restores the exact recorded backups and preserves displaced caches.
  Close the same applications first; missing backups block restore. Remove any
  required assignment before uninstalling. A restored deployment is not eligible
  for another automatic reset.

### Administrator-triggered Remediations

Upload exported `Detect-M365ActivationRemediation.ps1` as detection and
`Remediate-M365Activation.ps1` as remediation:

- **Run this script using the logged-on credentials: Yes**.
- **Run script in 64-bit PowerShell: Yes** on 64-bit Windows.
- Encoding: exported UTF-8 with BOM. If enforcing signature checks, sign the
  exported scripts with a trusted code-signing certificate before upload.
- Verify the applicable Intune Remediations license entitlement separately.
- Use a narrowly targeted, **on-demand run** after notifying the user. Do not
  enable broad recurring remediation. No logged-on user means no repair; SYSTEM,
  service and session-zero execution are rejected.
- Detection exit `1` means eligible and not previously completed, so Intune may
  invoke remediation. Exit `0` means the one-time cache operation already
  completed, **not** that Office activation is healthy. Exit `2` means blocked,
  deferred or needs manual review; Intune does not run remediation for that code.
  The output explicitly explains the condition.
- If an app starts between detection and remediation, remediation returns
  `1618` without closing it. Remediations reports a nonzero failure, not a Win32
  app retry; close apps and request another on-demand run.

### One-time state and recovery

Both deployment routes share the affected user's local
`%LOCALAPPDATA%\EndpointEngineeringLab\M365Activation\MO1588495.json`.
An exclusive lock and a persisted pre-change claim prevent concurrent operations
and repeated resets. A completed incident is not rerun when Office recreates its
caches or a later package build is installed.

Malformed, interrupted, failed or restored state blocks automatic repair.
Investigate the preserved caches and local log before any manual recovery; do not
delete the marker as a routine retry mechanism. A user can edit user-context
state, so it is an operational guard, not a security or licensing attestation.

`Invoke-M365ActivationDeployment.ps1 -Mode Repair -WhatIf` previews locally.
`-Mode Restore` performs the same guarded recovery as the exported uninstall.
Do not use the manual tool to bypass a failed deployment's safety state.

## Manual tool: side effects and recovery

- Save work first. The repair closes only Office, Teams and OneDrive processes
  owned by the current user in the current Windows session.
- Without `-Force`, running apps must close gracefully or the operation aborts.
  `-Force` skips the save-work prompt and permits forced termination: unsaved
  work can be lost.
- `OneAuth` and `IdentityCache` are renamed inside the current user's local
  Microsoft application-data folder; nothing is deleted. Other Microsoft apps
  can require sign-in and MFA afterward. Apps are not automatically restarted.
- A partial reset attempts to undo completed renames. A failed restore attempts
  to put the displaced active cache back. Recovery failures are explicit and
  retain backups; inspect the local log before proceeding.
- `-Restore` selects the latest available backup for each cache independently.
  Current caches are retained under `.replaced_*`. Restoring one folder can
  succeed before another fails; the error must not be interpreted as a complete
  rollback.
- Real operations write a CMTrace-compatible log under the user's temporary
  folder. `-CheckOnly` and `-WhatIf` create no log and make no state changes.
- Manual-tool failures exit with code 1. Success means the requested local operation
  completed, **not** that licensing or activation was repaired. Verify in Office.

## Validation and publication

```powershell
Invoke-ScriptAnalyzer -Path . -Recurse
Invoke-Pester -Path .\tests -Output Detailed
```

Tests load the shared helper definitions, not a repair entry point. Native diagnostics,
process management and Office updates are mocked. Filesystem changes are confined
to Pester's disposable TestDrive. No elevation or tenant connection is required.
CI runs the analyzer and these tests in Windows PowerShell 5.1 and PowerShell 7.
Live Office updates, cache reset/restore, activation recovery and actual Intune
Win32/on-demand delivery remain unverified.

Never publish local logs, identity caches or backups. The `.old_*` and
`.replaced_*` folders contain authentication state, not harmless diagnostic data:
keep them local with the original user-profile access controls. No GitHub
publication is performed by this package.
