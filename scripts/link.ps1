# check | test [filter] | build : the engine between the devices (link/)
param([string]$Do = 'check', [string]$Filter = '')
$ErrorActionPreference = 'Continue'
. "$PSScriptRoot\env.ps1"; $env:RUSTUP_TOOLCHAIN='stable'; $env:CARGO_BUILD_JOBS='14'
Set-Location "$Root\link"
if ($Do -eq 'check') { $env:CARGO_TARGET_DIR="$Tools\target-link"; $o = cargo check --tests 2>&1 | % { "$_" }; $o | ? { $_ -match '^(error|warning)|^ +-->|^ +\|.*[\^~]|expected|found |help:|Finished|^\d+ +\|' } | select -First 110 }
if ($Do -eq 'test') { $env:CARGO_TARGET_DIR="$Tools\target-link"; $env:CARGO_PROFILE_DEV_OPT_LEVEL='1'; $o = cargo test --lib -- --test-threads 8 $Filter 2>&1 | % { "$_" }; $o | ? { $_ -match '^(error|test )|^ +-->|panicked|never:|left:|right:|Mbit|assertion|^warning: unused|no way|stuck' } | select -First 90 }
if ($Do -eq 'win') { $env:CARGO_TARGET_DIR="$Tools\target-link-rel"; $env:RUSTFLAGS='-C target-feature=+crt-static'; cargo build --release --lib 2>&1 | % { "$_" } | ? { $_ -match '^error|-->|Finished' }; ls "$Tools\target-link-rel\release\bytelink.dll" | % { "$($_.Name) $($_.Length) $($_.LastWriteTime)" } }
if ($Do -eq 'android') { Remove-Item env:RUSTFLAGS -EA 0; $env:CARGO_TARGET_DIR="$Tools\target-link-android"; $env:CFLAGS_aarch64_linux_android='--target=aarch64-linux-android21'; $env:CXXFLAGS_aarch64_linux_android='--target=aarch64-linux-android21'; $env:CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS='--cfg curve25519_dalek_backend="serial"'
  cargo ndk --platform 21 --target aarch64-linux-android build --release --lib 2>&1 | % { "$_" } | ? { $_ -match '^error|-->|Finished|undefined|ld' } | select -First 40; ls "$Tools\target-link-android\aarch64-linux-android\release\libbytelink.so" | % { "$($_.Name) $($_.Length) $($_.LastWriteTime)" } }
