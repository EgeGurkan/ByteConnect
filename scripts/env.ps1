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
