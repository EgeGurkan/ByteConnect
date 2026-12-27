# The window (Flutter), and everything together in one ByteConnect.exe.
. "$PSScriptRoot\env.ps1"
$d = $Root; $c = "$d\client"
$env:CMAKE_POLICY_VERSION_MINIMUM = '3.5'
Set-Location -LiteralPath "$c\flutter"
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
  python .\generate.py -f $stage -o . -e "$stage\ByteConnect.exe" 2>&1 | ForEach-Object { "$_" } | Where-Object { $_ -notmatch 'Compiling' } | Select-Object -Last 12
} finally { [IO.File]::WriteAllText($m, $old) }
$exe = "$Tools\target\release\rustdesk-portable-packer.exe"
if (Test-Path $exe) { Copy-Item $exe "$d\dist\ByteConnect.exe" -Force; $i = Get-Item "$d\dist\ByteConnect.exe"; "$($i.Name) $([math]::Round($i.Length/1MB,1)) MB, $($i.VersionInfo.ProductName) $($i.VersionInfo.FileVersion)" } else { 'FAILED: no packer' }
