#!/usr/bin/env bash
# Runs once, when the container is created. It's a script called as a single
# word from postCreateCommand because Zed joins lifecycle commands without
# quoting, so anything with spaces there breaks.
set -euo pipefail
cd "$(dirname "$0")/.."

# Run from the app's folder: corepack picks the pnpm version from the
# package.json in the current directory.
(cd apps/web-tools && pnpm install)

just doctor
