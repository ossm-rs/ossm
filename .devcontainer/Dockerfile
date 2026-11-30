FROM mcr.microsoft.com/devcontainers/rust:2-1-trixie

# Only the prerequisites scripts/setup.sh checks for but doesn't install live
# here: jq, and Node. setup.sh installs everything else when the container is
# created (see post-create.sh), from the same pins as a host.
RUN apt-get update \
    && apt-get install -y --no-install-recommends jq \
    && rm -rf /var/lib/apt/lists/*

# Node at the major version in .nvmrc, through nvm. pnpm comes from corepack
# and switches itself to each app's packageManager version. The binaries are
# linked into /usr/local/bin rather than added to PATH with ENV, because login
# shells (which some editors use to set up the container's environment) reset
# PATH to the base image's.
ENV NVM_DIR=/usr/local/share/nvm
COPY .nvmrc /tmp/.nvmrc
RUN mkdir -p "$NVM_DIR" \
    && curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.3/install.sh | PROFILE=/dev/null bash \
    && . "$NVM_DIR/nvm.sh" \
    && nvm install "$(cat /tmp/.nvmrc)" \
    && nvm alias default "$(cat /tmp/.nvmrc)" \
    && bin="$(dirname "$(nvm which default)")" \
    && "$bin/corepack" enable pnpm \
    && for tool in node npm npx corepack pnpm pnpx; do ln -s "$bin/$tool" "/usr/local/bin/$tool"; done
ENV COREPACK_ENABLE_DOWNLOAD_PROMPT=0
