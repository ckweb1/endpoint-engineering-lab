#Requires -Version 5.1
<#
.SYNOPSIS
Remove verified revoked Cloud PKI S/MIME certificates from published user attributes.
.DESCRIPTION
Version 1.0.0. Separate from certificate revocation: never changes a CA, revokes
certificates, deletes private keys or modifies local certificate stores.
Only status=revoked rows from Revoke-CloudPkiLeafCertificates.ps1 are eligible.
Each certificate is rechecked in Cloud PKI and matched by thumbprint and UPN.

Requires a preconnected delegated Microsoft Graph session in the intended
Global tenant and an Exchange Online connection to that same tenant.
Synchronized recipients are modified ONLY in AD, using an explicit mapping CSV.
Cloud-only mailboxes/mail users are modified ONLY through Exchange Online.
No automatic module installation, elevation, connection changes or sync trigger.

WhatIf still reads directories and writes backups, report and CMTrace log.
PKCS#7 values containing other unapproved end-entity certificates are blocked.
Malformed or unsupported attribute values block the affected user's cleanup.
Each user is backed up and re-read before delta removals; concurrent changes
detected before writing block that user. Directory operations are not atomic.
.PARAMETER RevokeReportPath
CSV from the companion revoke script. All eligible rows must use one tenant.
.PARAMETER ADMappingPath
Optional CSV required for synchronized recipients:
userPrincipalName,externalDirectoryObjectId,adObjectGuid
Obtain and verify this mapping independently. All IDs in examples are placeholders.
.PARAMETER ADServer
Writable domain controller used for all AD reads and writes. Required for AD cleanup.
.PARAMETER OutputDirectory
New directory for sensitive attribute backups, CMTrace log and results.csv.
Parent must exist. Restrict its parent ACLs before running; do not publish output.
.EXAMPLE
.\Clear-CloudPkiPublishedCertificates.ps1 -RevokeReportPath .\revoked.csv -WhatIf
.EXAMPLE
.\Clear-CloudPkiPublishedCertificates.ps1 -RevokeReportPath .\revoked.csv -ADMappingPath .\mapping.csv -ADServer dc.example.invalid -WhatIf
.NOTES
Requires Microsoft.Graph.Authentication >= 2.4.0, ExchangeOnlineManagement,
and RSAT ActiveDirectory for hybrid writes. Use the same PowerShell host in
which connections were established. Graph scopes: DeviceManagementCloudCA.Read.All
(or ReadWrite.All) and DeviceManagementConfiguration.Read.All (or ReadWrite.All).
Exchange RBAC must allow reading recipients and changing published certificates.
AD credentials need read/write access to the selected users' certificate attributes.

No certificate-use history is inferred. Confirm archival/decryption requirements
independently. Removal does not erase GAL/OAB/contact caches or endpoint keys.
Cloud publication for synchronized users remains pending until normal directory
synchronization completes. Rerun WhatIf afterwards to verify propagation.
No customer names, tenant IDs, credentials or user-specific paths are embedded.
Output is NOT anonymized. Provided AS IS; validate in a non-production environment.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()][string]$RevokeReportPath,
    [ValidateNotNullOrEmpty()][string]$ADMappingPath,
    [ValidateNotNullOrEmpty()][string]$ADServer,
    [ValidateNotNullOrEmpty()][string]$OutputDirectory = ".\CloudPKI-Cleanup-$((Get-Date).ToString('yyyyMMdd-HHmmss-fff'))-$([guid]::NewGuid().ToString('N'))"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$version = '1.0.0'
$attributes = @('UserCertificate', 'UserSMimeCertificate')
$logInitialized = $false

function Write-NewText {
    param([string]$Path, [string]$Text)
    $stream = [System.IO.File]::Open($Path, 'CreateNew', 'Write', 'Read')
    try {
        $bytes = (New-Object System.Text.UTF8Encoding($true)).GetBytes($Text)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush()
    } finally { $stream.Dispose() }
}

