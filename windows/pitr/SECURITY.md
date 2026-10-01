# Security and Safety

## Supported Scope

This project is an unsupported lab experiment. It is not intended for production deployment.

## Before Running

- Use a disposable Windows lab device.
- Create and verify a separate system backup.
- Inspect current VSS usage before changing storage limits.
- Run `Query` before `Apply`.
- Preserve the generated CLIXML baseline outside the repository.
- Review the script and use `-WhatIf` where applicable.

## Sensitive Artifacts

Do not commit:

- CLIXML baseline backups,
- logs containing user, device, or snapshot identifiers,
- generated PPKG files,
- exported task XML from a real device,
- credentials, tokens, tenant data, or environment-specific screenshots.

The repository `.gitignore` excludes the common generated artifacts, but every commit must still be reviewed manually.

## Reporting

For a security issue in the sample code, use a private repository issue or contact the repository owner directly. Do not include credentials, tokens, or customer data.
