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

# 3. just, the command runner for the build recipes, at least the version in
#    toolchain-versions.json (just-minimum), which the justfile's newest
#    features need. Any newer version is fine. `just --version` prints e.g.
#    "just 1.51.0".
$minimum = $versions.'just-minimum'
$installed = if (Has just) { (@(& just --version)[0] -split '\s+')[-1] } else { "" }
if ($installed -and ([version]$installed -ge [version]$minimum)) {
    Write-Host "just: $installed"
} else {
    if ($installed) { Write-Host "just $installed is older than $minimum; installing the latest with cargo-binstall" }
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

# 7. The wasm32 target for the stable toolchain, which the simulator bindings
#    build with.
if (@(& rustup target list --installed --toolchain stable 2>$null) -contains "wasm32-unknown-unknown") {
    Write-Host "wasm32-unknown-unknown: installed"
} else {
    Run rustup target add wasm32-unknown-unknown --toolchain stable
}

# 8. wasm-bindgen-cli, which must exactly match the wasm-bindgen crate in the
#    bindings' Cargo.lock. It goes in .tools too. A matching copy already on
#    PATH is fine. `wasm-bindgen --version` prints e.g. "wasm-bindgen 0.2.118".
$out = @(& (Join-Path $PSScriptRoot "wasm-bindgen-version.ps1"))
if ($LASTEXITCODE -ne 0) {
    foreach ($line in $out) { Write-Host $line -ForegroundColor Red }
    exit 1
}
$expected = $out[-1]
$installed = ""
if ((Has wasm-bindgen) -and (@(& wasm-bindgen --version)[0] -match '\d+\.\d+\.\d+')) { $installed = $Matches[0] }
if ($installed -eq $expected) {
    Write-Host "wasm-bindgen: $installed"
} else {
    Run cargo binstall wasm-bindgen-cli --locked --version $expected --root .tools
}

# 9. wasm-opt, which optimises the WASM output, at the version in
#    toolchain-versions.json. It comes from the wasm-opt crate, whose versions
#    follow binaryen's: 0.133.0 is binaryen 133. It goes in .tools too.
#    `wasm-opt --version` prints e.g. "wasm-opt version 133 (version_133)".
$expected = $versions.'wasm-opt'
$binaryen = $expected.Split('.')[1]
$installed = if (Has wasm-opt) { (@(& wasm-opt --version)[0] -split '\s+')[2] } else { "" }
if ($installed -eq $binaryen) {
    Write-Host "wasm-opt: $installed"
} else {
    Run cargo binstall wasm-opt --locked --version $expected --root .tools
}

# 10. Node, at the major version in .nvmrc. If you use fnm, this installs that
#     version with it (fnm reads .nvmrc). Otherwise install it yourself, e.g.
#     from https://nodejs.org. nvm-windows isn't used here: it doesn't read
#     .nvmrc and switching versions needs admin rights. `node --version` prints
#     e.g. "v24.11.1".
$expected = (Get-Content .nvmrc -Raw).Trim()
$installed = if (Has node) { (@(& node --version)[0]) -replace '^v', '' } else { "" }
if ($installed.Split('.')[0] -ne $expected) {
    if (-not (Has fnm)) {
        if (-not $installed) { $installed = "none" }
        Write-Host "Install Node $expected for the web simulator (found: $installed)," -ForegroundColor Red
        Write-Host "e.g. with fnm, then re-run this script." -ForegroundColor Red
        exit 1
    }
    Run fnm install
    fnm env --shell powershell | Out-String | Invoke-Expression
    fnm use | Out-Null
    $installed = (@(& node --version)[0]) -replace '^v', ''
    Write-Host "Installed Node $installed. In your own shell, run ``fnm use`` to switch to it."
}
Write-Host "node: $installed"

# 11. pnpm. Any version will do: pnpm switches itself to the packageManager
#     version in each app's package.json. Corepack ships with Node and provides it.
if (Has pnpm) {
    Push-Location apps\web-tools
    Write-Host "pnpm: $(@(& pnpm --version)[-1]) (in apps\web-tools)"
    Pop-Location
} else {
    Run corepack enable pnpm
}

# 12. The web simulator's JavaScript dependencies. Run it from the app's folder:
#     corepack picks the pnpm version from the package.json in the current
#     directory, so `--dir` from the repo root would get the wrong one.
Push-Location apps\web-tools
Run pnpm install
Pop-Location

# 13. Check the result.
Run just doctor
