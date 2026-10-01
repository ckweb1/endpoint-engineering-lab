# Scripts

Keep implementation and reusable project scripts in this directory.

## Requirements

- Include comment-based help, prerequisites, examples, and documented exit behavior.
- Parameterize environment-specific values; never hardcode customer identifiers or secrets.
- Use advanced functions or scripts with `SupportsShouldProcess` for state changes.
- Validate inputs before connecting to services or changing state.
- Make repeated execution safe and idempotent where practical.
- Produce structured, actionable errors and customer-approved logging without sensitive values.
- Document rollback and required privilege in the topic README and support boundary.
- Add focused tests under `tests` for every behavior change.

Separate detection/query logic from remediation or deployment logic so read-only validation can run independently.
