# Microsoft 365 Apps activation troubleshooting

Unsupported, manually operated Windows troubleshooting sample, adapted from a
user-supplied Copilot-generated draft. This is not an Intune detection script or
a scheduled remediation. No tenant access is required.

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

## Side effects and recovery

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
- Failures exit with code 1. Success means the requested local operation
  completed, **not** that licensing or activation was repaired. Verify in Office.

## Validation and publication

```powershell
Invoke-ScriptAnalyzer -Path . -Recurse
Invoke-Pester -Path .\tests -Output Detailed
```

Tests load helper definitions, not the script entry point. Native diagnostics,
process management and Office updates are mocked. Filesystem changes are confined
to Pester's disposable TestDrive. No elevation or tenant connection is required.
CI runs the analyzer and these tests in Windows PowerShell 5.1 and PowerShell 7.
Live Office updates, cache reset/restore and activation recovery remain unverified.

Never publish local logs, identity caches or backups. The `.old_*` and
`.replaced_*` folders contain authentication state, not harmless diagnostic data:
keep them local with the original user-profile access controls. No GitHub
publication is performed by this package.
