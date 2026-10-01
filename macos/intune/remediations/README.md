# macOS Intune Remediations

This area is reserved for tested macOS Intune Remediation packages.

## Package Layout

```text
remediation-name/
  README.md
  detect.sh
  remediate.sh
  tests/
```

Every package must document:

- supported macOS versions and CPU architectures,
- shell and tool dependencies,
- root versus user execution context,
- privacy or Full Disk Access requirements,
- deterministic detection output and exit codes,
- idempotent remediation and rollback,
- file ownership and permission handling.

No placeholder script is included until a real scenario is available.
