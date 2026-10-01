# Customer Endpoint Engineering Project

> Replace this title with a neutral project name after the repository has been created in the customer's approved GitHub or Azure DevOps organization.

## Ownership And Visibility

- Repository owner: `<CUSTOMER_OR_APPROVED_ORGANIZATION>`
- Business owner: `<CUSTOMER_ROLE_OR_TEAM>`
- Technical owner: `<CUSTOMER_ROLE_OR_TEAM>`
- Delivery contact: `<DELIVERY_ROLE_OR_TEAM>`
- Visibility: **Private**
- Data classification: `<APPROVED_CLASSIFICATION>`
- Planned handover date: `<YYYY-MM-DD>`

This repository is intended to be customer-owned from creation. Do not create the working repository under a personal account. If temporary hosting in an approved delivery organization is unavoidable, document authorization, access, retention, and the transfer date before adding customer material.

Private visibility is required but is not sufficient by itself. Customer contracts, employer policy, data residency, retention, audit, and intellectual-property requirements still apply.

## Purpose

Describe the customer outcome and technical scope without adding confidential business context that is unnecessary for operating the solution.

## Repository Layout

```text
.github/               Repository-specific Copilot and workflow configuration
configuration/         Sanitized examples and schemas; no secrets or exports
deployment/            Deployment entry points and rollback procedures
docs/                  Architecture, decisions, operations, and handover
scripts/               Product code and reusable project scripts
tests/                 Non-invasive automated tests
```

## Getting Started

1. Follow [docs/repository-setup.md](docs/repository-setup.md) when creating the working private repository.
2. Read [SECURITY.md](SECURITY.md) and [docs/support-boundary.md](docs/support-boundary.md).
3. Replace every `<PLACEHOLDER>` before customer use.
4. Store secrets in the customer-approved secret-management service, never in Git.
5. Review configuration examples before adapting them to an environment.
6. Run the tests documented in [tests/README.md](tests/README.md).
7. Use the deployment and rollback process in [deployment/README.md](deployment/README.md).

## Support Boundary

Document supported platforms, required permissions, expected side effects, known limitations, and escalation ownership in [docs/support-boundary.md](docs/support-boundary.md). Experimental or undocumented work must be isolated from production deliverables and identified explicitly.

## Validation

Record the exact lint, test, package, and deployment-validation commands for this project. Validation must not modify production systems.

```powershell
# Example only; replace with the project's real test command.
Invoke-Pester .\tests -Output Detailed
```

## Handover

Follow [docs/ownership-and-handover.md](docs/ownership-and-handover.md). Handover is complete only when the customer controls repository ownership, administrator access, secrets, automation identities, documentation, and operational recovery.
