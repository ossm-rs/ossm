#!/usr/bin/env bash
set -euo pipefail

# scripts/setup.sh installs the pinned tools in .tools/bin, which the just
# recipes put first on PATH. Do the same here so running this directly agrees.
PATH="$(cd "$(dirname "$0")/.." && pwd)/.tools/bin:$PATH"

ok=true

version() {
    "$1" --version 2>/dev/null | head -1
}

check() {
    if command -v "$1" &>/dev/null; then
        printf '  \033[32m✓\033[0m %-12s %s\n' "$1" "$(version "$1")"
    else
        printf '  \033[31m✗\033[0m %-12s %s\n' "$1" "$2"
        ok=false
    fi
}

check_optional() {
    if command -v "$1" &>/dev/null; then
        printf '  \033[32m✓\033[0m %-12s %s\n' "$1" "$(version "$1")"
    else
        printf '  \033[33m~\033[0m %-12s %s (optional)\n' "$1" "$2"
    fi
}

# Sets $pinned to the version toolchain-versions.json pins for key $2, or
# reports a failed check named $1 and returns 1.
pinned_version() {
    if ! command -v jq &>/dev/null; then
        printf '  \033[31m✗\033[0m %-12s %s\n' "$1" "needs jq to read the pinned version from toolchain-versions.json"
        ok=false
        return 1
    fi
    if ! pinned="$(jq -er --arg key "$2" '.[$key]' "$(dirname "$0")/../toolchain-versions.json" 2>/dev/null)"; then
        printf '  \033[31m✗\033[0m %-12s %s\n' "$1" "can't read $2 from toolchain-versions.json"
        ok=false
        return 1
    fi
}

# Tools scripts/setup.sh installs in .tools/bin at the version
# toolchain-versions.json pins.
# `<tool> --version` prints e.g. "espflash 4.3.0".
check_pinned() {
    local installed
    pinned_version "$1" "$1" || return 0
    if ! command -v "$1" &>/dev/null; then
        printf '  \033[31m✗\033[0m %-12s %s\n' "$1" "$2 (run: scripts/setup.sh)"
        ok=false
        return
    fi

    installed="$(version "$1" | awk '{ print $NF }')"
    if [ "$installed" = "$pinned" ]; then
        printf '  \033[32m✓\033[0m %-12s %s\n' "$1" "$installed (matches toolchain-versions.json)"
        return
    fi

    printf '  \033[31m✗\033[0m %-12s %s\n' "$1" "${installed:-unknown version} found, toolchain-versions.json pins $pinned"
    printf '      found at %s\n' "$(command -v "$1")"
    printf '      run: scripts/setup.sh\n'
    ok=false
}

# +esp should be the version pinned in toolchain-versions.json, so check the
# version, not just presence.
check_esp_toolchain() {
    local expected installed install
    pinned_version "+esp" esp-toolchain || return 0
    expected="$pinned"
    install="scripts/setup.sh"

    if ! installed="$(rustc +esp --version 2>/dev/null)"; then
        printf '  \033[31m✗\033[0m %-12s %s\n' "+esp" "needed to cross-compile for ESP32 targets (run: $install)"
        ok=false
        return
    fi

    # rustc +esp --version ends with espup's version, e.g. "... (1.95.0.0)".
    installed="$(printf '%s\n' "$installed" | sed -n 's/.*(\([0-9][0-9.]*\))$/\1/p')"
    if [ "$installed" = "$expected" ]; then
        printf '  \033[32m✓\033[0m %-12s %s\n' "+esp" "$installed (matches toolchain-versions.json)"
        return
    fi

    printf '  \033[31m✗\033[0m %-12s %s\n' "+esp" "${installed:-unknown version} found, toolchain-versions.json pins $expected"
    printf '      run: %s\n' "$install"
    ok=false
}

check_export_esp() {
    if [ -f "$HOME/export-esp.sh" ]; then
        printf '  \033[32m✓\033[0m ~/export-esp.sh\n'
    else
        printf '  \033[31m✗\033[0m ~/export-esp.sh not found - needed to set ESP toolchain paths\n'
        ok=false
    fi
}

check_wasm_target() {
    if rustup +stable target list --installed 2>/dev/null | grep -q wasm32-unknown-unknown; then
        printf '  \033[32m✓\033[0m %-12s %s\n' "wasm32" "wasm32-unknown-unknown target installed"
    else
        printf '  \033[31m✗\033[0m %-12s %s\n' "wasm32" "missing wasm32-unknown-unknown target (rustup +stable target add wasm32-unknown-unknown)"
        ok=false
    fi
}

# The wasm-bindgen CLI refuses to run unless it exactly matches the crate
# version in the bindings' Cargo.lock, so check the version, not just presence.
check_wasm_bindgen() {
    local expected installed
    if ! expected="$("$(dirname "$0")/wasm-bindgen-version.sh" 2>&1)"; then
        printf '  \033[31m✗\033[0m %-12s %s\n' "wasm-bindgen" "can't tell which CLI version the bindings need:"
        printf '%s\n' "$expected" | sed 's/^/      /'
        ok=false
        return
    fi

    if ! command -v wasm-bindgen &>/dev/null; then
        printf '  \033[31m✗\033[0m %-12s %s\n' "wasm-bindgen" "needed to build the WASM simulator (run: scripts/setup.sh)"
        ok=false
        return
    fi

    installed="$(version wasm-bindgen | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
    if [ "$installed" = "$expected" ]; then
        printf '  \033[32m✓\033[0m %-12s %s\n' "wasm-bindgen" "$installed (matches Cargo.lock)"
        return
    fi

    # scripts/setup.sh installs the matching CLI in .tools/bin, which comes first
    # on PATH, so it fixes this wherever the wrong one came from.
    printf '  \033[31m✗\033[0m %-12s %s\n' "wasm-bindgen" "${installed:-unknown version} found, bindings need $expected"
    printf '      found at %s\n' "$(command -v wasm-bindgen)"
    printf '      run: scripts/setup.sh\n'
    ok=false
}

