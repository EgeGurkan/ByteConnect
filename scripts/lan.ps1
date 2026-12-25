# The room network (lan/): all | win | android
param([string]$Do = 'all')
$ErrorActionPreference = 'Continue'
. "$PSScriptRoot\env.ps1"; $env:RUSTUP_TOOLCHAIN='stable'; $env:CARGO_BUILD_JOBS='14'
Set-Location -LiteralPath "$Root\lan"
if ($Do -ne 'android') {
  $env:CARGO_TARGET_DIR="$Tools\target-lan"; $env:RUSTFLAGS='-C target-feature=+crt-static'
  cargo build --release 2>&1 | % { "$_" } | ? { $_ -match '^error|Finished' }
}
if ($Do -ne 'win') {
  # With crt-static cargo leaves the .so out without a word.
  Remove-Item env:RUSTFLAGS -EA 0
  $env:CARGO_TARGET_DIR="$Tools\target-lan-android"; $env:CFLAGS_aarch64_linux_android='--target=aarch64-linux-android21'; $env:CXXFLAGS_aarch64_linux_android='--target=aarch64-linux-android21'
  $env:CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS='--cfg curve25519_dalek_backend="serial"'
  cargo ndk --platform 21 --target aarch64-linux-android build --release --lib 2>&1 | % { "$_" } | ? { $_ -match '^error|Finished' }
}
Get-ChildItem "$Tools\target-lan\release\*.exe","$Tools\target-lan-android\aarch64-linux-android\release\*.so" | % { "$($_.Name) $($_.Length) $($_.LastWriteTime)" }
