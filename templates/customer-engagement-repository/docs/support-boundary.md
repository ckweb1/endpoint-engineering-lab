# Support Boundary

## Classification

Select exactly one primary classification and remove the others:

- Customer production deliverable
- Customer pilot or proof of concept
- Unsupported lab investigation

## Supported Scope

- Supported operating systems: `<SUPPORTED_OS_VERSIONS>`
- Supported management platforms: `<SUPPORTED_MANAGEMENT_PLATFORMS>`
- Required licenses: `<REQUIRED_LICENSES>`
- Required permissions: `<LEAST_PRIVILEGE_PERMISSIONS>`
- Supported deployment context: `<USER_OR_SYSTEM_CONTEXT>`
- Supported architectures: `<SUPPORTED_ARCHITECTURES>`

## Expected Changes

Document every persistent system, tenant, policy, application, file, registry, profile, or network change made by the solution.

## Exclusions

List scenarios that are untested, unsupported, destructive, undocumented, or outside the engagement scope.

## Rollback

Define:

1. pre-change backup or export,
2. rollback command or procedure,
3. validation after rollback,
4. owner authorized to approve rollback,
5. escalation path when rollback fails.

A state-changing solution is not ready for customer deployment until rollback is testable or the customer has explicitly accepted the documented irreversibility.

## Operational Ownership

- Monitoring owner: `<CUSTOMER_ROLE_OR_TEAM>`
- Incident owner: `<CUSTOMER_ROLE_OR_TEAM>`
- Change approver: `<CUSTOMER_ROLE_OR_TEAM>`
- Delivery escalation: `<DELIVERY_ROLE_OR_TEAM>`
- Support end date: `<YYYY-MM-DD_OR_ONGOING>`

## Known Limitations

Record technical limitations and residual risks. Do not describe experimental behavior as a supported product capability or roadmap commitment.