function Write-CleanupLog {
    param([string]$Message, [ValidateRange(1, 3)][int]$Severity = 1)
    $now = [DateTimeOffset]::UtcNow
    $culture = [System.Globalization.CultureInfo]::InvariantCulture
    $safe = ($Message -replace '[\r\n]+', ' ').Replace(']LOG]!>', ']LOG] !>')
    $entry = '<![LOG[{0}]LOG]!><time="{1}+000" date="{2}" component="CloudPKI.CertificateCleanup" context="" type="{3}" thread="{4}" file="Clear-CloudPkiPublishedCertificates.ps1">' -f
        $safe, $now.ToString('HH:mm:ss.fff', $culture), $now.ToString('MM-dd-yyyy', $culture),
        $Severity, [System.Threading.Thread]::CurrentThread.ManagedThreadId
    [System.IO.File]::AppendAllText($logPath, $entry + [Environment]::NewLine,
        (New-Object System.Text.UTF8Encoding($true)))
}

trap {
    $fatal = $_
    if ($logInitialized) {
        try { Write-CleanupLog -Severity 3 -Message "Run stopped: $($fatal.Exception.Message)" }
        catch [System.IO.IOException], [System.UnauthorizedAccessException] {
            Write-Warning "Cannot log fatal error: $($_.Exception.Message)"
        }
    }
    throw $fatal
}

function ConvertTo-NonemptyGuid {
    param([string]$Value)
    $parsed = [guid]::Empty
    if (-not [guid]::TryParse($Value, [ref]$parsed) -or $parsed -eq [guid]::Empty) {
        throw 'Missing or invalid object/tenant GUID.'
    }
    $parsed.ToString()
}

function Get-Entity {
    param([string]$Uri)
    $entity = Invoke-MgGraphRequest -Method GET -Uri $Uri -OutputType Hashtable
    if ($entity -isnot [System.Collections.IDictionary]) { throw "Invalid Graph response: $Uri" }
    if ($entity.Contains('value')) { $entity = $entity['value'] }
    if ($entity -isnot [System.Collections.IDictionary] -or -not $entity['id']) {
        throw "Expected one Graph entity: $Uri"
    }
    $entity
}

function Get-AttributeValues {
    param($Values)
    if ($null -eq $Values) { return }
    if ($Values -is [byte[]] -or $Values -is [string]) {
        $items = @(,$Values)
    } else {
        $items = @($Values)
    }
    foreach ($item in $items) {
        if ($item -is [byte[]]) { $bytes = $item }
        elseif ($item -is [string]) { $bytes = [Convert]::FromBase64String($item) }
        else { throw 'Unsupported certificate attribute representation; expected binary or Base64.' }
        if ($bytes.Length -eq 0) { throw 'Empty binary certificate attribute value.' }
        [pscustomobject]@{ Bytes = $bytes; Base64 = [Convert]::ToBase64String($bytes); Original = $item }
    }
}

function Get-Snapshot {
    param($Object)
    $snapshot = @{}
    foreach ($attribute in $attributes) {
        if (-not $Object.PSObject.Properties[$attribute]) {
            throw "Recipient/AD object did not return $attribute; refusing to assume an empty attribute."
        }
        $snapshot[$attribute] = @(Get-AttributeValues -Values $Object.$attribute)
    }
    $snapshot
}

function Assert-SnapshotEqual {
    param($Before, $After)
    foreach ($attribute in $attributes) {
        $left = @($Before[$attribute] | ForEach-Object { $_.Base64 } | Sort-Object)
        $right = @($After[$attribute] | ForEach-Object { $_.Base64 } | Sort-Object)
        if ($left.Count -ne $right.Count -or
            [string]::Join('|', [string[]]$left) -cne [string]::Join('|', [string[]]$right)) {
            throw "Concurrent or unexpected change to $attribute; refresh inventory before retrying."
        }
    }
}

