# scripts/build_windows.ps1
# Build the onedir launcher (run_bibliometrix.exe + _internal) and Inno Setup installer.
#
# Prerequisites:
#   - Python with PyInstaller (pip install -r requirements-build.txt)
#   - Inno Setup 6+ (ISCC.exe)
#   - R-Portable present under .\R-Portable
#
#
# Usage (from repo root):
#   powershell -ExecutionPolicy Bypass -File .\scripts\build_windows.ps1
#   powershell -ExecutionPolicy Bypass -File .\scripts\build_windows.ps1 -SkipBake
#   powershell -ExecutionPolicy Bypass -File .\scripts\build_windows.ps1 -SkipInstaller

[CmdletBinding()]
param(
    [switch]$SkipBake,
    [switch]$SkipInstaller,
    [switch]$EnableOpenBLAS,
    # Copy exe + _internal to the repo root (often fails on Google Drive — use python run_bibliometrix.py instead).
    [switch]$StageToRepoRoot
)

$ErrorActionPreference = "Stop"
$Root = Resolve-Path (Join-Path $PSScriptRoot "..")
Set-Location $Root

function Find-ISCC {
    # Prefer newer Inno (7+) including per-user installs under LocalAppData.
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA "Programs\Inno Setup 7\ISCC.exe"),
        "$env:ProgramFiles\Inno Setup 7\ISCC.exe",
        "${env:ProgramFiles(x86)}\Inno Setup 7\ISCC.exe",
        (Join-Path $env:LOCALAPPDATA "Programs\Inno Setup 6\ISCC.exe"),
        "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
        "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
        "ISCC.exe"
    )
    foreach ($path in $candidates) {
        if (Get-Command $path -ErrorAction SilentlyContinue) {
            return (Get-Command $path).Source
        }
        if (Test-Path $path) {
            return $path
        }
    }

    # Fallback: any "Inno Setup *" folder under common roots.
    $searchRoots = @(
        (Join-Path $env:LOCALAPPDATA "Programs"),
        $env:ProgramFiles,
        ${env:ProgramFiles(x86)}
    ) | Where-Object { $_ -and (Test-Path $_) }
    foreach ($root in $searchRoots) {
        $hit = Get-ChildItem -Path $root -Directory -Filter "Inno Setup *" -ErrorAction SilentlyContinue |
            ForEach-Object { Join-Path $_.FullName "ISCC.exe" } |
            Where-Object { Test-Path $_ } |
            Select-Object -First 1
        if ($hit) { return $hit }
    }
    return $null
}

function Find-Rscript {
    $candidates = @(
        (Join-Path $Root "R-Portable\bin\Rscript.exe"),                 # portable-r-windows
        (Join-Path $Root "R-Portable\bin\x64\Rscript.exe"),
        (Join-Path $Root "R-Portable\App\R-Portable\bin\Rscript.exe"),  # PortableApps
        (Join-Path $Root "R-Portable\App\R-Portable\bin\x64\Rscript.exe")
    )
    foreach ($path in $candidates) {
        if (Test-Path $path) { return $path }
    }
    return $null
}

function Invoke-Robocopy {
    param(
        [Parameter(Mandatory)]
        [string]$Source,
        [Parameter(Mandatory)]
        [string]$Destination,
        [string[]]$ExtraArgs = @()
    )
    $robocopy = Join-Path $env:SystemRoot "System32\robocopy.exe"
    if (-not (Test-Path -LiteralPath $robocopy)) {
        throw "robocopy.exe not found at $robocopy"
    }
    $allArgs = @($Source, $Destination) + $ExtraArgs + @("/NFL", "/NDL", "/NJH", "/NJS", "/NC", "/NS")
    & $robocopy @allArgs
    # 0–7 = success (including “extra files” / copies made).
    if ($LASTEXITCODE -ge 8) {
        throw "robocopy failed with exit code $LASTEXITCODE (from '$Source' to '$Destination')."
    }
}

function Test-PathSafe {
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )
    try {
        return Test-Path -LiteralPath $Path
    } catch {
        return $true
    }
}

