function Format-CMTraceLogLine {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)]
    [ValidateSet("DEBUG", "INFO", "WARN", "ERROR")]
    [string]$Level,

    [Parameter(Mandatory)]
    [string]$Message,

    [datetimeoffset]$Timestamp = [datetimeoffset]::Now,

    [string]$Component = "IntunePrimaryUserDeviceSync"
  )

  $type = switch ($Level) {
    "DEBUG" { 1 }
    "INFO" { 1 }
    "WARN" { 2 }
    "ERROR" { 3 }
  }
  $safeMessage = $Message.Replace("`r", " ").Replace("`n", " ")
  $safeMessage = $safeMessage.Replace("]LOG]!>", "]LOG] >")
  $offsetMinutes = [int]$Timestamp.Offset.TotalMinutes
  $offset = if ($offsetMinutes -ge 0) {
    "+$offsetMinutes"
  } else {
    [string]$offsetMinutes
  }

  $template = (
    '<![LOG[{0}]LOG]!><time="{1:HH:mm:ss.fff}{2}" date="{1:MM-dd-yyyy}" ' +
    'component="{3}" context="" type="{4}" thread="{5}" file="">'
  )
  return $template -f `
    $safeMessage, `
    $Timestamp, `
    $offset, `
    $Component, `
    $type, `
    [System.Environment]::CurrentManagedThreadId
}

function Write-CMTraceLog {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)]
    [string]$Path,

    [Parameter(Mandatory)]
    [ValidateSet("DEBUG", "INFO", "WARN", "ERROR")]
    [string]$Level,

    [Parameter(Mandatory)]
    [string]$Message,

    [string]$Component = "IntunePrimaryUserDeviceSync"
  )

  $line = Format-CMTraceLogLine `
    -Level $Level `
    -Message $Message `
    -Component $Component
  Add-Content -LiteralPath $Path -Value $line -Encoding utf8 -WhatIf:$false
  Write-Information $line -InformationAction Continue
}

function Get-SyncDeviceAttributeState {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][System.Collections.IDictionary]$Device,
    [Parameter(Mandatory)][guid]$ObjectId,
    [Parameter(Mandatory)][guid]$DeviceId
  )

  if ([guid]$Device.id -ne $ObjectId -or [guid]$Device.deviceId -ne $DeviceId) {
    throw "Entra object ID/deviceId changed or mismatched."
  }
  if (-not $Device.Contains("extensionAttributes")) {
    throw "Graph omitted extensionAttributes; refusing to assume an empty value."
  }
  $attributes = $Device.extensionAttributes
  if ($null -ne $attributes -and $attributes -isnot [System.Collections.IDictionary]) {
    throw "Unexpected extensionAttributes representation."
  }
  $result = @{}
  foreach ($number in 1..15) {
    $key = "extensionAttribute$number"
    $value = if ($null -ne $attributes -and $attributes.Contains($key)) { $attributes[$key] } else { $null }
    if ($null -ne $value -and $value -isnot [string]) { throw "Non-string $key value." }
    $result[$key] = $value
  }
  return $result
}

Export-ModuleMember -Function Format-CMTraceLogLine, Write-CMTraceLog, Get-SyncDeviceAttributeState
