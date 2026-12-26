. "$PSScriptRoot\env.ps1"
# Built once, when they are missing.
foreach ($l in @(@('sodium', 'libsodium', 'libsodium.a'), @('openssl', 'openssl', 'libssl.a'))) {
  $n = $l[0]
  if (Test-Path "$Tools\inst-$n\arm64-android\lib\$($l[2])") { continue }
  $m = "$Tools\android-$n"; New-Item -ItemType Directory -Force $m | Out-Null
  [IO.File]::WriteAllText("$m\vcpkg.json", ('{"dependencies":["' + $l[1] + '"],"vcpkg-configuration":{"default-registry":{"kind":"builtin","baseline":"9e593bb18ea69cc5095e012465dcd675a822ed0d"},"overlay-triplets":["' + ("$Root\client\res\vcpkg-triplets" -replace '\\', '/') + '"]}}'))
  $env:VCPKG_MAX_CONCURRENCY = '12'; Set-Location $m
  & "$env:VCPKG_ROOT\vcpkg.exe" install --triplet arm64-android --host-triplet x64-windows-static --x-install-root="$Tools\inst-$n" --x-buildtrees-root="$Tools\bt-$n" --x-packages-root="$Tools\pk-$n" | Select-Object -Last 14
  if ($LASTEXITCODE -ne 0) { "FAILED $n"; exit 1 }
}
$env:OPENSSL_NO_VENDOR = '1'
$env:AARCH64_LINUX_ANDROID_OPENSSL_DIR = "$Tools\inst-openssl\arm64-android"
$env:AARCH64_LINUX_ANDROID_OPENSSL_STATIC = '1'
$env:SODIUM_LIB_DIR = "$Tools\inst-sodium\arm64-android\lib"
$env:CARGO_TARGET_DIR = "$Tools\target-android"
# On Windows cc-rs drops the API level from the target.
$env:CFLAGS_aarch64_linux_android = '--target=aarch64-linux-android21'
$env:CXXFLAGS_aarch64_linux_android = '--target=aarch64-linux-android21'
$env:BINDGEN_EXTRA_CLANG_ARGS_aarch64_linux_android = "--target=aarch64-linux-android21 --sysroot=$($Tools -replace '\\','/')/tools/android-sdk/ndk/28.2.13676358/toolchains/llvm/prebuilt/windows-x86_64/sysroot"
Set-Location -LiteralPath "$Root\client"
cargo ndk --platform 21 --target aarch64-linux-android build --locked --release --features flutter,hwcodec -j 16 2>&1 |
  ForEach-Object { "$_" } | Where-Object { $_ -notmatch '^\s*(Compiling|Downloaded|Downloading|Checking)|rerun-if|RemoteException' } |
  Where-Object { $_ -notmatch '^\s+[A-Z_a-z0-9-]+ = |cargo:rustc|cargo:info' } | Select-Object -Last 90 | ForEach-Object { if ($_.Length -gt 500) { $_.Substring(0, 500) } else { $_ } }
Get-Item "$Tools\target-android\aarch64-linux-android\release\liblibrustdesk.so" -ErrorAction SilentlyContinue | Select-Object Name, Length, LastWriteTime
