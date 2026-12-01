# Contributing

This repository contains endpoint engineering samples and unsupported lab investigations. Contributions must preserve each topic's support boundary.

## Requirements

- Keep production and research artifacts separated.
- Do not add tenant, customer, user, device, snapshot, or credential data.
- Do not commit generated PPKGs, logs, or CLIXML baselines.
- Preserve `SupportsShouldProcess`, rollback, and CMTrace behavior in Windows PowerShell projects.
- Add or update Pester tests for every behavior change.
- Do not invoke undocumented native interface methods without a separately reviewed safety design.

## Validation

Run before submitting a change:

```powershell
Invoke-Pester .\windows\pitr\tests\Set-PITR-LocalHack.Tests.ps1 -Output Detailed
Invoke-Pester .\windows\intune\remediations\prefer-ipv4-over-ipv6\tests -Output Detailed
```

All tests must pass without elevation and without changing the host PITR state.

For the [HotPatchTableSize package](windows/intune/remediations/hotpatch-table-size/),
run its `tests` directory in both 64-bit Windows PowerShell 5.1 and PowerShell 7,
and lint the topic-root scripts with its PSScriptAnalyzer settings. The dedicated
CI matrix covers these hosts without running a real remediation.

## Commit Scope

Prefer small commits that separate:

- behavior changes,
- tests,
- research notes,
- documentation and assets.
