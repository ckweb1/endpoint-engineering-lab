#Requires -Version 5.1
Set-StrictMode -Version Latest

$script:ActivationIds = @{
    1 = 'f520e45e-7413-4a34-a497-d2765967d094'
    2 = '1043add5-23b1-4afb-9a0f-64343c8f3f8d'
    3 = '83d49986-add3-41d7-ba33-87c7bfb5c0fb'
}

function Write-EsuLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][string] $Message,
        [ValidateSet(1, 2, 3)][int] $Severity = 1
    )
    $directory = Split-Path -Path $Path -Parent
    if (-not [IO.Directory]::Exists($directory)) {
        $null = [IO.Directory]::CreateDirectory($directory)
    }
    $now = [DateTime]::UtcNow
    $safe = ($Message -replace '[\r\n]+', ' ') -replace '\]LOG\]!>', ']LOG] >'
    $line = '<![LOG[{0}]LOG]!><time="{1}+000" date="{2}" component="Windows10Esu" context="" type="{3}" thread="{4}" file="">' -f
        $safe, $now.ToString('HH:mm:ss.fff'), $now.ToString('MM-dd-yyyy'), $Severity, $PID
    [IO.File]::AppendAllText($Path, $line + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
}

function Get-EsuErrorCode {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Management.Automation.ErrorRecord] $Record)
    # Provider exceptions can contain the MAK or method arguments.
    if ($Record.Exception.Message -cmatch '^ESU_[A-Z0-9_]+$') {
        return $Record.Exception.Message
    }
    return 'ESU_OPERATION_FAILED'
}

function Assert-EsuHost {
    [CmdletBinding()]
    param()
    if ($env:OS -ne 'Windows_NT' -or -not [Environment]::Is64BitProcess) {
        throw 'ESU_REQUIRES_WINDOWS_64BIT_HOST'
    }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = [Security.Principal.WindowsPrincipal]::new($identity)
        if (-not $identity.IsSystem -and
            -not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            throw 'ESU_REQUIRES_SYSTEM_OR_ELEVATED_ADMIN'
        }
    } finally {
        $identity.Dispose()
    }
}

function Assert-EsuPrerequisite {
    [CmdletBinding()]
    param()
    $os = Get-CimInstance -Namespace root\cimv2 -ClassName Win32_OperatingSystem -ErrorAction Stop
    $version = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
    $editions = @('Professional', 'ProfessionalN', 'ProfessionalEducation', 'ProfessionalEducationN',
        'ProfessionalWorkstation', 'ProfessionalWorkstationN', 'Enterprise', 'EnterpriseN', 'Education', 'EducationN')
    if ($os.ProductType -ne 1 -or $os.BuildNumber -ne '19045' -or
        $version.EditionID -notin $editions -or $version.UBR -isnot [int] -or $version.UBR -lt 6456) {
        throw 'ESU_REQUIRES_SUPPORTED_WINDOWS10_22H2_AND_KB5066791'
    }
    $preparation = @(Get-CimInstance -Namespace root\cimv2 -ClassName Win32_QuickFixEngineering `
        -Filter "HotFixID = 'KB5072653'" -ErrorAction Stop)
    if ($preparation.Count -ne 1) { throw 'ESU_KB5072653_NOT_CONFIRMED' }
    foreach ($path in @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
    )) {
        if (Test-Path -LiteralPath $path -ErrorAction Stop) { throw 'ESU_RESTART_REQUIRED' }
    }
}

function Assert-EsuPrivateFile {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Path)
    $file = Get-Item -LiteralPath $Path -ErrorAction Stop
    if ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $file.Length -gt 16384) {
        throw 'ESU_INVALID_PRIVATE_FILE'
    }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try { $allowed = @('S-1-5-18', 'S-1-5-32-544', $identity.User.Value) }
    finally { $identity.Dispose() }
    $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    if (@($acl.Access).Count -eq 0 -or
        $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $allowed) {
        throw 'ESU_PRIVATE_FILE_ACL_TOO_BROAD'
    }
    foreach ($rule in $acl.Access) {
        if ($rule.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
            $rule.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -notin $allowed) {
            throw 'ESU_PRIVATE_FILE_ACL_TOO_BROAD'
        }
    }
}

function Read-EsuConfiguration {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Path)
    try { $data = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop }
    catch { throw 'ESU_CONFIGURATION_UNREADABLE' }
    if ($null -eq $data -or
        (@($data.PSObject.Properties.Name | Sort-Object) -join ',') -cne 'Format,Version,Years' -or
        $data.Format -cne 'windows10-esu' -or $data.Version -ne 1 -or
        $data.Years -isnot [array] -or $data.Years.Count -eq 0) {
        throw 'ESU_INVALID_CONFIGURATION'
    }
    foreach ($year in $data.Years) {
        if ($year -isnot [int] -and $year -isnot [long]) { throw 'ESU_INVALID_YEARS' }
        if ($year -notin 1, 2, 3) { throw 'ESU_INVALID_YEARS' }
    }
    $years = @($data.Years | ForEach-Object { [int]$_ } | Sort-Object -Unique)
    if ($years.Count -ne $data.Years.Count) { throw 'ESU_DUPLICATE_YEARS' }
    return $years
}

function Read-EsuKeyFile {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Path, [Parameter(Mandatory)][int[]] $Years)
    Assert-EsuPrivateFile -Path $Path
    try { $data = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop }
    catch { throw 'ESU_KEY_FILE_UNREADABLE' }
    if ($null -eq $data -or @($data.PSObject.Properties).Count -ne 1 -or
        $data.PSObject.Properties.Name -cne 'Keys' -or $null -eq $data.Keys) {
        throw 'ESU_INVALID_KEY_FILE'
    }
    $keys = @{}
    foreach ($property in $data.Keys.PSObject.Properties) {
        if ($property.Name -notin '1', '2', '3' -or $property.Value -isnot [string] -or
            $property.Value -cnotmatch '^[A-Z0-9]{5}(?:-[A-Z0-9]{5}){4}$') {
            throw 'ESU_INVALID_KEY_FILE'
        }
        $keys[[int]$property.Name] = $property.Value
    }
    foreach ($year in $Years) {
        if (-not $keys.ContainsKey($year)) { throw 'ESU_REQUIRED_KEY_MISSING' }
    }
    return $keys
}

function Get-EsuProduct {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateSet(1, 2, 3)][int] $Year)
    $id = $script:ActivationIds[$Year]
    $products = @(Get-CimInstance -Namespace root\cimv2 -ClassName SoftwareLicensingProduct `
        -Filter "ID = '$id'" -ErrorAction Stop)
    if ($products.Count -gt 1) { throw 'ESU_AMBIGUOUS_ACTIVATION_ID' }
    if ($products.Count -eq 0) { return $null }
    $product = $products[0]
    if ($product.ID -ne $id -or $null -eq $product.LicenseStatus -or
        $product.LicenseStatus -notin 0, 1, 2, 3, 4, 5, 6) { throw 'ESU_INVALID_LICENSE_STATE' }
    return $product
}

