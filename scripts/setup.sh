#!/usr/bin/env bash
# Sets up macOS or Linux to build and flash OSSM firmware. On Windows, use
# scripts/setup.ps1 instead.
#
# Run it as-is, or read it and run each step yourself. Every step checks first
# and skips what's already done, so it's safe to re-run. Versions come from
# toolchain-versions.json.
#
# The pinned tools go in .tools/ in this repo rather than ~/.cargo/bin, so
# they don't clash with other projects. The just recipes put .tools/bin first
# on PATH.
set -euo pipefail

cd "$(dirname "$0")/.."
PATH="$PWD/.tools/bin:$PATH"

# Prints a command, then runs it.
run() {
    printf '\n$ %s\n' "$*"
    "$@"
}

# cargo-binstall: install without asking, and don't send install statistics to
# cargo-quickinstall.
export BINSTALL_NO_CONFIRM=true BINSTALL_DISABLE_TELEMETRY=true

# 1. Rust, via rustup. This script doesn't run the rustup installer for you:
#    follow https://rustup.rs, then re-run this script.
if ! command -v rustup &>/dev/null; then
    echo "rustup not found. Install it from https://rustup.rs, then re-run this script." >&2
    exit 1
fi
echo "rustup: $(rustup --version 2>/dev/null)"

# 2. jq, which reads toolchain-versions.json here and in `just doctor`, and
#    updates editor settings in `just focus`. Install it with your package
#    manager, e.g. `brew install jq` or `sudo apt install jq`.
if ! command -v jq &>/dev/null; then
    echo "jq not found. Install it with your package manager (e.g. brew install jq), then re-run this script." >&2
    exit 1
fi
echo "jq: $(jq --version)"

# 3. cargo-binstall, which the steps below use to download prebuilt tools
#    instead of compiling them, at the version in toolchain-versions.json. If no
#    prebuilt binary matches your platform, it compiles from source instead,
#    which is slower but still works. This runs binstall's own installer from
#    the pinned release, pointed at .tools. `cargo-binstall -V` prints e.g.
#    "1.29.0".
expected="$(jq -er '."cargo-binstall"' toolchain-versions.json)"
installed="$(.tools/bin/cargo-binstall -V 2>/dev/null || true)"
if [ "$installed" = "$expected" ]; then
    echo "cargo-binstall: $installed"
else
    curl -fsSL "https://raw.githubusercontent.com/cargo-bins/cargo-binstall/v$expected/install-from-binstall-release.sh" \
        | run env BINSTALL_VERSION="$expected" CARGO_HOME="$PWD/.tools" sh
fi

# 4. just, the command runner for the build recipes, at least the version in
#    toolchain-versions.json (just-minimum), which the justfile's newest
#    features need. Any newer version is fine. `just --version` prints e.g.
#    "just 1.51.0".
minimum="$(jq -er '."just-minimum"' toolchain-versions.json)"
installed="$(just --version 2>/dev/null | awk '{ print $NF }' || true)"
if [ -n "$installed" ] && [ "$(printf '%s\n' "$minimum" "$installed" | sort -V | head -1)" = "$minimum" ]; then
    echo "just: $installed"
else
    if [ -n "$installed" ]; then
        echo "just $installed is older than $minimum; installing the latest with cargo-binstall"
    fi
    run cargo binstall just --locked
fi

# 5. espup, which installs the ESP Rust toolchain, at the version in
#    toolchain-versions.json. `espup --version` prints e.g. "espup 0.17.1".
expected="$(jq -er '.espup' toolchain-versions.json)"
installed="$(.tools/bin/espup --version 2>/dev/null | awk '{ print $NF }' || true)"
if [ "$installed" = "$expected" ]; then
    echo "espup: $installed"
else
    run cargo binstall espup --locked --version "$expected" --root .tools
fi

# 6. The ESP Rust toolchain (+esp), at the version in toolchain-versions.json.
#    Installing replaces any +esp you already have. espup also writes
#    ~/export-esp.sh, which the justfile sources for the linker and libclang
#    paths. Only the esp32 and esp32s3 targets are needed.
expected="$(jq -er '."esp-toolchain"' toolchain-versions.json)"
# rustc +esp --version ends with espup's version, e.g. "... (1.95.0.0)".
installed="$(rustc +esp --version 2>/dev/null | sed -n 's/.*(\([0-9][0-9.]*\))$/\1/p' || true)"
if [ "$installed" = "$expected" ]; then
    echo "+esp: $installed"
