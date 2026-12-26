<#
PDFium Bundle Builder (Windows / Windows PowerShell 5.1)

Windows port of build.sh. Produces a self-contained static PDFium library for
MSVC/Rust linking, into a BUILD directory:

    <dist>\lib\pdfium.lib     MSVC static library (rustc-link-lib=static=pdfium)
    <dist>\include\public\    PDFium public C headers

<dist> is $env:PDFIUM_BUNDLE_DIST_DIR when set, else "dist" under the build
directory. The product is never written into this source tree and never copied
into a consumer's: consumers are told where it is via PDFIUM_BUNDLE_DIST_DIR.
Copying it into the consuming crate is what made both repositories
un-buildable from a fresh clone — the copy was gitignored, so the crate
expected a directory that existed only on the machine that ran this script.

It mirrors the macOS/Linux build.sh flow:
    depot_tools -> gclient sync pdfium -> gn gen (static) -> ninja -> archive.

Where it MUST differ from build.sh (platform reality, not preference):
  - MSVC emits .obj (not .o); the archiver is lib.exe (not ar); the static
    link name is pdfium.lib (not libpdfium.a).
  - depot_tools must use the locally installed Visual Studio, selected with
    DEPOT_TOOLS_WIN_TOOLCHAIN=0.
  - We ask gn for a single complete static lib (pdf_is_complete_lib=true). If
    that artifact is not produced we fall back to combining every non-test
    .obj with lib.exe, exactly as build.sh combines .o files with ar.

Prerequisites:
  - Visual Studio 2022 with "Desktop development with C++" + a Windows 10/11
    SDK (the Chromium toolchain needs cl.exe/lib.exe and the SDK debuggers).
  - Git on PATH.
  - ~15 GB free disk; a SHORT checkout path (Chromium source blows past
    MAX_PATH - prefer something like C:\src\pdfium_bundle).

Compatible with Windows PowerShell 5.1 (powershell.exe). Pure ASCII only.
#>

$ErrorActionPreference = "Stop"

# --- paths (mirror build.sh) ---------------------------------------------
$ScriptDir     = Split-Path -Parent $MyInvocation.MyCommand.Path
$BuildDir      = if ($env:PDFIUM_BUILD_DIR) { $env:PDFIUM_BUILD_DIR }
                 elseif ($env:BUILD_DIR) { Join-Path $env:BUILD_DIR "pdfium" }
                 else { Join-Path $ScriptDir "build" }
$DepotToolsDir = Join-Path $BuildDir "depot_tools"
$PdfiumDir     = Join-Path $BuildDir "pdfium"
$OutputDir     = if ($env:PDFIUM_BUNDLE_DIST_DIR) { $env:PDFIUM_BUNDLE_DIST_DIR }
                 else { Join-Path $BuildDir "dist" }
$OutRelease    = "out/Release"   # gn/ninja use forward slashes; this is relative to $PdfiumDir

# The PDFium revision this bundle builds. Read from pdfium-revision.txt beside
# this script so build.ps1 and build.sh cannot drift apart: two copies of a
# pin is two pins.
#
# Pinned, and not as tidiness. `gclient sync` with no revision takes PDFium's
# tip of main, which means this script built whatever Google had landed that
# morning -- and on 2026-07-29 what they landed was a major Windows SDK bump.
# Chromium commit 06f91b7a, "Update Win toolchain to SDK 10.0.28000.2270",
# moved `SDK_VERSION` in build/toolchain/win/setup_toolchain.py from
# 10.0.26100.0 to 10.0.28000.0, and that constant has no fallback: the build
# stops with
#
#     Exception: Path "...\Windows Kits\10\include\10.0.28000.0\um" from
#     environment variable "include" does not exist.
#
# Chromium gets that SDK from Google's internal toolchain download, which is
# exactly what DEPOT_TOOLS_WIN_TOOLCHAIN=0 turns off, and Microsoft does not
# publish a 28000 component: the Visual Studio installer catalogue offers
# Windows11SDK.22621 and .26100 and nothing newer. So an external build cannot
# satisfy tip of main at all, however the machine is provisioned.
#
# This revision is the last one whose DEPS still names a chromium/src/build
# with SDK_VERSION = 10.0.26100.0 -- a version the installer HAS. Moving the
# pin forward means checking that first.
$PdfiumRevision = (Get-Content -LiteralPath (Join-Path $ScriptDir "pdfium-revision.txt") -Raw).Trim()
if ([string]::IsNullOrWhiteSpace($PdfiumRevision)) {
    throw "pdfium-revision.txt is empty; this build has no revision to sync to"
}