function Get-RemovalPlan {
    param($Snapshot, [string[]]$Thumbprints)
    $plan = @{}
    foreach ($attribute in $attributes) {
        $removals = New-Object 'System.Collections.Generic.List[object]'
        foreach ($value in $Snapshot[$attribute]) {
            $contentType = [System.Security.Cryptography.X509Certificates.X509Certificate2]::GetCertContentType($value.Bytes)
            if ($contentType -notin @(
                    [System.Security.Cryptography.X509Certificates.X509ContentType]::Cert,
                    [System.Security.Cryptography.X509Certificates.X509ContentType]::Pkcs7)) {
                throw "Unsupported certificate encoding in $attribute. Only public DER/PKCS#7 values are supported."
            }
            $certs = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2Collection
            try {
                $certs.Import($value.Bytes)
                if ($certs.Count -eq 0) { throw "No certificates found in $attribute value." }
                $matched = @($certs | Where-Object { $_.Thumbprint -in $Thumbprints })
                if ($matched.Count -eq 0) { continue }
                foreach ($cert in $certs) {
                    $basic = $cert.Extensions['2.5.29.19']
                    $isCa = $null -ne $basic -and
                        ([System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]$basic).CertificateAuthority
                    if ($cert.Thumbprint -notin $Thumbprints -and -not $isCa) {
                        throw "PKCS#7 bundle in $attribute contains an additional unapproved end-entity certificate."
                    }
                    if ($cert.Thumbprint -in $Thumbprints) {
                        $eku = $cert.Extensions['2.5.29.37']
                        $usages = @()
                        if ($null -ne $eku) {
                            $usages = @(([System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]$eku).EnhancedKeyUsages |
                                ForEach-Object { $_.Value })
                        }
                        if ($isCa -or '1.3.6.1.5.5.7.3.4' -notin $usages) {
                            throw 'Allowlisted certificate is not an explicit S/MIME end-entity certificate.'
                        }
                    }
                }
                $removals.Add($value)
            } finally { foreach ($cert in $certs) { $cert.Dispose() } }
        }
        $plan[$attribute] = @($removals.ToArray())
    }
    $plan
}

function Get-CloudRecipient {
    param([string]$Identity, [string]$Kind)
    if ($Kind -eq 'Mailbox') { $items = @(Get-Mailbox -Identity $Identity -ErrorAction Stop) }
    else { $items = @(Get-MailUser -Identity $Identity -ErrorAction Stop) }
    if ($items.Count -ne 1) { throw 'Expected exactly one Exchange recipient.' }
    $items[0]
}

function Assert-RecipientIdentity {
    param($Recipient, [string]$Upn, [string]$ObjectId, [bool]$Synced)
    if ($Recipient.IsDirSynced -isnot [bool] -or $Recipient.IsDirSynced -ne $Synced -or
        $Recipient.UserPrincipalName -ne $Upn -or
        (ConvertTo-NonemptyGuid $Recipient.ExternalDirectoryObjectId) -ne $ObjectId) {
        throw 'Recipient identity or directory synchronization state changed/mismatched.'
    }
}

function Assert-GraphContext {
    param([string]$ExpectedTenant)
    $context = Get-MgContext
    if (-not $context -or $context.AuthType -ne 'Delegated' -or
        $context.Environment -ne 'Global' -or $context.TenantId -ne $ExpectedTenant -or
        @($context.Scopes | Where-Object { $_ -in @('DeviceManagementCloudCA.Read.All', 'DeviceManagementCloudCA.ReadWrite.All') }).Count -eq 0 -or
        @($context.Scopes | Where-Object { $_ -in @('DeviceManagementConfiguration.Read.All', 'DeviceManagementConfiguration.ReadWrite.All') }).Count -eq 0) {
        throw 'Connect-MgGraph to the report tenant using delegated Global authentication and required read scopes first.'
    }
}

function Assert-CloudRevocation {
    param($Row)
    $caId = ConvertTo-NonemptyGuid $Row.caId
    $leafId = ConvertTo-NonemptyGuid $Row.leafId
    $leaf = Get-Entity "$base/deviceManagement/cloudCertificationAuthority/$caId/cloudCertificationAuthorityLeafCertificate/$leafId"
    $thumbprint = ([string]$leaf['thumbprint'] -replace '[ :]', '').ToUpperInvariant()
    if ($leaf['id'] -ne $leafId -or $leaf['issuerId'] -ne $caId -or
        $leaf['certificateStatus'] -ne 'revoked' -or $leaf['userPrincipalName'] -ne $Row.userPrincipalName -or
        -not $leaf['serialNumber'] -or $leaf['serialNumber'] -ne $Row.serialNumber -or
        $thumbprint -notmatch '^[0-9A-F]{40}$') {
        throw 'Cloud PKI certificate is not verifiably revoked or does not match the CSV identity/serial.'
    }
    $thumbprint
}

$out = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
if ([System.IO.Directory]::Exists($out) -or [System.IO.File]::Exists($out)) { throw 'OutputDirectory must be new.' }
if (-not [System.IO.Directory]::Exists([System.IO.Path]::GetDirectoryName($out))) { throw 'OutputDirectory parent must exist.' }
$null = [System.IO.Directory]::CreateDirectory($out)
$logPath = Join-Path $out 'cleanup.log'
Write-NewText $logPath ''
$logInitialized = $true
Write-CleanupLog "Run started. ScriptVersion=$version; WhatIf=$WhatIfPreference; output=$out; timestamps=UTC."
Write-Host "Cleanup v$version; output: $out"

