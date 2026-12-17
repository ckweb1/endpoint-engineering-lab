# Repository Changelog

## 2026-12-17

- Added a manual Microsoft 365 Apps activation troubleshooting sample with
  current-user/session process checks, explicit failure handling, reversible
  cache operations and CMTrace logging. Added non-invasive Pester tests and
  PowerShell 5.1/7 CI; live repair and activation recovery remain unverified.
- Added local preparation for one-time user-context Win32/on-demand Remediations
  deployment with standalone exports, shared completion state and no forced
  application closure. Actual Intune delivery remains unverified.

## 2026-12-01

- Added the owner-approved HotPatchTableSize lab workaround with CMTrace logging,
  explicit admin/SYSTEM checks, pre-change backup, preview and 49 mocked tests
  in each PowerShell host. Live validation covers the already-compliant path
  only; actual write/rollback and app recovery remain unverified.
- Reworked the remediation catalog to distinguish support intent from validation
  evidence, with direct package links and deployment/rollback boundaries.
- Fixed explicit managed-device selection in additive mode by completing identity
  resolution before validating selection or creating the target group.
  Added regression coverage for valid and ineligible selections.

## 2026-11-30

- Verified group deletion using the exact resource's HTTP 404 response instead
  of assuming a filtered collection returns an empty result.
- Accepted existing SDK delegated access-token sessions with required identity
  metadata/scopes, without reconnecting or permitting unattended delegated use.
- Added opt-in owned lifecycle reconciliation, exact managed-device selection,
  guarded attribute updates/null clearing, primary-user projection, static
  status and per-device groups, stable-ID renaming, and created-group deletion.
  Added locked persistent state, mutation journals/removal limits, certificate
  and managed-identity unattended modes, and mocked lifecycle tests/examples.
- Added opt-in extensionAttribute1-15 marking to primary-user device grouping:
  fixed values, linked Autopilot group tags or exact tag mappings. Preserved
  group-only operation, rejected occupied attributes, and added mocked
  preview/concurrency/readback tests and backup/rollback guidance.
- Fixed source-group URL interpolation exposed by the new offline execution
  tests; included the primary-user tests in CI.
- Imported owner-approved Cloud PKI leaf revocation and published S/MIME
  certificate cleanup, Autopilot PAW tagging and AutoAcceptSsoPermission samples.
- Preserved their offline tests, added package safety/rollback documentation and
  isolated unsupported samples from production-validation claims.
- Added `SupportsShouldProcess` and regression cases to the SSO remediation.

## 2026-10-01

- Renamed the repository to `endpoint-engineering-lab`.
- Introduced platform-oriented Windows and macOS areas.
- Moved the PITR project to `windows/pitr` while preserving Git history.
- Established English as canonical documentation language and `de-DE` as a maintained translation.
- Added placeholders and scope definitions for Intune Remediations and Windows 365.
- Defined personal-first dual-remote synchronization.
- Added repository-wide Copilot instructions for safely importing and publishing material from other computers.
- Added a reusable Copilot assessment prompt and bilingual private-computer import guide.
- Added a customer-owned private engagement repository template with security, setup, testing, deployment, and handover guidance.
- Added a tested Intune Remediations package that configures Windows to prefer IPv4 over IPv6 without disabling IPv6.

Topic-specific release history remains with each project, for example [Windows PITR](windows/pitr/CHANGELOG.md).
