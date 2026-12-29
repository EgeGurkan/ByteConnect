# The small ByteConnect.apk for every Android device (setup/): it fetches the right one of the real files.
. "$PSScriptRoot\env.ps1"
$sdk = $env:ANDROID_HOME; $bt = "$sdk\build-tools\35.0.0"; $jar = "$sdk\platforms\android-36\android.jar"
$out = "$Tools\setup-apk"; $main = "$Root\client\flutter\android\app\src\main\res"
if (Test-Path $out) { Remove-Item $out -Recurse -Force }
New-Item -ItemType Directory -Force "$out\gen", "$out\classes", "$out\dex", "$out\res", "$Root\dist" | Out-Null
function Invoke-Step([string]$Name, [scriptblock]$Do) { & $Do; if ($LASTEXITCODE -ne 0) { "FAILED $Name"; exit 1 } }
Copy-Item "$Root\setup\res\*" "$out\res" -Recurse
# The same pictures as the app, so nothing changes on the screen when it comes.
foreach ($d in Get-ChildItem $main -Directory -Filter 'mipmap-*') {
  New-Item -ItemType Directory -Force "$out\res\$($d.Name)" | Out-Null
  Get-ChildItem $d.FullName | Where-Object { $_.Name -match '^ic_launcher(_foreground|_background)?\.(png|xml)$' } | Copy-Item -Destination "$out\res\$($d.Name)"
}
$banner = Get-ChildItem "$main\drawable*" -Recurse -Filter 'tv_banner.*' | Select-Object -First 1
New-Item -ItemType Directory -Force "$out\res\$($banner.Directory.Name)" | Out-Null
Copy-Item $banner.FullName "$out\res\$($banner.Directory.Name)"
$color = Get-ChildItem "$main\values" | Where-Object { Select-String -LiteralPath $_.FullName -SimpleMatch 'ic_launcher_background' -Quiet } | Select-Object -First 1
Copy-Item $color.FullName "$out\res\values\ic_launcher_background.xml"
Invoke-Step 'aapt2 compile' { & "$bt\aapt2.exe" compile --dir "$out\res" -o "$out\res.zip" }
Invoke-Step 'aapt2 link' { & "$bt\aapt2.exe" link -I $jar --manifest "$Root\setup\AndroidManifest.xml" --java "$out\gen" --min-sdk-version 22 --target-sdk-version 36 --version-code 1 --version-name setup -o "$out\base.apk" "$out\res.zip" }
$java = @(Get-ChildItem "$Root\setup\*.java", "$out\gen" -Recurse -Filter *.java | ForEach-Object { $_.FullName })
Invoke-Step 'javac' { & "$env:JAVA_HOME\bin\javac.exe" -nowarn -Xlint:-options -encoding UTF-8 -source 8 -target 8 -classpath $jar -d "$out\classes" $java }
$classes = @(Get-ChildItem "$out\classes" -Recurse -Filter *.class | ForEach-Object { $_.FullName })
Invoke-Step 'd8' { & "$bt\d8.bat" --release --min-api 22 --lib $jar --output "$out\dex" $classes }
Invoke-Step 'jar' { & "$env:JAVA_HOME\bin\jar.exe" -u -f "$out\base.apk" -C "$out\dex" classes.dex }
Invoke-Step 'zipalign' { & "$bt\zipalign.exe" -f 4 "$out\base.apk" "$out\aligned.apk" }
# With the key of the app, or Android would not take the one for the other. The words stay out of the command line.
$key = @{}; Get-Content "$Root\client\flutter\android\key.properties" | ForEach-Object { $k, $v = $_ -split '=', 2; if ($v) { $key[$k.Trim()] = $v.Trim() -replace '\\\\', '\' -replace '\\:', ':' } }
$env:BC_STORE = $key.storePassword; $env:BC_KEY = $key.keyPassword
$store = $key.storeFile; if (-not [IO.Path]::IsPathRooted($store)) { $store = Join-Path "$Root\client\flutter\android\app" $store }
Invoke-Step 'apksigner' { & "$bt\apksigner.bat" sign --ks $store --ks-key-alias $key.keyAlias --ks-pass env:BC_STORE --key-pass env:BC_KEY --out "$Root\dist\ByteConnect.apk" "$out\aligned.apk" }
Remove-Item env:BC_STORE, env:BC_KEY, "$Root\dist\ByteConnect.apk.idsig" -ErrorAction SilentlyContinue
Invoke-Step 'verify' { & "$bt\apksigner.bat" verify --min-sdk-version 22 "$Root\dist\ByteConnect.apk" }
"Built ByteConnect.apk $([math]::Round((Get-Item "$Root\dist\ByteConnect.apk").Length / 1KB)) KB"