$allRows = @(Import-Csv -LiteralPath $RevokeReportPath)
if ($allRows.Count -eq 0) { throw 'Revoke report is empty.' }
foreach ($column in @('tenantId', 'caId', 'leafId', 'userPrincipalName', 'serialNumber', 'action', 'status')) {
    if ($column -notin $allRows[0].PSObject.Properties.Name) { throw "Missing revoke CSV column: $column" }
}
$rows = @($allRows | Where-Object { $_.status -eq 'revoked' -and $_.action -eq 'revokeLeafCertificate' })
if ($rows.Count -eq 0) { throw 'No verified revoked leaf rows in the input report.' }
$tenants = @($rows | ForEach-Object { ConvertTo-NonemptyGuid $_.tenantId } | Sort-Object -Unique)
if ($tenants.Count -ne 1) { throw 'Eligible CSV rows must belong to exactly one tenant.' }
$tenantId = $tenants[0]
$base = 'https://graph.microsoft.com/beta'
$eligibleIds = New-Object 'System.Collections.Generic.HashSet[string]'
foreach ($row in $rows) {
    if ([string]::IsNullOrWhiteSpace($row.userPrincipalName) -or
        -not $eligibleIds.Add("$(ConvertTo-NonemptyGuid $row.caId)/$(ConvertTo-NonemptyGuid $row.leafId)")) {
        throw 'Missing UPN or duplicate certificate in eligible rows. Provide an unambiguous user report.'
    }
}
foreach ($command in @('Get-MgContext', 'Invoke-MgGraphRequest', 'Get-OrganizationConfig', 'Get-Recipient', 'Get-Mailbox', 'Get-MailUser')) {
    if (-not (Get-Command $command -ErrorAction SilentlyContinue)) {
        throw "Missing $command. Install/import the documented modules and establish Graph/Exchange Online connections first."
    }
}
Assert-GraphContext $tenantId
$orgs = @(Get-OrganizationConfig -ErrorAction Stop)
if ($orgs.Count -ne 1 -or (ConvertTo-NonemptyGuid $orgs[0].ExternalDirectoryOrganizationId) -ne $tenantId) {
    throw 'Exchange Online organization does not match the Graph/report tenant.'
}
Write-CleanupLog "Connections verified. Tenant=$tenantId; eligible certificates=$($rows.Count)."

$mappings = @()
if ($ADMappingPath) {
    $mappings = @(Import-Csv -LiteralPath $ADMappingPath)
    if ($mappings.Count -eq 0) { throw 'AD mapping CSV is empty.' }
    foreach ($column in @('userPrincipalName', 'externalDirectoryObjectId', 'adObjectGuid')) {
        if ($column -notin $mappings[0].PSObject.Properties.Name) { throw "Missing AD mapping column: $column" }
    }
}

