param([string]$Out = '')
. "$PSScriptRoot\env.ps1"
if (-not $Out) { $Out = "$Root\dist\ByteConnect.apk" }
$d = $Root; $c = "$d\client"
$jni = "$c\flutter\android\app\src\main\jniLibs\arm64-v8a"
New-Item -ItemType Directory -Force $jni, "$d\dist" | Out-Null
$strip = "$env:ANDROID_NDK_HOME\toolchains\llvm\prebuilt\windows-x86_64\bin\llvm-strip.exe"
Copy-Item "$env:ANDROID_NDK_HOME\toolchains\llvm\prebuilt\windows-x86_64\sysroot\usr\lib\aarch64-linux-android\libc++_shared.so" $jni -Force
Copy-Item "$Tools\target-android\aarch64-linux-android\release\liblibrustdesk.so" "$jni\librustdesk.so" -Force
Copy-Item "$Tools\target-lan-android\aarch64-linux-android\release\libbytelan.so", "$Tools\target-link-android\aarch64-linux-android\release\libbytelink.so", "$Tools\target-rdp-android\aarch64-linux-android\release\libbyterdp.so" $jni -Force
& $strip --strip-unneeded "$jni\libbytelan.so"
& $strip --strip-unneeded "$jni\libbytelink.so"
& $strip --strip-unneeded "$jni\libbyterdp.so"
& $strip --strip-unneeded "$jni\librustdesk.so"; "strip $LASTEXITCODE"
# The licenses have to come with the app.
$legal = "$c\flutter\android\app\src\main\assets\legal"
if (Test-Path $legal) { Remove-Item $legal -Recurse -Force }
New-Item -ItemType Directory -Force $legal | Out-Null
Copy-Item "$d\LICENSE" "$legal\LICENSE.txt"; Copy-Item "$d\NOTICE.md" $legal; Copy-Item "$d\licenses" $legal -Recurse
Set-Location -LiteralPath "$c\flutter"
$env:GRADLE_OPTS = '-Dorg.gradle.jvmargs=-Xmx4g'
# One from before must not pass for the new one.
$apk = "$c\flutter\build\app\outputs\flutter-apk\app-arm64-v8a-release.apk"
Remove-Item $apk -ErrorAction SilentlyContinue
flutter build apk --release --target-platform android-arm64 --split-per-abi 2>&1 | ForEach-Object { "$_" } |
  Where-Object { $_ -notmatch 'available\)$' } | Select-Object -Last 60 | ForEach-Object { if ($_.Length -gt 400) { $_.Substring(0, 400) } else { $_ } }
if (Test-Path $apk) {
  Copy-Item $apk $Out -Force
  $bt = "$env:ANDROID_HOME\build-tools\35.0.0"
  & "$bt\apksigner.bat" verify --print-certs $Out | Select-Object -First 3
  "signature exit $LASTEXITCODE"
  & "$bt\aapt2.exe" dump badging $Out | Select-String -Pattern "^package|^application-label:|minSdk|sdkVersion|targetSdk|native-code"
  Get-Item $Out | Select-Object Name, Length
} else { 'FAILED: no apk' }
