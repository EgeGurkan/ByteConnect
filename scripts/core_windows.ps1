# The core of the Windows app. Nothing from an Android build in the same window may reach it.
foreach ($v in 'CARGO_TARGET_DIR','OPENSSL_NO_VENDOR','SODIUM_LIB_DIR','CFLAGS_aarch64_linux_android','CXXFLAGS_aarch64_linux_android') { Remove-Item "env:$v" -ErrorAction SilentlyContinue }
. "$PSScriptRoot\env.ps1"; $env:CMAKE_POLICY_VERSION_MINIMUM='3.5'; $env:CARGO_BUILD_JOBS='8'
Set-Location -LiteralPath "$Root\client"
cargo build --locked --release --lib --features hwcodec,vram,flutter 2>&1 | % { "$_" } | ? { $_ -match '^error|Finished' }
$d = Get-Item "$Tools\target\release\librustdesk.dll"; if ($d.LastWriteTime -lt (Get-Date).AddMinutes(-20)) { 'FAILED: old core' }