$reportPath = Join-Path $out 'results.csv'
$resultTemplate = [pscustomobject][ordered]@{
    timestamp = ''; scriptVersion = $version; tenantId = $tenantId
    userPrincipalName = ''; externalDirectoryObjectId = ''; source = ''
    status = ''; plannedValues = 0; backup = ''; error = ''
}
Write-NewText $reportPath (@($resultTemplate | ConvertTo-Csv -NoTypeInformation)[0] + [Environment]::NewLine)
$failed = 0
foreach ($group in @($rows | Group-Object userPrincipalName)) {
    $upn = $group.Name
    $result = $resultTemplate.PSObject.Copy()
    $result.timestamp = [DateTimeOffset]::UtcNow.ToString('o')
    $result.userPrincipalName = $upn
    try {
        Write-CleanupLog "Inspecting user=$upn."
        $thumbprints = @($group.Group | ForEach-Object { Assert-CloudRevocation $_ } | Sort-Object -Unique)
        $recipients = @(Get-Recipient -Identity $upn -ErrorAction Stop)
        if ($recipients.Count -ne 1) { throw 'UPN did not resolve to exactly one Exchange recipient.' }
        if ($recipients[0].RecipientType -eq 'UserMailbox') { $kind = 'Mailbox' }
        elseif ($recipients[0].RecipientType -eq 'MailUser') { $kind = 'MailUser' }
        else { throw "Unsupported recipient type: $($recipients[0].RecipientType)" }
        $cloudId = ConvertTo-NonemptyGuid $recipients[0].ExternalDirectoryObjectId
        $cloud = Get-CloudRecipient $cloudId $kind
        if ($cloud.IsDirSynced -isnot [bool]) { throw 'Exchange did not return a boolean IsDirSynced value.' }
        $synced = $cloud.IsDirSynced
        Assert-RecipientIdentity $cloud $upn $cloudId $synced
        $cloudSnapshot = Get-Snapshot $cloud
        $result.externalDirectoryObjectId = $cloudId
        $adGuid = $null
        if ($synced) {
            $result.source = 'AD'
            if (-not $ADServer -or -not $ADMappingPath) { throw 'Synchronized user requires ADServer and explicit ADMappingPath; no cloud write attempted.' }
            foreach ($command in @('Get-ADUser', 'Set-ADUser')) {
                if (-not (Get-Command $command -ErrorAction SilentlyContinue)) { throw "Missing $command. Install/import RSAT ActiveDirectory." }
            }
            $mapping = @($mappings | Where-Object { $_.userPrincipalName -eq $upn })
            if ($mapping.Count -ne 1 -or (ConvertTo-NonemptyGuid $mapping[0].externalDirectoryObjectId) -ne $cloudId) {
                throw 'Expected one AD mapping matching the verified Exchange UPN and cloud object ID.'
            }
            $adGuid = ConvertTo-NonemptyGuid $mapping[0].adObjectGuid
            $adUsers = @(Get-ADUser -Identity $adGuid -Server $ADServer -Properties userCertificate, userSMIMECertificate, userPrincipalName -ErrorAction Stop)
            if ($adUsers.Count -ne 1 -or $adUsers[0].UserPrincipalName -ne $upn -or
                (ConvertTo-NonemptyGuid $adUsers[0].ObjectGUID) -ne $adGuid) { throw 'AD GUID/UPN mapping verification failed.' }
            $snapshot = Get-Snapshot $adUsers[0]
        } else {
            $result.source = 'ExchangeOnline'
            $snapshot = $cloudSnapshot
        }
        $plan = Get-RemovalPlan $snapshot $thumbprints
        foreach ($attribute in $attributes) { $result.plannedValues += $plan[$attribute].Count }
        $backupAttributes = @{}
        foreach ($attribute in $attributes) {
            $backupAttributes[$attribute] = @($snapshot[$attribute] | ForEach-Object { $_.Base64 })
        }
        $backup = [ordered]@{
            scriptVersion = $version; timestamp = $result.timestamp; tenantId = $tenantId
            userPrincipalName = $upn; externalDirectoryObjectId = $cloudId
            source = $result.source; adObjectGuid = $adGuid; adServer = $ADServer
            attributesBase64 = $backupAttributes; approvedThumbprints = $thumbprints
        }
        $result.backup = Join-Path $out "$cloudId.xml"
        Write-NewText $result.backup ([System.Management.Automation.PSSerializer]::Serialize($backup, 10))
        Write-CleanupLog "Backup saved. user=$upn; source=$($result.source); planned attribute values=$($result.plannedValues); backup=$($result.backup)."
        if ($result.plannedValues -eq 0) {
            $result.status = 'alreadyAbsent'
        } elseif ($PSCmdlet.ShouldProcess(
                "Tenant=$tenantId; user=$upn; object=$cloudId; source=$($result.source)",
                "Remove $($result.plannedValues) published attribute value(s) containing only approved revoked S/MIME leaves")) {
            Assert-GraphContext $tenantId
            foreach ($row in $group.Group) {
                if ((Assert-CloudRevocation $row) -notin $thumbprints) { throw 'Cloud certificate identity changed before cleanup.' }
            }
            $currentCloud = Get-CloudRecipient $cloudId $kind
            Assert-RecipientIdentity $currentCloud $upn $cloudId $synced
            if ($synced) {
                $current = Get-ADUser -Identity $adGuid -Server $ADServer -Properties userCertificate, userSMIMECertificate, userPrincipalName -ErrorAction Stop
                if ($current.UserPrincipalName -ne $upn -or (ConvertTo-NonemptyGuid $current.ObjectGUID) -ne $adGuid) { throw 'AD identity changed before cleanup.' }
                Assert-SnapshotEqual $snapshot (Get-Snapshot $current)
            } else {
                Assert-SnapshotEqual $snapshot (Get-Snapshot $currentCloud)
                $org = @(Get-OrganizationConfig -ErrorAction Stop)
                if ($org.Count -ne 1 -or (ConvertTo-NonemptyGuid $org[0].ExternalDirectoryOrganizationId) -ne $tenantId) { throw 'Exchange tenant changed before cleanup.' }
            }
            Write-CleanupLog "Removing exact approved attribute values. user=$upn; source=$($result.source)."
            $result.status = 'writeAttempted'
            $remove = @{}
            foreach ($attribute in $attributes) {
                if ($plan[$attribute].Count -gt 0) {
                    if ($synced) { $remove[$attribute] = [object[]]@($plan[$attribute] | ForEach-Object { ,$_.Bytes }) }
                    else { $remove[$attribute] = @{ Remove = [object[]]@($plan[$attribute] | ForEach-Object { ,$_.Original }) } }
                }
            }
            if ($synced) {
                Set-ADUser -Identity $adGuid -Server $ADServer -Remove $remove -Confirm:$false -ErrorAction Stop
                $afterObject = Get-ADUser -Identity $adGuid -Server $ADServer -Properties userCertificate, userSMIMECertificate, userPrincipalName -ErrorAction Stop
                if ($afterObject.UserPrincipalName -ne $upn -or
                    (ConvertTo-NonemptyGuid $afterObject.ObjectGUID) -ne $adGuid) {
                    throw 'AD verification returned a different user identity.'
                }
            } else {
                $setCommand = if ($kind -eq 'Mailbox') { 'Set-Mailbox' } else { 'Set-MailUser' }
                & $setCommand -Identity $cloudId @remove -Confirm:$false -ErrorAction Stop
                $afterObject = Get-CloudRecipient $cloudId $kind
                Assert-RecipientIdentity $afterObject $upn $cloudId $false
            }
            $after = Get-Snapshot $afterObject
            $expected = @{}
            foreach ($attribute in $attributes) {
                $removedBase64 = @($plan[$attribute] | ForEach-Object { $_.Base64 })
                $expected[$attribute] = @($snapshot[$attribute] | Where-Object { $_.Base64 -cnotin $removedBase64 })
            }
            Assert-SnapshotEqual $expected $after
            $result.status = if ($synced) { 'removedADPendingSync' } else { 'removedCloudVerified' }
        } else {
            $result.status = if ($WhatIfPreference) { 'whatif' } else { 'skipped' }
        }
        if ($synced -and $result.status -in @('alreadyAbsent', 'removedADPendingSync')) {
            $cloudPlan = Get-RemovalPlan $cloudSnapshot $thumbprints
            $pending = 0
            foreach ($attribute in $attributes) { $pending += $cloudPlan[$attribute].Count }
            if ($pending -gt 0) {
                $result.status = 'ADCleanCloudPendingSync'
                Write-Warning "AD cleaned for $upn; cloud still publishes $pending matching value(s). Await normal sync and rerun WhatIf."
                Write-CleanupLog -Severity 2 -Message "AD cleaned; cloud still publishes $pending matching value(s). Await normal sync and rerun WhatIf. user=$upn."
            } else { $result.status = 'ADCleanCloudVerified' }
        }
    } catch {
        $result.error = $_.Exception.Message
        $result.status = if ($result.status -eq 'writeAttempted') { 'writeFailedOrUnverified' } else { 'failed' }
        $failed++
        Write-Warning "Cleanup failed for ${upn}: $($result.error)"
    }
    $csv = @($result | ConvertTo-Csv -NoTypeInformation)
    [System.IO.File]::AppendAllText($reportPath, $csv[1] + [Environment]::NewLine,
        (New-Object System.Text.UTF8Encoding($true)))
    $severity = if ($result.status -in @('failed', 'writeFailedOrUnverified')) { 3 } else { 1 }
    Write-CleanupLog -Severity $severity -Message "User=$upn; source=$($result.source); status=$($result.status); error=$($result.error)"
}
Write-CleanupLog "Summary: users=$(@($rows | Group-Object userPrincipalName).Count); failures=$failed; report=$reportPath."
Write-Host "Cleanup finished; failures=$failed; report: $reportPath"
if ($failed -gt 0) { throw "$failed user cleanup(s) failed or could not be verified. See results and backups in $out." }
Write-CleanupLog 'Run completed.'
