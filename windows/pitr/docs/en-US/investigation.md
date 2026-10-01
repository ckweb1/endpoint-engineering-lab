# Windows Point-in-Time Restore Without MDM: An On-Premises Lab Investigation

> **Warning:** This document describes an unsupported experiment using undocumented Windows implementation details. Use only on isolated, disposable lab systems with a verified backup. Registry, scheduled-task, and VSS behavior can change in any Windows update.

## Summary

Windows Point-in-Time Restore (PITR) is documented through the Recovery Configuration Service Provider (CSP). In the investigated On-Premises environment, none of the usual configuration transports was available:

- no MDM service,
- no PITR WMI Bridge class,
- no Recovery node accepted by Windows Configuration Designer,
- and therefore no working provisioning package.

The investigation followed the documented CSP through local provider registration, `PITR.dll`, registry priority sources, the Microsoft `PITRTask`, and VSS. The result is not a supported management channel. It is a reversible PowerShell lab that records what was observed on one Windows build family.

## Test Context

The observations were collected on October 1, 2026:

- Windows build family: `26100`
- ICD: `10.0.26100.9457`
- Pester: `6.1.0`

All paths, CLSIDs, registry names, and behavior are point-in-time implementation details.

## Starting Point

The documented CSP path is:

```text
./Device/Vendor/MSFT/Recovery/PointInTimeRestore
```

It exposes:

```text
EnablePointInTimeRestore
SetMaxDiskUsage
SetRestorePointFrequency
SetRestorePointRetention
```

The initial assumption was that a provisioning package could configure these values without MDM.

## Attempt 1: Windows Configuration Designer

A PowerShell script generated customizations XML and passed it to ICD. ICD rejected the configuration before package creation:

```text
Recovery is not a valid child node for /
```

ICD returned exit code `100`. The operating system implemented the CSP, but this ICD catalog did not expose Recovery as a valid provisioning node.

**Finding:** CSP documentation does not imply Windows Configuration Designer catalog support.

## CSP and WMI Bridge Are Different Layers

A CSP does not use the WMI Bridge. The bridge is an optional local adapter for selected CSP nodes.

![MDM and WMI Bridge architecture](../assets/01-csp-wmi-architecture.png)

No PITR class existed in `root\cimv2\mdm\dmmap` on the tested system.

## Attempt 2: Synthetic WMI Bridge Classes

Two reversible MOF mappings were tested:

```text
MDM_PointInTimeRestore
  -> ./Vendor/MSFT/PointInTimeRestore

MDM_Recovery_PointInTimeRestore
  -> ./Vendor/MSFT/Recovery/PointInTimeRestore
```

Both returned:

```text
0x80041024 (WBEM_E_PROVIDER_NOT_CAPABLE)
```

`DMWmiBridgeProv` validates mappings against its own supported class model. Registering MOF can describe a class, but it cannot add provider capability.

## Local Recovery CSP Provider

Local registration exposed two relevant CLSIDs:

```text
Recovery
{75a51d14-fad5-4455-ad77-6dce0579ebb3}

Deprecated PITR alias
{174652c6-7f4f-4bfe-ae3b-0ded0558e4e0}
```

Both resolved to:

```text
C:\Windows\System32\RemoteRemediationCSP.dll
```

The feature was present locally; the unavailable part was a usable configuration transport.

## A Read-Only Probe of PITR.dll

`C:\Windows\System32\OOBE\PITR.dll` exported:

```text
GetPITRInterface_Internal
GetSettingsInterface_Internal
```

Call-site analysis suggested:

```text
GetPITRInterface_Internal(NULL, 1, out base)
GetSettingsInterface_Internal(base, 2, out settings)
```

Both calls returned `HRESULT 0`. The interfaces were released without invoking undocumented VTable methods. A valid pointer does not establish method signatures, ownership rules, or a safe configuration contract.

## Registry Sources and Priority

