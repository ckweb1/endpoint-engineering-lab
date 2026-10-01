# Configuration

Store schemas and sanitized examples here. Do not commit live environment exports or values copied from customer portals.

## Rules

- Use `*.example.*` for committed examples.
- Use synthetic domains such as `example.invalid` and clearly fake identifiers.
- Resolve secrets at runtime from the customer-approved secret store.
- Validate configuration before making changes.
- Document defaults, allowed values, precedence, and failure behavior.
- Keep local and generated configuration ignored by Git.

`settings.example.json` demonstrates the intended shape only. Adapt it to the project and add schema validation before deployment.
