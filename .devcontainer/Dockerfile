FROM mcr.microsoft.com/devcontainers/rust:2-1-trixie

# Everything `just doctor` checks for, at the versions the repo pins. The pins
# are copied in on their own, so changing one rebuilds the image from here.
COPY toolchain-versions.json .nvmrc /tmp/ossm/
COPY scripts/wasm-bindgen-version.sh /tmp/ossm/scripts/
COPY bindings/web-simulator/Cargo.lock /tmp/ossm/bindings/web-simulator/
COPY bindings/trajectory-recorder/Cargo.lock /tmp/ossm/bindings/trajectory-recorder/

RUN apt-get update \
    && apt-get install -y --no-install-recommends jq \
    && rm -rf /var/lib/apt/lists/*

# wasm-opt, from binaryen's own release.
RUN version="$(jq -er .binaryen /tmp/ossm/toolchain-versions.json)" \
    && case "$(uname -m)" in x86_64) arch=x86_64-linux ;; aarch64) arch=aarch64-linux ;; esac \
    && curl -fsSL "https://github.com/WebAssembly/binaryen/releases/download/version_$version/binaryen-version_$version-$arch.tar.gz" \
        | tar xz -C /opt \
    && ln -s "/opt/binaryen-version_$version/bin/wasm-opt" /usr/local/bin/wasm-opt

# Node at the major version in .nvmrc, through nvm. pnpm comes from corepack
# and switches itself to each app's packageManager version. The binaries are
# linked into /usr/local/bin rather than added to PATH with ENV, because login
# shells (which some editors use to set up the container's environment) reset
# PATH to the base image's.
ENV NVM_DIR=/usr/local/share/nvm
RUN mkdir -p "$NVM_DIR" \
    && curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.3/install.sh | PROFILE=/dev/null bash \
    && . "$NVM_DIR/nvm.sh" \
    && nvm install "$(cat /tmp/ossm/.nvmrc)" \
    && nvm alias default "$(cat /tmp/ossm/.nvmrc)" \
    && bin="$(dirname "$(nvm which default)")" \
    && "$bin/corepack" enable pnpm \
    && for tool in node npm npx corepack pnpm pnpx; do ln -s "$bin/$tool" "/usr/local/bin/$tool"; done
ENV COREPACK_ENABLE_DOWNLOAD_PROMPT=0

# The Rust tools go in the image's rustup and cargo, as the user the container
# runs as, so ~/export-esp.sh lands in its home.
USER vscode
ENV BINSTALL_NO_CONFIRM=true BINSTALL_DISABLE_TELEMETRY=true
RUN version="$(jq -er '."cargo-binstall"' /tmp/ossm/toolchain-versions.json)" \
    && curl -fsSL "https://raw.githubusercontent.com/cargo-bins/cargo-binstall/v$version/install-from-binstall-release.sh" \
        | BINSTALL_VERSION="$version" bash \
    && cargo binstall --locked just espup \
        "espflash@$(jq -er .espflash /tmp/ossm/toolchain-versions.json)" \
        "wasm-bindgen-cli@$(/tmp/ossm/scripts/wasm-bindgen-version.sh)" \
    && espup install --toolchain-version "$(jq -er '."esp-toolchain"' /tmp/ossm/toolchain-versions.json)" \
        --targets esp32,esp32s3 \
    && rustup target add wasm32-unknown-unknown --toolchain stable \
    && rm -rf /usr/local/cargo/registry
USER root