Write-Host "=== PDFium Bundle Builder (Windows) ==="
Write-Host "Build directory:  $BuildDir"
Write-Host "Output directory: $OutputDir"

# --- helper: run a native command and stop on a non-zero exit code -------
function Invoke-Native {
    param(
        [Parameter(Mandatory = $true)][string]$File,
        [string[]]$Arguments = @(),
        [string]$WorkingDirectory
    )
    if ($WorkingDirectory) { Push-Location $WorkingDirectory }
    try {
        & $File @Arguments
        if ($LASTEXITCODE -ne 0) {
            throw "Command failed (exit $LASTEXITCODE): $File $($Arguments -join ' ')"
        }
    }
    finally {
        if ($WorkingDirectory) { Pop-Location }
    }
}

# --- locate Visual Studio's lib.exe (for the object-combine fallback) ----
function Get-MsvcLibExe {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
    if (-not (Test-Path -LiteralPath $vswhere)) {
        throw "vswhere.exe not found - install Visual Studio 2022 with the C++ workload."
    }
    $installPath = & $vswhere -latest -products * `
        -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 `
        -property installationPath
    if ([string]::IsNullOrWhiteSpace($installPath)) {
        throw "No Visual Studio install with the VC x64 toolset was found."
    }
    $arch = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "arm64" } else { "x64" }
    $lib = Get-ChildItem -Path (Join-Path $installPath "VC\Tools\MSVC") -Recurse `
        -Filter "lib.exe" -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match "Hostx64\\$arch\\lib.exe$" -or $_.FullName -match "Hostx64\\x64\\lib.exe$" } |
        Select-Object -First 1
    if (-not $lib) { throw "lib.exe not found under the VC toolset at $installPath." }
    return $lib.FullName
}

# Create working + output roots.
New-Item -ItemType Directory -Path $BuildDir  -Force | Out-Null
New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null

# --- Windows toolchain env for depot_tools -------------------------------
# 0 = use the locally installed Visual Studio rather than Google's internal
# toolchain package. depot_tools must be FIRST on PATH so its python/git
# shims win.
$env:DEPOT_TOOLS_WIN_TOOLCHAIN = "0"
$env:DEPOT_TOOLS_UPDATE        = "1"
$env:GYP_MSVS_VERSION          = "2022"
$env:PATH                      = "$DepotToolsDir;$env:PATH"

# Chromium's setup_toolchain.py validates that every path in LIB/INCLUDE/LIBPATH
# exists and aborts on a stray entry. depot_tools sets these up itself from the
# installed SDK via vcvars, so clear any inherited MSVC env (e.g. a leftover
# user-level LIB pointing at a non-existent dir) before gn runs.
$env:LIB     = $null
$env:INCLUDE = $null
$env:LIBPATH = $null
Remove-Item Env:CL   -ErrorAction SilentlyContinue
Remove-Item Env:_CL_ -ErrorAction SilentlyContinue

# Every step below is guarded on evidence that it FINISHED, never on a
# directory existing. The two are not the same, and treating them as the same
# is what made this script fragile: a clone or a sync killed part way — a lost
# network, a full disk, a closed laptop — left the directory behind, so every
# later run skipped the step and failed somewhere further down, forever. The
# fetches here take tens of minutes and pull ~14 GiB, so being interrupted is
# the normal case and not the exotic one. build.sh carries the same rule.

$gclient = Join-Path $DepotToolsDir "gclient.bat"
$gn      = Join-Path $DepotToolsDir "gn.bat"
$ninja   = Join-Path $DepotToolsDir "ninja.bat"

# --- Step 1: depot_tools --------------------------------------------------
# Guarded on the tool this needs, not on the directory holding it. A partial
# clone is a directory with no gclient.bat in it, and is replaced rather than
# trusted. The clone lands under a scratch name and is renamed into place, so
# the guarded path only ever appears complete.
if (-not (Test-Path -LiteralPath $gclient)) {
    if (Test-Path -LiteralPath $DepotToolsDir) {
        Write-Host "depot_tools is present but has no gclient.bat - discarding a partial clone"
        Remove-Item -LiteralPath $DepotToolsDir -Recurse -Force
    }
    Write-Host "Downloading depot_tools..."
    $depotPartial = "$DepotToolsDir.partial"
    if (Test-Path -LiteralPath $depotPartial) {
        Remove-Item -LiteralPath $depotPartial -Recurse -Force
    }
    Invoke-Native -File "git" -WorkingDirectory $BuildDir -Arguments @(
        "clone", "https://chromium.googlesource.com/chromium/tools/depot_tools.git",
        $depotPartial
    )
    Move-Item -LiteralPath $depotPartial -Destination $DepotToolsDir
}

# First gclient run bootstraps depot_tools' bundled Python/git on Windows.
Write-Host "Bootstrapping depot_tools (first run may take a while)..."
& $gclient | Out-Null  # may return non-zero while only printing help; that is fine

# --- Step 2: fetch PDFium source -----------------------------------------
# `gclient sync` IS the resync - it is incremental and idempotent, and running
# it on a half-fetched tree is precisely how that tree gets finished. So the
# stamp is written by us after sync returns 0, and its absence means "sync",
# not "the directory is missing". Set RESYNC=1 to force one, as in build.sh -
# this script is env-var driven throughout and the two must agree.
#
# The stamp holds the revision it was written for, so raising the pin is
# enough to cause a resync. A stamp that only recorded THAT a sync happened
# would leave every machine with an existing build tree on the old revision,
# silently, with nothing to say the pin had moved.
$syncedStamp = Join-Path $BuildDir ".pdfium-synced"
$syncedAt    = if (Test-Path -LiteralPath $syncedStamp) {
                   (Get-Content -LiteralPath $syncedStamp -Raw).Trim()
               } else { "" }
if (($syncedAt -ne $PdfiumRevision) -or ($env:RESYNC -eq "1")) {
    Remove-Item -LiteralPath $syncedStamp -Force -ErrorAction SilentlyContinue
    # The gclient config file is written once; rewriting it on every run would
    # discard any local customisation for no gain.
    if (-not (Test-Path -LiteralPath (Join-Path $BuildDir ".gclient"))) {
        Write-Host "Configuring gclient for PDFium..."
        Invoke-Native -File $gclient -WorkingDirectory $BuildDir -Arguments @(
            "config", "--unmanaged", "https://pdfium.googlesource.com/pdfium.git"
        )
    }
    # `--revision` pins PDFium itself; its DEPS then pin everything under it,
    # including the chromium/src/build that decides which Windows SDK the
    # toolchain asks for. Syncing and then checking out separately would leave
    # DEPS resolved against the wrong revision: gclient runs the DEPS of
    # whatever it synced, so the revision has to be part of the sync.
    Write-Host "Syncing PDFium source at $PdfiumRevision (multi-GB on a first run)..."
    Invoke-Native -File $gclient -WorkingDirectory $BuildDir -Arguments @(
        "sync", "--revision", "pdfium@$PdfiumRevision"
    )
    if (-not (Test-Path -LiteralPath $PdfiumDir)) {
        throw "PDFium source directory not found after gclient sync: $PdfiumDir"
    }
    # What was asked for is what is there. A sync that quietly landed on some
    # other revision would build a different PDFium than this bundle claims,
    # and the SDK failure it guards against would come back with no sign of
    # why.
    $at = (& git -C $PdfiumDir rev-parse HEAD 2>$null).Trim()
    if ($at -ne $PdfiumRevision) {
        throw ("PDFium synced to $at but this bundle pins $PdfiumRevision; " +
               "the checkout does not match the revision it was told to use")
    }
    Set-Content -LiteralPath $syncedStamp -Value $PdfiumRevision -Encoding ASCII
}

# --- Step 3: configure the static build ----------------------------------
# Same feature set as build.sh (no Skia / XFA / V8, everything bundled
# static), plus pdf_is_complete_lib=true so ninja can emit ONE static lib.
# All-boolean args => no embedded quotes to escape through PowerShell.
Write-Host "Configuring build for static linking..."
$gnArgs = @(
    "is_debug=false"
    "symbol_level=0"
    "pdf_use_skia=false"
    "pdf_enable_xfa=false"
    "pdf_enable_v8=false"
    "pdf_is_standalone=true"
    "is_component_build=false"
    "pdf_is_complete_lib=true"
    "use_custom_libcxx=false"
    "treat_warnings_as_errors=false"
    "pdf_bundle_freetype=true"
    "use_system_freetype=false"
    "use_system_libpng=false"
    "use_system_zlib=false"
    "use_system_libjpeg=false"
) -join " "
# If gn rejects an arg (PDFium occasionally drops one), remove it from the
# list above and re-run; the message names the offending arg.
Invoke-Native -File $gn -WorkingDirectory $PdfiumDir -Arguments @("gen", $OutRelease, "--args=$gnArgs")

# --- Step 4: build --------------------------------------------------------
Write-Host "Building PDFium (ninja)..."
Invoke-Native -File $ninja -WorkingDirectory $PdfiumDir -Arguments @("-C", $OutRelease, "pdfium")

# --- Step 5: assemble the distribution -----------------------------------
# Assembled under a staging name and PUBLISHED by rename. Populating
# $OutputDir in place meant that an interrupted run left a directory that
# looked like a distribution and was not - a truncated pdfium.lib, or headers
# that never arrived - and the consumer linked against it and failed with an
# error about a symbol rather than about a half-built bundle.
Write-Host "Creating distribution package..."
$StagingDir = "$OutputDir.staging"
if (Test-Path -LiteralPath $StagingDir) { Remove-Item -LiteralPath $StagingDir -Recurse -Force }
$libDir = Join-Path $StagingDir "lib"
$incDir = Join-Path $StagingDir "include"
New-Item -ItemType Directory -Path $libDir -Force | Out-Null
New-Item -ItemType Directory -Path $incDir -Force | Out-Null

$libOut     = Join-Path $libDir "pdfium.lib"
$objRoot    = Join-Path $PdfiumDir "out\Release\obj"

# Prefer the single complete static library produced by pdf_is_complete_lib.
# Match the real static lib named exactly "pdfium.lib" - NOT the shared
# library's import stub "pdfium.dll.lib".
$completeLib = Get-ChildItem -Path (Join-Path $PdfiumDir "out\Release") -Recurse `
    -Filter "pdfium.lib" -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -eq "pdfium.lib" } |
    Sort-Object Length -Descending | Select-Object -First 1

