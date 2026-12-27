# check | test [filter] | win | android : the Remote Desktop sessions (rdp/)
param([string]$Do = 'check', [string]$Filter = '')
$ErrorActionPreference = 'Continue'
. "$PSScriptRoot\env.ps1"; $env:RUSTUP_TOOLCHAIN='stable'; $env:CARGO_BUILD_JOBS='14'; $env:CMAKE_POLICY_VERSION_MINIMUM='3.5'
# The sound library is built with the cmake that vcpkg brought along.
$cmake = Get-ChildItem "$env:VCPKG_ROOT\downloads\tools\cmake-*\*\bin\cmake.exe" -ErrorAction SilentlyContinue | Select-Object -Last 1
$ninja = Get-ChildItem "$env:VCPKG_ROOT\downloads\tools\ninja-*\ninja.exe" -ErrorAction SilentlyContinue | Select-Object -Last 1
foreach ($t in $cmake, $ninja) { if ($t) { $env:Path = "$($t.DirectoryName);$env:Path" } }
Set-Location -LiteralPath "$Root\rdp"
if ($Do -eq 'check') { $env:CARGO_TARGET_DIR="$Tools\target-rdp"; cargo check --tests --examples 2>&1 | % { "$_" } | ? { $_ -match '^(error|warning)|^ +-->|^ +\|.*[\^~]|expected|found |help:|Finished|^\d+ +\|' } | select -First 110 }
if ($Do -eq 'test') { $env:CARGO_TARGET_DIR="$Tools\target-rdp"; $env:CARGO_PROFILE_DEV_OPT_LEVEL='1'; cargo test --lib -- $Filter 2>&1 | % { "$_" } | ? { $_ -match '^(error|test )|^ +-->|panicked|never:|left:|right:|assertion|^warning: unused' } | select -First 90 }
if ($Do -eq 'win') { $env:CARGO_TARGET_DIR="$Tools\target-rdp-rel"; $env:RUSTFLAGS='-C target-feature=+crt-static'; cargo build --release --lib 2>&1 | % { "$_" } | ? { $_ -match '^error|-->|Finished|unresolved' }; ls "$Tools\target-rdp-rel\release\byterdp.dll" | % { "$($_.Name) $($_.Length) $($_.LastWriteTime)" } }
if ($Do -eq 'android') { $env:CMAKE_GENERATOR='Ninja'; $env:CARGO_TARGET_DIR="$Tools\target-rdp-android"; $env:CFLAGS_aarch64_linux_android='--target=aarch64-linux-android26'; $env:CXXFLAGS_aarch64_linux_android='--target=aarch64-linux-android26'; $env:CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS='--cfg curve25519_dalek_backend="serial"'
  cargo ndk --platform 26 --target aarch64-linux-android build --release --lib 2>&1 | % { "$_" } | ? { $_ -match '^error|-->|Finished|undefined' } | select -First 40; ls "$Tools\target-rdp-android\aarch64-linux-android\release\libbyterdp.so" | % { "$($_.Name) $($_.Length) $($_.LastWriteTime)" } }