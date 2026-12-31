#requires -Version 5.1
<#
Offline regression checks for the post-lab snapshot collector.
Synthetic command stubs prevent collection of real CI or workstation evidence.
Run in Windows PowerShell 5.1: .\tests\test-collect-volatile-snapshot.ps1
#>
$ErrorActionPreference = 'Stop'
$collector = Join-Path $PSScriptRoot '..\scripts\collect-volatile-snapshot.ps1'
$root = Join-Path ([System.IO.Path]::GetTempPath()) ("snapshot-tests-" + [guid]::NewGuid())

# Parse without executing to detect syntax errors.
$tokens = $null
$errors = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($collector, [ref]$tokens, [ref]$errors)
if ($errors.Count -ne 0) { throw ($errors | Out-String) }

# Replace host queries with deterministic synthetic data for this test scope.
function query.exe { 'Synthetic logged-on users' }
function netstat.exe { 'Synthetic network connections' }
function net.exe { 'Synthetic mapped drives' }
function Get-CimInstance { [pscustomobject]@{ LastBootUpTime = [datetime]'2026-11-09T10:00:00' } }
function Get-Process {
  [pscustomobject]@{
    ProcessName = 'SyntheticProcess'
    Id = 123
    CPU = 0
    WorkingSet64 = 4096
    StartTime = [datetime]'2026-11-09T10:00:00'
  }
}
function Get-History { [pscustomobject]@{ Id = 1; CommandLine = 'Synthetic command' } }
function Get-Clipboard { 'Synthetic clipboard' }

function Assert-True([bool]$Condition, [string]$Message) {
  if (-not $Condition) { throw $Message }
}

function Test-Manifest([string]$Folder, [bool]$WithClipboard) {
  $expected = @('SystemTime.txt', 'LoggedOnUsers.txt', 'NetworkConnections.txt',
    'MappedDrives.txt', 'RunningProcesses.csv', 'SessionHistory.csv')
  if ($WithClipboard) { $expected += 'Clipboard.txt' }
  $records = @(Import-Csv -LiteralPath (Join-Path $Folder 'SHA256_Manifest.csv'))
  Assert-True ($records.Count -eq $expected.Count) 'Unexpected manifest count.'
  Assert-True (@(Compare-Object ($expected | Sort-Object) ($records.FileName | Sort-Object)).Count -eq 0) 'Unexpected manifest entries.'
  foreach ($record in $records) {
    $actual = (Get-FileHash -LiteralPath (Join-Path $Folder $record.FileName) -Algorithm SHA256).Hash
    Assert-True ($actual -eq $record.SHA256) "Hash mismatch: $($record.FileName)"
  }
  $clipboardExists = Test-Path -LiteralPath (Join-Path $Folder 'Clipboard.txt')
  Assert-True ($clipboardExists -eq $WithClipboard) 'Unexpected clipboard output.'
  Assert-True ((Get-Content -LiteralPath (Join-Path $Folder 'LoggedOnUsers.txt') -Raw).Trim() -eq 'Synthetic logged-on users') 'Native-command stub not used.'
}

try {
  & $collector -Phase Before -OutputRoot $root -IncludeClipboard
  $before = Join-Path $root 'Before'
  Test-Manifest $before $true
  Write-Host 'PASS: fresh Before capture and seven matching artifact hashes.'

  & $collector -Phase After -OutputRoot $root
  $after = Join-Path $root 'After'
  Test-Manifest $after $false
  Write-Host 'PASS: fresh After capture with six matching hashes; no clipboard file.'

  # Add an unrelated artifact to imitate a prior or partial evidence directory.
  Set-Content -LiteralPath (Join-Path $before 'PriorEvidence.txt') -Value 'Preserve this evidence.'
  $originals = @(Get-ChildItem -LiteralPath $before -File | Sort-Object Name | Get-FileHash -Algorithm SHA256)
  $rejected = $false
  try { & $collector -Phase Before -OutputRoot $root } catch {
    $rejected = $_.Exception.Message -like 'Evidence directory already exists:*'
  }
  Assert-True $rejected 'Repeat capture did not reject an existing phase.'
  $current = @(Get-ChildItem -LiteralPath $before -File | Sort-Object Name | Get-FileHash -Algorithm SHA256)
  Assert-True (@(Compare-Object $originals $current -Property Path, Hash).Count -eq 0) 'Existing evidence or manifest was modified.'
  Write-Host 'PASS: repeat capture rejected with all prior files and hashes unchanged.'

  # An interrupted (empty) phase must also be preserved.
  $partialRoot = Join-Path $root 'Partial'
  New-Item -ItemType Directory -Path (Join-Path $partialRoot 'Before') -Force | Out-Null
  $rejected = $false
  try { & $collector -Phase Before -OutputRoot $partialRoot } catch {
    $rejected = $_.Exception.Message -like 'Evidence directory already exists:*'
  }
  Assert-True $rejected 'Existing empty phase was not rejected.'
  Assert-True (@(Get-ChildItem -LiteralPath (Join-Path $partialRoot 'Before') -Force).Count -eq 0) 'Partial phase changed.'
  Write-Host 'PASS: empty prior capture rejected without modification.'
}
finally {
  if (Test-Path -LiteralPath $root) {
    Remove-Item -LiteralPath $root -Recurse -Force
  }
}
