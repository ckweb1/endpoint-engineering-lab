# Commercial Windows 10 ESU - Intune Win32 deployment

An independent implementation of Microsoft's documented commercial ESU
activation procedure, not a consumer-ESU enrollment tool. The Windows licensing
procedure is supported by Microsoft; these repository scripts are samples, not
a Microsoft-supported product. See the [repository disclaimer](../../../../DISCLAIMER.md).

## Files and validation boundary

| File | Purpose |
| --- | --- |
| [Install-Windows10Esu.ps1](Install-Windows10Esu.ps1) | Guarded, idempotent installation and online activation |
| [Detect-Windows10Esu.ps1](Detect-Windows10Esu.ps1) | Standalone custom Intune Win32 detection script |
| [Windows10Esu.psm1](Windows10Esu.psm1) | Shared local CIM, validation, deployment and CMTrace helpers |
| [EsuDeployment.json](EsuDeployment.json) | Public, explicit required years; example selects years 1 and 2 |
| [EsuKeys.example.json](EsuKeys.example.json) | Invalid placeholders only; create the real file outside Git |
| [Tests](tests/Windows10Esu.Tests.ps1) | Mocked licensing and prerequisites; no host activation |

PowerShell 5.1 and 7 are validation targets. Offline tests do not prove real
ESU activation, Intune delivery, MAK entitlement, or receipt of security updates.
No live activation was performed during development.

## Prerequisites