if ($completeLib -and $completeLib.Length -gt 1MB) {
    Write-Host "Using complete static library: $($completeLib.FullName) ($([math]::Round($completeLib.Length/1MB)) MB)"
    Copy-Item -LiteralPath $completeLib.FullName -Destination $libOut -Force
}
else {
    # Fallback: combine every non-test .obj with lib.exe, mirroring build.sh's
    # `ar rcs libpdfium.a $(verified .o files)`.
    Write-Host "Complete lib not found; combining object files with lib.exe..."
    if (-not (Test-Path -LiteralPath $objRoot)) {
        throw "Object directory not found: $objRoot (did ninja build succeed?)"
    }
    $objs = Get-ChildItem -Path $objRoot -Recurse -Filter "*.obj" -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch "(_test|test_|fuzzer)" } |
        ForEach-Object { $_.FullName }
    Write-Host "Found $($objs.Count) object files"
    if ($objs.Count -eq 0) { throw "No object files found under $objRoot" }

    # lib.exe can take far more files than the command line allows; pass them
    # via a response file, one quoted absolute path per line.
    $rsp = Join-Path $BuildDir "pdfium_objects.rsp"
    $rspLines = $objs | ForEach-Object { '"' + $_ + '"' }
    [System.IO.File]::WriteAllLines($rsp, $rspLines, (New-Object System.Text.ASCIIEncoding))

    $libExe = Get-MsvcLibExe
    # Put the toolset bin dir on PATH so lib.exe resolves its sibling DLLs.
    $env:PATH = (Split-Path -Parent $libExe) + ";$env:PATH"
    Invoke-Native -File $libExe -Arguments @("/NOLOGO", "/OUT:$libOut", "@$rsp")
}

