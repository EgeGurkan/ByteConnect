# Everything: engines, cores, APK, EXE. -NoEngine leaves link/ and lan/ as they were built last.
param([switch]$NoEngine)
. "$PSScriptRoot\env.ps1"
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
  (Start-Part 'lan' 'lan.ps1') | Wait-Process; Show-Part 'lan'
}
(Start-Part 'core-win' 'core_windows.ps1'), (Start-Part 'core-android' 'core_android.ps1') | Wait-Process; Show-Part 'core-win', 'core-android'
# Both use the same Flutter project, so one after the other.
(Start-Part 'apk' 'apk.ps1') | Wait-Process; Show-Part 'apk'
(Start-Part 'exe' 'windows.ps1') | Wait-Process; Show-Part 'exe'
