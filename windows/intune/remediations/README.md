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
- Error codes are package-specific: read the topic contract before interpreting
  exit `1`; some packages use exit `2` to prevent remediation after an inspection
  error. Intune invokes remediation only for detection exit `1`.
- Remediation is idempotent and safe to rerun.
- Scripts use CMTrace-compatible logging where persistent logs are needed.
- Tests mock device state and never modify the test host.
- The README documents Intune execution context, architecture, timeout, dependencies, and rollback.

## Package Catalog

Choose by purpose, then check **support intent** and **validation evidence**
independently. A documented Microsoft workaround is not Microsoft support for
these scripts. Passing mocked tests is not production deployment approval.

| Package | Purpose | Support intent | Validation evidence / remaining boundary |
|---|---|---|---|
| [Prefer IPv4 over IPv6](prefer-ipv4-over-ipv6/) | Prefer IPv4 through `DisabledComponents = 0x20`, without disabling IPv6 | Production-oriented sample; repository disclaimer applies | Non-invasive Pester tests; follow topic restart/rollback guidance and validate your environment |
| [Auto-accept SSO permission](auto-accept-sso-permission/) | Deploy Microsoft's documented SSO consent policy | Production-oriented sample using a supported Windows policy; see topic applicability | Offline tests; effective Windows SSO/consent behavior and deployment unverified |
| [HotPatchTableSize](hotpatch-table-size/) | Temporary KB5132043 workaround, REG_DWORD >= `0x2000` | Unsupported lab workaround | 49 tests in each PowerShell host; live no-change path verified; live writes/rollback, app recovery and Intune deployment unverified |

## Using a package

1. Read its README, applicability and prerequisites; do not infer applicability
   from its folder name or a successful registry check.
2. Select the paired detection/remediation scripts at the topic root, not files
   under `tests/`. Inspect documented exit codes and CMTrace log locations.
3. Use an approved pilot assignment with the documented Intune architecture and
   execution context. Preview is not proof that a change was applied.
4. Arrange any required restart and verify the actual feature/application.
   Keep rollback evidence privately; never upload device logs or backups here.

Each package owns its scripts, tests and safety documentation. Keep unsupported
material labeled rather than moving it into a production category merely
because a no-change run passed.
