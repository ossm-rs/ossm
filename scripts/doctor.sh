#!/usr/bin/env bash
# Checks that the tools this repo needs are installed at the versions it pins.
# Install them however you like; when a check fails, it says what it found and
# suggests one way to fix it.
#
# Versions come from toolchain-versions.json, .nvmrc, the apps' packageManager
# and the bindings' Cargo.lock.
#
# Usage: doctor.sh [firmware] [web]. With no sections, checks everything.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
ok=true

sections=("$@")
[ ${#sections[@]} -gt 0 ] || sections=(firmware web)
for section in "${sections[@]}"; do
    case "$section" in
        firmware | web) ;;
        *)
            echo "Unknown section: $section (expected firmware or web)" >&2
            exit 2
            ;;
    esac
done

wants() {
    [[ " ${sections[*]} " == *" $1 "* ]]
}

# Checking pnpm inside an app can make corepack offer to download it; don't
# wait for an answer.
export COREPACK_ENABLE_DOWNLOAD_PROMPT=0

pass() {
    printf '  \033[32m✓\033[0m %-12s %s\n' "$1" "$2"
}

# fail <name> <problem> [fix...]: each fix is printed on its own line.
fail() {
    printf '  \033[31m✗\033[0m %-12s %s\n' "$1" "$2"
    shift 2
    for line in "$@"; do
        printf '      %s\n' "$line"
    done
    ok=false
}

found_at() {
    printf 'found at %s' "$(command -v "$1")"
}

# jq reads toolchain-versions.json, so nothing below works without it.
if ! command -v jq &>/dev/null; then
    fail jq "not found" "needed to read toolchain-versions.json; install it with your package manager"
    exit 1
fi

pinned() {
    jq -er --arg key "$1" '.[$key]' "$root/toolchain-versions.json"
}

check_present() {
    if command -v "$1" &>/dev/null; then
        pass "$1" "$("$1" --version 2>/dev/null | head -1)"
    else
        fail "$1" "not found" "$2"
    fi
}

# `rustc +esp --version` ends with espup's version, e.g. "... (1.94.0.2)".
check_esp_toolchain() {
    local expected installed fix
    expected="$(pinned esp-toolchain)"
    fix="e.g. espup install --toolchain-version $expected --targets esp32,esp32s3"
    if ! installed="$(rustc +esp --version 2>/dev/null)"; then
        fail "+esp" "not found, toolchain-versions.json pins $expected" "$fix"
        return
    fi
    installed="$(sed -n 's/.*(\([0-9][0-9.]*\))$/\1/p' <<<"$installed")"
    if [ "$installed" = "$expected" ]; then
        pass "+esp" "$installed"
    else
        fail "+esp" "${installed:-unknown version} found, toolchain-versions.json pins $expected" "$fix"
    fi
}

# espup writes it; the justfile sources it for the linker and libclang paths.
# Where those are already in the environment, as in CI, it isn't needed.
check_export_esp() {
    if [ -f "$HOME/export-esp.sh" ]; then
        pass "export-esp" "~/export-esp.sh"
    elif [ -n "${LIBCLANG_PATH:-}" ]; then
        pass "export-esp" "not needed, LIBCLANG_PATH is set"
    else
        fail "export-esp" "~/export-esp.sh not found" \
            "espup writes it, e.g. espup install --toolchain-version $(pinned esp-toolchain) --targets esp32,esp32s3"
    fi
}

# `espflash --version` prints e.g. "espflash 4.4.0".
check_espflash() {
    local expected installed fix
    expected="$(pinned espflash)"
    fix="e.g. cargo binstall espflash@$expected, or cargo install espflash@$expected --locked"
    if ! command -v espflash &>/dev/null; then
        fail espflash "not found, toolchain-versions.json pins $expected" "$fix"
        return
    fi
    installed="$(espflash --version 2>/dev/null | awk '{ print $NF }')"
    if [ "$installed" = "$expected" ]; then
        pass espflash "$installed"
    else
        fail espflash "${installed:-unknown version} found, toolchain-versions.json pins $expected" "$(found_at espflash)" "$fix"
    fi
}

# Any version from just-minimum up. `just --version` prints e.g. "just 1.51.0".
check_just() {
    local minimum installed
    minimum="$(pinned just-minimum)"
    if ! command -v just &>/dev/null; then
        fail just "not found, needs $minimum or newer" "see https://just.systems/man/en/packages.html"
        return
    fi
    installed="$(just --version | awk '{ print $NF }')"
    if [ "$(printf '%s\n' "$minimum" "$installed" | sort -V | head -1)" = "$minimum" ]; then
        pass just "$installed"
    else
        fail just "$installed found, the justfile needs $minimum or newer" "$(found_at just)" "see https://just.systems/man/en/packages.html"
    fi
}