else
    if [ -n "$installed" ]; then
        echo "Replacing +esp $installed with $expected"
    fi
    run .tools/bin/espup install --toolchain-version "$expected" --targets esp32,esp32s3
fi

# 7. espflash, for flashing firmware to the board, at the version in
#    toolchain-versions.json. `espflash --version` prints e.g. "espflash 4.3.0".
expected="$(jq -er '.espflash' toolchain-versions.json)"
installed="$(.tools/bin/espflash --version 2>/dev/null | awk '{ print $NF }' || true)"
if [ "$installed" = "$expected" ]; then
    echo "espflash: $installed"
else
    run cargo binstall espflash --locked --version "$expected" --root .tools
fi

# The firmware tools are done. The rest is for the web simulator.

# 8. The wasm32 target for the stable toolchain, which the simulator bindings
#    build with.
if rustup target list --installed --toolchain stable 2>/dev/null | grep -qx wasm32-unknown-unknown; then
    echo "wasm32-unknown-unknown: installed"
else
    run rustup target add wasm32-unknown-unknown --toolchain stable
fi

# 9. wasm-bindgen-cli, which must exactly match the wasm-bindgen crate in the
#    bindings' Cargo.lock. It goes in .tools too. A matching copy already on
#    PATH is fine. `wasm-bindgen --version` prints e.g. "wasm-bindgen 0.2.118".
expected="$(scripts/wasm-bindgen-version.sh)"
installed="$(wasm-bindgen --version 2>/dev/null | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)"
if [ "$installed" = "$expected" ]; then
    echo "wasm-bindgen: $installed"
else
    run cargo binstall wasm-bindgen-cli --locked --version "$expected" --root .tools
fi

# 10. wasm-opt, which optimises the WASM output, at the version in
#     toolchain-versions.json. It comes from the wasm-opt crate, whose versions
#     follow binaryen's: 0.133.0 is binaryen 133. It goes in .tools too.
#     `wasm-opt --version` prints e.g. "wasm-opt version 133 (version_133)".
expected="$(jq -er '."wasm-opt"' toolchain-versions.json)"
binaryen="${expected#0.}"
binaryen="${binaryen%%.*}"
installed="$(wasm-opt --version 2>/dev/null | awk '{ print $3 }' || true)"
if [ "$installed" = "$binaryen" ]; then
    echo "wasm-opt: $installed"
else
    run cargo binstall wasm-opt --locked --version "$expected" --root .tools
fi

# 11. Node, at the major version in .nvmrc. If you use fnm or nvm, this installs
#     that version with it (both read .nvmrc). Otherwise install it yourself,
#     e.g. from https://nodejs.org. `node --version` prints e.g. "v24.11.1".
expected="$(tr -d '[:space:]' < .nvmrc)"
installed="$(node --version 2>/dev/null | sed 's/^v//' || true)"
if [ "${installed%%.*}" != "$expected" ]; then
    nvm_sh="${NVM_DIR:-$HOME/.nvm}/nvm.sh"
    if command -v fnm &>/dev/null; then
        run fnm install
        eval "$(fnm env --shell bash)"
        fnm use >/dev/null
    elif [ -s "$nvm_sh" ]; then
        # nvm is a shell function, and its script fails under `set -u`.
        set +u
        . "$nvm_sh"
        run nvm install
        set -u
    else
        echo "Install Node $expected for the web simulator (found: ${installed:-none})," >&2
        echo "e.g. with fnm or nvm, then re-run this script." >&2
        exit 1
    fi
    installed="$(node --version | sed 's/^v//')"
    echo "Installed Node $installed. In your own shell, run \`fnm use\` or \`nvm use\` to switch to it."
fi
echo "node: $installed"

# 12. pnpm. Any version will do: pnpm switches itself to the packageManager
#     version in each app's package.json. Corepack ships with Node and provides it.
if command -v pnpm &>/dev/null; then
    echo "pnpm: $(cd apps/web-tools && pnpm --version | tail -1) (in apps/web-tools)"
else
    run corepack enable pnpm
fi

# 13. The web simulator's JavaScript dependencies. Run it from the app's folder:
#     corepack picks the pnpm version from the package.json in the current
#     directory, so `--dir` from the repo root would get the wrong one.
(cd apps/web-tools && run pnpm install)

# 14. Check the result.
run just doctor
