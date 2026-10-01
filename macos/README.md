# macOS

macOS endpoint engineering content is isolated from Windows because execution context, shell behavior, packaging, permissions, and management contracts differ substantially.

## Areas

- [Intune Remediations](intune/remediations/) - macOS detection and remediation conventions.

macOS scripts should use POSIX-compatible shell behavior where required, document tested macOS versions and architectures, and explicitly address privacy permissions, root execution, and ownership.
