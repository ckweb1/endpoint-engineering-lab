# Localization Policy

## Canonical Language

English (`en-US`) is authoritative for repository navigation, technical contracts, script parameters, tests, logs, and machine-readable output.

## Documentation

Use one of these patterns:

```text
README.md
README.de-DE.md
```

or, for larger topics:

```text
docs/
  en-US/
    investigation.md
    blog.md
  de-DE/
    investigation.md
    blog.md
```

Translations must:

- link to or name the canonical English document,
- preserve warnings and support boundaries,
- state the synchronization date,
- avoid introducing technical claims absent from the canonical source.

## PowerShell

Do not localize parameter names, object property names, log fields, event identifiers, or exit-code behavior.

When a script has enough user-facing text to justify localization, use PowerShell localized data:

```text
scripts/
  Set-Example.ps1
  en-US/
    Set-Example.strings.psd1
  de-DE/
    Set-Example.strings.psd1
```

Load resources with `Import-LocalizedData` and provide an English fallback. Keep CMTrace component names and structured values language-neutral.

Localization should be introduced only when it removes real duplication or serves an identified audience; do not add empty resource files preemptively.
