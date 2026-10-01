# Security and Safety

## Scope

This repository contains endpoint engineering samples and unsupported lab investigations. Topic-specific security notes take precedence where they are more restrictive.

## Never Commit

- credentials, tokens, certificates, or private keys,
- tenant, customer, user, or device identifiers,
- CLIXML state backups or exported production configuration,
- logs, memory dumps, event logs, or generated provisioning packages,
- screenshots containing environment-specific information.

## Executable Content

Before running any script:

- review the topic README and disclaimer,
- validate the supported OS and management context,
- use a disposable lab device for undocumented behavior,
- run tests before state-changing commands,
- preserve an independent backup and rollback path.

## Reporting

Report security issues privately to the repository owner. Do not include secrets or customer data in issues, pull requests, or logs.