function Invoke-EsuMethod {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $Instance,
        [Parameter(Mandatory)][ValidateSet('InstallProductKey', 'Activate')][string] $Method,
        [hashtable] $Arguments = @{}
    )
    try {
        $result = Invoke-CimMethod -InputObject $Instance -MethodName $Method -Arguments $Arguments `
            -OperationTimeoutSec 60 -Verbose:$false -Debug:$false -ErrorAction Stop
    } catch { throw 'ESU_LICENSING_METHOD_FAILED' }
    if ($null -eq $result -or $null -eq $result.ReturnValue -or $result.ReturnValue -ne 0) {
        throw 'ESU_LICENSING_METHOD_NONZERO'
    }
}

function Wait-EsuProduct {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int] $Year,
        [switch] $Licensed,
        [ValidateRange(1, 120)][int] $TimeoutSeconds = 60
    )
    $watch = [Diagnostics.Stopwatch]::StartNew()
    do {
        $product = Get-EsuProduct -Year $Year
        if ($null -ne $product -and -not [string]::IsNullOrWhiteSpace($product.PartialProductKey) -and
            (-not $Licensed -or $product.LicenseStatus -eq 1)) { return $product }
        if ($watch.Elapsed.TotalSeconds -ge $TimeoutSeconds) { break }
        Start-Sleep -Seconds 2
    } while ($true)
    throw 'ESU_LICENSE_VERIFICATION_TIMEOUT'
}

function Set-EsuDeploymentFile {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string] $Directory,
        [Parameter(Mandatory)][string] $ConfigurationPath
    )
    if ((Split-Path -Path $Directory -Leaf) -ne 'Windows10Esu') { throw 'ESU_UNSAFE_INSTALL_DIRECTORY' }
    if (-not $PSCmdlet.ShouldProcess('ESU local deployment files', 'Install protected detection dependencies')) { return }
    if (-not [IO.Directory]::Exists($Directory)) { $null = [IO.Directory]::CreateDirectory($Directory) }
    $item = Get-Item -LiteralPath $Directory -ErrorAction Stop
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'ESU_UNSAFE_INSTALL_DIRECTORY' }
    $acl = [Security.AccessControl.DirectorySecurity]::new()
    $acl.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($sid in 'S-1-5-18', 'S-1-5-32-544') {
        $rule = [Security.AccessControl.FileSystemAccessRule]::new(
            [Security.Principal.SecurityIdentifier]::new($sid), 'FullControl',
            'ContainerInherit,ObjectInherit', 'None', 'Allow')
        $acl.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $Directory -AclObject $acl -ErrorAction Stop
    foreach ($pair in @(
        @{ Source = $PSCommandPath; Name = 'Windows10Esu.psm1' },
        @{ Source = $ConfigurationPath; Name = 'EsuDeployment.json' }
    )) {
        $destination = Join-Path $Directory $pair.Name
        if (Test-Path -LiteralPath $destination) {
            $existing = Get-Item -LiteralPath $destination -ErrorAction Stop
            if ($existing.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'ESU_UNSAFE_INSTALL_FILE' }
        }
        Copy-Item -LiteralPath $pair.Source -Destination $destination -Force -ErrorAction Stop
        $fileAcl = [Security.AccessControl.FileSecurity]::new()
        $fileAcl.SetAccessRuleProtection($true, $false)
        $fileAcl.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))
        foreach ($sid in 'S-1-5-18', 'S-1-5-32-544') {
            $fileAcl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
                [Security.Principal.SecurityIdentifier]::new($sid), 'FullControl', 'Allow'))
        }
        Set-Acl -LiteralPath $destination -AclObject $fileAcl -ErrorAction Stop
        if ((Get-FileHash -LiteralPath $pair.Source -Algorithm SHA256 -ErrorAction Stop).Hash -ne
            (Get-FileHash -LiteralPath $destination -Algorithm SHA256 -ErrorAction Stop).Hash) {
            throw 'ESU_DEPLOYMENT_COPY_MISMATCH'
        }
    }
}

function Invoke-EsuInstallation {
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory)][string] $KeyFile,
        [Parameter(Mandatory)][string] $ConfigurationPath,
        [Parameter(Mandatory)][string] $InstallDirectory,
        [Parameter(Mandatory)][string] $LogPath
    )
    Assert-EsuHost
    Write-EsuLog -Path $LogPath -Message 'Installation preflight started. Version=1.0.0'
    Assert-EsuPrerequisite
    $years = @(Read-EsuConfiguration -Path $ConfigurationPath)
    $keys = Read-EsuKeyFile -Path $KeyFile -Years $years
    try {
        if (-not $PSCmdlet.ShouldProcess('Local Windows 10 ESU licensing', 'Install configured years and activate online')) {
            Write-EsuLog -Path $LogPath -Message 'Preview or declined operation; no licensing or deployment changes.'
            return [pscustomobject]@{ Preview = $true; Years = $years }
        }
        Set-EsuDeploymentFile -Directory $InstallDirectory -ConfigurationPath $ConfigurationPath -Confirm:$false
        foreach ($year in $years) {
            $product = Get-EsuProduct -Year $year
            if ($null -ne $product -and $product.LicenseStatus -eq 1) {
                Write-EsuLog -Path $LogPath -Message "Year $year already licensed; no key replacement."
                continue
            }
            if ($null -eq $product -or [string]::IsNullOrWhiteSpace($product.PartialProductKey)) {
                Write-EsuLog -Path $LogPath -Message "Year $year key installation requested."
                $services = @(Get-CimInstance -Namespace root\cimv2 -ClassName SoftwareLicensingService -ErrorAction Stop)
                if ($services.Count -ne 1) { throw 'ESU_LICENSING_SERVICE_AMBIGUOUS' }
                Invoke-EsuMethod -Instance $services[0] -Method InstallProductKey -Arguments @{ ProductKey = $keys[$year] }
                $product = Wait-EsuProduct -Year $year
                if ($product.PartialProductKey -cne $keys[$year].Substring($keys[$year].Length - 5)) {
                    throw 'ESU_INSTALLED_KEY_DOES_NOT_MATCH_SELECTED_YEAR'
                }
            }
            Write-EsuLog -Path $LogPath -Message "Year $year online activation requested."
            Invoke-EsuMethod -Instance $product -Method Activate
            $null = Wait-EsuProduct -Year $year -Licensed
            Write-EsuLog -Path $LogPath -Message "Year $year licensed state verified."
        }
        foreach ($year in $years) {
            $product = Get-EsuProduct -Year $year
            if ($null -eq $product -or $product.LicenseStatus -ne 1) { throw 'ESU_FINAL_VERIFICATION_FAILED' }
        }
        Write-EsuLog -Path $LogPath -Message 'All configured activation IDs are licensed. Installation complete.'
        return [pscustomobject]@{ Preview = $false; Years = $years }
    } finally {
        $keys.Clear()
    }
}

function Test-EsuDeployment {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $ConfigurationPath, [Parameter(Mandatory)][string] $LogPath)
    Assert-EsuHost
    Write-EsuLog -Path $LogPath -Message 'Read-only licensing detection started. Version=1.0.0'
    Assert-EsuPrerequisite
    $years = @(Read-EsuConfiguration -Path $ConfigurationPath)
    $compliant = $true
    foreach ($year in $years) {
        $product = Get-EsuProduct -Year $year
        if ($null -eq $product -or $product.LicenseStatus -ne 1) { $compliant = $false }
    }
    Write-EsuLog -Path $LogPath -Message "Detection complete. AllConfiguredYearsLicensed=$compliant"
    return $compliant
}

Export-ModuleMember -Function Write-EsuLog, Get-EsuErrorCode, Invoke-EsuInstallation, Test-EsuDeployment
