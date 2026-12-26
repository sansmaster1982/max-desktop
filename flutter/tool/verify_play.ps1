#requires -Version 7.0
# Check the actual base manifest packaged in an AAB, before and after upload signing.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Bundle,
    [Parameter(Mandatory)][ValidateRange(1,2100000000)][int]$BuildNumber,
    [string]$BundletoolJar
)
$ErrorActionPreference = 'Stop'
$bundlePath = (Resolve-Path -LiteralPath $Bundle).Path
if ([IO.Path]::GetExtension($bundlePath) -ne '.aab') { throw 'Expected an Android App Bundle' }

if ($BundletoolJar) {
    $javaArgs = @('-Dfile.encoding=UTF-8', '-jar', (Resolve-Path -LiteralPath $BundletoolJar).Path)
} else {
    # Use bundletool from the local Android Gradle plugin cache, not a downloaded executable.
    $gh = if ($env:GRADLE_USER_HOME) { $env:GRADLE_USER_HOME } else { Join-Path $HOME '.gradle' }
    $cache = Join-Path $gh 'caches/modules-2/files-2.1'
    $artifacts = @(
        'com.android.tools.build/bundletool/1.18.0',
        'com.android.tools.build/aapt2-proto/8.10.1-12782657',
        'com.google.protobuf/protobuf-java/3.25.5',
        'com.google.protobuf/protobuf-java-util/3.25.5',
        'com.google.guava/guava/33.3.1-jre',
        'com.google.guava/failureaccess/1.0.2',
        'com.google.dagger/dagger/2.28.3',
        'javax.inject/javax.inject/1',
        'org.bitbucket.b_c/jose4j/0.9.5',
        'org.slf4j/slf4j-api/1.7.30',
        'com.google.code.gson/gson/2.11.0',
        'com.google.errorprone/error_prone_annotations/2.30.0',
        'com.google.auto.value/auto-value-annotations/1.6.2',
        'com.google.code.findbugs/jsr305/3.0.2',
        'com.google.j2objc/j2objc-annotations/3.0.0',
        'org.checkerframework/checker-qual/3.43.0'
    )
    $jars = foreach ($artifact in $artifacts) {
        $files = @(Get-ChildItem -LiteralPath (Join-Path $cache $artifact) -Recurse -File -Filter '*.jar')
        if ($files.Count -ne 1) { throw "Missing or ambiguous cached jar $artifact" }
        $files[0].FullName
    }
    $javaArgs = @('-Dfile.encoding=UTF-8', '-cp', ($jars -join ';'), 'com.android.tools.build.bundletool.BundleToolMain')
}
Push-Location -LiteralPath (Split-Path -Parent $bundlePath)
try {
    $name = Split-Path -Leaf $bundlePath
    & java.exe @javaArgs validate "--bundle=$name" | Out-Null
    if ($LASTEXITCODE) {throw 'Invalid AAB'}
    $xml = & java.exe @javaArgs dump manifest --module=base "--bundle=$name"
    if ($LASTEXITCODE) {throw 'Cannot read the AAB base manifest'}
    $doc = [xml]($xml -join "`n")
    $root = $doc.DocumentElement
    $sdk = $root.SelectSingleNode('uses-sdk')
    $ns = 'http://schemas.android.com/apk/res/android'
    $id = $root.GetAttribute('package')
    $version = $root.GetAttribute('versionCode',$ns)
    $min = [int]$sdk.GetAttribute('minSdkVersion',$ns)
    $target = [int]$sdk.GetAttribute('targetSdkVersion',$ns)
    if ($id -cne 'one.maxim.maxim_messenger.mobile' -or $version -cne [string]$BuildNumber) { throw "Unexpected package or build number: $id $version" }
    if ($min -lt 24) {throw "Play automatic protection requires minSdk >= 24. Found $min."}
    if ($target -lt 36) {throw "MAXIM Play builds must target API 36 or higher. Found $target."}
    if ($root.SelectSingleNode('application').GetAttribute('debuggable',$ns) -eq 'true') {throw 'Debug build'}
    foreach($permission in $root.SelectNodes('uses-permission')) {
        if ($permission.GetAttribute('name',$ns) -match '^android\.permission\.READ_MEDIA_(IMAGES|VIDEO)$') {throw 'Unexpected broad media access'}
    }
    "Validated $name. Package $id, versionCode=$version, minSdk=$min, targetSdk=$target"
} finally {Pop-Location}
