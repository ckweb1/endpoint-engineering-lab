# Windows Intune Remediations

This area contains paired Windows Intune Remediation packages. Each package
states its validation and support boundary; offline-tested samples must not be
treated as an approved production baseline.

## Package Layout

```text
remediation-name/
  README.md
  Detect.ps1
  Remediate.ps1
  tests/
    remediation-name.Tests.ps1
```

## Contract

- Detection exits `0` when compliant and `1` when remediation is required.
- Unexpected failures use a documented non-compliance result and emit actionable output.
- Remediation is idempotent and safe to rerun.
- Scripts use CMTrace-compatible logging where persistent logs are needed.
- Tests mock device state and never modify the test host.
- The README documents Intune execution context, architecture, timeout, dependencies, and rollback.

## Packages

| Package | Purpose | Tests |
|---|---|---:|
| [Prefer IPv4 over IPv6](prefer-ipv4-over-ipv6/) | Enforces the documented `DisabledComponents` value `0x20` without disabling IPv6 | 15 |

## Unsupported, offline-tested samples

- [Auto-accept SSO permission](auto-accept-sso-permission/) - enforces the requested
  DWORD/type with CMTrace logging, readback and remediation preview. Actual
  Windows SSO behavior and deployment remain subject to lab validation.
