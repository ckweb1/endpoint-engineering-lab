# Deployment And Rollback

Deployment must use customer-controlled identities, environments, approvals, and secret stores.

## Preflight

- Confirm approved change record and maintenance window.
- Confirm target scope, exclusions, required permissions, and current backups.
- Run tests and read-only validation.
- Review the exact planned change or `WhatIf` output.
- Confirm rollback owner and escalation availability.

## Deployment

Document the exact approved command or workflow, expected duration, observable progress, success criteria, and safe retry behavior. Avoid workstation-bound manual steps where a customer-controlled workflow is available.

## Verification

Verify functional outcome, policy/application state, monitoring, and absence of unintended scope changes. Store operational evidence only in the customer-approved system, not automatically in Git.

## Rollback

Document the exact rollback trigger, command or workflow, validation, and escalation path. Test rollback in an isolated environment before production deployment whenever practical.

## Automation Boundary

Do not add an active production workflow to the template. Create workflows only after the customer has approved runners, environments, branch protections, identities, action sources, and artifact retention.
