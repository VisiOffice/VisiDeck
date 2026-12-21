# Install VisiDeck from its setup.exe on a Windows machine that never built
# it, open documents the way Explorer does, upgrade in place and uninstall:
#
#   tests/packaging/windows_install.ps1 -Setup <setup.exe> -Upgrade <later setup.exe> -Fixtures tests/fixtures
#
# Run by .github/workflows/windows.yml on a fresh runner. It installs per
# user into the default folder, which must not exist yet, and leaves the
# machine as it found it when it passes.
param(
  [Parameter(Mandatory = $true)][string]$Setup,
  [Parameter(Mandatory = $true)][string]$Upgrade,
  [Parameter(Mandatory = $true)][string]$Fixtures
)
$ErrorActionPreference = 'Stop'
$Setup = (Resolve-Path $Setup).Path
$Upgrade = (Resolve-Path $Upgrade).Path
$Fixtures = (Resolve-Path $Fixtures).Path

$manifest = Get-Content -Raw (Join-Path $PSScriptRoot '..\..\packaging\package.json') | ConvertFrom-Json
$appId = 'com.visioffice.VisiDeck'
$guid = '{FF660704-BE03-40C9-B33A-713DDDC0E136}'
if (($manifest.id -ne $appId -or $manifest.windows.app_id -ne $guid)) {
  throw "packaging/package.json no longer matches this test: id $($manifest.id), app_id $($manifest.windows.app_id)"
}
$installDir = Join-Path $env:LOCALAPPDATA 'Programs\VisiDeck'
$exe = Join-Path $installDir 'visideck.exe'
$uninstKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\$guid"
$lnk = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\VisiDeck.lnk'
$work = Join-Path $env:RUNNER_TEMP 'visideck install test'
if (Test-Path $installDir) { throw "$installDir already exists; refusing to install over it" }
if (Test-Path $work) { throw "$work already exists" }
New-Item -ItemType Directory -Path $work | Out-Null

function Fail($msg) { throw "FAIL: $msg" }

function Wait-Gone($path, $seconds) {
  $deadline = (Get-Date).AddSeconds($seconds)
  while ((Test-Path $path) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 250 }
  if (Test-Path $path) { Fail "$path still exists after $seconds s" }
}

function Install($setupExe, $label) {
  $log = Join-Path $work "install $label.log"
  $p = Start-Process -FilePath $setupExe -Wait -PassThru -ArgumentList @('--silent', "--log=`"$log`"")
  if ($p.ExitCode -ne 0) {
    Get-Content $log -ErrorAction SilentlyContinue | Select-Object -Last 30
    Fail "$label install exited $($p.ExitCode)"
  }
  Write-Host "  $label install: exit 0"
}

# Run the installed app headless on one frame, as Explorer would start it
# for a document when one is given: through the registered open command.
function Invoke-App($label, $document, $expect) {
  $png = Join-Path $work "$label.png"
  $tree = Join-Path $work "$label.json"
  $argList = @()
  if ($document) {
    $ext = [IO.Path]::GetExtension($document).TrimStart('.')
    $cmd = (Get-ItemProperty "HKCU:\Software\Classes\$appId.$ext\shell\open\command").'(default)'
    if ($cmd -ne "`"$exe`" `"%1`"") { Fail ".$ext open command is '$cmd'" }
    $argList += "`"$document`""
  }
  $argList += @('--snap', "`"$png`"", '--tree', "`"$tree`"")
  $p = Start-Process -FilePath $exe -ArgumentList $argList -PassThru
  if (-not $p.WaitForExit(120000)) { $p.Kill(); Fail "${label}: visideck.exe did not exit within 120 s" }
  if ($p.ExitCode -ne 0) { Fail "${label}: visideck.exe exited $($p.ExitCode)" }
  if (-not (Test-Path $png) -or (Get-Item $png).Length -lt 1000) { Fail "${label}: no rendered frame at $png" }
  $json = Get-Content -Raw -Encoding UTF8 $tree
  if (-not $json.Contains($expect)) { Fail "${label}: the window does not show '$expect'" }
  Write-Host "  ${label}: exit 0, $((Get-Item $png).Length)-byte frame showing '$expect'"
}