function Remove-DirectoryRobust {
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )
    if (-not (Test-PathSafe $Path)) {
        return
    }
    $empty = Join-Path $env:TEMP ("bibliometrix-empty-{0}" -f [Guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $empty -Force | Out-Null
    try {
        Invoke-Robocopy -Source $empty -Destination $Path -ExtraArgs @("/MIR", "/R:3", "/W:2")
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
    } finally {
        Remove-Item -LiteralPath $empty -Recurse -Force -ErrorAction SilentlyContinue
    }
    if (Test-PathSafe $Path) {
        throw @"
Could not remove '$Path'.
Close Bibliometrix Desktop / any run_bibliometrix.exe from this folder, pause Google Drive sync if the repo is on Drive, then re-run the build.
"@
    }
}

function Clear-StagedInternal {
    param(
        [Parameter(Mandatory)]
        [string]$InternalRoot
    )
    Remove-DirectoryRobust -Path $InternalRoot
}

function Rename-StagedInternalIfPresent {
    param(
        [Parameter(Mandatory)]
        [string]$InternalRoot
    )
    if (-not (Test-PathSafe $InternalRoot)) {
        return
    }
    $parent = Split-Path $InternalRoot -Parent
    $staleName = "_internal.stale.{0}" -f (Get-Date -Format "yyyyMMddHHmmss")
    Write-Host "==> Renaming locked _internal to $staleName (you can delete it later)..."
    Rename-Item -LiteralPath $InternalRoot -NewName $staleName -ErrorAction Stop
}

function Stop-LauncherHoldingRepo {
    $stopScript = Join-Path $Root "stop_bibliometrix.ps1"
    if (-not (Test-Path -LiteralPath $stopScript)) {
        return
    }
    Write-Host "==> Stopping processes using the staged launcher (this repo)..."
    & powershell -ExecutionPolicy Bypass -File $stopScript -AppDir ([string]$Root)
    Start-Sleep -Seconds 2
}

$Rscript = Find-Rscript
if (-not $Rscript) {
    throw @"
Rscript not found under .\R-Portable.
Expected either:
  R-Portable\bin\Rscript.exe
  R-Portable\App\R-Portable\bin\Rscript.exe
"@
}
Write-Host "Using Rscript: $Rscript"

if (-not $SkipBake) {
    Write-Host "==> Baking bibliometrix binaries into R-Portable..."
    & $Rscript (Join-Path $Root "scripts\bake_packages.R")
    if ($LASTEXITCODE -ne 0) {
        throw "bake_packages.R failed with exit code $LASTEXITCODE"
    }
    Write-Host "==> Trimming non-runtime docs/tests/Tcl from R-Portable..."
    & powershell -ExecutionPolicy Bypass -File (Join-Path $Root "scripts\trim_r_portable.ps1")
    if ($EnableOpenBLAS) {
        Write-Host "==> Enabling OpenBLAS (optional; replaces Rblas.dll and Rlapack.dll)..."
        & powershell -ExecutionPolicy Bypass -File (Join-Path $Root "scripts\enable_openblas.ps1")
        if ($LASTEXITCODE -ne 0) {
            throw "enable_openblas.ps1 failed with exit code $LASTEXITCODE"
        }
    }
} else {
    Write-Host "==> Skipping package bake (-SkipBake)"
}

Write-Host "==> Installing/upgrading PyInstaller..."
python -m pip install --upgrade -r (Join-Path $Root "requirements-build.txt")

Write-Host "==> Building onedir launcher (run_bibliometrix.exe + _internal)..."
# Build on a local disk — PyInstaller + _internal on Google Drive often hit "Access is denied".
$localBuildRoot = Join-Path $env:LOCALAPPDATA "BibliometrixDesktop\pyinstaller"
$pyDistDir = Join-Path $localBuildRoot "dist"
$pyWorkDir = Join-Path $localBuildRoot "build"
New-Item -ItemType Directory -Force -Path $pyDistDir, $pyWorkDir | Out-Null
$distAppDir = Join-Path $pyDistDir "run_bibliometrix"
$exeBuilt = Join-Path $distAppDir "run_bibliometrix.exe"
$exeRoot = Join-Path $Root "run_bibliometrix.exe"
$internalRoot = Join-Path $Root "_internal"
Write-Host "PyInstaller output: $distAppDir"

python -m PyInstaller `
    --noconfirm `
    --clean `
    --onedir `
    --noconsole `
    --name run_bibliometrix `
    --icon (Join-Path $Root "app_icon.ico") `
    --distpath $pyDistDir `
    --workpath $pyWorkDir `
    --specpath $localBuildRoot `
    (Join-Path $Root "run_bibliometrix.py")

if (-not (Test-Path $exeBuilt)) {
    throw "PyInstaller did not produce $exeBuilt"
}

if ($StageToRepoRoot) {
    Write-Host "==> Staging launcher next to R-Portable at repo root (-StageToRepoRoot)..."
    Stop-LauncherHoldingRepo
    try {
        Clear-StagedInternal -InternalRoot $internalRoot
    } catch {
        Write-Warning $_.Exception.Message
        Rename-StagedInternalIfPresent -InternalRoot $internalRoot
    }
    if (Test-PathSafe $exeRoot) {
        Remove-Item -LiteralPath $exeRoot -Force -ErrorAction Stop
    }
    Invoke-Robocopy -Source $distAppDir -Destination ([string]$Root) -ExtraArgs @("run_bibliometrix.exe", "/R:3", "/W:2")
    Invoke-Robocopy -Source (Join-Path $distAppDir "_internal") -Destination $internalRoot -ExtraArgs @("/E", "/R:3", "/W:2")
    Write-Host "Staged launcher at $exeRoot (with _internal\)"
} else {
    Write-Host "Launcher built at $exeBuilt"
    Write-Host "Local test: python run_bibliometrix.py   (from repo root; uses R-Portable there)"
}

if ($SkipInstaller) {
    Write-Host "==> Skipping Inno Setup (-SkipInstaller)"
    Write-Host "Done."
    exit 0
}

$iscc = Find-ISCC
if (-not $iscc) {
    throw "Inno Setup (ISCC.exe) not found. Install Inno Setup 6+ (including per-user installs) or pass -SkipInstaller."
}

Write-Host "==> Compiling installer with $iscc ..."
$launcherDirDefine = "/DLauncherDir=$distAppDir"
& $iscc $launcherDirDefine (Join-Path $Root "installer_config.iss")
if ($LASTEXITCODE -ne 0) {
    throw "ISCC failed with exit code $LASTEXITCODE"
}

$version = (Get-Content (Join-Path $Root "version.txt") -Raw).Trim()
$setup = Join-Path $Root "Output\BibliometrixDesktopSetup_$version.exe"
if (-not (Test-Path $setup)) {
    throw "Expected installer not found: $setup"
}

Write-Host ""
Write-Host "Build complete:"
Write-Host "  Launcher : $exeBuilt"
Write-Host "  Installer: $setup"
Write-Host ""
Write-Host "Next: test on a clean Windows account, then upload the installer to GitHub Releases."