The investigation identified:

```text
HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Setup\Recovery\PITR\Settings
```

Base value names:

```text
Active
SnapshotInterval
MaxTimespan
MaxGlobalSize
```

Observed source suffixes:

| Suffix | Likely source | Evidence boundary |
|---|---|---|
| `_Default` | Windows default | Name observed; write path not tested |
| `_DISM` | Image servicing | Name observed; write path not tested |
| `_GPO` | Group Policy | Internal source appears anticipated; no supported GPO path was found |
| `_CSP` | Configuration Service Provider | Runtime behavior validated |
| `_UX` | Settings user experience | Runtime behavior validated |

Only `_CSP` and `_UX` were validated. `_CSP` took precedence over `_UX`, and Settings displayed managed semantics with disabled controls. The `_GPO` string is not evidence of a current feature or future roadmap.

## Registry Values Were Not the Whole System

Windows already provides:

```text
\Microsoft\Windows\Setup\PITRTask
```

Its COM handler is:

```text
{093CB270-C282-4C22-B2EA-7D2BF1C30BBF}
```

implemented by:

```text
C:\Windows\System32\OOBE\PITRTask.dll
```

Runtime observation showed that the task reads settings, coordinates VSS behavior, updates limits, and schedules its next execution.

![Observed PITR configuration model](../assets/02-pitr-configuration-model.png)

## Task Constraints

A normal task start remained queued because of task conditions, including idle requirements. For a controlled lab test, Task Scheduler COM `RunEx` was called with flag `2`:

```powershell
$registeredTask.RunEx($null, 2, 0, $null)
```

Flag `2` is `TASK_RUN_IGNORE_CONSTRAINTS`. This deliberately bypasses task conditions and is exposed only as an explicit lab option.

## Safety Defects Found During Development

An early implementation ran `New-Item -Force` against an existing registry key and removed existing `_UX` values. The script was corrected to create the key only when absent. Baseline data was repaired from the recorded original state.

A second issue was the planned 10 GB VSS limit while current usage was approximately 18.2 GB. Lowering the limit could have deleted snapshots, so the lab used 30 GB (`30720 MB`).

These failures drove the final safeguards:

- preserve the first baseline instead of overwriting it,
- store value existence, type, and data,
- export the complete task XML,
- use `SupportsShouldProcess`,
- separate Restore from Purge,
- emit CMTrace logs,
- and test system-facing behavior through mocks or static contracts.

## Lab Script

`Set-PITR-LocalHack.ps1` provides:

- `Query` - report UX/CSP values, task state, triggers, and VSS storage;
- `Apply` - write `_UX` or `_CSP` values and start the existing Microsoft task;
- `Restore` - restore the captured registry baseline and task XML;
- `Purge` - remove selected UX/CSP values without changing task XML or VSS snapshots.

`-Managed` selects `_CSP`. Without it, the selected level is `_UX`. `-AllSettingLevels` is available for Purge and removes both sets.

## Validation

The non-invasive Pester suite validates syntax, parameter contracts, help, disclaimers, backup behavior, log selection, CMTrace format, and UX/CSP purge scope. It does not change the real registry, task, or VSS state.

```powershell
Invoke-Pester .\windows\pitr\tests\Set-PITR-LocalHack.Tests.ps1 -Output Detailed
```

Validated result: **18 passed, 0 failed**.

## What Was Demonstrated

On the tested build:

1. Recovery CSP was locally implemented.
2. ICD still rejected Recovery as a provisioning node.
3. Synthetic MOF registration could not extend the WMI Bridge provider.
4. PITR used source-qualified registry values.
5. `_CSP` had higher effective priority than `_UX`.
6. The Microsoft PITR task performed essential VSS and scheduling work.
7. A reversible local lab experiment was technically possible.

This does not make the method supported, update-stable, or suitable for broad deployment. A documented MDM path remains the production choice where available.
