#!/usr/bin/env bash
# Runs once, when the container is created. It's a script called as a single
# word from postCreateCommand because Zed joins lifecycle commands without
# quoting, so anything with spaces there breaks.
set -euo pipefail
cd "$(dirname "$0")/.."

# These are Docker volumes (see devcontainer.json): .tools and the node_modules so
# the container's Linux builds don't overwrite the host's, the rest so
# downloads survive a rebuild. Docker creates new ones owned by root.
sudo chown "$(id -u):$(id -g)" \
    .tools apps/web-tools/node_modules apps/docs/node_modules \
    /usr/local/rustup /usr/local/cargo/registry \
    ~/.local/share/pnpm ~/.cache

# espup writes ~/export-esp.sh when it installs +esp, but once +esp is cached
# in the rustup volume, setup.sh skips that. Keep the file in the volume too, so
# it survives a rebuild alongside the toolchain it points at.
ln -sf /usr/local/rustup/export-esp.sh ~/export-esp.sh

# Install everything else the same way as on a host. This also installs just,
# which the next step needs.
scripts/setup.sh

# Point rust-analyzer at the ESP32-S3 firmware, unless editor settings already
# exist (they're shared with the host).
[ -f .vscode/settings.json ] || [ -f .zed/settings.json ] || just focus esp32s3
