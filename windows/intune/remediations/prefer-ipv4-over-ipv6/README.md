# Prefer IPv4 Over IPv6

An Intune Remediations package that configures Windows to prefer IPv4 over IPv6 in default prefix policy by setting `DisabledComponents` to decimal `32` (`0x20`). It does **not** disable or unbind IPv6.

Microsoft recommends preferring IPv4 over IPv6 instead of disabling IPv6 when that network behavior is required. See [Configure IPv6 for advanced users](https://learn.microsoft.com/en-us/troubleshoot/windows-server/networking/configure-ipv6-in-windows).

## Support Boundary

This package implements a documented Windows registry configuration. Validate application, identity, VPN, DirectAccess, clustering, and network behavior in a representative pilot before broad deployment.

The package enforces the exact value `0x20`. It therefore replaces any existing `DisabledComponents` bitmask, including settings that disable IPv6 interfaces or transition technologies. Do not deploy it where another policy owns that value or where additional bits are intentional.

A Windows restart is required before the prefix-policy change takes effect. The remediation does not restart devices automatically.

## Package Contents

```text
prefer-ipv4-over-ipv6/
  README.md
  Detect.ps1
  Remediate.ps1
  tests/
    prefer-ipv4-over-ipv6.Tests.ps1
```

The scripts are an independent generic implementation of the documented setting. Source signatures, PAW identifiers, role-scope tags, assignments, groups, and deployment metadata are not included.

## Detection Contract

`Detect.ps1` reads:

```text
HKLM\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters
  DisabledComponents (REG_DWORD)
```

| State | Output | Exit code |
|---|---|---:|
| Value is exactly `0x20` | Compliant | `0` |
| Value is absent or different | Non-compliant | `1` |
| Registry read fails | Detection error | `1` |

Detection is read-only and does not create log files.

## Remediation Contract

`Remediate.ps1`:

1. reads the current value,
2. exits successfully without writing when it is already `0x20`,
3. writes `DisabledComponents` as `REG_DWORD` `0x20`,
4. reads the value again and fails if verification does not match,
5. reports that a restart is required.

The script supports `WhatIf` for local review and writes CMTrace-compatible operational entries. Log-directory priority is:

1. `%SystemRoot%\CCM\Logs`
2. `%SystemRoot%\Logs`
3. `%ProgramData%\Microsoft\IntuneManagementExtension\Logs`
4. `%ProgramData%\Microsoft Scout\Logs`

Logging failure does not hide the Intune result or change the registry outcome.

## Recommended Intune Settings

| Setting | Value |
|---|---|
| Run this script using the logged-on credentials | No |
| Enforce script signature check | No, unless the published scripts are signed by your trusted signing process |
| Run script in 64-bit PowerShell | Yes |
| Assignment | Start with a controlled device pilot group |
| Schedule | Daily is normally sufficient; choose according to configuration-drift requirements |

Upload `Detect.ps1` as the detection script and `Remediate.ps1` as the remediation script. Do not upload the test helper mode or source `.txt` files separately; `-TestMode` is inert unless explicitly supplied and exists only for non-invasive Pester loading.

## Deployment

Before assignment:

1. inventory existing `DisabledComponents` values and ownership,
2. exclude devices where another policy intentionally uses a different bitmask,
3. agree on restart communication and timing,
4. run the Pester suite,
5. test detection, remediation, restart, and post-restart network behavior on a pilot device.

The package does not schedule or force a restart. Use the customer's established restart-management process.

## Rollback

Removing the Intune assignment does not revert the registry value.

For devices that had no prior `DisabledComponents` policy, remove the value and restart Windows to return to the default preference:

```powershell
Remove-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters' -Name 'DisabledComponents'
```

If a different value existed before deployment, restore that approved DWORD instead. Do not remove or set the value to `0` without confirming ownership and the previous desired state. Validate the restored value and network behavior after restart.

## Tests

Run from the repository root:

```powershell
Invoke-Pester .\windows\intune\remediations\prefer-ipv4-over-ipv6\tests -Output Detailed
```

Tests parse both scripts and mock all registry writes, reads, and logging. They require neither elevation nor changes to the test host.
