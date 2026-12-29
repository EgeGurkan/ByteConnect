# Everything: engines, cores, APK, EXE. -NoEngine leaves link/, rdp/, lan/ and noise/ as they were built last.
param([switch]$NoEngine)
. "$PSScriptRoot\env.ps1"
# The compilers write the place of the source into the programs. So the work happens in a copy at a
# neutral place, and nothing about the folders of the developer gets into a release.
$copy = "$Tools\src\ByteConnect"
if ($Root -ne $copy) {
  robocopy $Root $copy /MIR /XJ /XD .git upstream signing private dist target build .dart_tool .gradle .kotlin ephemeral jniLibs __pycache__ /XF .flutter-plugins .flutter-plugins-dependencies local.properties data.bin app_metadata.toml Runner.res version.rs /NFL /NDL /NJH /NJS | Out-Null
  if ($LASTEXITCODE -ge 8) { throw 'The copy of the source failed' }
  $global:LASTEXITCODE = 0 # robocopy says 1 to 7 when all is well
  if (-not (Test-Path "$copy\client\target")) { New-Item -ItemType Directory -Force "$Tools\target" | Out-Null; cmd /c mklink /J "$copy\client\target" "$Tools\target" | Out-Null }
  & "$copy\scripts\build_all.ps1" -NoEngine:$NoEngine
  New-Item -ItemType Directory -Force "$Root\dist" | Out-Null
  Remove-Item "$Root\dist\ByteConnect*.apk" -ErrorAction SilentlyContinue
  Copy-Item "$copy\dist\ByteConnect.exe", "$copy\dist\ByteConnect*.apk" "$Root\dist" -Force
  return
}
$log = "$Tools\release-logs"; New-Item -ItemType Directory -Force $log | Out-Null
function Start-Part([string]$Name, [string]$File, [string]$More = '') {
  Start-Process powershell -WindowStyle Hidden -PassThru -RedirectStandardOutput "$log\$Name.txt" -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot\$File`" $More"
}
function Show-Part([string[]]$Names) {
  foreach ($n in $Names) {
    $t = Get-Content "$log\$n.txt"; "$(Get-Date -Format HH:mm:ss) $n : $(($t | Where-Object { $_ -match '^error|FAILED|Finished|Built|MB,' }) -join ' / ')"
    if ($t -match '^error|FAILED') { throw "$n failed, see $log\$n.txt" }
  }
}
if (-not $NoEngine) {
  (Start-Part 'link-win' 'link.ps1' 'win'), (Start-Part 'link-android' 'link.ps1' 'android') | Wait-Process; Show-Part 'link-win', 'link-android'
  (Start-Part 'rdp-win' 'rdp.ps1' 'win'), (Start-Part 'rdp-android' 'rdp.ps1' 'android') | Wait-Process; Show-Part 'rdp-win', 'rdp-android'
  (Start-Part 'lan' 'lan.ps1') | Wait-Process; Show-Part 'lan'
  (Start-Part 'noise-win' 'noise.ps1' 'win'), (Start-Part 'noise-android' 'noise.ps1' 'android') | Wait-Process; Show-Part 'noise-win', 'noise-android'
}
(Start-Part 'core-win' 'core_windows.ps1'), (Start-Part 'core-android' 'core_android.ps1') | Wait-Process; Show-Part 'core-win', 'core-android'
# The updater compares this number, so a stale one would offer an old release forever.
$want = [regex]::Match((Get-Content "$Root\client\Cargo.toml" -Raw), '(?m)^version = (".+?")').Groups[1].Value
if (-not (Select-String -LiteralPath "$Root\client\src\version.rs" -SimpleMatch $want -Quiet)) { throw "The cores were not built as $want" }
# Both use the same Flutter project, so one after the other.
(Start-Part 'apk' 'apk.ps1') | Wait-Process; Show-Part 'apk'
(Start-Part 'exe' 'windows.ps1'), (Start-Part 'setup' 'setup_apk.ps1') | Wait-Process; Show-Part 'exe', 'setup'
