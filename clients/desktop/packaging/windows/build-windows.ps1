<#
.SYNOPSIS
    Builds and packages Alkemio Messenger for Windows 10/11 (MSVC + Qt 6.8 + Rust alkemio-cpp-bridge).
.DESCRIPTION
    1. Builds Release Rust static library (`alkemio_cpp_bridge.lib`) and stages C++20 headers.
    2. Configures & compiles `clients/desktop` using the `windows-msvc-release` CMake preset.
    3. Runs `windeployqt` with `--qmldir` to bundle Qt 6.8 runtime DLLs, QML modules, and multimedia plugins
       (plus MSVC runtime DLLs when present so the package runs cleanly on fresh Windows 11 machines).
    4. Emits a per-user Inno Setup `.exe` installer (`Alkemio-Messenger-v<version>-win64-setup.exe`)
       and/or portable `.zip` (`Alkemio-Messenger-v<version>-win64-portable.zip`).
.EXAMPLE
    .\clients\desktop\packaging\windows\build-windows.ps1 -QtRoot "C:\Qt\6.8.3\msvc2022_64" -Version "0.0.1" -PackageFormat "ALL"
#>
param(
    [string]$QtRoot = $env:QT_ROOT_DIR,
    [string]$Version = "0.0.1",
    [switch]$SkipTests,
    [ValidateSet("INNO", "ZIP", "INNO_AND_ZIP", "WIX", "NSIS", "ALL")]
    [string]$PackageFormat = "INNO_AND_ZIP"
)

$ErrorActionPreference = "Stop"

$CleanVersion = $Version.Trim().TrimStart("v")
if ($CleanVersion -notmatch '^\d+\.\d+\.\d+') {
    throw "Version must start with MAJOR.MINOR.PATCH (got '$Version')."
}

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$DesktopDir = Resolve-Path (Join-Path $ScriptDir "..\..")
$RepoRoot = Resolve-Path (Join-Path $DesktopDir "..\..")
$BuildDir = Join-Path $DesktopDir "build\windows-release"
$StageDir = Join-Path $DesktopDir "build\windows-stage"
$DistDir = Join-Path $DesktopDir "build\dist"

if (-not $QtRoot) {
    throw "Set -QtRoot or QT_ROOT_DIR to your Qt 6.8 MSVC installation (e.g. C:\Qt\6.8.3\msvc2022_64)."
}

$env:PATH = "$(Join-Path $QtRoot 'bin');$env:PATH"
$env:CMAKE_PREFIX_PATH = $QtRoot

Write-Host "==> Building Release Rust alkemio-cpp-bridge (/MD, matching Qt 6.8) (v$CleanVersion)"
Push-Location $RepoRoot
try {
    cargo build --release -p alkemio-cpp-bridge
    if ($LASTEXITCODE -ne 0) { throw "cargo build alkemio-cpp-bridge failed" }

    Write-Host "==> Building Release Rust alkemio_calls_dll.dll (/MT, isolating LiveKit WebRTC)"
    $PrevRustFlags = $env:RUSTFLAGS
    $env:RUSTFLAGS = if ($PrevRustFlags) { "$PrevRustFlags -C target-feature=+crt-static" } else { "-C target-feature=+crt-static" }
    try {
        cargo build --release -p alkemio-calls-dll
        if ($LASTEXITCODE -ne 0) { throw "cargo build alkemio-calls-dll failed" }
    } finally {
        if ($null -eq $PrevRustFlags) {
            Remove-Item Env:RUSTFLAGS -ErrorAction SilentlyContinue
        } else {
            $env:RUSTFLAGS = $PrevRustFlags
        }
    }

    function Copy-HeaderFile {
        param(
            [Parameter(Mandatory = $true)][string]$SourcePath,
            [Parameter(Mandatory = $true)][string]$DestPath
        )
        $item = Get-Item -LiteralPath $SourcePath -ErrorAction Stop
        $effectivePath = $SourcePath
        $rawTarget = if ($item.LinkTarget) {
            $item.LinkTarget
        } elseif ($item.Target) {
            @($item.Target)[0]
        } else {
            $null
        }
        if ($item.LinkType -and $rawTarget) {
            $target = $rawTarget -replace '^\\\\\?\\', ''
            if (-not [System.IO.Path]::IsPathRooted($target)) {
                $target = Join-Path $item.DirectoryName $target
            }
            $effectivePath = [System.IO.Path]::GetFullPath($target)
        }
        [System.IO.File]::Copy($effectivePath, $DestPath, $true)
    }

    $IncludeDir = Join-Path $RepoRoot "target\cpp-bridge\include"
    New-Item -ItemType Directory -Force -Path (Join-Path $IncludeDir "rust") | Out-Null

    # Cargo 1.101+ nests build script outputs under `target\release\build\<pkg>\<hash>\out\...`;
    # resolve the real generated header directly from `OUT_DIR` (falling back to `target\cxxbridge`
    # with explicit symlink dereferencing) so Windows `Copy-Item` never trips on relative symlinks.
    $ReleaseBuildDir = Join-Path $RepoRoot "target\release\build"
    $BridgeHeader = Get-ChildItem -Path $ReleaseBuildDir -Recurse -File -Filter "lib.rs.h" -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -like "*\alkemio-cpp-bridge*\out\cxxbridge\include\alkemio-cpp-bridge\src\lib.rs.h" } |
        Sort-Object LastWriteTimeUtc -Descending |
        Select-Object -First 1 -ExpandProperty FullName
    if (-not $BridgeHeader) {
        $BridgeHeader = Join-Path $RepoRoot "target\cxxbridge\alkemio-cpp-bridge\src\lib.rs.h"
    }

    $CxxHeader = Get-ChildItem -Path $ReleaseBuildDir -Recurse -Filter "cxx.h" -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -like "*\alkemio-cpp-bridge*\out\cxxbridge\include\rust\cxx.h" } |
        Sort-Object LastWriteTimeUtc -Descending |
        Select-Object -First 1 -ExpandProperty FullName
    if (-not $CxxHeader) {
        $CxxHeader = Join-Path $RepoRoot "target\cxxbridge\rust\cxx.h"
    }

    Copy-HeaderFile -SourcePath $BridgeHeader -DestPath (Join-Path $IncludeDir "alkemio_cpp_bridge.h")
    Copy-HeaderFile -SourcePath $CxxHeader -DestPath (Join-Path $IncludeDir "rust\cxx.h")
    Copy-HeaderFile -SourcePath (Join-Path $RepoRoot "crates\alkemio-cpp-bridge\include\alkemio_cpp_bridge_host.h") -DestPath (Join-Path $IncludeDir "alkemio_cpp_bridge_host.h")
} finally {
    Pop-Location
}

