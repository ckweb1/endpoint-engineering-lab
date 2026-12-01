# Intune Remediation: HotPatchTableSize (KB5132043 / msi.dll)

Standalone PowerShell detection and remediation for the documented November 2026
Windows 11 hotpatch issue. **Unsupported lab sample, not a Microsoft-supported
script.** Pilot and approve it in your environment before deployment.

## At a glance

| Property | Boundary |
|---|---|
| Intended use | Temporary workaround for explicitly approved devices affected by KB5132043 |
| Hosts/context | 64-bit Windows PowerShell 5.1 or PowerShell 7; SYSTEM or elevated administrator |
| Managed change | Only `HotPatchTableSize`, plus a pre-change rollback marker; no automatic restart |
| Offline validation | 49 mocked tests passed in each host; no elevation or host registry changes required |
| Live validation | Already-compliant DWORD retained during one elevated detection/remediation/detection run |
| Still unverified | Live missing/lower-value write and rollback, post-restart app recovery, Intune deployment |

The live check validated the no-change path only. It did not lower a working
configuration to force a write. Private device receipts and logs are not included.
See the [package catalog](../README.md#package-catalog) for other remediations;
support intent and validation evidence are listed separately.

## Purpose and scope

Microsoft documents application failures after hotpatch **KB5132043**, builds
26100.9911, 26200.9911 and 26300.9911. Applications loading the 32-bit Windows
Installer DLL (`msi.dll`), including some 64-bit applications, can fail with
`ERROR_ALLOTTED_SPACE_EXCEEDED (0xC0000099)`. The standard November monthly
security update is distinct and is not expected to be affected.

The workaround is a registry value followed by a **restart**:

| Key | Value | Type | Data |
|---|---|---|---|
| `HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management` | `HotPatchTableSize` | REG_DWORD | **0x2000 hexadecimal = 8192 decimal** |

Decimal `2000` is **not** the workaround. Scripts preserve a higher existing
DWORD; a numeric string or QWORD is not accepted as a DWORD.

**Assignment is the support boundary:** these scripts do not inspect the installed
KB, Windows build, symptoms or device eligibility. The original default is
preserved: a missing value needs remediation, without an enrollment filter.
Do not assign broadly to unaffected devices. Check the current Microsoft guidance
before deployment; a subsequent update may supersede this temporary workaround.

## Files and requirements

- [Detection](Detect-HotPatchTableSize.ps1): reads registry/CIM, changes no managed configuration.
- [Remediation](Remediate-HotPatchTableSize.ps1): backs up, applies and verifies; no automatic restart.
- [Detection tests](tests/Detect-HotPatchTableSize.Tests.ps1) and
  [remediation tests](tests/Remediate-HotPatchTableSize.Tests.ps1): mocked registry/CIM;
  filesystem writes restricted to Pester TestDrive.
- [Analyzer settings](PSScriptAnalyzerSettings.psd1) and
  [repository CI](../../../../.github/workflows/pester.yml): dedicated Windows PowerShell 5.1/PowerShell 7 matrix.

Execution requires **64-bit Windows PowerShell 5.1 or 64-bit PowerShell 7 on
Windows**. Both scripts accept SYSTEM directly; manual execution requires an
elevated administrator token, not just membership in the Administrators group.
Remediation also needs permission to write these registry locations.
The Memory Management key must already exist;
read/access errors are not treated as a missing value.
The standalone scripts need no modules, network access or package installation.

## Output, logs and exit codes

Both entrypoints write one status line to the success/output stream. Native
`WhatIf`/confirmation messages can additionally appear in the host UI.

| Script | Code | Meaning |
|---|---|---|
| Detection | 0 | DWORD >= 8192, or explicitly configured exemption/not-applicable |
| Detection | 1 | Missing value (default) or DWORD < 8192; remediation needed |
| Detection | 2 | Inspection/logging error, wrong value type, invalid marker or unsupported host |
| Remediation | 0 | Verified threshold, already compliant, or explicitly reported preview/operator skip |
| Remediation | 1 | Error, including backup, verification or logging failure |

Intune triggers remediation only for detection exit **1**. Exit 2 intentionally
does not authorize a write after an access error or unexpected state. Preview/
operator skip exit 0 does **not** claim a change was applied.

Default logs, appended as UTF-8 without BOM in CMTrace format:

- `%ProgramData%\Microsoft\IntuneManagementExtension\Logs\Detect-HotPatchTableSize.log`
- `%ProgramData%\Microsoft\IntuneManagementExtension\Logs\Remediate-HotPatchTableSize.log`

Use `-LogDirectory` to override. Logging creates its directory, including during
`-WhatIf`; detection is configuration-read-only, not filesystem-write-free.
Startup logging failure prevents registry mutation. A later log failure returns
an error even if the registry was already changed; inspect configuration and
backup before retrying. No silent logging fallback or automatic rollback.

Detection parameters, preserving the original defaults:

| Parameter | Default | Meaning |
|---|---|---|
| `TreatMissingAsNonCompliant` | `$true` | A missing value needs remediation |
| `RequireHotpatchEnrollment` | `$false` (switch omitted) | Optionally require effective `AllowRebootlessUpdates` DWORD 1 |

The optional enrollment check is not a KB/affected-device check. For Intune,
which does not supply these command-line arguments, edit the uploaded detection
script's parameter defaults deliberately if you need different behavior.

## Backup, restart and rollback

Before any target write, remediation persists and reads back:

`HKLM\SOFTWARE\HotPatchTableSizeRemediation`

- `PreviousValue` (REG_SZ): first original DWORD in hex, or `NotSet`.
  A valid original baseline is preserved on subsequent drift remediation.
- `RemediatedAtUtc` (REG_SZ): UTC round-trip timestamp of the **change attempt**,
  recorded before writing the target. Compatible original-package `...Z`
  timestamps are accepted.

The timestamp is deliberately conservative, not proof of a successful write.
On a compliant DWORD, detection compares it to `LastBootUpTime` and reports
`REBOOT PENDING` until a later boot. Without a marker, detection checks only the
registry threshold; it cannot establish restart history or kernel activation.
Even exit 0 while a restart is pending means **registry compliance only**.
Application success must be verified after restarting through your normal
restart process.

Marker failures stop before target mutation. A partial/invalid marker is an
error requiring review, not permission to overwrite the rollback evidence.
A target-write/verification failure can leave a valid pre-change marker; a
partially applied change is never automatically rolled back.

For an approved **manual rollback**, pause this remediation assignment first.
From 64-bit elevated PowerShell or Registry Editor:

1. Inspect the CMTrace log, current DWORD and marker; confirm the baseline still
   applies and no policy/administrator has intentionally changed the value.
2. If `PreviousValue` is `NotSet`, remove only `HotPatchTableSize` from the Memory
   Management key. Otherwise restore that hex value as **REG_DWORD**, not string.
3. Verify the restored value/type (or absence), then remove only the
   `HotPatchTableSizeRemediation` marker key after retaining any required evidence.
4. Restart through the approved process and verify applications.

Never delete the Memory Management key. Do not guess missing/corrupt backup data.
Restoring the old value can reintroduce the original problem; investigate with
Microsoft Support if the documented workaround does not resolve it. Uninstalling
an update is not an unconditional fallback recommended by this package.

The pre-write reread avoids lowering a higher DWORD already observed at that
point. Registry reads/writes and marker operations are **not atomic** against
concurrent GPO/MDM/admin changes. Remove conflicting policy rather than relying
on this package to win a race. Logs are append-only with no built-in rotation.

## Intune deployment

Use **Devices > Scripts and remediations > Remediations > Create**.

| Setting | Value |
|---|---|
| Detection script | `Detect-HotPatchTableSize.ps1` |
| Remediation script | `Remediate-HotPatchTableSize.ps1` |
| Run using logged-on credentials | **No (SYSTEM)** |
| Run in 64-bit PowerShell | **Yes** |
| Signature policy | Follow your organization policy; supplied files are unsigned |
| Assignment | Explicitly approved affected-device pilot, then controlled rollout |
| Schedule | Organization-approved; check conflicts before periodic enforcement |

Inspect pre-/post-remediation output, coordinate the restart separately, and
verify affected apps after restart. Detection/remediation do not reboot, change
Intune assignments or change a power state.

## Safe local validation

Use existing Pester >= 5.5 and PSScriptAnalyzer. Install missing tooling only
through your approved process; do not bypass publisher verification.

```powershell
Import-Module Pester -MinimumVersion 5.5.0
Import-Module PSScriptAnalyzer
Get-ChildItem .\*.ps1 | ForEach-Object {
    Invoke-ScriptAnalyzer -Path $_.FullName -Settings .\PSScriptAnalyzerSettings.psd1
}
Invoke-Pester -Path .\tests -Output Detailed
```

Run in both hosts. Windows PowerShell 5.1 may require explicit manifest paths
for already installed modern modules; do not inadvertently use bundled Pester 3.
Tests require no elevation and never write real registry state or restart.
Security-principal checks are mocked, so the suite runs as a standard user.
CI uses isolated hosted Windows runners, not your managed devices.

Offline tests are mocked; the separately observed live no-change run is not proof
of a production Intune deployment, live write/rollback or application recovery.
Running either actual script outside tests is a separate
operator decision; obtain approval before live remediation.

## Public reference

- [Microsoft: November 10, 2026 - Hotpatch KB5132043, known issue and workaround](https://support.microsoft.com/en-au/servicing/os/hotpatch/windows-11/2026/november-kb5132043-windows-11-24h2-25h2-26h2-security-update)

Provided as-is, without warranty. No internal-only source or tenant data is needed.
The owner approved redistribution of the supplied AI-generated draft and its
reviewed implementation. No downloaded package or private run output is included.
See the [repository disclaimer](../../../../DISCLAIMER.md).
