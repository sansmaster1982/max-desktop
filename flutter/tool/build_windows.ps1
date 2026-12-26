#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Stage,
    [ValidateRange(1,999999)][int]$BuildNumber = 13071,
    [switch]$LoginDiagnostics,
    [switch]$Offline,
    [switch]$ReuseStage
)
$ErrorActionPreference = 'Stop'
$env:FLUTTER_SUPPRESS_ANALYTICS = 'true'
$src = Split-Path $PSScriptRoot -Parent
if (!$IsWindows -or !$env:MAXIM_WEBVIEW2_SDK) { throw 'Windows x64 and MAXIM_WEBVIEW2_SDK are required' }
$stage = [IO.Path]::GetFullPath($Stage)
if ($stage -notmatch '^[A-Za-z]:\\[A-Za-z0-9_.\\-]+$' -or $stage.StartsWith($src,[StringComparison]::OrdinalIgnoreCase)) {
    throw 'Use a dedicated ASCII build path without spaces outside the source tree'
}
$marker = Join-Path $stage '.maxim-flutter-build'
if (Test-Path -LiteralPath $stage) {
    if (!$ReuseStage -or !(Test-Path -LiteralPath $marker) -or (Get-Content -LiteralPath $marker -Raw).Trim() -ne $src) {
        throw 'Choose a fresh build folder. Only a previous MAXIM build can be reused.'
    }
} else {
    New-Item -ItemType Directory -Path $stage | Out-Null
    Set-Content -LiteralPath $marker -Value $src
}

function Add-MaximBuildJunctions {
    $cache = if ($env:PUB_CACHE) { $env:PUB_CACHE } else { Join-Path $env:LOCALAPPDATA 'Pub/Cache' }
    $sdk = (Resolve-Path (Join-Path $cache 'hosted/pub.dev')).Path
    $plugins = (Get-Content .flutter-plugins-dependencies -Raw | ConvertFrom-Json).plugins.windows
    $dest = New-Item -ItemType Directory -Path './windows/flutter/ephemeral/.plugin_symlinks' -Force
    foreach ($p in $plugins) {
        $name = $p.name
        $loc = (Resolve-Path -LiteralPath $p.path).Path.TrimEnd('\')
        if ($name -notmatch '^[a-z0-9_]+$' -or !$loc.StartsWith("$sdk\$name-",[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Unexpected plugin path'
        }
        $j = Join-Path $dest.FullName $name
        if (!(Test-Path -LiteralPath $j)) {
            New-Item -ItemType Junction -Path $j -Target $loc | Out-Null
        } elseif ((Get-Item -LiteralPath $j).Target.TrimEnd('\') -ne $loc) {
            throw 'Use a fresh build folder after changing plugin versions'
        }
    }
}

foreach ($sub in 'lib','assets','windows','windows_calls','tool') {
    & robocopy.exe "$src\$sub" "$stage\$sub" /E /XJ /XD ephemeral .dart_tool __pycache__ /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -gt 7) { throw "Cannot copy $sub" }
}
Copy-Item -LiteralPath "$src/pubspec.yaml","$src/pubspec.lock" -Destination $stage
Push-Location -LiteralPath $stage
try {
    $getArgs = @('pub','get','--enforce-lockfile')
    if ($Offline) { $getArgs += '--offline' }
    & flutter.bat @getArgs *> pub_win.log
    if ($LASTEXITCODE) {
        if (!(Select-String -LiteralPath pub_win.log -SimpleMatch -Pattern 'requires symlink support' -Quiet)) {
            Get-Content pub_win.log -Tail 12
            throw 'Dependency resolution failed'
        }
        Add-MaximBuildJunctions
        & flutter.bat @getArgs
        if ($LASTEXITCODE) { throw 'Windows plugin registration failed' }
    }
    $argsBuild = @('build','windows','--no-pub','--release',"--build-number=$BuildNumber","--dart-define=MAXIM_BUILD_NUMBER=$BuildNumber")
    if ($LoginDiagnostics) { $argsBuild += '--dart-define=MAXIM_SMS_INSPECT=true' }
    & flutter.bat @argsBuild *> build_win.log
    if ($LASTEXITCODE -and (Select-String -LiteralPath build_win.log -SimpleMatch -Pattern 'requires symlink support' -Quiet)) {
        # A fresh Windows build can regenerate the plugin directory after pub get.
        Add-MaximBuildJunctions
        & flutter.bat @argsBuild *> build_win.log
    }
    if ($LASTEXITCODE -and (Select-String -LiteralPath build_win.log -Pattern 'error MSB3073.*ANGLE_EXTRACT' -Quiet)) {
        # Some VS CMake builds cannot fully extract the pinned ANGLE archive.
        $bin = 'build/windows/x64'
        $zip = "$bin/ANGLE.7z"
        if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne 'CC5911BB15D596FD5A2B362613AD35B7093B427117269A7359054A65746A5F9A') {
            throw 'Unexpected ANGLE archive'
        }
        & "$env:ProgramFiles/7-Zip/7z.exe" x $zip "-o$bin/ANGLE" -y
        if ($LASTEXITCODE) { throw 'ANGLE extraction failed' }
        & flutter.bat @argsBuild *> build_win.log
    }
    if ($LASTEXITCODE) {
        Get-Content build_win.log -Tail 12
        throw 'Flutter compilation failed'
    }
    $dest = Join-Path $stage 'build/windows/x64/runner/Release'
    $pkg = (Get-Content .dart_tool/package_config.json -Raw | ConvertFrom-Json).packages |
        Where-Object name -EQ sqflite_common_ffi
    $sqlite = Join-Path ([uri]$pkg.rootUri).LocalPath 'lib/src/windows/sqlite3.dll'
    Copy-Item -LiteralPath $sqlite -Destination $dest
    & python -B tool/windows_calls.py $dest
    if ($LASTEXITCODE) { throw 'WebView2 host compilation failed' }
    Copy-Item -LiteralPath "$env:MAXIM_WEBVIEW2_SDK/LICENSE.txt" -Destination "$dest/WebView2-LICENSE.txt"
    Copy-Item -LiteralPath "$env:MAXIM_WEBVIEW2_SDK/NOTICE.txt" -Destination "$dest/WebView2-NOTICE.txt"
    foreach ($file in 'MAXIM.exe','sqlite3.dll','flutter_windows.dll','libmpv-2.dll','call_host/MAXIM.CallHost.exe','data/app.so','data/flutter_assets/NOTICES.Z') {
        if (!(Test-Path -LiteralPath "$dest/$file" -PathType Leaf)) { throw "Missing $file" }
    }
    $dest
} finally {
    Pop-Location
}