if (-not (Test-Path -LiteralPath $libOut)) { throw "Static library was not produced: $libOut" }
$libMB = [math]::Round((Get-Item -LiteralPath $libOut).Length / 1MB, 1)
Write-Host "Static library: $libOut ($libMB MB)"

# Copy the public headers: dist\include\public\ (build.sh: cp -r public/ include/).
$publicSrc = Join-Path $PdfiumDir "public"
if (-not (Test-Path -LiteralPath $publicSrc)) { throw "PDFium public headers not found: $publicSrc" }
Copy-Item -LiteralPath $publicSrc -Destination $incDir -Recurse -Force

# --- the licences of everything in the library ---------------------------
# PDFium's own, and that of each third-party component a file of which was
# compiled into it: build.sh's collect_licences, which says why. ninja records
# every file each object was compiled from.
$deps = & $ninja -C (Join-Path $PdfiumDir $OutRelease) -t deps
if ($LASTEXITCODE -ne 0) { throw "ninja -t deps failed (exit $LASTEXITCODE)" }
$components = @($deps | ForEach-Object { $_.Replace('\', '/') } |
    Where-Object { $_ -match '\.\./(third_party/[^/]+|base/allocator/partition_allocator)/' } |
    ForEach-Object { $Matches[1] } | Where-Object { $_ -ne 'third_party/llvm-build' } | Sort-Object -Unique)
if ($components.Count -eq 0) {
    throw "ninja names no third-party file in this build, and PDFium has several components."
}
$licencesDir = Join-Path $StagingDir "licences"
New-Item -ItemType Directory -Path (Join-Path $licencesDir "PDFium") -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $PdfiumDir "LICENSE") -Destination (Join-Path $licencesDir "PDFium")
$missing = @()
foreach ($component in $components) {
    $componentDir = Join-Path $PdfiumDir $component
    $readme = @("README.pdfium", "README.chromium") | ForEach-Object { Join-Path $componentDir $_ } |
        Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    $named = @()
    if ($readme) {
        $named = @(Get-Content -LiteralPath $readme | Where-Object { $_ -match '^License File:\s*(\S.*)$' } |
            ForEach-Object { $Matches[1] -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }
    if ($named.Count -gt 0) {
        $files = @($named | ForEach-Object {
            $from = if ($_.StartsWith('//')) { Join-Path $PdfiumDir $_.Substring(2) } else { Join-Path $componentDir $_ }
            if (-not (Test-Path -LiteralPath $from)) {
                $missing += "$readme says the licence of $component is $_, which is not there."
            }
            else { $from }
        })
    }
    else {
        $files = @(Get-ChildItem -LiteralPath $componentDir -Recurse -Depth 1 -File |
            Where-Object { $_.Name -like 'LICENSE*' -or $_.Name -like 'COPYING*' } | ForEach-Object { $_.FullName })
    }
    # Chromium's own code has no licence of its own: its files name Chromium's,
    # which PDFium's tree has in buildtools.
    $chromium = Join-Path $PdfiumDir 'buildtools/LICENSE'
    if ($files.Count -eq 0 -and $component -like 'base/*' -and (Test-Path -LiteralPath $chromium)) { $files = @($chromium) }
    if ($files.Count -eq 0) {
        $missing += "$component is in the library and has no licence file."
        continue
    }
    $to = Join-Path $licencesDir (Split-Path -Leaf $component)
    New-Item -ItemType Directory -Path $to -Force | Out-Null
    foreach ($from in $files) { Copy-Item -LiteralPath $from -Destination $to -Force }
}
# Every one that is missing is named before this stops.
if ($missing.Count -gt 0) { throw ($missing -join "`n") }
Write-Host "Licences of PDFium and $($components.Count) components: $licencesDir"

# What a program that links the library links beside it.
Set-Content -LiteralPath (Join-Path $StagingDir "link_flags.txt") -Encoding ASCII -Value (
    "/LIBPATH:lib pdfium.lib gdi32.lib user32.lib advapi32.lib winmm.lib ole32.lib " +
    "oleaut32.lib shell32.lib shlwapi.lib version.lib usp10.lib")

# --- Step 6: publish ------------------------------------------------------
# Two renames, so $OutputDir goes from the previous complete distribution
# straight to this one and is never observed half-populated.
$previousDir = "$OutputDir.previous"
if (Test-Path -LiteralPath $previousDir) { Remove-Item -LiteralPath $previousDir -Recurse -Force }
if (Test-Path -LiteralPath $OutputDir) { Move-Item -LiteralPath $OutputDir -Destination $previousDir }
Move-Item -LiteralPath $StagingDir -Destination $OutputDir
if (Test-Path -LiteralPath $previousDir) { Remove-Item -LiteralPath $previousDir -Recurse -Force }

$libOut = Join-Path (Join-Path $OutputDir "lib") "pdfium.lib"
$incDir = Join-Path $OutputDir "include"

Write-Host "=== Build Complete ==="
Write-Host "PDFium static library: $libOut"
Write-Host "Headers:               $incDir\public"
Write-Host ""
Write-Host "To use it, point the consuming crate at this directory:"
Write-Host ""
Write-Host "    PDFIUM_BUNDLE_DIST_DIR=$OutputDir"
Write-Host ""
Write-Host "Nothing is copied anywhere; the consuming crate reads that variable."
