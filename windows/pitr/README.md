# Windows Point-in-Time Restore Lab

> [!CAUTION]
> Experimental and unsupported. This repository uses undocumented Windows implementation details and is intended only for isolated, disposable lab systems. Do not use it in production.

A reversible PowerShell lab for investigating Windows Point-in-Time Restore (PITR) without an available MDM, WMI Bridge class, or Windows Configuration Designer catalog node.

![PITR configuration model](docs/assets/02-pitr-configuration-model.png)

## What This Repository Contains

- A guarded PowerShell script for querying, applying, restoring, and purging local PITR settings.
- Non-invasive Pester tests that do not modify the registry, Task Scheduler, VSS, or PITR.
- Canonical English investigation and blog documents with maintained German translations.
- Read-only and reversible research scripts documenting the paths that were evaluated.
- Architecture diagrams and their editable HTML/CSS source.

## Validated Environment

The findings are a point-in-time observation from October 1, 2026:

- Windows build family: `26100`
- Windows Configuration Designer / ICD: `10.0.26100.9457`
- Pester: `6.1.0`

Paths, registry names, CLSIDs, task behavior, and priority levels may change in any Windows update.

## Quick Start

Open an elevated PowerShell session:

```powershell
Set-Location .\windows\pitr\scripts

# Inspect current UX/CSP, task, and VSS state
.\Set-PITR-LocalHack.ps1 -Mode Query

# Apply managed CSP-priority values in a lab
.\Set-PITR-LocalHack.ps1 `
    -Mode Apply `
    -Managed `
    -MaxDiskUsageMB 30720 `
    -RestorePointFrequencyMinutes 1440 `
    -RestorePointRetentionMinutes 4320 `
    -ForceTaskRun `
    -Confirm:$false

# Restore the saved managed baseline
.\Set-PITR-LocalHack.ps1 -Mode Restore -Managed -Confirm:$false

# Remove both UX and CSP values without changing task XML or VSS snapshots
.\Set-PITR-LocalHack.ps1 -Mode Purge -AllSettingLevels -Confirm:$false
```

Before reducing `MaxDiskUsageMB`, inspect current VSS usage. A lower limit can delete existing shadow copies.

Full command help:

```powershell
Get-Help .\windows\pitr\scripts\Set-PITR-LocalHack.ps1 -Full
```

## Tests

The test suite is designed to run unelevated and without modifying the real PITR state:

```powershell
Invoke-Pester .\windows\pitr\tests\Set-PITR-LocalHack.Tests.ps1 -Output Detailed
```

Current result: **18 passed, 0 failed**.

A GitHub Actions workflow for `windows-latest` is included. Enable it only where the private repository is permitted to use GitHub-hosted Windows runners; local Pester remains the required validation path otherwise.

## Repository Layout

```text
scripts/             Lab script intended for direct use
tests/               Non-invasive Pester tests
docs/en-US/           Canonical English investigation and blog
docs/de-DE/           Maintained German translations
docs/assets/          Diagrams and editable source
research/            Failed paths and read-only probes retained for context
```

Generated backups, logs, provisioning packages, and machine-specific output are intentionally excluded from Git.

## Documentation

- [Technical investigation](docs/en-US/investigation.md)
- [English blog draft](docs/en-US/blog.md)
- [German technical investigation](docs/de-DE/investigation.md)
- [German blog draft](docs/de-DE/blog.md)
- [Architecture: CSP and WMI Bridge](docs/assets/01-csp-wmi-architecture.png)
- [Architecture: PITR configuration model](docs/assets/02-pitr-configuration-model.png)

## Scope and Support

This project does not provide a supported On-Premises management channel for PITR. It documents an experiment and the component model observed on one Windows build family. See [DISCLAIMER.md](DISCLAIMER.md) before running any script.

No Microsoft product roadmap or future GPO support should be inferred from internal names found during the investigation.
