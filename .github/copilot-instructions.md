# Endpoint Engineering Lab Instructions

## Repository Role

- Treat the personal `origin` remote as the source of record.
- Treat a `microsoft` remote as an optional private mirror; work must remain usable when that remote or account is unavailable.
- Keep platform material in the existing taxonomy: `windows/pitr`, `windows/intune/remediations`, `windows/windows-365`, `macos/intune/remediations`, or `shared`.
- Read the nearest topic README before changing executable content.

## Importing Material From Another Computer

When asked to import, archive, clean up, or publish existing scripts:

1. Inventory candidate files without executing them.
2. Establish that the user owns the material or has permission to redistribute it. Do not import downloaded packages, employer-owned source, or third-party snippets without a compatible license and attribution.
3. Scan for credentials, tokens, certificates, tenant/customer/user/device identifiers, internal URLs, environment-specific paths, logs, exports, and production data. Replace legitimate configuration with documented parameters or examples; do not merely hide sensitive values in Git history.
4. Classify the support boundary as production sample, unsupported lab research, or private-only material. If ownership, sensitivity, or support status is unclear, stop before staging or pushing and ask the user.
5. Place each accepted item in the narrowest existing platform area. Create a new topic directory only when the material has its own scripts, tests, and documentation.
6. Normalize names, paths, help, and examples so they are portable and contain no machine-specific assumptions.
7. Add a concise English README describing purpose, prerequisites, side effects, rollback, support status, and validation. Add German documentation only when it will be maintained according to `LOCALIZATION.md`.
8. Add focused, non-invasive tests before publication. Run the narrowest relevant tests and a repository-wide secret/sensitive-data scan.
9. Show the user the publication assessment and any residual risk before making a public repository or changing repository visibility.

## Engineering Requirements

- Follow `CONTRIBUTING.md`, `SECURITY.md`, `DISCLAIMER.md`, and `LOCALIZATION.md`.
- Keep production samples separate from undocumented experiments and research evidence.
- Use English for code, parameters, object properties, logs, tests, and canonical documentation.
- For state-changing PowerShell, use `SupportsShouldProcess`, explicit validation, actionable errors, and rollback where practical.
- Use CMTrace-compatible logging for Windows management scripts. Never log secrets or environment exports.
- Keep Intune detection read-only and deterministic. Remediation must be idempotent and return meaningful exit codes.
- Tests must not require elevation or alter the test host unless they are explicitly isolated integration tests.
- Prefer small changes and existing repository patterns over new abstractions.

## Validation And Sync

- Never commit generated logs, CLIXML, PPKGs, credentials, tokens, certificates, or machine-specific backups.
- Run `git diff --check`, relevant tests, and documentation-link validation before committing imported material.
- Keep commits scoped by behavior, tests, research, or documentation where practical.
- Push the personal `origin` first. If the optional `microsoft` remote exists, use `tools/Sync-GitRemotes.ps1`; a Microsoft mirror failure must not endanger or block the personal copy.
- Do not change repository visibility, create releases, or publish externally without explicit user approval.