$CallsDllPath = Join-Path $RepoRoot "target\release\alkemio_calls_dll.dll"
if (-not (Test-Path $CallsDllPath)) {
    throw "Expected alkemio_calls_dll.dll at $CallsDllPath"
}

Write-Host "==> Configuring & building Qt 6.8 MSVC Release (v$CleanVersion)"
Push-Location $DesktopDir
try {
    $BridgeLib = Join-Path $RepoRoot "target\release\alkemio_cpp_bridge.lib"
    $BuildTestsOpt = if ($SkipTests) { "OFF" } else { "ON" }
    cmake --preset windows-msvc-release `
        "-DCMAKE_PREFIX_PATH=$QtRoot" `
        "-DALKEMIO_VERSION=$CleanVersion" `
        "-DALKEMIO_DESKTOP_REQUIRE_CPP_BRIDGE=ON" `
        "-DALKEMIO_CPP_BRIDGE_LIB=$BridgeLib" `
        "-DALKEMIO_DESKTOP_BUILD_TESTS=$BuildTestsOpt"
    if ($LASTEXITCODE -ne 0) { throw "cmake configure failed" }

    cmake --build --preset windows-msvc-release --parallel
    if ($LASTEXITCODE -ne 0) { throw "cmake build failed" }

    Copy-Item -Force $CallsDllPath (Join-Path $BuildDir "alkemio_calls_dll.dll")

    if (-not $SkipTests) {
        $env:QT_PLUGIN_PATH = Join-Path $QtRoot "plugins"
        $env:QML_IMPORT_PATH = Join-Path $QtRoot "qml"
        $env:QML2_IMPORT_PATH = Join-Path $QtRoot "qml"
        $env:QT_QUICK_BACKEND = "software"
        $env:QT_FORCE_STDERR_LOGGING = "1"
        ctest --preset windows-msvc-release --output-on-failure --verbose
        if ($LASTEXITCODE -ne 0) { throw "ctest failed (exit $LASTEXITCODE)" }
    }
} finally {
    Pop-Location
}

Write-Host "==> Staging binary & running windeployqt"
if (Test-Path $StageDir) { Remove-Item -Recurse -Force $StageDir }
New-Item -ItemType Directory -Force -Path $StageDir | Out-Null
New-Item -ItemType Directory -Force -Path $DistDir | Out-Null

$ExePath = Join-Path $BuildDir "alkemio-desktop.exe"
Copy-Item -Force $ExePath (Join-Path $StageDir "alkemio-desktop.exe")
Copy-Item -Force $CallsDllPath (Join-Path $StageDir "alkemio_calls_dll.dll")

$LicenseFile = Join-Path $RepoRoot "LICENSE"
if (Test-Path $LicenseFile) {
    Copy-Item -Force $LicenseFile (Join-Path $StageDir "LICENSE.txt")
}

& (Join-Path $QtRoot "bin\windeployqt.exe") `
    --release `
    --no-compiler-runtime `
    --qmldir (Join-Path $DesktopDir "qml") `
    (Join-Path $StageDir "alkemio-desktop.exe")
if ($LASTEXITCODE -ne 0) { throw "windeployqt failed" }

# Verify optional Qt6Pdf & Qt6WebEngineQuick runtime staging (native PDF + Collabora WOPI)
$QtBinDir = Join-Path $QtRoot "bin"
if (Test-Path (Join-Path $StageDir "Qt6Pdf.dll")) {
    Write-Host "==> Verified Qt6Pdf.dll staged for native PDF rendering"
} elseif (Test-Path (Join-Path $QtBinDir "Qt6Pdf.dll")) {
    Copy-Item -Force (Join-Path $QtBinDir "Qt6Pdf.dll") $StageDir
    Write-Host "==> Staged Qt6Pdf.dll from $QtBinDir"
} else {
    Write-Warning "Qt6Pdf.dll not present in $QtRoot; install Qt PDF module (`qtpdf`) for built-in Windows PDF rendering."
}
if (Test-Path (Join-Path $StageDir "Qt6WebEngineCore.dll")) {
    foreach ($helper in @("QtWebEngineProcess.exe")) {
        $srcHelper = Join-Path $QtBinDir $helper
        if ((Test-Path $srcHelper) -and -not (Test-Path (Join-Path $StageDir $helper))) {
            Copy-Item -Force $srcHelper $StageDir
        }
    }
    $QtResources = Join-Path $QtRoot "resources"
    if ((Test-Path $QtResources) -and -not (Test-Path (Join-Path $StageDir "resources"))) {
        Copy-Item -Recurse -Force $QtResources (Join-Path $StageDir "resources")
    }
    $WebEngineLocales = Join-Path $QtRoot "translations\qtwebengine_locales"
    if (Test-Path $WebEngineLocales) {
        New-Item -ItemType Directory -Force -Path (Join-Path $StageDir "translations") | Out-Null
        if (-not (Test-Path (Join-Path $StageDir "translations\qtwebengine_locales"))) {
            Copy-Item -Recurse -Force $WebEngineLocales (Join-Path $StageDir "translations\qtwebengine_locales")
        }
    }
    Write-Host "==> Verified Qt6WebEngineQuick resources & QtWebEngineProcess.exe staged"
}

# Bundle MSVC C++ redistributable runtime DLLs (vcruntime140 / msvcp140) when available
# so both the portable ZIP and per-user installer run on fresh Windows 11 systems.
if ($env:VCToolsRedistDir) {
    $CrtDir = Join-Path $env:VCToolsRedistDir "x64\Microsoft.VC143.CRT"
    if (-not (Test-Path $CrtDir)) {
        $CrtDir = Join-Path $env:VCToolsRedistDir "x64\Microsoft.VC142.CRT"
    }
    if (Test-Path $CrtDir) {
        Copy-Item -Force (Join-Path $CrtDir "*.dll") $StageDir
    }
}

if ($PackageFormat -eq "ZIP" -or $PackageFormat -eq "INNO_AND_ZIP" -or $PackageFormat -eq "ALL") {
    $ZipPath = Join-Path $DistDir "Alkemio-Messenger-v$CleanVersion-win64-portable.zip"
    if (Test-Path $ZipPath) { Remove-Item -Force $ZipPath }
    Compress-Archive -Path (Join-Path $StageDir "*") -DestinationPath $ZipPath
    Write-Host "Built portable ZIP: $ZipPath"
}

if ($PackageFormat -eq "INNO" -or $PackageFormat -eq "INNO_AND_ZIP" -or $PackageFormat -eq "ALL") {
    $IsccCmd = Get-Command "iscc.exe" -ErrorAction SilentlyContinue
    $IsccPath = if ($IsccCmd) {
        $IsccCmd.Source
    } elseif (Test-Path "C:\Program Files (x86)\Inno Setup 6\ISCC.exe") {
        "C:\Program Files (x86)\Inno Setup 6\ISCC.exe"
    } elseif (Test-Path "C:\Program Files\Inno Setup 6\ISCC.exe") {
        "C:\Program Files\Inno Setup 6\ISCC.exe"
    } else {
        throw "Inno Setup compiler (ISCC.exe) not found in PATH or Program Files."
    }

    Write-Host "==> Compiling Inno Setup per-user installer via $IsccPath"
    $IssFile = Join-Path $ScriptDir "alkemio-installer.iss"
    & $IsccPath `
        "/DMyAppVersion=$CleanVersion" `
        "/DStageDir=$StageDir" `
        "/DOutputDir=$DistDir" `
        "/DLicensePath=$LicenseFile" `
        $IssFile
    if ($LASTEXITCODE -ne 0) { throw "ISCC.exe failed" }
    Write-Host "Built Inno Setup installer: $(Join-Path $DistDir "Alkemio-Messenger-v$CleanVersion-win64-setup.exe")"
}

if ($PackageFormat -eq "WIX") {
    Push-Location $BuildDir
    try {
        cpack -G WIX -B $DistDir
    } finally {
        Pop-Location
    }
}

if ($PackageFormat -eq "NSIS") {
    Push-Location $BuildDir
    try {
        cpack -G NSIS -B $DistDir
    } finally {
        Pop-Location
    }
}

Write-Host "==> Windows packaging complete in $DistDir"
