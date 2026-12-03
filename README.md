# Endpoint Engineering Lab

> [!CAUTION]
> Experimental and unsupported. Content in this repository may use undocumented platform behavior and is intended only for isolated lab systems unless a topic explicitly states otherwise.

A platform-oriented collection of endpoint engineering investigations, scripts, tests, and documentation for Windows, Microsoft Intune, Windows 365, and macOS.

English is the canonical documentation language. Maintained translations use locale-qualified files or directories such as `README.de-DE.md` and `docs/de-DE/`.

## Areas

| Platform | Area | Status |
|---|---|---|
| Windows | [Point-in-Time Restore](windows/pitr/) | Active lab investigation |
| Windows | [Intune Remediations](windows/intune/remediations/) | Package catalog with separate support and validation boundaries |
| Windows | [Intune administration scripts](windows/intune/scripts/) | Active; Microsoft Graph device-group helper available |
| Windows | [Windows 365](windows/windows-365/) | Structure prepared |
| macOS | [Intune Remediations](macos/intune/remediations/) | Structure prepared |
| Shared | [Cross-platform material](shared/) | Structure prepared |
| Templates | [Customer-owned engagement repository](templates/customer-engagement-repository/) | Ready for adaptation |

## Repository Model

```text
windows/
  pitr/                 Windows PITR investigation, tooling, tests, and docs
  intune/remediations/  Windows detection and remediation packages
  intune/scripts/       Microsoft Graph and Intune administration helpers
  windows-365/          Cloud PC and provisioning investigations
macos/
  intune/remediations/  macOS detection and remediation packages
shared/                 Cross-platform conventions and reusable documentation
.github/workflows/      Optional CI definitions
```

Each topic owns its scripts, tests, research notes, assets, and localized documentation. Generated output, secrets, customer data, logs, and machine-specific backups must never be committed.

## Language and Localization

- `README.md` and `docs/en-US/` are authoritative.
- `README.de-DE.md` and `docs/de-DE/` are maintained German translations.
- Code identifiers, parameters, log schemas, and machine-readable output remain English.
- User-facing PowerShell text may later use `Import-LocalizedData` with `en-US/*.psd1` and `de-DE/*.psd1` resources.
- A translation must link back to its canonical English source and state when it was last synchronized.

See [LOCALIZATION.md](LOCALIZATION.md) for the full policy.

## Quality Bar

Every executable topic should provide:

- an explicit support and safety boundary,
- idempotent or reversible behavior where practical,
- `SupportsShouldProcess` for state-changing PowerShell,
- CMTrace-compatible logging for Windows management scripts,
- tests that avoid changing the test host,
- documented validation scope and known limitations.

## Mirroring

The repository is maintained with separate personal and Microsoft remotes. The personal remote is the long-term source of record; the Microsoft remote is an additional private mirror. The local sync helper pushes personal first so loss of organizational access cannot prevent preservation of the latest work.

```powershell
# Preview both pushes
.\tools\Sync-GitRemotes.ps1 -WhatIf

# Push the current clean branch to personal first, then Microsoft
.\tools\Sync-GitRemotes.ps1
```

The helper never creates commits and refuses to run with uncommitted changes. A failed personal push stops synchronization; a failed Microsoft push becomes a warning after the personal copy is safe.

Both GitHub accounts must already be authenticated with GitHub CLI (`gh auth login`). The helper activates the account matching each remote and leaves the personal account active when synchronization completes.

## Working From Another Computer

Use [Import Scripts From Another Computer](docs/en-US/import-from-private-computer.md) to assess and preserve legacy scripts safely. After adding the legacy folder as an additional VS Code workspace folder, run **Assess Private Scripts** from the Copilot prompt list before copying any files.

## Current Projects

The first complete topic is [Windows PITR](windows/pitr/), an unsupported lab investigation into configuring Point-in-Time Restore without an available MDM, WMI Bridge class, or Windows Configuration Designer catalog node.

[Prefer IPv4 over IPv6](windows/intune/remediations/prefer-ipv4-over-ipv6/) is the first production-oriented Intune Remediations package. It implements the documented Windows prefix-policy preference with non-invasive tests and explicit restart and rollback guidance.

[Synchronize primary-user devices](windows/intune/scripts/sync-primary-user-devices/)
is an additive Microsoft Graph helper that creates or reuses a static Entra ID
device group and adds devices whose Intune primary users belong to a configured
source group.

The [administration scripts](windows/intune/scripts/) also include unsupported,
offline-tested [Cloud PKI certificate operations](windows/intune/scripts/cloud-pki-certificates/)
and [Autopilot PAW tagging](windows/intune/scripts/autopilot-paw-extension-attribute/).
The [Auto-accept SSO permission pair](windows/intune/remediations/auto-accept-sso-permission/)
is a production-oriented sample implementing Microsoft's documented, supported
Windows policy. Its scripts have offline tests; live deployment remains unverified.
Each topic documents prerequisites, side effects, recovery and remaining live
validation requirements.

The [HotPatchTableSize workaround](windows/intune/remediations/hotpatch-table-size/)
is an unsupported KB5132043 lab package tested on PowerShell 5.1/7. Its live
already-compliant path was verified; live writes/rollback, post-restart app
recovery and Intune deployment remain unverified. The
[remediation catalog](windows/intune/remediations/#package-catalog) makes these
differences visible before selecting a package.

## Support

Nothing in this repository constitutes a Microsoft support statement, product commitment, or roadmap. Review [DISCLAIMER.md](DISCLAIMER.md) and the topic-specific safety documentation before using any script.
