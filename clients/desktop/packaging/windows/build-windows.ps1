<#
.SYNOPSIS
    Builds and packages Alkemio Messenger for Windows 11 (MSVC + Qt 6.8 + Rust alkemio-cpp-bridge).
.DESCRIPTION
    1. Builds Release Rust static library (`alkemio_cpp_bridge.lib`) and stages C++20 headers.
    2. Configures & compiles `clients/desktop` using the `windows-msvc-release` CMake preset.
    3. Runs `windeployqt` with `--qmldir` to bundle Qt 6.8 runtime DLLs, QML modules, and multimedia plugins.
    4. Emits a portable `.zip` and (when WiX or NSIS is installed) a signed-ready Windows installer.
.EXAMPLE
    .\clients\desktop\packaging\windows\build-windows.ps1 -QtRoot "C:\Qt\6.8.3\msvc2022_64"
#>
param(
    [string]$QtRoot = $env:QT_ROOT_DIR,
    [switch]$SkipTests,
    [ValidateSet("ZIP", "WIX", "NSIS", "ALL")]
    [string]$PackageFormat = "ZIP"
)

$ErrorActionPreference = "Stop"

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

Write-Host "==> Building Release Rust alkemio-cpp-bridge"
Push-Location $RepoRoot
try {
    cargo build --release -p alkemio-cpp-bridge
    if ($LASTEXITCODE -ne 0) { throw "cargo build failed" }

    $IncludeDir = Join-Path $RepoRoot "target\cpp-bridge\include"
    New-Item -ItemType Directory -Force -Path (Join-Path $IncludeDir "rust") | Out-Null
    Copy-Item -Force (Join-Path $RepoRoot "target\cxxbridge\alkemio-cpp-bridge\src\lib.rs.h") (Join-Path $IncludeDir "alkemio_cpp_bridge.h")
    Copy-Item -Force (Join-Path $RepoRoot "target\cxxbridge\rust\cxx.h") (Join-Path $IncludeDir "rust\cxx.h")
    Copy-Item -Force (Join-Path $RepoRoot "crates\alkemio-cpp-bridge\include\alkemio_cpp_bridge_host.h") (Join-Path $IncludeDir "alkemio_cpp_bridge_host.h")
} finally {
    Pop-Location
}

Write-Host "==> Configuring & building Qt 6.8 MSVC Release"
Push-Location $DesktopDir
try {
    $BridgeLib = Join-Path $RepoRoot "target\release\alkemio_cpp_bridge.lib"
    $BuildTestsOpt = if ($SkipTests) { "OFF" } else { "ON" }
    cmake --preset windows-msvc-release `
        "-DCMAKE_PREFIX_PATH=$QtRoot" `
        "-DALKEMIO_DESKTOP_REQUIRE_CPP_BRIDGE=ON" `
        "-DALKEMIO_CPP_BRIDGE_LIB=$BridgeLib" `
        "-DALKEMIO_DESKTOP_BUILD_TESTS=$BuildTestsOpt"
    if ($LASTEXITCODE -ne 0) { throw "cmake configure failed" }

    cmake --build --preset windows-msvc-release --parallel
    if ($LASTEXITCODE -ne 0) { throw "cmake build failed" }

    if (-not $SkipTests) {
        ctest --preset windows-msvc-release --output-on-failure
        if ($LASTEXITCODE -ne 0) { throw "ctest failed" }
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

& (Join-Path $QtRoot "bin\windeployqt.exe") `
    --release `
    --no-compiler-runtime `
    --qmldir (Join-Path $DesktopDir "qml") `
    (Join-Path $StageDir "alkemio-desktop.exe")
if ($LASTEXITCODE -ne 0) { throw "windeployqt failed" }

if ($PackageFormat -eq "ZIP" -or $PackageFormat -eq "ALL") {
    $ZipPath = Join-Path $DistDir "Alkemio-0.1.0-win64-portable.zip"
    if (Test-Path $ZipPath) { Remove-Item -Force $ZipPath }
    Compress-Archive -Path (Join-Path $StageDir "*") -DestinationPath $ZipPath
    Write-Host "Built portable ZIP: $ZipPath"
}

if ($PackageFormat -eq "WIX" -or $PackageFormat -eq "ALL") {
    Push-Location $BuildDir
    try {
        cpack -G WIX -B $DistDir
    } finally {
        Pop-Location
    }
}

if ($PackageFormat -eq "NSIS" -or $PackageFormat -eq "ALL") {
    Push-Location $BuildDir
    try {
        cpack -G NSIS -B $DistDir
    } finally {
        Pop-Location
    }
}

Write-Host "==> Windows packaging complete in $DistDir"