# Only the major version is pinned. `node --version` prints e.g. "v24.11.1".
check_node() {
    local expected installed fix
    expected="$(tr -d '[:space:]' <"$root/.nvmrc")"
    fix="e.g. fnm install or nvm install (both read .nvmrc), or https://nodejs.org"
    if ! command -v node &>/dev/null; then
        fail node "not found, .nvmrc pins Node $expected" "$fix"
        return
    fi
    installed="$(node --version | sed 's/^v//')"
    if [ "${installed%%.*}" = "$expected" ]; then
        pass node "$installed"
    else
        fail node "$installed found, .nvmrc pins Node $expected" "$(found_at node)" "$fix"
    fi
}

# pnpm switches itself to the packageManager version in package.json, so check
# the version that runs inside the app rather than the one on PATH.
# packageManager is e.g. "pnpm@10.30.3", optionally with a "+sha512..." hash.
check_pnpm() {
    local app expected installed
    app="$root/apps/web-tools"
    expected="$(jq -r '.packageManager' "$app/package.json" | sed 's/^pnpm@//; s/+.*//')"
    if ! command -v pnpm &>/dev/null; then
        fail pnpm "not found, packageManager pins $expected" "e.g. corepack enable pnpm"
        return
    fi
    installed="$(cd "$app" && pnpm --version 2>/dev/null | tail -1)"
    if [ "$installed" = "$expected" ]; then
        pass pnpm "$installed"
    else
        fail pnpm "${installed:-unknown version} runs in apps/web-tools, packageManager pins $expected" \
            "$(found_at pnpm)" "pnpm 9.7 or newer switches to the pinned version itself"
    fi
}

check_wasm_target() {
    if rustup +stable target list --installed 2>/dev/null | grep -qx wasm32-unknown-unknown; then
        pass wasm32 "wasm32-unknown-unknown"
    else
        fail wasm32 "wasm32-unknown-unknown target not installed" "e.g. rustup +stable target add wasm32-unknown-unknown"
    fi
}

# The CLI refuses to run unless it exactly matches the crate version in the
# bindings' Cargo.lock. `wasm-bindgen --version` prints e.g. "wasm-bindgen 0.2.118".
check_wasm_bindgen() {
    local expected installed fix
    if ! expected="$("$root/scripts/wasm-bindgen-version.sh" 2>&1)"; then
        fail wasm-bindgen "can't tell which version the bindings need:" "$expected"
        return
    fi
    fix="e.g. cargo binstall wasm-bindgen-cli@$expected, or cargo install wasm-bindgen-cli@$expected --locked"
    if ! command -v wasm-bindgen &>/dev/null; then
        fail wasm-bindgen "not found, the bindings' Cargo.lock needs $expected" "$fix"
        return
    fi
    installed="$(wasm-bindgen --version 2>/dev/null | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
    if [ "$installed" = "$expected" ]; then
        pass wasm-bindgen "$installed"
    else
        fail wasm-bindgen "${installed:-unknown version} found, the bindings' Cargo.lock needs $expected" "$(found_at wasm-bindgen)" "$fix"
    fi
}

# wasm-opt is part of binaryen. CI uses the pinned version; a newer one only
# changes the output slightly, so any version from the pin up will do.
# `wasm-opt --version` prints e.g. "wasm-opt version 129 (version_129)".
check_wasm_opt() {
    local minimum installed fix
    minimum="$(pinned binaryen)"
    fix="e.g. download https://github.com/WebAssembly/binaryen/releases/tag/version_$minimum"
    if ! command -v wasm-opt &>/dev/null; then
        fail wasm-opt "not found, needs binaryen $minimum or newer" "$fix"
        return
    fi
    installed="$(wasm-opt --version 2>/dev/null | awk '{ print $3 }')"
    if [[ "$installed" =~ ^[0-9]+$ ]] && [ "$installed" -ge "$minimum" ]; then
        pass wasm-opt "$installed"
    else
        fail wasm-opt "${installed:-unknown version} found, needs binaryen $minimum or newer" "$(found_at wasm-opt)" "$fix"
    fi
}

echo "Tools..."
check_just
check_present jq "install it with your package manager"
check_present rustup "see https://rustup.rs"

if wants firmware; then
    echo ""
    echo "Firmware..."
    check_esp_toolchain
    check_export_esp
    check_espflash
fi

if wants web; then
    echo ""
    echo "Web simulator..."
    check_node
    check_pnpm
    check_wasm_target
    check_wasm_bindgen
    check_wasm_opt
fi

echo ""
if $ok; then
    printf '\033[32mAll good!\033[0m\n'
else
    printf '\033[31mSome checks failed. See above for details.\033[0m\n'
    exit 1
fi