Write-Host '== environment'
# Give the installer and the app a PATH of Windows' own folders, so
# SDL3.dll and freetype.dll can only come from the installed app.
$env:PATH = @((Join-Path $env:SystemRoot 'System32'), $env:SystemRoot,
  (Join-Path $env:SystemRoot 'System32\Wbem'), (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0')) -join ';'
$env:SDL_VIDEODRIVER = 'dummy'; $env:SDL_AUDIODRIVER = 'dummy'
# Documents in a folder with spaces and non-ASCII letters in its name.
$docs = Join-Path $work 'Décks à ouvrir'
New-Item -ItemType Directory -Path $docs | Out-Null
Copy-Item (Join-Path $Fixtures 'four-slides-v2.vdeck') (Join-Path $docs 'Four slides.vdeck')
Copy-Item (Join-Path $Fixtures 'four-slides-v2.vdeck') (Join-Path $docs 'Older format.visideck')
Copy-Item (Join-Path $Fixtures 'standard.pptx') (Join-Path $docs 'Quarterly review.pptx')

Write-Host '== install'
Install $Setup 'first'
foreach ($f in 'visideck.exe', 'visideck.ico', 'SDL3.dll', 'freetype.dll', 'uninstall.exe', 'THIRD-PARTY.txt') {
  if (-not (Test-Path (Join-Path $installDir $f))) { Fail "$f was not installed" }
}
$sig = (Get-AuthenticodeSignature $exe).Status
Write-Host "  installed in $installDir (visideck.exe signature: $sig)"
$entry = Get-ItemProperty $uninstKey
if ($entry.DisplayName -ne 'VisiDeck') { Fail "Apps list name is '$($entry.DisplayName)'" }
$version1 = $entry.DisplayVersion
Write-Host "  Apps list: $($entry.DisplayName) $version1 by $($entry.Publisher)"
if (-not (Test-Path $lnk)) { Fail 'no Start menu shortcut' }
foreach ($ext in 'vdeck', 'visideck') {
  $progid = (Get-ItemProperty "HKCU:\Software\Classes\.$ext").'(default)'
  if ($progid -ne "$appId.$ext") { Fail ".$ext maps to '$progid'" }
  $icon = (Get-ItemProperty "HKCU:\Software\Classes\$appId.$ext\DefaultIcon").'(default)'
  Write-Host "  .$ext -> $progid, icon $icon"
}
# .pptx is offered under "Open with" only; VisiDeck never becomes its default.
$pptx = Get-ItemProperty 'HKCU:\Software\Classes\.pptx' -ErrorAction SilentlyContinue
if ($pptx.'(default)' -eq "$appId.pptx") { Fail '.pptx default was set to VisiDeck' }
$owp = Get-ItemProperty 'HKCU:\Software\Classes\.pptx\OpenWithProgids' -ErrorAction SilentlyContinue
if ($null -eq $owp -or -not ($owp.PSObject.Properties.Name -contains "$appId.pptx")) {
  Fail ".pptx\OpenWithProgids does not list $appId.pptx"
}
Write-Host "  .pptx -> Open with only ($appId.pptx)"

Write-Host '== run'
Invoke-App 'new deck' $null 'Next steps'
Invoke-App 'open .vdeck' (Join-Path $docs 'Four slides.vdeck') 'Fourth slide'
Invoke-App 'open .visideck' (Join-Path $docs 'Older format.visideck') 'Fourth slide'
Invoke-App 'open .pptx' (Join-Path $docs 'Quarterly review.pptx') 'Roadmap'

Write-Host '== reinstall and upgrade in place'
Install $Setup 'same version again'
Install $Upgrade 'upgrade'
$version2 = (Get-ItemProperty $uninstKey).DisplayVersion
if ($version2 -eq $version1) { Fail "still version $version1 after the upgrade" }
if (@(Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall' |
    Where-Object { (Get-ItemProperty $_.PSPath).DisplayName -eq 'VisiDeck' }).Count -ne 1) {
  Fail 'the Apps list has more than one VisiDeck after the upgrade'
}
Write-Host "  upgraded $version1 -> $version2 in place"
Invoke-App 'upgraded, open .vdeck' (Join-Path $docs 'Four slides.vdeck') 'Fourth slide'

Write-Host '== uninstall'
$p = Start-Process -FilePath (Join-Path $installDir 'uninstall.exe') -ArgumentList '--silent' -Wait -PassThru
if ($p.ExitCode -ne 0) { Fail "uninstall.exe exited $($p.ExitCode)" }
Wait-Gone $exe 60
Wait-Gone (Join-Path $installDir 'SDL3.dll') 10
Wait-Gone $installDir 10
if (Test-Path $uninstKey) { Fail 'the Apps list entry was left behind' }
if (Test-Path $lnk) { Fail 'the Start menu shortcut was left behind' }
foreach ($ext in 'vdeck', 'visideck', 'pptx') {
  if (Test-Path "HKCU:\Software\Classes\$appId.$ext") { Fail "ProgID $appId.$ext was left behind" }
  $left = (Get-ItemProperty "HKCU:\Software\Classes\.$ext" -ErrorAction SilentlyContinue).'(default)'
  if ($left -eq "$appId.$ext") { Fail ".$ext still maps to VisiDeck" }
  $owp = Get-ItemProperty "HKCU:\Software\Classes\.$ext\OpenWithProgids" -ErrorAction SilentlyContinue
  if ($owp -and ($owp.PSObject.Properties.Name -contains "$appId.$ext")) { Fail ".$ext Open with still lists VisiDeck" }
}
foreach ($f in Get-ChildItem $docs) {
  if (-not (Test-Path $f.FullName)) { Fail "uninstall removed the document $($f.Name)" }
}
Write-Host '  app folder, Apps list entry, shortcut and file associations removed; documents kept'
Remove-Item -Recurse -Force $work
Write-Host 'PASS'
