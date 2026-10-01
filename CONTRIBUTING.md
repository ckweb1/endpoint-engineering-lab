# Contributing

This repository documents an unsupported Windows lab experiment. Contributions must preserve that boundary.

## Requirements

- Keep production and research artifacts separated.
- Do not add tenant, customer, user, device, snapshot, or credential data.
- Do not commit generated PPKGs, logs, or CLIXML baselines.
- Preserve `SupportsShouldProcess`, rollback, and CMTrace behavior.
- Add or update Pester tests for every behavior change.
- Do not invoke undocumented native interface methods without a separately reviewed safety design.

## Validation

Run before submitting a change:

```powershell
Invoke-Pester .\tests\Set-PITR-LocalHack.Tests.ps1 -Output Detailed
```

All tests must pass without elevation and without changing the host PITR state.

## Commit Scope

Prefer small commits that separate:

- behavior changes,
- tests,
- research notes,
- documentation and assets.
