---
description: "Inventory and assess scripts from another computer before importing or publishing them"
name: "Assess Private Scripts"
argument-hint: "Add the legacy script folder to the workspace, then run this prompt"
agent: "agent"
---

Inspect additional workspace folders containing legacy scripts without executing or modifying their contents.

Follow the repository instructions in [copilot-instructions.md](../copilot-instructions.md). Inventory plausible original work and assess each candidate for:

- ownership and redistribution rights,
- credentials, customer data, internal references, and environment-specific values,
- current usefulness and technical quality,
- side effects, privilege requirements, and support boundary,
- the appropriate destination in this repository,
- cleanup, documentation, rollback, and tests required before publication.

Exclude downloaded packages, generated artifacts, dependencies, and obvious third-party source from import candidates unless a compatible license and attribution are verified.

Return a prioritized table with these columns: candidate, purpose, ownership status, sensitivity risk, proposed destination, required work, and recommendation. Do not copy, execute, stage, commit, push, or publish any candidate during this assessment.
