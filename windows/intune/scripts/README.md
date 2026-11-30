# Microsoft Intune Administration Scripts

Reviewed Windows and Microsoft Graph administration helpers belong here.

## Available topics

- [Synchronize primary-user devices](sync-primary-user-devices/) - reads users
  from a source Entra ID group, resolves their Intune primary-user devices, and
  additively places the corresponding Entra device objects in a static security
  group.

Each topic must document permissions, side effects, support boundaries, and
non-invasive validation.

## Unsupported, offline-tested samples

- [Cloud PKI certificates](cloud-pki-certificates/) - independent leaf revocation
  and authoritative-directory cleanup, with irreversible-operation warnings.
- [Autopilot PAW marker](autopilot-paw-extension-attribute/) - exact group-tag
  selection and guarded Entra `extensionAttribute1` updates; not device hardening.
