# Sets up Windows to build and flash OSSM firmware. On macOS or Linux, use
# scripts/setup.sh instead. Run it from the repo root with:
#
#   powershell -ExecutionPolicy Bypass -File scripts\setup.ps1
#
# Run it as-is, or read it and run each step yourself. Every step checks first
# and skips what's already done, so it's safe to re-run. Versions come from
# toolchain-versions.json.
#
# The pinned tools go in .tools\ in this repo rather than ~\.cargo\bin, so
# they don't clash with other projects. The just recipes put .tools\bin first
# on PATH.

Set-Location (Split-Path -Parent $PSScriptRoot)
$env:PATH = (Join-Path (Get-Location) ".tools\bin") + ";" + $env:PATH

# Prints a command, then runs it. Stops the script if the command fails.
function Run {
    param([Parameter(ValueFromRemainingArguments)] $CommandLine)
    Write-Host ""
    Write-Host "> $($CommandLine -join ' ')"
    $exe, $rest = $CommandLine
    & $exe @rest
    if ($LASTEXITCODE -ne 0) {
        Write-Host "'$($CommandLine -join ' ')' failed with exit code $LASTEXITCODE" -ForegroundColor Red
        exit 1
    }
}

function Has($name) {
    [bool](Get-Command $name -ErrorAction SilentlyContinue)
}

# cargo-binstall: install without asking, and don't send install statistics to
# cargo-quickinstall.
$env:BINSTALL_NO_CONFIRM = "true"
$env:BINSTALL_DISABLE_TELEMETRY = "true"

# 1. Rust, via rustup. This script doesn't run the rustup installer for you:
#    follow https://rustup.rs, then re-run this script.
if (-not (Has rustup)) {
    Write-Host "rustup not found. Install it from https://rustup.rs, then re-run this script." -ForegroundColor Red
    exit 1
}
Write-Host "rustup: $(@(& rustup --version 2>$null)[0])"

$versions = Get-Content toolchain-versions.json -Raw | ConvertFrom-Json

# 2. cargo-binstall, which the steps below use to download prebuilt tools
#    instead of compiling them, at the version in toolchain-versions.json. If no
#    prebuilt binary matches your platform, it compiles from source instead,
#    which is slower but still works. This runs binstall's own installer from
#    the pinned release, pointed at .tools. `cargo-binstall -V` prints e.g.
#    "1.29.0".
$expected = $versions.'cargo-binstall'
$binstall = ".tools\bin\cargo-binstall.exe"
$installed = if (Test-Path $binstall) { @(& $binstall -V)[0] } else { "" }
if ($installed -eq $expected) {
    Write-Host "cargo-binstall: $installed"
} else {
    $installer = "https://raw.githubusercontent.com/cargo-bins/cargo-binstall/v$expected/install-from-binstall-release.ps1"
    $tools = Join-Path (Get-Location) ".tools"
    Run powershell -NoProfile -ExecutionPolicy Bypass -Command "`$env:BINSTALL_VERSION = '$expected'; `$env:CARGO_HOME = '$tools'; Invoke-Expression (Invoke-WebRequest -UseBasicParsing '$installer').Content"
}

# 3. just, the command runner for the build recipes.
if (Has just) {
    Write-Host "just: $(just --version)"
} else {
    Run cargo binstall just --locked
}

# 4. espup, which installs the ESP Rust toolchain, at the version in
#    toolchain-versions.json. `espup --version` prints e.g. "espup 0.17.1".
$expected = $versions.espup
$espup = ".tools\bin\espup.exe"
$installed = if (Test-Path $espup) { (@(& $espup --version)[0] -split '\s+')[-1] } else { "" }
if ($installed -eq $expected) {
    Write-Host "espup: $installed"
} else {
    Run cargo binstall espup --locked --version $expected --root .tools
}

# 5. The ESP Rust toolchain (+esp), at the version in toolchain-versions.json.
#    Installing replaces any +esp you already have. espup also writes
#    ~\export-esp.ps1, which the justfile loads for the linker and libclang
#    paths. Only the esp32 and esp32s3 targets are needed.
$expected = $versions.'esp-toolchain'
# rustc +esp --version ends with espup's version, e.g. "... (1.95.0.0)".
$installed = ""
$rustcVer = try { @(& rustc +esp --version 2>$null)[0] } catch { "" }
if ($rustcVer -match '\(([0-9][0-9.]*)\)\s*$') { $installed = $Matches[1] }
if ($installed -eq $expected) {
    Write-Host "+esp: $installed"
} else {
    if ($installed) { Write-Host "Replacing +esp $installed with $expected" }
    Run $espup install --toolchain-version $expected --targets esp32,esp32s3
}

# 6. espflash, for flashing firmware to the board, at the version in
#    toolchain-versions.json. `espflash --version` prints e.g. "espflash 4.3.0".
$expected = $versions.espflash
$espflash = ".tools\bin\espflash.exe"
$installed = if (Test-Path $espflash) { (@(& $espflash --version)[0] -split '\s+')[-1] } else { "" }
if ($installed -eq $expected) {
    Write-Host "espflash: $installed"
} else {
    Run cargo binstall espflash --locked --version $expected --root .tools
}

# The firmware tools are done. The rest is for the web simulator.

# 7. Node, at the major version in .nvmrc. This script doesn't install Node for
#    you: use a version manager such as fnm (`fnm install`) or nvm-windows, or
#    https://nodejs.org. `node --version` prints e.g. "v24.11.1".
$expected = (Get-Content .nvmrc -Raw).Trim()
$installed = if (Has node) { (@(& node --version)[0]) -replace '^v', '' } else { "" }
if ($installed.Split('.')[0] -ne $expected) {
    if (-not $installed) { $installed = "none" }
    Write-Host "The firmware tools are set up. For the web simulator, install Node $expected" -ForegroundColor Red
    Write-Host "(found: $installed), e.g. with ``fnm install``, then re-run this script." -ForegroundColor Red
    exit 1
}
Write-Host "node: $installed"

# 8. pnpm. Any version will do: pnpm switches itself to the packageManager
#    version in each app's package.json. Corepack ships with Node and provides it.
if (Has pnpm) {
    Push-Location apps\web-tools
    Write-Host "pnpm: $(@(& pnpm --version)[-1]) (in apps\web-tools)"
    Pop-Location
} else {
    Run corepack enable pnpm
}

# 9. Check the result. Doctor also checks the WASM tools for the web simulator,
#    which this script doesn't install yet.
Run just doctor
