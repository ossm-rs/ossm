# Checks that the tools this repo needs are installed at the versions it pins.
# Install them however you like; when a check fails, it says what it found and
# suggests one way to fix it. Mirrors doctor.sh.
#
# Versions come from toolchain-versions.json, .nvmrc, the apps' packageManager
# and the bindings' Cargo.lock.
#
# Usage: doctor.ps1 [firmware] [web]. With no sections, checks everything.

$root = Split-Path -Parent $PSScriptRoot
$pins = Get-Content (Join-Path $root "toolchain-versions.json") -Raw | ConvertFrom-Json
$ok = $true

$sections = if ($args.Count -gt 0) { @($args) } else { @("firmware", "web") }
foreach ($section in $sections) {
    if ($section -notin @("firmware", "web")) {
        Write-Host "Unknown section: $section (expected firmware or web)" -ForegroundColor Red
        exit 2
    }
}

# Checking pnpm inside an app can make corepack offer to download it; don't
# wait for an answer.
$env:COREPACK_ENABLE_DOWNLOAD_PROMPT = "0"

function Pass($name, $detail) {
    Write-Host "  + " -ForegroundColor Green -NoNewline
    Write-Host ("{0,-12} {1}" -f $name, $detail)
}

# Each fix is printed on its own line.
function Fail($name, $problem, [string[]]$fix = @()) {
    Write-Host "  x " -ForegroundColor Red -NoNewline
    Write-Host ("{0,-12} {1}" -f $name, $problem)
    foreach ($line in $fix) { Write-Host "      $line" }
    $script:ok = $false
}

function Has($name) {
    [bool](Get-Command $name -ErrorAction SilentlyContinue)
}

function FoundAt($name) {
    "found at $((Get-Command $name).Source)"
}

function FirstLine($cmd, [string[]]$arguments = @("--version")) {
    try { @(& $cmd @arguments 2>$null)[0] } catch { "" }
}

function CheckPresent($name, $fix) {
    if (Has $name) { Pass $name (FirstLine $name) } else { Fail $name "not found" @($fix) }
}

# `rustc +esp --version` ends with espup's version, e.g. "... (1.94.0.2)".
function CheckEspToolchain() {
    $expected = $pins.'esp-toolchain'
    $fix = "e.g. espup install --toolchain-version $expected --targets esp32,esp32s3"
    $out = FirstLine rustc @("+esp", "--version")
    if (-not $out) {
        Fail "+esp" "not found, toolchain-versions.json pins $expected" @($fix)
        return
    }
    $installed = if ($out -match '\(([0-9][0-9.]*)\)\s*$') { $Matches[1] } else { "unknown version" }
    if ($installed -eq $expected) {
        Pass "+esp" $installed
    } else {
        Fail "+esp" "$installed found, toolchain-versions.json pins $expected" @($fix)
    }
}

# espup writes it; the justfile sources it for the linker and libclang paths.
# Where those are already in the environment, as in CI, it isn't needed.
function CheckExportEsp() {
    if (Test-Path (Join-Path $env:USERPROFILE "export-esp.ps1")) {
        Pass "export-esp" "~/export-esp.ps1"
    } elseif ($env:LIBCLANG_PATH) {
        Pass "export-esp" "not needed, LIBCLANG_PATH is set"
    } else {
        Fail "export-esp" "~/export-esp.ps1 not found" `
            @("espup writes it, e.g. espup install --toolchain-version $($pins.'esp-toolchain') --targets esp32,esp32s3")
    }
}

# `espflash --version` prints e.g. "espflash 4.4.0".
function CheckEspflash() {
    $expected = $pins.espflash
    $fix = "e.g. cargo binstall espflash@$expected, or cargo install espflash@$expected --locked"
    if (-not (Has espflash)) {
        Fail espflash "not found, toolchain-versions.json pins $expected" @($fix)
        return
    }
    $installed = ((FirstLine espflash) -split '\s+')[-1]
    if ($installed -eq $expected) {
        Pass espflash $installed
    } else {
        Fail espflash "$installed found, toolchain-versions.json pins $expected" @((FoundAt espflash), $fix)
    }
}

# Any version from just-minimum up. `just --version` prints e.g. "just 1.51.0".
function CheckJust() {
    $minimum = $pins.'just-minimum'
    $fix = "see https://just.systems/man/en/packages.html"
    if (-not (Has just)) {
        Fail just "not found, needs $minimum or newer" @($fix)
        return
    }
    $installed = ((FirstLine just) -split '\s+')[-1]
    if ([version]$installed -ge [version]$minimum) {
        Pass just $installed
    } else {
        Fail just "$installed found, the justfile needs $minimum or newer" @((FoundAt just), $fix)
    }
}

# Only the major version is pinned. `node --version` prints e.g. "v24.11.1".
function CheckNode() {
    $expected = (Get-Content (Join-Path $root ".nvmrc") -Raw).Trim()
    $fix = "e.g. fnm install or nvm install $expected, or https://nodejs.org"
    if (-not (Has node)) {
        Fail node "not found, .nvmrc pins Node $expected" @($fix)
        return
    }
    $installed = (FirstLine node) -replace '^v', ''
    if ($installed.Split('.')[0] -eq $expected) {
        Pass node $installed
    } else {
        Fail node "$installed found, .nvmrc pins Node $expected" @((FoundAt node), $fix)
    }
}

# pnpm switches itself to the packageManager version in package.json, so check
# the version that runs inside the app rather than the one on PATH.
# packageManager is e.g. "pnpm@10.30.3", optionally with a "+sha512..." hash.
function CheckPnpm() {
    $app = Join-Path $root "apps\web-tools"
    $packageManager = (Get-Content (Join-Path $app "package.json") -Raw | ConvertFrom-Json).packageManager
    $expected = $packageManager -replace '^pnpm@', '' -replace '\+.*$', ''
    if (-not (Has pnpm)) {
        Fail pnpm "not found, packageManager pins $expected" @("e.g. corepack enable pnpm")
        return
    }
    Push-Location $app
    $installed = try { @(& pnpm --version 2>$null)[-1] } catch { "" }
    Pop-Location
    if ($installed -eq $expected) {
        Pass pnpm $installed
    } else {
        Fail pnpm "$installed runs in apps\web-tools, packageManager pins $expected" `
            @((FoundAt pnpm), "pnpm 9.7 or newer switches to the pinned version itself")
    }
}

