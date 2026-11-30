# Disposable Windows CI runner only. Refuse to alter an existing installation.
param(
  [Parameter(Mandatory = $true)][string]$Msi,
  [Parameter(Mandatory = $true)][string]$ConsoleSmoke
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
try {
  Invoke-Msi ('/i "{0}"' -f $Msi)
  $entries = Find-Taskly
  if ($entries.Count -ne 1) { throw "Expected one Taskly uninstall entry, got $($entries.Count)" }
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
  'OK: MSI clean install, installed executable console smoke, shortcut and uninstall'
} finally {
  # Only remove the package installed by this test; the clean-runner preflight
  # ensures no preexisting Taskly registration is modified.
  if ((Find-Taskly).Count -gt 0) {
    Invoke-Msi ('/x "{0}"' -f $Msi)
  }
}
