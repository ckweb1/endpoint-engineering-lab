# Tests

Tests should provide confidence without requiring production access or changing the test host.

## Test Layers

- Static tests: syntax, formatting, help, metadata, and prohibited patterns.
- Unit tests: behavior with external commands and APIs mocked.
- Contract tests: sanitized request and response shapes using synthetic data.
- Integration tests: isolated non-production environment only, explicitly invoked and documented.

## Requirements

- Default tests must run without elevation and without customer credentials.
- Mock tenant, device, filesystem, registry, network, and deployment side effects.
- Assert idempotence, error behavior, `WhatIf`, logging redaction, and rollback where applicable.
- Never record production responses as fixtures.
- Keep integration tests clearly named and excluded from the default test command.

Document the exact project command here. Example:

```powershell
Invoke-Pester .\tests -Output Detailed
```
