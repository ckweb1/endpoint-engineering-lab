# Windows Point-in-Time Restore Without MDM? A Journey Through CSP, WMI, the Registry, and a Little Reverse Engineering

Hello, my name is Christian Kielhorn.

Sometimes an investigation begins with a question that sounds simple:

> Can we configure Windows Point-in-Time Restore in a fully On-Premises environment when we have neither MDM nor a suitable local management channel?

My first thought was straightforward: the CSP is documented, so we create a provisioning package and finish in a few minutes.

Spoiler: we did not.

Instead, the small configuration task became a journey through Windows Configuration Designer, the WMI Bridge, local CSP registration, `PITR.dll`, registry priorities, Task Scheduler, and VSS.

This is that journey. It is not a supported solution or production recommendation. It is a technical experiment for an isolated lab.

> **Important:** The method uses undocumented Windows implementation details. It may change in any update. Registry and VSS changes can alter recovery behavior or remove snapshots. Use only on disposable systems with a verified backup.

## The Current and Desired State

The current state was easy to describe:

- Windows build family `26100`,
- no MDM service,
- no desired cloud dependency,
- no PITR class in the WMI Bridge,
- and initially no working provisioning package.

The desired state was equally simple:

- enable PITR in a lab,
- configure frequency and retention,
- define a storage limit,
- keep every change observable and reversible.

Microsoft documents the Recovery CSP at:

```text
./Device/Vendor/MSFT/Recovery/PointInTimeRestore
```

That looked promising.

## Attempt One: Windows Configuration Designer

Without MDM, a provisioning package seemed like the obvious path. A PowerShell script produced customizations XML and passed it to ICD `10.0.26100.9457`.

The result was immediate:

```text
Recovery is not a valid child node for /
```

Exit code `100`. End of attempt one.

The operating system knew the Recovery CSP, but the ICD catalog did not accept it as a provisioning node. Knowing a CSP URI is not enough to make Windows Configuration Designer package it.

## Then WMI?

Many CSP settings are locally reachable through the WMI Bridge in `root\cimv2\mdm\dmmap`. I searched for PITR and found no matching class.

This is where an architectural distinction matters: the CSP does not use the WMI Bridge. The bridge is only an optional local adapter for selected CSP nodes.

![CSP and WMI Bridge architecture](../assets/01-csp-wmi-architecture.png)

A CSP can be present and fully usable through MDM while no local WMI mapping exists.

## Could We Add the Class Ourselves?

It was worth testing.

Two reversible MOF mappings were registered and removed again after the experiment. Both returned:

```text
0x80041024 (WBEM_E_PROVIDER_NOT_CAPABLE)
```

That negative result was valuable. `DMWmiBridgeProv` maintains its own supported mapping model. A MOF file can describe a class, but it cannot teach the provider a new capability.

## Following the Recovery CSP

Local registration led to `RemoteRemediationCSP.dll`. That confirmed the feature itself was installed. The missing part was only an available transport for our environment.

`C:\Windows\System32\OOBE\PITR.dll` then exposed two internal entry points:

```text
GetPITRInterface_Internal
GetSettingsInterface_Internal
```

A read-only probe successfully obtained both interfaces and released them. I deliberately did not invoke unknown VTable methods. With undocumented COM-like interfaces, one incorrect slot or signature can become a memory-corruption problem. Sometimes the responsible reverse-engineering decision is knowing where to stop.

## The Registry Discovery

The turning point was this path:

```text
HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Setup\Recovery\PITR\Settings
```

PITR used four base names and several source suffixes:

```text
Active
SnapshotInterval
MaxTimespan
MaxGlobalSize

_Default
_DISM
_GPO
_CSP
_UX
```

The suffixes strongly suggested a source-priority model. `_CSP` and `_UX` were the two levels we validated.

When both existed, `_CSP` won. Windows Settings displayed the organization-managed message and disabled the controls. That was the first visible indication that we had found the same model Windows was actually using.

`_GPO` is particularly interesting. It suggests that Group Policy was at least considered as an internal source. It does not prove that a supported GPO path exists, and it certainly does not prove a future roadmap.

