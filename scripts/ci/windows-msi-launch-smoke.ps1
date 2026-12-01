# Disposable Windows CI runner only. Refuse to alter an existing installation.
param(
  [Parameter(Mandatory = $true)][string]$Msi,
  [Parameter(Mandatory = $true)][string]$ConsoleSmoke,
  [string]$PreviousMsi,
  [string]$ExpectedVersion
)
$ErrorActionPreference = 'Stop'
$Msi = (Resolve-Path -LiteralPath $Msi).Path
$ConsoleSmoke = (Resolve-Path -LiteralPath $ConsoleSmoke).Path
$installDir = Join-Path $env:ProgramFiles 'Taskly'
$shortcut = Join-Path ([Environment]::GetFolderPath('CommonPrograms')) 'Taskly\Taskly.lnk'
function Find-Taskly {
  @(Get-ChildItem 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall' |
    Where-Object { $_.GetValue('DisplayName') -eq 'Taskly' })
}
function Invoke-Msi([string]$Arguments) {
  $proc = Start-Process msiexec.exe -ArgumentList @($Arguments, '/qn', '/norestart') -Wait -PassThru
  if ($proc.ExitCode -ne 0) { throw "msiexec failed ($($proc.ExitCode)): $Arguments" }
}
if ((Find-Taskly).Count -ne 0 -or (Test-Path $installDir) -or (Test-Path $shortcut)) {
  throw 'MSI smoke requires a clean disposable runner'
}
# The user's config/data root is independent of Program Files. Preserve a
# disposable marker across upgrade and uninstall; this is not a database
# migration test (the application acceptance suite owns that contract).
$dataRoot = Join-Path $HOME '.taskly'
$marker = Join-Path $dataRoot ('ci-msi-' + [guid]::NewGuid().ToString() + '.txt')
$rootExisted = Test-Path $dataRoot
$markerValue = [guid]::NewGuid().ToString()
$oldCode = $null
function Assert-DataMarker {
  if (-not (Test-Path -LiteralPath $marker) -or (Get-Content -LiteralPath $marker -Raw).Trim() -ne $markerValue) {
    throw 'MSI lifecycle changed the user data marker'
  }
}
try {
  New-Item -ItemType Directory -Force -Path $dataRoot | Out-Null
  Set-Content -LiteralPath $marker -Value $markerValue
  if ($PreviousMsi) {
    $PreviousMsi = (Resolve-Path -LiteralPath $PreviousMsi).Path
    Invoke-Msi ('/i "{0}"' -f $PreviousMsi)
    $old = Find-Taskly
    if ($old.Count -ne 1 -or $old[0].GetValue('DisplayVersion') -ne '0.1.0') { throw 'Released predecessor did not install as expected' }
    $oldCode = $old[0].PSChildName
    Assert-DataMarker
  }
  Invoke-Msi ('/i "{0}"' -f $Msi)
  $entries = Find-Taskly
  if ($entries.Count -ne 1) { throw "Expected one Taskly uninstall entry, got $($entries.Count)" }
  if ($ExpectedVersion -and $entries[0].GetValue('DisplayVersion') -ne $ExpectedVersion) { throw 'Installed version mismatch' }
  if ($oldCode -and $entries[0].PSChildName -eq $oldCode) { throw 'Upgrade retained predecessor product code' }
  Assert-DataMarker
  $exe = Join-Path $installDir 'Taskly.exe'
  if (-not (Test-Path -LiteralPath $exe)) { throw 'Installed Taskly.exe missing' }
  if (-not (Test-Path -LiteralPath $shortcut)) { throw 'Start Menu shortcut missing' }
  $shell = New-Object -ComObject WScript.Shell
  $target = $shell.CreateShortcut($shortcut).TargetPath
  if ($target -ne $exe) { throw "Unexpected shortcut target: $target" }
  & $ConsoleSmoke -Exe $exe
  Invoke-Msi ('/x "{0}"' -f $Msi)
  if ((Find-Taskly).Count -ne 0 -or (Test-Path $installDir) -or (Test-Path $shortcut)) {
    throw 'Uninstall left registration, install directory or Start Menu shortcut'
  }
  Assert-DataMarker
  if ($PreviousMsi) { 'OK: published 0.1.0 upgraded, launched and uninstalled; user data marker preserved' }
  else { 'OK: MSI clean install, installed executable console smoke, shortcut and uninstall' }
} finally {
  # Only remove the package installed by this test; the clean-runner preflight
  # ensures no preexisting Taskly registration is modified.
  if ((Find-Taskly).Count -gt 0) {
    foreach ($entry in (Find-Taskly)) { Invoke-Msi ('/x {0}' -f $entry.PSChildName) }
  }
  if (Test-Path -LiteralPath $marker) { Remove-Item -LiteralPath $marker }
  if (-not $rootExisted -and (Test-Path $dataRoot) -and @(Get-ChildItem -LiteralPath $dataRoot -Force).Count -eq 0) { Remove-Item -LiteralPath $dataRoot }
}