- Commercial Windows 10 22H2, build 19045, UBR at least 6456
  ([KB5066791](https://support.microsoft.com/help/5066791) or later).
- [KB5072653](https://support.microsoft.com/help/5072653) installed **after**
  that cumulative update, with its required restart completed.
  Pending CBS/Windows Update restart markers block licensing changes.
- This sample requires KB5072653 to be visible through
  `Win32_QuickFixEngineering`. If the inventory omits it, the script deliberately
  blocks; investigate servicing evidence rather than bypassing the check.
  Current patch level and package presence do not prove installation order.
- Pro, Enterprise or Education editions listed in the module; Windows Home,
  Windows 11, Server, LTSC/LTSB and multi-session/other editions are not targeted
  by this sample. Narrow Intune assignments and requirements accordingly.
- 64-bit Windows PowerShell 5.1 or 64-bit PowerShell 7, SYSTEM or an elevated
  administrator. No self-elevation or silent 32-bit relaunch.
- Correct, purchased commercial ESU MAKs for every selected year and access
  to the activation endpoints in the
  [Microsoft procedure](https://learn.microsoft.com/en-us/windows/whats-new/enable-extended-security-updates).
  Entitlement and any prior-year purchase requirements must be reviewed separately.

The script does not install prerequisite updates, reboot, enroll consumer ESU,
disable security controls, or work around licensing.

## Private configuration and packaging

1. Copy the installer, module and deployment JSON to a **private staging folder
   outside this public repository and outside synchronized folders**.
2. Select the required years explicitly in `EsuDeployment.json` (unique integers
   from 1 to 3). The shipped example selects `[1, 2]`; it is not an entitlement
   statement or an automatic date-based selection. Detection requires **all**
   selected years to be licensed, not just year 1.
3. Use the example's structure to create `EsuKeys.private.json` in that staging
   folder. Replace placeholders locally with the matching purchased MAKs.
   Never paste keys into chat, Git, tickets, logs, command lines or transcripts.
4. Restrict the key file's owner and permissions to SYSTEM, local Administrators,
   or the executing identity. No other allow ACEs are accepted, including
   inherited ones. For a SYSTEM deployment the executing identity is SYSTEM;
   a build user's read ACE is therefore not accepted on the client.
   Restrict the staging folder too. The script validates but does not silently
   repair the private key file's ACL.
5. Package only those four files using the Microsoft Win32 Content Prep Tool.
   Keep the resulting `.intunewin` private; do not package tests or development
   folders. Validate the extracted key-file ACL on an isolated pilot.
6. Upload the standalone detection script separately to Intune.

There is deliberately no command-line `-ProductKey` parameter. Installation
passes the MAK directly to `SoftwareLicensingService.InstallProductKey` through
local CIM, not through a child process command line. The key must still exist
in plaintext in the private package, extracted cache, process memory and Windows
licensing components. Intune packaging is **not** a vault against endpoint
administrators/SYSTEM, and ACLs are not encryption. Review deployment RBAC,
content access, disk encryption and cache retention.

The private key file is never copied into the permanent deployment directory.
The installer does not erase the supplied file: it may be managed by Intune or
needed for a retry. Clean up the private staging/cache material according to
your organization's supported retention process after verifying deployment.
`.gitignore` is an accidental-commit guard, not a secret-protection mechanism.

## Intune configuration

Install behavior: **System**. Use explicit Windows 10 22H2/edition requirements
and an approved pilot group. Do not assign to all Windows devices.

For a 32-bit Intune launcher on x64 Windows, use the native 64-bit host:

```text
%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File ".\Install-Windows10Esu.ps1" -KeyFile ".\EsuKeys.private.json"
```

From an already 64-bit process use `System32` instead of `Sysnative`. Use a
trusted signing policy instead of `Bypass` where required by your organization;
no system execution-policy setting is changed. PowerShell 7 is optional, not
downloaded or installed by this package.

Detection: upload `Detect-Windows10Esu.ps1`, run as **64-bit**, do not run as the
logged-on user. The standalone script imports the installed protected module
and reads the installed public years configuration from:

```text
%ProgramData%\EndpointEngineeringLab\Windows10Esu
```

No separate key is needed for detection. Installation copies only that module
and public JSON, verifies their SHA256 hashes, and restricts their ACLs to
SYSTEM and Administrators. A custom installation directory must have the leaf
name `Windows10Esu`; customize detection identically if relocating.

Allow a 30-minute Intune installation timeout. There are no fixed 30/120-second
blind sleeps: key visibility and licensed state are polled every two seconds
for up to 60 seconds each, and each CIM method has a 60-second operation timeout.
Provider/management infrastructure failures can still require an Intune timeout.

| Operation | Exit / output contract |
| --- | --- |
| Install | `0` only after all selected IDs are verified licensed; `1` on failure |
| Explicit `-WhatIf` or declined `-Confirm` | `0`, explicitly marked preview; no deployment/license changes, local logging and reads only |
| Detection | `0` **and** one stdout success line only when every selected ID is licensed |
| Missing deployment / unlicensed selected year | `1`, no stdout success |
| Detection operational error | `2`, stderr, no stdout success |

Intune Win32 interprets nonzero detection as not installed; exit `2` does **not**
prevent a retry/installation as an Intune Remediations error might. The
installer independently rechecks prerequisites before any licensing change.

Automatic uninstall is intentionally not implemented. If Intune requires an
uninstall command, use an explicit failing command rather than a false success:

```text
powershell.exe -NoProfile -NonInteractive -Command "Write-Error 'Automatic ESU license removal is not supported; follow the reviewed rollback procedure.'; exit 1"
```

Do not advertise user self-service uninstall. See rollback below.

## Behavior, side effects and recovery

- An already licensed selected activation ID is left alone, even if its key
  differs from the supplied key. An installed but unlicensed selected product
  is activated using its existing key, not blindly replaced. Key rotation and
  recovery from a revoked/wrong installed key require a separate reviewed change.
- A missing key is installed, then checked against the exact selected ESU
  activation ID and supplied key suffix **together**. The suffix alone never
  establishes compliance. All final checks use the exact activation IDs.
- Input syntax cannot prove a MAK belongs to the selected year or even to ESU.
  Verify that mapping against your licensing portal before deployment. A
  mistakenly supplied non-ESU key can affect other licensing when installed;
  later verification can detect the mismatch but cannot undo that installation.
- CIM return values and refreshed licensing state must both indicate success.
  No localized `slmgr` dialogs or output strings are used. Provider exceptions
  are reduced to safe error codes rather than potentially echoing a key.
- Failures stop subsequent years. Earlier successful installations/activations
  remain, consume applicable MAK activations and are not automatically undone.
  A retry skips already licensed years. Logging/copy failures are failures, not
  success; a failure after licensing changed does not revert that change.
- There is no automatic backup of existing keys, no global key removal and no
  automatic `slmgr /upk`, rearm, reboot or registry-key clearing.

Before rollout, keep a **private** change record of previous licensing state and
a supported restoration path. For rollback first remove/disable the enforcing
assignment. Have the licensing administrator review any product removal using
the **exact ESU activation ID** and Microsoft's supported licensing tools;
never remove the base Windows key accidentally. Removal does not refund MAK
counts or entitlements, and may stop ESU updates. Restore previous licensing
only from an independently secured source.

Removing the installed module/JSON only removes this package's detection
metadata, not ESU licensing. Do not present metadata cleanup as license rollback.

## Logging and troubleshooting

UTF-8/no-BOM, UTC CMTrace append logs:

```text
%ProgramData%\Microsoft\IntuneManagementExtension\Logs\Install-Windows10Esu.log
%ProgramData%\Microsoft\IntuneManagementExtension\Logs\Detect-Windows10Esu.log
```

Use `-LogDirectory` for a controlled alternate location. No MAK, key suffix,
installation ID, device export or provider exception text is intentionally
logged. Do not upload logs to this repository.

| Code / symptom | Action |
| --- | --- |
| `ESU_REQUIRES_*` | Correct OS, edition, patch level, host bitness or elevation |
| `ESU_KB5072653_NOT_CONFIRMED` | Verify servicing, installation order and restart; investigate QFE inventory |
| `ESU_RESTART_REQUIRED` | Complete the pending servicing restart through your approved maintenance process |
| `ESU_*CONFIGURATION`, `ESU_*YEARS` | Correct the public JSON schema and selected years |
| `ESU_*KEY*`, `ESU_INVALID_PRIVATE_FILE` | Verify private file structure, matching commercial MAKs and restricted ACLs; never send keys in diagnostics |
| `ESU_LICENSING_METHOD_*` | Check activation connectivity, entitlement and licensing health locally; no raw provider errors are exported |
| `ESU_LICENSE_VERIFICATION_TIMEOUT` | Investigate licensing state and activation; do not assume success or add blind sleeps |
| `ESU_*DEPLOYMENT*`, `ESU_UNSAFE_INSTALL_*` | Check the protected destination and filesystem permissions |
| `ESU_OPERATION_FAILED` | Safe generic failure; inspect prerequisites and local platform health without exporting secrets |

## Validation and provenance

Run non-invasive tests in both PowerShell hosts:

```powershell
Import-Module Pester -MinimumVersion 5.0
Invoke-Pester .\tests\Windows10Esu.Tests.ps1 -Output Detailed
```

The 33 tests mock OS/registry/licensing calls and use temporary files. They require
no elevation or actual keys. Do not run installation on this development PC.
Use `-WhatIf` only on an appropriate, authorized test device with a private
configuration; preview still validates prerequisites and logs.

Official references:

- [Enable commercial Windows 10 ESU](https://learn.microsoft.com/en-us/windows/whats-new/enable-extended-security-updates)
- [InstallProductKey CIM/WMI method](https://learn.microsoft.com/en-us/previous-versions/windows/desktop/sppwmi/installproductkey-softwarelicensingservice)
- [Activate CIM/WMI method](https://learn.microsoft.com/en-us/previous-versions/windows/desktop/sppwmi/activate-softwarelicensingproduct)

The requested upstream script was reviewed at
[`caf0c07750b0be066d13150dec311e3570902555`](https://github.com/mrbodean/Technet/blob/caf0c07750b0be066d13150dec311e3570902555/Intune%20Win32%20App%20Source/Win10-ESU/Win10ESU-install.ps1).
Its repository MIT license and file-specific sample terms differ. With the
owner's approval this package was independently implemented from the documented
Windows interfaces; no upstream implementation or license header was copied.
This is not a relicensing of the upstream script.
