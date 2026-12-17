# Microsoft Intune Administration Scripts

Reviewed Windows and Microsoft Graph administration helpers belong here.

## Available topics

- [Commercial Windows 10 ESU](windows10-esu/) - Intune Win32 installation and
  exact-activation-ID detection, using a private MAK file, guarded CIM calls and
  CMTrace logs. Offline-tested sample implementing documented Windows licensing;
  live activation and Intune delivery require pilot validation.
- [Synchronize primary-user devices](sync-primary-user-devices/) - reads users
  from a source Entra ID group, resolves their Intune primary-user devices, and
  additively places the corresponding Entra device objects in a static security
  group.

Each topic must document permissions, side effects, support boundaries, and
non-invasive validation.

## Unsupported, offline-tested samples

- [Microsoft 365 Apps activation troubleshooting](m365-activation/) - manual
  diagnostics plus one-time user-context Win32/on-demand Remediations entrypoints
  with reversible cache operations. Deployment defers while applications run;
  live Office repair and Intune delivery remain unverified.
- [Cloud PKI certificates](cloud-pki-certificates/) - independent leaf revocation
  and authoritative-directory cleanup, with irreversible-operation warnings.
- [Autopilot PAW marker](autopilot-paw-extension-attribute/) - exact group-tag
  selection and guarded Entra `extensionAttribute1` updates; not device hardening.
