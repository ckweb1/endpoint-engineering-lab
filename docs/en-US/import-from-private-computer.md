# Import Scripts From Another Computer

This workflow preserves original endpoint engineering work in the personal private repository without accidentally importing third-party packages, credentials, customer data, or unsupported code as production guidance.

## Prepare The Private Computer

1. Authenticate Git and GitHub CLI with the personal GitHub account.
2. Clone or update the personal repository:

   ```powershell
   git clone https://github.com/ckweb1/endpoint-engineering-lab.git
   code endpoint-engineering-lab
   ```

   For an existing clone, run `git pull --ff-only origin main` before starting.
3. In VS Code, use **File > Add Folder to Workspace** and add the folder containing the legacy scripts. Keep that folder outside the Git repository so unreviewed files cannot be committed accidentally.
4. Open Copilot Chat, type `/`, and select **Assess Private Scripts** from the repository prompt list.

The prompt inventories the additional workspace folder read-only. It must not execute, modify, copy, stage, commit, or publish candidate files.

## Review The Assessment

Copilot returns a prioritized table covering ownership, sensitivity, technical quality, proposed destination, required cleanup, and recommendation.

Reject or quarantine material when any of these apply:

- ownership or redistribution rights are unclear,
- it originated in a downloaded package or third-party repository,
- it contains credentials, tenant/customer identifiers, internal URLs, production exports, or logs,
- rollback and side effects cannot be explained,
- it depends on private infrastructure that cannot be replaced with documented parameters.

Saving material in this private repository does not make it suitable for public release. Public visibility, releases, and external publication always require a separate explicit decision.

## Import An Approved Candidate

After reviewing the assessment, tell Copilot which named candidate to import. Copilot must follow `.github/copilot-instructions.md` and should:

1. copy only the approved source into the narrowest platform topic,
2. remove machine-specific assumptions and parameterize legitimate configuration,
3. add an English README with prerequisites, side effects, support boundary, validation, and rollback,
4. add focused non-invasive tests,
5. scan the resulting change for secrets and environment data,
6. show the final diff and residual risks before committing.

Do not import an entire legacy directory merely for convenience.

## Validate And Preserve

Run the relevant tests and repository checks before committing. Keep the commit focused on one candidate or closely related script set.

Push the personal repository first:

```powershell
git push origin main
```

If both personal and Microsoft remotes are configured, use:

```powershell
.\tools\Sync-GitRemotes.ps1 -WhatIf
.\tools\Sync-GitRemotes.ps1
```

The personal `origin` remains the source of record. Failure or absence of the optional Microsoft mirror must not block preservation of the personal copy.
