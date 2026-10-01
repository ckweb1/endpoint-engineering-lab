# Customer Project Instructions

## Ownership And Safety

- Treat this as a customer-owned private repository and follow the customer's approved engineering, security, retention, and data-classification policies.
- Read `README.md`, `SECURITY.md`, and `docs/support-boundary.md` before changing executable content.
- Never add credentials, tokens, certificates, production exports, logs, customer datasets, or unnecessary tenant/user/device identifiers.
- Do not copy code from personal repositories, downloaded packages, or third parties unless ownership, license compatibility, and attribution have been verified.
- Do not change visibility, create public forks, publish releases externally, or transfer ownership without explicit customer approval.

## Engineering

- Keep implementation in `scripts`, sanitized examples in `configuration`, validation in `tests`, deployment logic in `deployment`, and operational knowledge in `docs`.
- Parameterize environment-specific values and resolve secrets at runtime from the customer-approved secret store.
- Use English for code, parameters, structured output, logs, tests, and canonical documentation unless the customer requires another documented standard.
- Make state-changing PowerShell advanced functions or scripts support `ShouldProcess`, validate inputs, provide actionable errors, and document rollback.
- Keep detection and validation read-only. Make remediation and deployment idempotent where practical.
- Add focused, non-invasive tests for behavior changes. Do not run against production unless the user explicitly invokes an approved deployment process.

## Delivery Workflow

- Inspect first and state assumptions, side effects, required permissions, and rollback before implementing a new customer-specific change.
- Keep commits small and avoid mixing customer configuration with reusable generic code.
- Run relevant tests, `git diff --check`, documentation-link validation, and a sensitive-data scan before committing.
- Show residual risks and the proposed diff before deployment or handover.