# nvm is a shell function, not a binary - check for its install directory instead
check_nvm() {
    if [ -d "${NVM_DIR:-$HOME/.nvm}" ]; then
        nvm_ver=""
        if [ -f "${NVM_DIR:-$HOME/.nvm}/nvm.sh" ]; then
            # shellcheck disable=SC1091
            . "${NVM_DIR:-$HOME/.nvm}/nvm.sh" 2>/dev/null
            nvm_ver="$(nvm --version 2>/dev/null)"
        fi
        printf '  \033[32m✓\033[0m %-12s %s\n' "nvm" "${nvm_ver:-installed}"
    else
        printf '  \033[33m~\033[0m %-12s %s (optional)\n' "nvm" "manages Node.js versions"
    fi
}

# Node's major version comes from .nvmrc, as it does for nvm, fnm, CI and the
# flake. `node --version` prints e.g. "v24.11.1".
check_node() {
    local expected installed
    expected="$(tr -d '[:space:]' < "$(dirname "$0")/../.nvmrc")"
    if ! command -v node &>/dev/null; then
        printf '  \033[31m✗\033[0m %-12s %s\n' "node" "needed as the JS runtime for pnpm (install Node $expected)"
        ok=false
        return
    fi

    installed="$(node --version | sed 's/^v//')"
    if [ "${installed%%.*}" = "$expected" ]; then
        printf '  \033[32m✓\033[0m %-12s %s\n' "node" "$installed (matches .nvmrc)"
        return
    fi

    printf '  \033[31m✗\033[0m %-12s %s\n' "node" "$installed found, .nvmrc pins Node $expected"
    printf '      found at %s\n' "$(command -v node)"
    printf '      run: nvm use (or fnm use), or install Node %s\n' "$expected"
    ok=false
}

# Any pnpm switches itself to the packageManager version in package.json, so
# check the version it runs inside the app, not the one on PATH.
check_pnpm() {
    local app expected installed
    app="$(dirname "$0")/../apps/web-tools"
    if ! command -v pnpm &>/dev/null; then
        printf '  \033[31m✗\033[0m %-12s %s\n' "pnpm" "needed to run the web simulator dev server (run: scripts/setup.sh)"
        ok=false
        return
    fi
    if ! command -v jq &>/dev/null; then
        printf '  \033[31m✗\033[0m %-12s %s\n' "pnpm" "needs jq to read packageManager from package.json"
        ok=false
        return
    fi

    # packageManager is e.g. "pnpm@10.30.3", optionally with a "+sha512..." hash.
    expected="$(jq -r '.packageManager' "$app/package.json" | sed 's/^pnpm@//; s/+.*//')"
    installed="$(cd "$app" && pnpm --version 2>/dev/null | tail -1)"
    if [ "$installed" = "$expected" ]; then
        printf '  \033[32m✓\033[0m %-12s %s\n' "pnpm" "$installed (matches packageManager)"
        return
    fi

    printf '  \033[31m✗\033[0m %-12s %s\n' "pnpm" "${installed:-unknown version} runs in apps/web-tools, packageManager pins $expected"
    printf '      found at %s; pnpm 9.7 or newer switches to the pinned version itself\n' "$(command -v pnpm)"
    ok=false
}

# scripts/setup.sh installs wasm-opt from the wasm-opt crate, whose versions
# follow binaryen's: 0.133.0 is binaryen 133. `wasm-opt --version` prints e.g.
# "wasm-opt version 133 (version_133)".
check_wasm_opt() {
    local expected installed
    pinned_version wasm-opt wasm-opt || return 0
    expected="${pinned#0.}"
    expected="${expected%%.*}"
    if ! command -v wasm-opt &>/dev/null; then
        printf '  \033[31m✗\033[0m %-12s %s\n' "wasm-opt" "needed to optimise WASM output (run: scripts/setup.sh)"
        ok=false
        return
    fi

    installed="$(version wasm-opt | awk '{ print $3 }')"
    if [ "$installed" = "$expected" ]; then
        printf '  \033[32m✓\033[0m %-12s %s\n' "wasm-opt" "$installed (matches toolchain-versions.json)"
        return
    fi

    printf '  \033[31m✗\033[0m %-12s %s\n' "wasm-opt" "${installed:-unknown version} found, toolchain-versions.json pins $pinned (binaryen $expected)"
    printf '      found at %s\n' "$(command -v wasm-opt)"
    printf '      run: scripts/setup.sh\n'
    ok=false
}

echo "Firmware..."
check cargo            "needed to compile Rust crates"
check_pinned espup     "needed to install the ESP Rust toolchain"
check_pinned espflash  "needed to flash firmware to ESP32 boards"
check_esp_toolchain
check_export_esp

echo ""
echo "Tools..."
check jq               "needed by 'just focus' to update editor settings"

echo ""
echo "Web simulator..."
check_nvm
check_node
check_pnpm
check_wasm_bindgen
check_wasm_opt
check_wasm_target

echo ""
if $ok; then
    printf '\033[32mAll good!\033[0m\n'
else
    printf '\033[31mSome checks failed. See above for details.\033[0m\n'
    exit 1
fi
