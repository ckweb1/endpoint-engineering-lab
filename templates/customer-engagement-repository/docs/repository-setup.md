# Repository Setup

Create the working repository in the customer's GitHub organization or another organization explicitly approved for the engagement.

## Initial Settings

- [ ] Use a neutral project name approved by the customer.
- [ ] Set visibility to **Private** before the first push.
- [ ] Record the owning organization, customer technical owner, classification, and handover date in `README.md`.
- [ ] Disable or restrict forking according to customer policy.
- [ ] Disable unused repository features such as public discussions, pages, or packages.
- [ ] Configure customer-controlled teams instead of individual access where possible.
- [ ] Review base permissions so organization membership does not grant unintended access.

## Main Branch

- [ ] Set `main` as the default branch.
- [ ] Require pull requests and customer-approved reviewers for production-impacting changes.
- [ ] Require relevant tests and sensitive-data checks.
- [ ] Prevent force pushes and branch deletion.
- [ ] Require conversation resolution and current branches when customer policy requires it.
- [ ] Apply customer rules for signed commits, linear history, or merge methods.

## Security And Automation

- [ ] Enable the customer-approved secret-scanning and dependency features.
- [ ] Restrict Actions to approved sources and pin external actions according to policy.
- [ ] Use customer-controlled environments for deployment approval.
- [ ] Prefer workload identity over long-lived credentials.
- [ ] Configure log and artifact retention according to customer policy.
- [ ] Review installed apps, webhooks, deploy keys, runners, and automation identities.

## Ownership

Copy `.github/CODEOWNERS.example` to `.github/CODEOWNERS` only after replacing the placeholder with a real customer-controlled team. Verify that the team has repository access.

## Before First Customer Content

- [ ] Remove or replace all `<PLACEHOLDER>` values.
- [ ] Confirm that no personal remote is configured for the working repository.
- [ ] Confirm the clone URL belongs to the approved organization.
- [ ] Run a sensitive-data scan on the initial commit.
- [ ] Record the approved repository URL in the engagement system of record.
