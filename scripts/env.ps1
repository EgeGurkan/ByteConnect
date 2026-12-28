# The folders of the build tools. Set BYTECONNECT_TOOLS when yours are somewhere else.
$Root = Split-Path $PSScriptRoot
$Tools = if ($env:BYTECONNECT_TOOLS) { $env:BYTECONNECT_TOOLS } else { 'C:\rdbuild' }
$env:CARGO_HOME = "$Tools\cargo"
$env:RUSTUP_TOOLCHAIN = '1.75'
$env:VCPKG_ROOT = "$Tools\vcpkg"
$env:VCPKG_DISABLE_METRICS = '1'
$env:LIBCLANG_PATH = "$Tools\tools\llvm\bin"
$env:JAVA_HOME = "$Tools\tools\jdk17"
$env:ANDROID_HOME = "$Tools\tools\android-sdk"
$env:ANDROID_SDK_ROOT = $env:ANDROID_HOME
$env:ANDROID_NDK_HOME = "$Tools\tools\android-sdk\ndk\28.2.13676358"
$env:ANDROID_NDK_ROOT = $env:ANDROID_NDK_HOME
$env:GRADLE_USER_HOME = "$Tools\gradle"
$env:PUB_CACHE = "$Tools\pub"
$env:Path = "$Tools\tools\git\cmd;$Tools\cargo\bin;$Tools\tools\flutter\bin;$Tools\tools\jdk17\bin;$Tools\tools\llvm\bin;$env:USERPROFILE\.cargo\bin;$env:Path"
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = 'Tls12'
# What the two kinds of Android devices are called: phones and tablets have 64 bits, many TV boxes 32.
$Abis = @(
  @{ Name = '64bit'; Rust = 'aarch64-linux-android'; Clang = 'aarch64-linux-android'; Jni = 'arm64-v8a'; Vcpkg = 'arm64-android'; Lib = 'arm64-android'; Libs = ''; Sys = 'aarch64-linux-android' },
  @{ Name = '32bit'; Rust = 'armv7-linux-androideabi'; Clang = 'armv7a-linux-androideabi'; Jni = 'armeabi-v7a'; Vcpkg = 'arm-neon-android'; Lib = 'arm-android'; Libs = '-32'; Sys = 'arm-linux-androideabi' }
)
# On Windows cc-rs drops the API level from the target.
function Set-AbiFlags($Abi, [int]$Level) {
  $v = $Abi.Rust -replace '-', '_'
  Set-Item "env:CFLAGS_$v" "--target=$($Abi.Clang)$Level"
  Set-Item "env:CXXFLAGS_$v" "--target=$($Abi.Clang)$Level"
}
# The compiler of today and the code for elliptic curves with vector instructions do not go together.
function Set-AbiCurve($Abi) {
  Set-Item "env:CARGO_TARGET_$(($Abi.Rust -replace '-', '_').ToUpperInvariant())_RUSTFLAGS" '--cfg curve25519_dalek_backend="serial"'
}
