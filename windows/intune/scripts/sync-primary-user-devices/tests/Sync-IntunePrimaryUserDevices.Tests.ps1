BeforeAll {
  $topicRoot = Split-Path -Parent $PSScriptRoot
  $helperPath = Join-Path (
    $topicRoot
  ) "Sync-IntunePrimaryUserDevices.Helpers.psm1"
  Import-Module $helperPath -Force
}

Describe "Sync-IntunePrimaryUserDevices script quality" {
  It "parses without syntax errors" {
    $scriptPath = Join-Path (
      (Split-Path -Parent $PSScriptRoot)
    ) "Sync-IntunePrimaryUserDevices.ps1"
    $tokens = $null
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile(
      $scriptPath,
      [ref]$tokens,
      [ref]$errors
    )

    $errors | Should -BeNullOrEmpty
  }

  It "declares SupportsShouldProcess" {
    $scriptPath = Join-Path (
      (Split-Path -Parent $PSScriptRoot)
    ) "Sync-IntunePrimaryUserDevices.ps1"
    $content = Get-Content -LiteralPath $scriptPath -Raw

    $content | Should -Match (
      '\[CmdletBinding\(SupportsShouldProcess,\s*ConfirmImpact\s*=\s*"Medium"\)\]'
    )
  }

  It "uses no destructive Graph DELETE request" {
    $scriptPath = Join-Path (
      (Split-Path -Parent $PSScriptRoot)
    ) "Sync-IntunePrimaryUserDevices.ps1"
    $content = Get-Content -LiteralPath $scriptPath -Raw

    $content | Should -Not -Match '-Method\s+DELETE'
  }
}

Describe "CMTrace logging" {
  It "formats information messages as CMTrace type 1" {
    $timestamp = [datetimeoffset]::Parse(
      "2026-10-14T20:15:16.123+02:00"
    )

    $line = Format-CMTraceLogLine `
      -Level INFO `
      -Message "Completed." `
      -Timestamp $timestamp

    $line | Should -Match '^<!\[LOG\[Completed\.\]LOG\]!>'
    $line | Should -Match 'time="20:15:16\.123\+120"'
    $line | Should -Match 'date="10-14-2026"'
    $line | Should -Match 'type="1"'
  }

  It "maps errors to CMTrace type 3 and removes line breaks" {
    $line = Format-CMTraceLogLine `
      -Level ERROR `
      -Message "First`r`nSecond"

    $line | Should -Match 'type="3"'
    $line | Should -Match 'First  Second'
    $line | Should -Not -Match "`r|`n"
  }
}
