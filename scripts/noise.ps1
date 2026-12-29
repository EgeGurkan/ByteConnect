# test | win | android : the noise suppression of the calls (noise/)
param([string]$Do = 'test')
$ErrorActionPreference = 'Continue'
. "$PSScriptRoot\env.ps1"; $env:RUSTUP_TOOLCHAIN = 'stable'; $env:CARGO_BUILD_JOBS = '10'
Set-Location "$Root\noise"
if ($Do -eq 'test') { $env:CARGO_TARGET_DIR = "$Tools\target-noise"; $env:CARGO_PROFILE_RELEASE_LTO = 'false'; $env:CARGO_PROFILE_RELEASE_CODEGEN_UNITS = '16'
  cargo test --release --lib --locked -- --nocapture --test-threads 1 2>&1 | % { "$_" } | ? { $_ -match '^(error|test )|^ +-->|panicked|dB|never|left|right|assertion' } | select -First 60 }
if ($Do -eq 'win') { $env:CARGO_TARGET_DIR = "$Tools\target-noise-rel"; $env:RUSTFLAGS = '-C target-feature=+crt-static'; cargo build --release --lib --locked 2>&1 | % { "$_" } | ? { $_ -match '^error|-->|Finished' }; ls "$Tools\target-noise-rel\release\bytenoise.dll" | % { "$($_.Name) $($_.Length) $($_.LastWriteTime)" } }
if ($Do -eq 'android') { Remove-Item env:RUSTFLAGS -EA 0; $env:CARGO_TARGET_DIR = "$Tools\target-noise-android"
  foreach ($a in $Abis) { Set-AbiFlags $a 21
    cargo ndk --platform 21 --target $a.Rust build --release --lib --locked 2>&1 | % { "$_" } | ? { $_ -match '^error|-->|Finished|undefined|ld' } | select -First 40; ls "$Tools\target-noise-android\$($a.Rust)\release\libbytenoise.so" | % { "$($_.Name) $($_.Length) $($_.LastWriteTime)" } } }
