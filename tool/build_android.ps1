# The Android AOT compiler in Flutter 3.29 on Windows requires an ASCII build path.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string] $BuildRoot,
    [switch] $Play,
    [ValidateRange(1,2100000000)][int] $BuildNumber,
    [string] $BundletoolJar,
    [switch] $Offline
)
$ErrorActionPreference = 'Stop'
if ($Play -and !$BuildNumber) { throw 'Specify a new -BuildNumber for Google Play.' }
if ($BundletoolJar) { $BundletoolJar = (Resolve-Path -LiteralPath $BundletoolJar).Path }
$source = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$stage = [IO.Path]::GetFullPath($BuildRoot)
if ($stage -cmatch '[^\x20-\x7e]' -or $stage.StartsWith($source,[StringComparison]::OrdinalIgnoreCase)) {
    throw 'Choose a separate build directory with an ASCII path.'
}
$owner = Join-Path $stage 'maxim-source.txt'
if (Test-Path -LiteralPath $stage) {
    if ($Play -or (Test-Path -LiteralPath (Join-Path $stage 'maxim-play.txt'))) {
        throw 'Use a fresh Play build directory, separate from APK builds.'
    }
    if (!(Test-Path -LiteralPath $owner) -or (Get-Content -LiteralPath $owner -Raw -Encoding UTF8).Trim() -ne $source) {
        throw 'Build directory already in use.'
    }
} else {
    New-Item -ItemType Directory -Path $stage | Out-Null
    Set-Content -LiteralPath $owner -Encoding UTF8 -Value $source
    if ($Play) { Set-Content -LiteralPath (Join-Path $stage 'maxim-play.txt') -Value $BuildNumber }
}
foreach ($part in @('pubspec.yaml','pubspec.lock','android/app/src','android/app/build.gradle.kts','android/build.gradle.kts','android/gradle.properties','android/gradle','android/settings.gradle.kts','android/gradlew','android/gradlew.bat','assets','lib')) {
    # Flutter generates missing platform wrapper scripts during the build.
    if ($part -in @('android/gradlew', 'android/gradlew.bat') -and
        !(Test-Path -LiteralPath (Join-Path $source $part))) { continue }
    foreach($file in Get-ChildItem -LiteralPath (Join-Path $source $part) -Recurse -File) {
        $rel = $file.FullName.Substring($source.Length+1)
        if($rel -match 'GeneratedPluginRegistrant|[.]jks$|[.]keystore$') {continue}
        $dest = Join-Path $stage $rel
        if (Test-Path -LiteralPath $dest) {
            if((Get-FileHash -LiteralPath $file.FullName).Hash -eq (Get-FileHash -LiteralPath $dest).Hash){continue}
        }
        New-Item -ItemType Directory -Path (Split-Path -Parent $dest) -Force | Out-Null
        Copy-Item -LiteralPath $file.FullName -Destination $dest
    }
}
$buildArgs = @('build','apk','--release','--no-pub','--target-platform','android-arm,android-arm64,android-x64')
if ($BuildNumber) { $buildArgs += @("--build-number=$BuildNumber","--dart-define=MAXIM_BUILD_NUMBER=$BuildNumber") }
if ($Play) {
    Add-Content -LiteralPath (Join-Path $stage 'android/gradle.properties') -Value @('', 'maximPlay=true') -Encoding ascii
    $buildArgs[1] = 'appbundle'
    $buildArgs += '--dart-define=MAXIM_SMS_INSPECT=false'
}
Push-Location -LiteralPath $stage
try {
    if ($Offline) {flutter pub get --offline} else {flutter pub get}
    if ($LASTEXITCODE -ne 0) {throw 'pub get failed'}
    flutter @buildArgs
    if ($LASTEXITCODE -ne 0) {throw 'Android build failed'}
    if ($Play) {
        $bundle = Join-Path $stage 'build/app/outputs/bundle/release/app-release.aab'
        & (Join-Path $PSScriptRoot 'verify_play.ps1') -Bundle $bundle -BuildNumber $BuildNumber -BundletoolJar $BundletoolJar
        $out = Join-Path $source 'build/app/outputs/bundle/release'
        New-Item -ItemType Directory -Path $out -Force | Out-Null
        $dest = Join-Path $out "MAXIM-play-$BuildNumber-UNSIGNED.aab"
        [IO.File]::Copy($bundle, $dest, $false)
        Get-FileHash -LiteralPath $dest
        return
    }
    $out = Join-Path $source 'build\app\outputs\flutter-apk'
    New-Item -ItemType Directory -Path $out -Force | Out-Null
    Copy-Item -LiteralPath 'build\app\outputs\flutter-apk\app-release.apk' -Destination $out
    Get-FileHash -LiteralPath (Join-Path $out 'app-release.apk')
} finally { Pop-Location }
