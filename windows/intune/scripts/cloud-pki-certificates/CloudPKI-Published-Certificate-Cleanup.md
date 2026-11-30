# Published Cloud PKI S/MIME certificate cleanup

Version **1.0.0**. Companion to [leaf revocation](Revoke-CloudPkiLeafCertificates.ps1); it does not replace or repeat revocation.

The [cleanup script](Clear-CloudPkiPublishedCertificates.ps1) removes only public certificate attribute values matching verified revoked Cloud PKI leaves. It never changes the issuing CA, local certificate stores, private keys or messages.

## Mixed-directory write paths

- **Synchronized recipient:** remove exact binary values from `userCertificate` / `userSMIMECertificate` in the authoritative AD. Never write these attributes to the cloud copy. Use the same writable DC for reads and writes.
- **Cloud-only mailbox or mail user:** remove exact values using Exchange Online `Set-Mailbox` / `Set-MailUser`. This is not a Graph PATCH of an Entra user.
- **After AD cleanup:** cloud publication is checked separately. Pending synchronization is reported, not silently considered complete; no synchronization is forced. Rerun a preview after the normal sync interval.

Only CSV rows with `action=revokeLeafCertificate` and `status=revoked` are eligible. The script rechecks each leaf in Graph for revoked status, CA ID, leaf ID, serial, UPN and thumbprint. A matching published certificate must explicitly carry the S/MIME emailProtection EKU. Thumbprint matching, rather than a subject/issuer string match, identifies the exact certificate.

PKCS#7 bundles are parsed. A value containing an unrelated end-entity certificate is blocked rather than removed or rewritten; CA-chain certificates may accompany approved leaves. Malformed/unsupported values block that user's cleanup. No private-key container is imported.

## Before running

1. Independently confirm that encryption/archive/recovery requirements permit retiring these certificates. A CA record does not prove that no email was encrypted.
2. Stop any publication/profile process that would reintroduce the old certificates. Do not pause or revoke the CA.
3. Keep the revoke CSV and backups in a restricted location. The output folder inherits its parent's ACLs; choose and secure that parent before running.
4. Use Windows PowerShell 5.1 with .NET Framework 4.7.2 or later, or PowerShell 7 on Windows. The script does not install dependencies or elevate.
5. Install/import `Microsoft.Graph.Authentication` 2.4.0 or later and `ExchangeOnlineManagement`. For hybrid users, also install/import the RSAT `ActiveDirectory` module in the same host. Establish both delegated connections yourself:

```powershell
Import-Module Microsoft.Graph.Authentication -MinimumVersion 2.4.0
Import-Module ExchangeOnlineManagement

$tenantId = Read-Host 'Intended tenant GUID'
Connect-MgGraph -TenantId $tenantId -ContextScope Process -Scopes @(
    'DeviceManagementCloudCA.Read.All'
    'DeviceManagementConfiguration.Read.All'
)
Connect-ExchangeOnline
```

Both sessions must target the revoke CSV's tenant. The script validates the Graph context and Exchange organization ID. Existing Graph `ReadWrite.All` equivalents are accepted. Exchange RBAC must allow reading recipients and modifying their published certificate attributes. AD rights must permit changing only the intended users' certificate attributes. Graph beta authorization must be validated in the target environment.

### Explicit AD mapping

For synchronized users, supply a separately verified CSV with these headers:

```csv
userPrincipalName,externalDirectoryObjectId,adObjectGuid
```

Each selected UPN must have exactly one mapping to its Entra/Exchange object ID and authoritative AD `ObjectGUID`. Do not guess this mapping from display names. Build it from your established identity synchronization/source-anchor mapping, then review it. The script also verifies the AD object's UPN and GUID; environments using different on-premises and cloud UPNs are deliberately blocked, not automatically reconciled.

This mapping and a writable DC are required only for selected synchronized users. A missing/invalid mapping fails that user without falling back to a cloud write. Other eligible users may still be processed; any user failure produces a terminating error at the end.

## Preview

Cloud-only recipients:

```powershell
.\Clear-CloudPkiPublishedCertificates.ps1 -RevokeReportPath .\revoked.csv -WhatIf
```

Mixed users:

```powershell
Import-Module ActiveDirectory
$dc = Read-Host 'Writable domain controller'
.\Clear-CloudPkiPublishedCertificates.ps1 `
    -RevokeReportPath .\revoked.csv `
    -ADMappingPath .\mapping.csv `
    -ADServer $dc `
    -WhatIf
```

Review the CSV and CMTrace log. Rerun without `-WhatIf` only after review. High-impact confirmations remain active. `-WhatIf` still reads Graph, Exchange and AD and writes local backups, CSV and log; it performs no directory changes.

`-OutputDirectory` can specify a new folder under an existing secured parent. Existing output folders and backup files are never overwritten.

## Backup, verification and recovery

- Before a user's first write, both original source attributes are backed up as exact Base64 binary values in a per-user CLIXML file, with source identity, tenant, AD mapping and approved thumbprints.
- Fresh reads before writing detect changed identity, synchronization state or attribute inventory. Changes use delta removals rather than replacing entire attributes. Directory operations are not transactional; partial writes or delayed reads can still require investigation.
- After writing, both attributes are read and compared with the expected remaining bytes. Missing removals or changed unrelated values cause a failure, not a verified-success result.
- `ADCleanCloudPendingSync` means local AD is clean but Exchange still publishes matching values. Wait for synchronization and rerun a preview.
- `ADCleanCloudVerified` means both AD and the observed cloud publication are clean. Other caches are not covered.
- `writeFailedOrUnverified` requires inspection of the source, backup, CSV and log before retrying. Do not assume a failed command made no changes.

For recovery, decode only the reviewed missing backup values using `[Convert]::FromBase64String(...)`, confirm the user GUID/tenant/source again, and **add only those missing values** back to the authoritative attribute using the applicable directory command. Do not replace whole attributes from an old snapshot or restore to a synchronized cloud copy. Restoring publication does not undo certificate revocation and does not restore a private key. No automatic restore is performed.

## Privacy and validation

The source contains no embedded real customer names, tenant IDs, CA IDs, credentials or profile paths. Logs, CSVs, mapping files and backup XML are **not anonymized**. Never commit or publicly share them; exclude custom output folders in your repository's ignore rules.

[Offline tests](tests/Test-ClearCloudPkiPublishedCertificates.ps1) use synthetic identities, real ephemeral in-memory public certificates and mocked directory commands. They cover mixed AD/cloud paths, exact preservation, DER/PKCS#7, previews, mapping/tenant checks, backups, concurrent changes and failed/unverified writes under PowerShell 5.1 and 7.

Live Exchange binary-value serialization, permissions, synchronization, AD module compatibility and actual directory writes have **not** been validated against a tenant. Start with a lab and one explicitly approved user before any production rollout. No test creates persistent certificate-store entries.

Provided AS IS, without warranties. This is not a Microsoft support statement or supported Microsoft product.

## References

- [S/MIME publication and synchronization](https://learn.microsoft.com/en-us/exchange/security-and-compliance/smime-exo/configure-smime-exo)
- [Set-ADUser](https://learn.microsoft.com/en-us/powershell/module/activedirectory/set-aduser)
- [Set-Mailbox](https://learn.microsoft.com/en-us/powershell/module/exchangepowershell/set-mailbox)
- [Set-MailUser](https://learn.microsoft.com/en-us/powershell/module/exchangepowershell/set-mailuser)
