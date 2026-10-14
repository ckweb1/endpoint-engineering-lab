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
  Add-Content -LiteralPath $Path -Value $line -Encoding utf8
  Write-Information $line -InformationAction Continue
}

Export-ModuleMember -Function Format-CMTraceLogLine, Write-CMTraceLog
