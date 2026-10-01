# Security And Data Handling

## Repository Boundary

This private repository may contain customer-specific source and sanitized configuration, but it is not an approved secret store or production-data archive.

## Never Commit

- passwords, access tokens, API keys, certificates, private keys, or recovery codes,
- tenant, user, device, or customer identifiers unless explicitly approved and technically required,
- production exports, logs, screenshots, memory dumps, support bundles, or backups,
- internal URLs or network details that are unnecessary for operating the delivered solution,
- third-party source without verified redistribution rights and required attribution.

Use documented placeholders in examples. Store operational secrets in the customer-approved secret-management service and reference them at runtime through the approved identity mechanism.

## Access

- Grant least-privilege access through customer-controlled groups.
- Avoid direct individual grants where customer groups are available.
- Review administrators, deploy keys, apps, actions, and automation identities regularly.
- Remove delivery-team access according to the agreed handover and retention plan.

## Automation

Pin external actions and dependencies according to customer policy. Workflows must not expose secrets in command lines, logs, artifacts, pull-request output, or error messages. Production deployment requires customer-approved environments and protection rules.

## Reporting

Document the customer-approved private security contact here: `<SECURITY_CONTACT_PROCESS>`.

Do not disclose suspected security issues in public issues, public forks, or external paste services.
