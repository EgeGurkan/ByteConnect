. "$PSScriptRoot\env.ps1"
$sysroot = "$($Tools -replace '\\','/')/tools/android-sdk/ndk/28.2.13676358/toolchains/llvm/prebuilt/windows-x86_64/sysroot"
# Built once, when they are missing.
foreach ($a in $Abis) {
  foreach ($l in @(@('sodium', 'libsodium', 'libsodium.a'), @('openssl', 'openssl', 'libssl.a'))) {
    $n = $l[0]
    if (Test-Path "$Tools\inst-$n$($a.Libs)\$($a.Vcpkg)\lib\$($l[2])") { continue }
    $m = "$Tools\android-$n"; New-Item -ItemType Directory -Force $m | Out-Null
    [IO.File]::WriteAllText("$m\vcpkg.json", ('{"dependencies":["' + $l[1] + '"],"vcpkg-configuration":{"default-registry":{"kind":"builtin","baseline":"9e593bb18ea69cc5095e012465dcd675a822ed0d"},"overlay-triplets":["' + ("$Root\client\res\vcpkg-triplets" -replace '\\', '/') + '"]}}'))
    $env:VCPKG_MAX_CONCURRENCY = '12'; Set-Location $m
    & "$env:VCPKG_ROOT\vcpkg.exe" install --triplet $a.Vcpkg --host-triplet x64-windows-static --x-install-root="$Tools\inst-$n$($a.Libs)" --x-buildtrees-root="$Tools\bt-$n" --x-packages-root="$Tools\pk-$n" | Select-Object -Last 14
    if ($LASTEXITCODE -ne 0) { "FAILED $n $($a.Name)"; exit 1 }
  }
}
# On Windows the crate looks for the library under a name of its own.
foreach ($a in $Abis) {
  $lib = "$Tools\inst-sodium$($a.Libs)\$($a.Vcpkg)\lib"
  if (-not (Test-Path "$lib\liblibsodium.a")) { Copy-Item "$lib\libsodium.a" "$lib\liblibsodium.a" }
}
$env:OPENSSL_NO_VENDOR = '1'
$env:CARGO_TARGET_DIR = "$Tools\target-android"
Set-Location -LiteralPath "$Root\client"
foreach ($a in $Abis) {
  $v = $a.Rust -replace '-', '_'
  Set-Item "env:$($v.ToUpperInvariant())_OPENSSL_DIR" "$Tools\inst-openssl$($a.Libs)\$($a.Vcpkg)"
  Set-Item "env:$($v.ToUpperInvariant())_OPENSSL_STATIC" '1'
  $env:SODIUM_LIB_DIR = "$Tools\inst-sodium$($a.Libs)\$($a.Vcpkg)\lib"
  Set-AbiFlags $a 21
  Set-Item "env:BINDGEN_EXTRA_CLANG_ARGS_$v" "--target=$($a.Clang)21 --sysroot=$sysroot"
  $so = "$Tools\target-android\$($a.Rust)\release\liblibrustdesk.so"
  cargo ndk --platform 21 --target $a.Rust build --locked --release --features flutter,hwcodec -j 16 2>&1 |
    ForEach-Object { "$_" } | Where-Object { $_ -notmatch '^\s*(Compiling|Downloaded|Downloading|Checking)|rerun-if|RemoteException' } |
    Where-Object { $_ -notmatch '^\s+[A-Z_a-z0-9-]+ = |cargo:rustc|cargo:info' } | Select-Object -Last 90 | ForEach-Object { if ($_.Length -gt 500) { $_.Substring(0, 500) } else { $_ } }
  Get-Item $so -ErrorAction SilentlyContinue | Select-Object Name, Length, LastWriteTime
}
