. "$PSScriptRoot\env.ps1"
$d = $Root; $c = "$d\client"
New-Item -ItemType Directory -Force "$d\dist" | Out-Null
$ndk = "$env:ANDROID_NDK_HOME\toolchains\llvm\prebuilt\windows-x86_64"
$strip = "$ndk\bin\llvm-strip.exe"
foreach ($a in $Abis) {
  $jni = "$c\flutter\android\app\src\main\jniLibs\$($a.Jni)"
  New-Item -ItemType Directory -Force $jni | Out-Null
  Copy-Item "$ndk\sysroot\usr\lib\$($a.Sys)\libc++_shared.so" $jni -Force
  Copy-Item "$Tools\target-android\$($a.Rust)\release\liblibrustdesk.so" "$jni\librustdesk.so" -Force
  foreach ($e in 'lan', 'link', 'rdp', 'noise') { Copy-Item "$Tools\target-$e-android\$($a.Rust)\release\libbyte$e.so" $jni -Force }
  foreach ($e in 'libbytelan', 'libbytelink', 'libbyterdp', 'libbytenoise', 'librustdesk') { & $strip --strip-unneeded "$jni\$e.so" }
  "strip $LASTEXITCODE"
}
# The licenses have to come with the app.
$legal = "$c\flutter\android\app\src\main\assets\legal"
if (Test-Path $legal) { Remove-Item $legal -Recurse -Force }
New-Item -ItemType Directory -Force $legal | Out-Null
Copy-Item "$d\LICENSE" "$legal\LICENSE.txt"; Copy-Item "$d\NOTICE.md" $legal; Copy-Item "$d\licenses" $legal -Recurse
Set-Location -LiteralPath "$c\flutter"
$env:GRADLE_OPTS = '-Dorg.gradle.jvmargs=-Xmx4g'
# One from before must not pass for the new one.
$built = "$c\flutter\build\app\outputs\flutter-apk"
Remove-Item "$built\app-*-release.apk", "$d\dist\ByteConnect*.apk" -ErrorAction SilentlyContinue
flutter build apk --release --target-platform android-arm64,android-arm --split-per-abi 2>&1 | ForEach-Object { "$_" } |
  Where-Object { $_ -notmatch 'available\)$' } | Select-Object -Last 60 | ForEach-Object { if ($_.Length -gt 400) { $_.Substring(0, 400) } else { $_ } }
$version = [regex]::Match((Get-Content "$c\flutter\pubspec.yaml" -Raw), '(?m)^version: ([0-9.]+)').Groups[1].Value
$bt = "$env:ANDROID_HOME\build-tools\35.0.0"
foreach ($a in $Abis) {
  $apk = "$built\app-$($a.Jni)-release.apk"
  if (-not (Test-Path $apk)) { "FAILED: no apk for $($a.Name)"; continue }
  $out = "$d\dist\ByteConnect-$version-$($a.Name).apk"
  Copy-Item $apk $out -Force
  & "$bt\apksigner.bat" verify --print-certs $out | Select-Object -First 3
  "signature exit $LASTEXITCODE"
  & "$bt\aapt2.exe" dump badging $out | Select-String -Pattern "^package|^application-label:|minSdk|sdkVersion|targetSdk|native-code|leanback"
  Get-Item $out | Select-Object Name, Length
}
