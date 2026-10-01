# Windows Intune Remediations

This area is reserved for production-quality Windows Intune Remediation packages.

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

No sample package is added until a real scenario is implemented and tested.