## Registry Values Were Not Enough

Windows already had a Microsoft task:

```text
\Microsoft\Windows\Setup\PITRTask
```

The task read the settings, interacted with VSS, changed storage limits, and scheduled its next execution.

![Observed PITR configuration model](../assets/02-pitr-configuration-model.png)

The registry described the configuration. The Microsoft task performed the follow-up work.

The first normal start stayed queued because of task conditions. For the controlled test, Task Scheduler COM `RunEx` with `TASK_RUN_IGNORE_CONSTRAINTS` allowed the existing task to run immediately.

## The Mistake That Became a Safety Feature

An early script used:

```powershell
New-Item -Path $settingsPath -Force
```

The key already existed, and the command removed existing `_UX` values in this context.

Not good.

The baseline was repaired from the recorded original state, and the code changed to create the key only when absent. More importantly, that mistake established the rules for the final script:

- capture a baseline before writing,
- never silently overwrite that baseline,
- record whether each value existed,
- preserve registry type and value,
- export the complete task XML,
- provide a tested Restore operation.

Reverse engineering without rollback is not investigation. It is gambling.

## A Second Surprise: VSS Capacity

The initial plan used a 10 GB storage limit. The device already consumed approximately 18.2 GB for shadow copies.

Reducing the limit could have deleted existing snapshots, so the lab used 30 GB instead:

```text
30720 MB
```

After the task ran, the logs confirmed a new snapshot, the updated VSS limit, and a successfully scheduled next execution.

The practical rule is simple: always inspect current VSS usage before reducing a PITR storage limit.

## Turning the Investigation Into a Reversible Script

The individual steps became `Set-PITR-LocalHack.ps1`.

The name is intentionally direct. This is a lab tool, not a supported management product.

It supports:

```text
Query    Report registry, task, trigger, and VSS state
Apply    Write UX or CSP values and start the Microsoft task
Restore  Restore the captured registry and task baseline
Purge    Remove selected UX/CSP values without touching VSS snapshots
```

`-Managed` selects `_CSP`; otherwise the script uses `_UX`. `-AllSettingLevels` removes both during Purge.

The script uses `SupportsShouldProcess`, separate baseline files, CMTrace logging, and explicit warning text.

## Testing the Tool Without Testing on the Machine

The Pester suite validates the contract without changing real PITR state:

```powershell
Invoke-Pester .\windows\pitr\tests\Set-PITR-LocalHack.Tests.ps1 -Output Detailed
```

Current result:

```text
Tests Passed: 18
Tests Failed: 0
```

The tests cover syntax, parameters, disclaimers, backup behavior, logging, and exact UX/CSP purge scope.

## What Worked in the End?

On the tested lab build:

- Recovery CSP was locally implemented.
- ICD still refused to package it.
- WMI Bridge could not be extended with synthetic MOF.
- PITR used registry values qualified by source.
- `_CSP` produced the expected managed priority over `_UX`.
- `PITRTask` created a snapshot, applied the VSS limit, and rescheduled itself.
- The complete experiment could be backed up, restored, purged, logged, and tested.

That is a functioning lab experiment. It is not a newly supported On-Premises management channel.

## What I Took Away

I started by trying to set one documented CSP.

The more useful result was understanding the component boundaries:

- CSP, provisioning, and WMI Bridge are separate layers.
- A present CSP does not guarantee every local adapter.
- PITR is configuration plus operating-system task logic.
- Negative results can eliminate entire classes of bad workarounds.
- Undocumented experiments need backup, rollback, logging, and tests from the beginning.

The planned five minutes became a little more work. At least now we know much more clearly how the pieces fit together.

Happy lab testing.

## Disclaimer

The sample scripts are provided **AS IS**, without warranty of any kind, and are not supported under any Microsoft standard support program or service. The entire risk arising from their use or performance remains with the user. This experiment is intended only for isolated lab systems and must not be interpreted as a supported product configuration or a statement about future Microsoft functionality.
