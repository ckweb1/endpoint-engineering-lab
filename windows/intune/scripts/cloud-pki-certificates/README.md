# Cloud PKI leaf revocation and published-certificate cleanup

> **Unsupported administrative samples.** Validate authorization and behavior in
> a non-production tenant first. Offline tests do not establish production safety.

These are separate, explicitly invoked operations:

1. [Revoke-CloudPkiLeafCertificates.ps1](Revoke-CloudPkiLeafCertificates.ps1),
   version **1.1.0**, revokes the active leaf certificates inventoried for one
   selected issuing CA.
2. [Clear-CloudPkiPublishedCertificates.ps1](Clear-CloudPkiPublishedCertificates.ps1),
   version **1.0.0**, removes matching public S/MIME certificate values from the
   authoritative AD or Exchange Online recipient attributes after independently
   verifying revocation. Read the [cleanup guide](CloudPKI-Published-Certificate-Cleanup.md)
   before using it.

Neither script pauses, disables, revokes or deletes the CA. Neither deletes
private keys or messages. Revocation is **irreversible**; publication cleanup
does not undo revocation and cannot prove that a certificate was never used to
encrypt email.

## Prerequisites

- Windows PowerShell 5.1 with .NET Framework 4.7.2 or later, or PowerShell 7
  on Windows.
- Microsoft.Graph.Authentication **2.4.0 or later**, Global cloud and delegated
  authentication. The minimum is a technical API baseline, not a recommendation
  to install an old SDK release.
- An entitled Intune Cloud PKI tenant, admin consent and appropriately authorized
  Intune/Entra roles. Local elevation does not grant cloud permissions.
- Revoke requests `DeviceManagementCloudCA.ReadWrite.All` and
  `DeviceManagementConfiguration.Read.All`. Cleanup accepts the documented read
  scopes or their read/write equivalents. Both scripts use Graph **beta**:
  validate the actual endpoint authorization in the target tenant.
- Cleanup additionally needs preconnected Exchange Online and, for synchronized
  users, the ActiveDirectory module, a writable DC and an independently verified
  identity mapping. See the cleanup guide for exact permissions and connections.

The revoke script reuses a suitable Graph connection. Otherwise it connects
using process-scoped authentication. A missing/old Graph module can be installed
for CurrentUser only after explicit consent; `-WhatIf` never installs it.
Cleanup does not install dependencies or establish connections. Neither script
automatically disconnects a shared session; close a session you opened when done.

## Preview and revocation

Run from this topic directory, using a secured working/output location:

```powershell
.\Revoke-CloudPkiLeafCertificates.ps1 -WhatIf
```

Without a CA ID, select exactly one active/paused issuing CA in Out-GridView or
the numbered console list. Canceling selects nothing. For explicit targeting:

```powershell
$tenantId = Read-Host 'Intended tenant GUID'
$caId = Read-Host 'Issuing CA GUID'
.\Revoke-CloudPkiLeafCertificates.ps1 `
    -TenantId $tenantId -CaId $caId -UseConsoleSelection -WhatIf
```

Review the CSV and target before removing `-WhatIf`; high-impact confirmation
remains enabled. Revocation affects all active leaves collected for that CA,
not only S/MIME leaves. New certificates issued after inventory are not included.
The script does not stop future issuance or change profiles.

Each POST is followed by bounded status checks. Failed or unverified operations
are recorded, processing continues with the remaining selected certificates,
and any such failure produces a terminating error at the end. A failed request
is not proof that no remote change occurred: inspect current status before retrying.
CRL publication, client caches and revocation checking affect enforcement.

## Outputs and recovery

Revoke creates a new CSV and CMTrace log, including during `-WhatIf`; existing
files are not overwritten. `-ReportPath` and `-LogPath` require existing parents
and distinct paths. An initial logging failure stops before revocation.

There is **no rollback for certificate revocation**. Recovery means an authorized
replacement certificate and distribution workflow, not restoring an old status.
For publication cleanup, secure per-user backups before writing; restore only
reviewed missing public attribute values at their authoritative source as
described in the cleanup guide. Do not blindly replace entire attributes.

Logs, CSVs, mappings and backups contain operational identities and are **not
anonymized**. Use restricted storage outside the checkout. Never commit generated
output. Only synthetic identities are included in tests; no credentials, original
certificates, production exports or downloaded packages accompany these samples.

## Validation

Run each dependency-free offline harness in a fresh PowerShell process:

```powershell
pwsh -NoProfile -File .\tests\Test-RevokeCloudPkiLeafCertificates.ps1
pwsh -NoProfile -File .\tests\Test-ClearCloudPkiPublishedCertificates.ps1
powershell.exe -NoProfile -File .\tests\Test-RevokeCloudPkiLeafCertificates.ps1
powershell.exe -NoProfile -File .\tests\Test-ClearCloudPkiPublishedCertificates.ps1
```

The original assertion harnesses are intentionally retained rather than
rewritten as Pester tests. They mock Graph, module installation, prompts, AD
and Exchange; temporary test outputs are removed. Cleanup creates ephemeral
in-memory certificates, not certificate-store entries. No elevation, real
tenant connection, installation or host directory changes are required.

The suites cover selection, tenant/issuer checks, pagination, preview,
verification failures and logs; cleanup also covers exact DER/PKCS#7 matching,
unrelated-value preservation, hybrid/cloud routing, backups and concurrent
changes. Actual permissions, Exchange serialization, synchronization and
production directory writes still require live lab validation.

## References and provenance

The owner approved redistribution of these conversation-developed scripts and
the supplied original revocation template. No customer implementation guide
or downloaded third-party package is included.

- [Cloud PKI revoke leaf action](https://learn.microsoft.com/en-us/graph/api/intune-cloudpkigraphservice-cloudcertificationauthority-revokeleafcertificate?view=graph-rest-beta)
- [Cloud PKI leaf inventory](https://learn.microsoft.com/en-us/graph/api/intune-cloudpkigraphservice-cloudcertificationauthorityleafcertificate-list?view=graph-rest-beta)
- [Repository disclaimer](../../../../DISCLAIMER.md)
