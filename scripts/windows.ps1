# The window (Flutter), and everything together in one ByteConnect.exe.
. "$PSScriptRoot\env.ps1"
$d = $Root; $c = "$d\client"
$env:CMAKE_POLICY_VERSION_MINIMUM = '3.5'
# What makes the sound and the picture of calls, as the plugin names it. It is fetched once.
$rtc = "$Tools\tools\libwebrtc-m150.7871.10"
if (-not (Test-Path "$rtc\libwebrtc\lib\libwebrtc.dll")) {
  New-Item -ItemType Directory -Force $rtc | Out-Null
  curl.exe -sSL -o "$rtc\libwebrtc.zip" 'https://github.com/webrtc-sdk/webrtc-build/releases/download/m150.7871.10/libwebrtc-win-x64-release.zip'
  if ((Get-FileHash "$rtc\libwebrtc.zip").Hash -ne '07BBC368878AA79B4E1DC30F94F6184F34CE6D9B7BEC48452B0850221BE98120') { 'FAILED: another libwebrtc'; exit 1 }
  Expand-Archive "$rtc\libwebrtc.zip" "$rtc\new" -Force
  $lib = Get-ChildItem "$rtc\new" -Recurse -Filter libwebrtc.dll | Select-Object -First 1
  Move-Item $lib.Directory.Parent.FullName "$rtc\libwebrtc"
  Remove-Item "$rtc\new", "$rtc\libwebrtc.zip" -Recurse -Force -ErrorAction SilentlyContinue
}
$env:FLUTTER_WEBRTC_LIBWEBRTC_DIR = "$rtc\libwebrtc" -replace '\\', '/'
Set-Location -LiteralPath "$c\flutter"
# The list of the plugins is made again: the copy of the source brings an old one.
flutter pub get 2>&1 | Out-Null
flutter build windows --release --no-pub 2>&1 | ForEach-Object { "$_" } | Where-Object { $_ -match 'error|Built|FAILED|Exception' } | Select-Object -Last 15
if ($LASTEXITCODE -ne 0) { 'FAILED flutter'; exit 1 }
$stage = "$Tools\stage\ByteConnect"
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Force $stage, "$stage\usbmmidd_v2\x64", "$d\dist" | Out-Null
Copy-Item "$c\flutter\build\windows\x64\runner\Release\*" $stage -Recurse -Force
# The network of the LAN bridge, and the signed adapter driver of WireGuard that it uses.
Copy-Item "$Tools\target-lan\release\ByteConnectLan.exe" $stage -Force
Copy-Item "$d\third_party\windows\wintun.dll" $stage -Force
# The connections between the devices (link/).
Copy-Item "$Tools\target-link-rel\release\bytelink.dll" $stage -Force
# The noise suppression of the calls (noise/).
Copy-Item "$Tools\target-noise-rel\release\bytenoise.dll" $stage -Force
# Remote Desktop sessions (rdp/).
Copy-Item "$Tools\target-rdp-rel\release\byterdp.dll" $stage -Force
# Virtual display driver: a computer without a monitor still has a screen to share.
$u = "$d\third_party\windows\usbmmidd_v2"
Copy-Item "$u\License.txt", "$u\usbmmidd.cat", "$u\usbmmIdd.inf", "$u\idd_instructions.txt" "$stage\usbmmidd_v2" -Force
Copy-Item "$u\x64\usbmmIdd.dll" "$stage\usbmmidd_v2\x64" -Force
# Open-source license and third-party notices bundled with the Windows distribution.
Copy-Item "$d\LICENSE" "$stage\LICENSE.txt" -Force
Copy-Item "$d\NOTICE.md" "$stage\NOTICE.md" -Force
if (Test-Path "$d\licenses") { Copy-Item "$d\licenses" "$stage\licenses" -Recurse -Force }
Copy-Item "$d\LICENSE" "$d\dist\LICENSE.txt" -Force
Copy-Item "$d\NOTICE.md" "$d\dist\NOTICE.md" -Force
Copy-Item "$c\flutter\build\windows\x64\runner\ByteConnect.dir\Release\Runner.res" "$c\libs\portable\Runner.res" -Force
Get-ChildItem $stage | Select-Object Name, Length | Format-Table -AutoSize
# A packer that is left from before would hide a failed build.
Remove-Item "$Tools\target\release\rustdesk-portable-packer.exe" -ErrorAction Ignore
$m = "$c\res\manifest.xml"
$old = [IO.File]::ReadAllText($m)
try {
  [IO.File]::WriteAllText($m, (($old -split "`n" | Where-Object { $_ -notmatch 'dpiAware' }) -join "`n"))
  Set-Location -LiteralPath "$c\libs\portable"
  python .\generate.py -f $stage -o . -e "$stage\ByteConnect.exe" 2>&1 | ForEach-Object { "$_" } | Where-Object { $_ -notmatch 'Compiling|^Processing' } | Select-Object -Last 12
} finally { [IO.File]::WriteAllText($m, $old) }
$exe = "$Tools\target\release\rustdesk-portable-packer.exe"
if (Test-Path $exe) { Copy-Item $exe "$d\dist\ByteConnect.exe" -Force; $i = Get-Item "$d\dist\ByteConnect.exe"; "$($i.Name) $([math]::Round($i.Length/1MB,1)) MB, $($i.VersionInfo.ProductName) $($i.VersionInfo.FileVersion)" } else { 'FAILED: no packer' }