function CheckWasmTarget() {
    if (@(& rustup +stable target list --installed 2>$null) -contains "wasm32-unknown-unknown") {
        Pass wasm32 "wasm32-unknown-unknown"
    } else {
        Fail wasm32 "wasm32-unknown-unknown target not installed" @("e.g. rustup +stable target add wasm32-unknown-unknown")
    }
}

# The CLI refuses to run unless it exactly matches the crate version in the
# bindings' Cargo.lock. `wasm-bindgen --version` prints e.g. "wasm-bindgen 0.2.118".
function CheckWasmBindgen() {
    $out = @(& (Join-Path $PSScriptRoot "wasm-bindgen-version.ps1"))
    if ($LASTEXITCODE -ne 0) {
        Fail wasm-bindgen "can't tell which version the bindings need:" $out
        return
    }
    $expected = $out[-1]
    $fix = "e.g. cargo binstall wasm-bindgen-cli@$expected, or cargo install wasm-bindgen-cli@$expected --locked"
    if (-not (Has wasm-bindgen)) {
        Fail wasm-bindgen "not found, the bindings' Cargo.lock needs $expected" @($fix)
        return
    }
    $installed = if ((FirstLine wasm-bindgen) -match '\d+\.\d+\.\d+') { $Matches[0] } else { "unknown version" }
    if ($installed -eq $expected) {
        Pass wasm-bindgen $installed
    } else {
        Fail wasm-bindgen "$installed found, the bindings' Cargo.lock needs $expected" @((FoundAt wasm-bindgen), $fix)
    }
}

# wasm-opt is part of binaryen. CI uses the pinned version; a newer one only
# changes the output slightly, so any version from the pin up will do.
# `wasm-opt --version` prints e.g. "wasm-opt version 129 (version_129)".
function CheckWasmOpt() {
    $minimum = $pins.binaryen
    $fix = "e.g. download https://github.com/WebAssembly/binaryen/releases/tag/version_$minimum"
    if (-not (Has wasm-opt)) {
        Fail wasm-opt "not found, needs binaryen $minimum or newer" @($fix)
        return
    }
    $installed = ((FirstLine wasm-opt) -split '\s+')[2]
    if ($installed -match '^\d+$' -and [int]$installed -ge [int]$minimum) {
        Pass wasm-opt $installed
    } else {
        Fail wasm-opt "$installed found, needs binaryen $minimum or newer" @((FoundAt wasm-opt), $fix)
    }
}

Write-Host "Tools..."
CheckJust
CheckPresent rustup "see https://rustup.rs"

if ($sections -contains "firmware") {
    Write-Host ""
    Write-Host "Firmware..."
    CheckEspToolchain
    CheckExportEsp
    CheckEspflash
}

if ($sections -contains "web") {
    Write-Host ""
    Write-Host "Web simulator..."
    CheckNode
    CheckPnpm
    CheckWasmTarget
    CheckWasmBindgen
    CheckWasmOpt
}

Write-Host ""
if ($ok) {
    Write-Host "All good!" -ForegroundColor Green
} else {
    Write-Host "Some checks failed. See above for details." -ForegroundColor Red
    exit 1
}
