# syntax=docker/dockerfile:1
# Base image. Floating by default so a rebuild picks up point releases. A release build pins a digest: --build-arg BASE_IMAGE=debian:bookworm-slim@sha256:...
ARG BASE_IMAGE=debian:bookworm-slim
FROM ${BASE_IMAGE}

# The version comes from the VERSION file in the build context, and the
# launcher passes it from that file on every build. A bare docker build with
# no --build-arg LLMDEV_VERSION leaves the label empty.
ARG LLMDEV_VERSION
LABEL org.opencontainers.image.version="${LLMDEV_VERSION}"

# Version pins. Every ARG here defaults to empty, and empty takes the newest
# release the source offers at build time, so a rebuild updates everything.
# A pin exists only where the user sets one, e.g.:
#   docker build --build-arg NODE_VERSION=22.23.5 --build-arg GO_VERSION=1.23.4 ...
# QEMU_VERSION: empty = current bookworm-backports candidate. The same pin
# applies to qemu-system-x86 and qemu-utils, e.g.:
#   --build-arg QEMU_VERSION=1:10.0.2+ds-2+deb13u1~bpo12+1
ARG NODE_VERSION=
ARG GO_VERSION=
ARG BUN_VERSION=
ARG TYPESCRIPT_VERSION=
ARG PNPM_VERSION=
ARG PI_VERSION=
ARG HUGO_VERSION=
ARG JIRA_VERSION=
ARG QEMU_VERSION=
# DOCKER_VERSION: empty = newest docker-ce-cli from the download.docker.com
# apt repo. The pin is the full apt version string, epoch included, e.g.:
#   --build-arg DOCKER_VERSION=5:29.9.3-1~debian.12~bookworm
ARG DOCKER_VERSION=
# LIBNBD_VERSION: empty = newest stable release, resolved at build time from
# the download.libguestfs.org directory index.
ARG LIBNBD_VERSION=
# GITEA_MCP_VERSION: empty = newest non-prerelease release, resolved at build
# time from the Gitea API. The pin is the release tag without its v prefix.
ARG GITEA_MCP_VERSION=
# GOPLS_VERSION, GOLANGCI_LINT_VERSION, GOSEC_VERSION: empty = newest release
# of each Go module. The pin is the module version go install takes, v prefix
# included.
ARG GOPLS_VERSION=
ARG GOLANGCI_LINT_VERSION=
ARG GOSEC_VERSION=

# Bake image ownership to the host user that builds. Defaults fit the
# common first desktop user.
ARG USER_UID=1000
ARG USER_GID=1000

# Build-time feature gates. All default to "true" (opt-out).
# Override via .env -> `docker build --build-arg BUILD_X=false ...`.
# Any value other than literal "false" is treated as include.
ARG BUILD_CHROMIUM=true
ARG BUILD_QEMU=true
ARG BUILD_LIBVIRT=true
ARG BUILD_PHP=true
ARG BUILD_GO=true
ARG BUILD_PYTHON=true
ARG BUILD_DBS=true
ARG BUILD_NODE_EXTRAS=true
ARG BUILD_DOCKER_CLI=true
ARG BUILD_HUGO=true
ARG BUILD_JIRA_CLI=true
ARG BUILD_GITEA_MCP=true
ARG BUILD_IMAGEMAGICK=true
ARG BUILD_NET_TOOLS=true
ARG BUILD_X11=true
ARG BUILD_GH=true
ARG BUILD_BUILD_TOOLS=true
ARG BUILD_PI=true

# amd64 only: Node, Go, Jira, Hugo and Gitea MCP all download x86_64 binaries.
ARG TARGETARCH
RUN if [ "${TARGETARCH:-amd64}" != "amd64" ]; then echo "llmdev: this image is linux/amd64 only, got ${TARGETARCH}" >&2; exit 1; fi

# System packages repo setup. Register package sources before installing.
# The Docker repo key is checked against its published fingerprint before apt
# trusts it.
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    set -eu; \
    apt-get update; \
    apt-get install -y --no-install-recommends ca-certificates curl gnupg lsb-release; \
    if [ "${BUILD_GH}" != "false" ]; then \
      curl -fsSL -o /usr/share/keyrings/githubcli-archive-keyring.gpg \
        https://cli.github.com/packages/githubcli-archive-keyring.gpg; \
      echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list; \
    fi; \
    if [ "${BUILD_DOCKER_CLI}" != "false" ]; then \
      curl -fsSL -o /tmp/docker.asc https://download.docker.com/linux/debian/gpg; \
      DOCKER_KEY_FPR="$(gpg --batch --show-keys --with-colons /tmp/docker.asc | grep -m1 '^fpr' | cut -d: -f10)"; \
      if [ "${DOCKER_KEY_FPR}" != "9DC858229FC7DD38854AE2D88D81803C0EBFCD88" ]; then \
        echo "llmdev: Docker apt key fingerprint mismatch, got '${DOCKER_KEY_FPR}', expected 9DC8 5822 9FC7 DD38 854A  E2D8  8D81 803C 0EBF CD88" >&2; exit 1; \
      fi; \
      gpg --batch --dearmor -o /usr/share/keyrings/docker.gpg /tmp/docker.asc; \
      chmod a+r /usr/share/keyrings/docker.gpg; \
      rm -f /tmp/docker.asc; \
      echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/docker.gpg] https://download.docker.com/linux/debian bookworm stable" > /etc/apt/sources.list.d/docker.list; \
    fi; \
    [ "${BUILD_PHP}" != "false" ] && { \
      curl -fsSL https://packages.sury.org/php/apt.gpg | gpg --dearmor -o /usr/share/keyrings/sury-php.gpg; \
      echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/sury-php.gpg] https://packages.sury.org/php/ bookworm main" > /etc/apt/sources.list.d/php.list; \
    } || true; \
    [ "${BUILD_QEMU}" != "false" ] && { \
      echo "deb http://deb.debian.org/debian bookworm-backports main" > /etc/apt/sources.list.d/backports.list; \
    } || true; \
    apt-get update

# System packages. The package list is assembled conditionally from the
# BUILD_* flags above. A single apt pass covers everything; BuildKit
# cache mounts speed up rebuilds. QEMU comes from bookworm-backports so
# the emulator is 10.x rather than stable 7.2, while gdb and libc6-dbg
# stay on stable.
# apt-get update runs first because the package lists arrive through a cache
# mount and can be stale. The Docker block installs the client and the buildx
# and compose plugins. Without them, docker build and docker compose fail. It
# adds no engine and no docker group. The plugins float with the repo, so
# DOCKER_VERSION pins the client alone. The host daemon is reached with
# docker=true in .llmdev at runtime.
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    set -eu; \
    apt-get update; \
    PKGS="ca-certificates curl file git gnupg htop less make nano openssh-client patch procps ripgrep screen tmux tree unzip vim wget jq xz-utils"; \
    [ "${BUILD_CHROMIUM}"     != "false" ] && PKGS="$PKGS chromium fonts-liberation libayatana-appindicator3-1 libasound2 libatk-bridge2.0-0 libatk1.0-0 libcups2 libdbus-1-3 libdrm2 libgbm1 libgtk-3-0 libnspr4 libnss3 libx11-xcb1 libxcomposite1 libxdamage1 libxrandr2 xdg-utils libegl1 libgl1 libglvnd0 libglx0 libvulkan1"; \
    [ "${BUILD_DBS}"          != "false" ] && PKGS="$PKGS mariadb-client postgresql-client pgcli redis-tools sqlite3"; \
    [ "${BUILD_GH}"           != "false" ] && PKGS="$PKGS gh"; \
    [ "${BUILD_IMAGEMAGICK}"  != "false" ] && PKGS="$PKGS imagemagick"; \
    [ "${BUILD_NET_TOOLS}"    != "false" ] && PKGS="$PKGS dnsutils iproute2 iputils-ping net-tools netcat-openbsd traceroute"; \
    [ "${BUILD_X11}"          != "false" ] && PKGS="$PKGS xclip xauth"; \
    [ "${BUILD_BUILD_TOOLS}"  != "false" ] && PKGS="$PKGS autoconf automake libtool meson ninja-build flex bison gperf gawk texinfo pkg-config rsync python3-pexpect g++ libgmp-dev libmpfr-dev libmpc-dev"; \
    [ "${BUILD_PHP}"          != "false" ] && { for v in 8.1 8.2 8.3 8.4 8.5; do PKGS="$PKGS php${v}-cli php${v}-xml php${v}-mbstring php${v}-curl php${v}-zip php${v}-intl"; done; } || true; \
    [ "${BUILD_GO}"           != "false" ] && PKGS="$PKGS gcc libc6-dev pkg-config"; \
    [ "${BUILD_PYTHON}"       != "false" ] && PKGS="$PKGS python3 python3-pip python3-venv"; \
    [ "${BUILD_QEMU}"         != "false" ] && PKGS="$PKGS gdb libc6-dbg gcc pkg-config libfuse3-dev fuse3 nbdkit"; \
    [ "${BUILD_LIBVIRT}"      != "false" ] && PKGS="$PKGS libvirt-clients"; \
    apt-get install -y --no-install-recommends $PKGS; \
    if [ "${BUILD_QEMU}" != "false" ]; then \
      if [ -n "${QEMU_VERSION}" ]; then \
        apt-get install -y --no-install-recommends "qemu-system-x86=${QEMU_VERSION}" "qemu-utils=${QEMU_VERSION}"; \
      else \
        apt-get install -y --no-install-recommends -t bookworm-backports qemu-system-x86 qemu-utils; \
      fi; \
    fi; \
    if [ "${BUILD_DOCKER_CLI}" != "false" ]; then \
      if [ -n "${DOCKER_VERSION}" ]; then \
        apt-get install -y --no-install-recommends "docker-ce-cli=${DOCKER_VERSION}" docker-buildx-plugin docker-compose-plugin; \
      else \
        apt-get install -y --no-install-recommends docker-ce-cli docker-buildx-plugin docker-compose-plugin; \
      fi; \
    fi

# Install Node.js from official binaries. SHASUMS256.txt sits beside the
# tarball, so the download is checked against it before it is extracted.
# Empty NODE_VERSION takes the newest v22 release. Pin via --build-arg NODE_VERSION=...
RUN set -eu; \
    NODE_VER="${NODE_VERSION:-$(curl -fsSL 'https://nodejs.org/dist/index.json' | jq -r '[.[] | select(.version | startswith("v22."))][0].version' | sed 's/^v//')}"; \
    [ -n "${NODE_VER}" ] || { echo "llmdev: cannot resolve the newest Node v22 release from https://nodejs.org/dist/index.json" >&2; exit 1; }; \
    mkdir -p /tmp/node-dist; \
    curl -fsSL -o /tmp/node-dist/SHASUMS256.txt "https://nodejs.org/dist/v${NODE_VER}/SHASUMS256.txt"; \
    curl -fsSL -o "/tmp/node-dist/node-v${NODE_VER}-linux-x64.tar.xz" "https://nodejs.org/dist/v${NODE_VER}/node-v${NODE_VER}-linux-x64.tar.xz"; \
    (cd /tmp/node-dist && grep -F "  node-v${NODE_VER}-linux-x64.tar.xz" SHASUMS256.txt | sha256sum -c -); \
    tar -xJf "/tmp/node-dist/node-v${NODE_VER}-linux-x64.tar.xz" -C /usr/local --strip-components=1; \
    rm -rf /tmp/node-dist

# Tool path env vars (effective during build and at runtime). Harmless if
# the associated tool is gated out at build time.
ENV PUPPETEER_EXECUTABLE_PATH=/usr/bin/chromium
ENV CHROME_PATH=/usr/bin/chromium
ENV PATH="/home/user/.local/bin:/home/user/.local/cargo/bin:/home/user/.local/go/bin:/usr/local/go/bin:/usr/local/bin:${PATH}"
ENV GOPATH="/go"
ENV GOROOT="/usr/local/go"

# Set PHP 8.5 as the default version for CLI tools and Composer.
RUN if [ "${BUILD_PHP}" != "false" ]; then \
      update-alternatives --set php /usr/bin/php8.5; \
    fi

# Chromium container defaults (/etc/chromium.d drop-in). Sourced by Debian's
# /usr/bin/chromium wrapper before user args, so the flags apply to chromium,
# puppeteer and playwright alike (PUPPETEER_EXECUTABLE_PATH = the wrapper).
# Quoted outer heredoc => no build-time expansion; the shell resolves
# ${BUILD_CHROMIUM} at RUN time (ARGs are env vars inside RUN).
RUN <<'EOT'
set -eu
if [ "${BUILD_CHROMIUM}" != "false" ]; then
  mkdir -p /etc/chromium.d
  cat > /etc/chromium.d/99-llmdev.sh <<'EOF'
#!/bin/sh
# llmdev container defaults for Chromium. Sourced by Debian's /usr/bin/chromium
# wrapper; flags land BEFORE user args so users can still override anything.
# Also applies to puppeteer/playwright (PUPPETEER_EXECUTABLE_PATH = wrapper).

# Chromium SIGTRAP-crashes at startup when ~/.config is unwritable (root-owned
# in this image): crashpad cannot create its database. Redirect to the writable
# llmdev-local volume cache. Respect a user-set XDG_CONFIG_HOME.
if [ -z "${XDG_CONFIG_HOME:-}" ] && [ ! -w "${HOME:-/home/user}/.config" ]; then
  export XDG_CONFIG_HOME=/home/user/.local/cache/chromium-config
  mkdir -p "${XDG_CONFIG_HOME}" 2>/dev/null || true
fi

# No session bus in this container; stop dbus connection error spam.
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-disabled:}"

# Container-safe defaults: non-root user, no capabilities, 64MB /dev/shm.
CHROMIUM_FLAGS="${CHROMIUM_FLAGS:-} --no-sandbox --disable-gpu-sandbox --ignore-gpu-blocklist --disable-dev-shm-usage"

# Hardware WebGL when a GPU is passed through: chromium's own Vulkan backend
# (--enable-features=Vulkan) with --disable-vulkan-surface runs headless without
# VK_KHR_surface or an X server; without it ANGLE falls back to SwiftShader.
# Only when a render node exists -- GPU-less hosts keep the software default.
if ls /dev/dri/renderD* >/dev/null 2>&1; then
  CHROMIUM_FLAGS="${CHROMIUM_FLAGS} --enable-gpu --use-angle=vulkan --enable-features=Vulkan --disable-vulkan-surface"
fi
EOF
fi
EOT

# Install Pi (@earendil-works/pi-coding-agent — NOT the deprecated @mariozechner scope).
# --ignore-scripts is officially recommended by the pi project. Node 22+ required.
# Pin via --build-arg PI_VERSION=...
RUN --mount=type=cache,target=/root/.npm \
    if [ "${BUILD_PI}" != "false" ]; then \
      npm install -g --ignore-scripts "@earendil-works/pi-coding-agent${PI_VERSION:+@$PI_VERSION}"; \
    fi

# bun, typescript, pnpm. Pin via --build-arg BUN_VERSION=... etc.
RUN --mount=type=cache,target=/root/.npm \
    if [ "${BUILD_NODE_EXTRAS}" != "false" ]; then \
      npm install -g \
        "bun${BUN_VERSION:+@$BUN_VERSION}" \
        "typescript${TYPESCRIPT_VERSION:+@$TYPESCRIPT_VERSION}" \
        "pnpm${PNPM_VERSION:+@$PNPM_VERSION}"; \
    fi

# Install Composer (PHP). composer.phar is checked against its published
# sha256sum before it is moved into place. Build-time tools install under
# /opt/composer, which the llmdev-local volume does not overlay, and are
# symlinked into /usr/local/bin so all users can run them. The runtime
# COMPOSER_HOME points at the volume, so user-added tools survive restarts.
RUN if [ "${BUILD_PHP}" != "false" ]; then \
      export COMPOSER_HOME=/opt/composer; \
      mkdir -p "${COMPOSER_HOME}" \
      && curl -fsSL -o /tmp/composer.phar https://getcomposer.org/download/latest-stable/composer.phar \
      && curl -fsSL -o /tmp/composer.phar.sha256sum https://getcomposer.org/download/latest-stable/composer.phar.sha256sum \
      && (cd /tmp && sha256sum -c composer.phar.sha256sum) \
      && mv /tmp/composer.phar /usr/local/bin/composer \
      && chmod +x /usr/local/bin/composer \
      && rm -f /tmp/composer.phar.sha256sum \
      && composer global require \
           phpstan/phpstan \
           squizlabs/php_codesniffer \
           friendsofphp/php-cs-fixer \
           phpunit/phpunit \
           laravel/installer \
      && ln -sf "${COMPOSER_HOME}/vendor/bin/"* /usr/local/bin/; \
    fi

# Install Go (needed for go-civitai-download + gopls MCP). The go.dev release
# list carries a sha256 per file, and the tarball is checked against it before
# it is extracted. Empty GO_VERSION takes the newest stable release. Pin via
# --build-arg GO_VERSION=...
RUN if [ "${BUILD_GO}" != "false" ]; then \
      set -eu; \
      curl -fsSL -o /tmp/go-releases.json 'https://go.dev/dl/?mode=json&include=all'; \
      GO_VER="${GO_VERSION:-$(jq -r '[.[] | select(.stable)][0].version | ltrimstr("go")' /tmp/go-releases.json)}"; \
      GO_FILE="go${GO_VER}.linux-amd64.tar.gz"; \
      GO_SHA="$(jq -r --arg f "${GO_FILE}" '[.[].files[] | select(.filename == $f)] | if length == 1 then .[0].sha256 else empty end' /tmp/go-releases.json)"; \
      if [ -z "${GO_SHA}" ]; then echo "llmdev: ${GO_FILE} has no sha256 in the go.dev release list, GO_VERSION is '${GO_VERSION:-}'" >&2; exit 1; fi; \
      curl -fsSL -o "/tmp/${GO_FILE}" "https://go.dev/dl/${GO_FILE}"; \
      echo "${GO_SHA}  /tmp/${GO_FILE}" | sha256sum -c -; \
      tar -C /usr/local -xzf "/tmp/${GO_FILE}"; \
      rm -f "/tmp/${GO_FILE}" /tmp/go-releases.json; \
    fi

# Install Go tools and copy to /usr/local/bin so all users can access them.
# Build caches live on BuildKit cache mounts (not the image); runtime caches
# are redirected into the llmdev-local volume, so /go needs no
# world-writable perms. Pin via --build-arg GOPLS_VERSION=... etc.
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build \
    if [ "${BUILD_GO}" != "false" ]; then \
      go install "golang.org/x/tools/gopls@${GOPLS_VERSION:-latest}" && \
      go install "github.com/golangci/golangci-lint/v2/cmd/golangci-lint@${GOLANGCI_LINT_VERSION:-latest}" && \
      go install "github.com/securego/gosec/v2/cmd/gosec@${GOSEC_VERSION:-latest}" && \
      cp /go/bin/gopls /go/bin/golangci-lint /go/bin/gosec /usr/local/bin/; \
    fi

# Install uv/uvx for running Python MCP servers (like mcp-server-sqlite)
RUN --mount=type=cache,target=/root/.cache/pip \
    if [ "${BUILD_PYTHON}" != "false" ]; then \
      pip3 install --break-system-packages uv; \
    fi

# Install Python dev tools (lint/format/type-check/test). Mirrors the
# Go/PHP dev-tool blocks for language parity. Gated by BUILD_PYTHON.
RUN --mount=type=cache,target=/root/.cache/pip \
    if [ "${BUILD_PYTHON}" != "false" ]; then \
      pip3 install --break-system-packages \
        ruff mypy black pytest pytest-cov \
        bandit pip-audit \
        pre-commit \
        build twine pip-tools \
        ipython; \
    fi

# Install Jira CLI (ankitpokhrel/jira-cli). Pin via --build-arg JIRA_VERSION=...
# The release checksum file is checked against the tarball before extraction.
RUN if [ "${BUILD_JIRA_CLI}" != "false" ]; then \
      JIRA_VER="${JIRA_VERSION:-$(curl -fsSL https://api.github.com/repos/ankitpokhrel/jira-cli/releases/latest | jq -r '.tag_name' | sed 's/^v//')}"; \
      [ -n "${JIRA_VER}" ] || { echo "llmdev: cannot resolve the newest Jira CLI release from the GitHub API, JIRA_VERSION is '${JIRA_VERSION:-}'" >&2; exit 1; }; \
      mkdir -p /tmp/jira-dist && \
      curl -fsSL -o /tmp/jira-dist/checksums.txt "https://github.com/ankitpokhrel/jira-cli/releases/download/v${JIRA_VER}/checksums.txt" && \
      curl -fsSL -o "/tmp/jira-dist/jira_${JIRA_VER}_linux_x86_64.tar.gz" "https://github.com/ankitpokhrel/jira-cli/releases/download/v${JIRA_VER}/jira_${JIRA_VER}_linux_x86_64.tar.gz" && \
      (cd /tmp/jira-dist && grep -F "  jira_${JIRA_VER}_linux_x86_64.tar.gz" checksums.txt | sha256sum -c -) && \
      tar -xzf "/tmp/jira-dist/jira_${JIRA_VER}_linux_x86_64.tar.gz" -C /tmp/jira-dist && \
      mv "/tmp/jira-dist/jira_${JIRA_VER}_linux_x86_64/bin/jira" /usr/local/bin/jira && chmod +x /usr/local/bin/jira && \
      rm -rf /tmp/jira-dist; \
    fi

# Install Hugo (extended build, includes SCSS support). Pin via --build-arg HUGO_VERSION=...
# The release checksum file is checked against the tarball before extraction.
RUN if [ "${BUILD_HUGO}" != "false" ]; then \
      HUGO_VER="${HUGO_VERSION:-$(curl -fsSL https://api.github.com/repos/gohugoio/hugo/releases/latest | jq -r '.tag_name' | sed 's/^v//')}"; \
      [ -n "${HUGO_VER}" ] || { echo "llmdev: cannot resolve the newest Hugo release from the GitHub API, HUGO_VERSION is '${HUGO_VERSION:-}'" >&2; exit 1; }; \
      mkdir -p /tmp/hugo-dist && \
      curl -fsSL -o "/tmp/hugo-dist/hugo_${HUGO_VER}_checksums.txt" "https://github.com/gohugoio/hugo/releases/download/v${HUGO_VER}/hugo_${HUGO_VER}_checksums.txt" && \
      curl -fsSL -o "/tmp/hugo-dist/hugo_extended_${HUGO_VER}_linux-amd64.tar.gz" "https://github.com/gohugoio/hugo/releases/download/v${HUGO_VER}/hugo_extended_${HUGO_VER}_linux-amd64.tar.gz" && \
      (cd /tmp/hugo-dist && grep -F "  hugo_extended_${HUGO_VER}_linux-amd64.tar.gz" "hugo_${HUGO_VER}_checksums.txt" | sha256sum -c -) && \
      tar -xzf "/tmp/hugo-dist/hugo_extended_${HUGO_VER}_linux-amd64.tar.gz" -C /usr/local/bin hugo && \
      chmod +x /usr/local/bin/hugo && \
      rm -rf /tmp/hugo-dist; \
    fi

# Install Gitea MCP. Pin via --build-arg GITEA_MCP_VERSION=...
# The release checksum file is checked against the tarball before extraction.
RUN if [ "${BUILD_GITEA_MCP}" != "false" ]; then \
      GITEA_MCP_VER="${GITEA_MCP_VERSION:-$(curl -fsSL --connect-timeout 30 --retry 3 --retry-delay 5 https://gitea.com/api/v1/repos/gitea/gitea-mcp/releases | jq -r '.[] | select(.prerelease != true and .draft != true) | .tag_name' | sed 's/^v//' | sort -V | tail -1)}"; \
      [ -n "${GITEA_MCP_VER}" ] || { echo "llmdev: cannot resolve the newest gitea-mcp release from the Gitea API, GITEA_MCP_VERSION is '${GITEA_MCP_VERSION:-}'" >&2; exit 1; }; \
      mkdir -p /tmp/gitea-mcp-dist && \
      curl -fsSL --connect-timeout 30 --retry 3 --retry-delay 5 -o "/tmp/gitea-mcp-dist/gitea-mcp_${GITEA_MCP_VER}_checksums.txt" "https://gitea.com/gitea/gitea-mcp/releases/download/v${GITEA_MCP_VER}/gitea-mcp_${GITEA_MCP_VER}_checksums.txt" && \
      curl -fsSL --connect-timeout 30 --retry 3 --retry-delay 5 -o "/tmp/gitea-mcp-dist/gitea-mcp_Linux_x86_64.tar.gz" "https://gitea.com/gitea/gitea-mcp/releases/download/v${GITEA_MCP_VER}/gitea-mcp_Linux_x86_64.tar.gz" && \
      (cd /tmp/gitea-mcp-dist && grep -F "  gitea-mcp_Linux_x86_64.tar.gz" "gitea-mcp_${GITEA_MCP_VER}_checksums.txt" | sha256sum -c -) && \
      tar -xzf /tmp/gitea-mcp-dist/gitea-mcp_Linux_x86_64.tar.gz -C /usr/local/bin && \
      rm -rf /tmp/gitea-mcp-dist; \
    fi

# Install nbdfuse from the libnbd release tarball. No bookworm package
# exists, so this is a source build. Gated with QEMU since it mounts
# qemu NBD exports as files. Empty LIBNBD_VERSION resolves the newest
# stable release from the download.libguestfs.org index, the highest
# N.M-stable directory and then the highest tarball in it. A listing
# that does not parse fails the build instead of guessing. Pin via
# --build-arg LIBNBD_VERSION=...
RUN if [ "${BUILD_QEMU}" != "false" ]; then \
      NBD_INDEX=https://download.libguestfs.org/libnbd; \
      if [ -n "${LIBNBD_VERSION}" ]; then \
        NBD_VER="${LIBNBD_VERSION}"; \
        NBD_SERIES="${NBD_VER%.*}-stable"; \
      else \
        NBD_SERIES="$(curl -fsSL "${NBD_INDEX}/" | grep -oE 'href="[0-9]+[.][0-9]+-stable/"' | cut -d'"' -f2 | sort -V | tail -1)"; \
        NBD_SERIES="${NBD_SERIES%/}"; \
        if [ -z "${NBD_SERIES}" ]; then echo "llmdev: cannot resolve LIBNBD_VERSION, no N.M-stable directory found under ${NBD_INDEX}/" >&2; exit 1; fi; \
        NBD_VER="$(curl -fsSL "${NBD_INDEX}/${NBD_SERIES}/" | grep -oE 'libnbd-[0-9]+[.][0-9]+[.][0-9]+[.]tar[.]gz' | sed -e 's/^libnbd-//' -e 's/[.]tar[.]gz$//' | sort -V | tail -1)"; \
        if [ -z "${NBD_VER}" ]; then echo "llmdev: cannot resolve LIBNBD_VERSION, no libnbd-N.M.P.tar.gz found under ${NBD_INDEX}/${NBD_SERIES}/" >&2; exit 1; fi; \
      fi; \
      curl -fsSL "https://download.libguestfs.org/libnbd/${NBD_SERIES}/libnbd-${NBD_VER}.tar.gz" | tar xz -C /tmp; \
      cd /tmp/libnbd-${NBD_VER} \
      && ./configure --without-ocaml \
      && make -j"$(nproc)" \
      && make install \
      && rm -rf /tmp/libnbd-${NBD_VER}; \
    fi

# Tool manifest. A standalone script so it can be linted and run outside the
# image. Prints one version line per installed tool and skips whatever the
# BUILD_* gates left out.
COPY --chmod=755 llmdev-versions.sh /etc/llmdev-versions.sh

# Runtime user. USER_UID and USER_GID bake image ownership to the host user
# so the home tree and volumes match whoever builds. Defaults fit the common
# first desktop user. It sits below the install layers because BuildKit
# invalidates from the first use of an ARG, and above the skeleton because
# that step creates /home/user content owned by this user.
RUN groupadd --gid "${USER_GID}" user 2>/dev/null || true; \
    useradd --uid "${USER_UID}" --gid "${USER_GID}" --create-home --shell /bin/bash user

# Skeleton mount points for the host UID's home. The writable bind mounts
# (overlayed at runtime) are owned by the host user, so no world-writable
# perms are needed on the image skeleton. /home/user/.local is pre-owned to
# USER_UID so the named llmdev-local volume mounts writable for the invoking
# host user (chown-able without caps at runtime).
RUN mkdir -p /home/user/.config/gh \
             /home/user/.config/.jira \
             /home/user/.local/state/bash \
             /home/user/.local/bin \
             /home/user/.local/cache \
             /home/user/.local/cargo \
             /home/user/.local/go/bin \
             /home/user/.local/composer \
             /home/user/.pi/agent \
             /home/user \
             && chown -R ${USER_UID}:${USER_GID} /home/user/.local

# Runtime cache redirection. These point into the llmdev-local named volume,
# which is mounted at /home/user/.local at runtime. They MUST come after the
# install steps above so that Go/npm/pip/etc. use their default cache
# locations during build (writing into the cache mounts or /go/bin) instead
# of the not-yet-mounted volume paths.
ENV XDG_CACHE_HOME=/home/user/.local/cache
ENV GOCACHE=/home/user/.local/cache/go-build
ENV GOMODCACHE=/home/user/.local/cache/go-mod
ENV GOBIN=/home/user/.local/go/bin
ENV PIP_CACHE_DIR=/home/user/.local/cache/pip
ENV UV_CACHE_DIR=/home/user/.local/cache/uv
ENV COMPOSER_HOME=/home/user/.local/composer
ENV COMPOSER_CACHE_DIR=/home/user/.local/cache/composer
ENV NPM_CONFIG_CACHE=/home/user/.local/cache/npm

# Persistent user-tool homes (in the llmdev-local volume). These are
# runtime-only — set after build steps so the build uses default locations.
ENV CARGO_HOME=/home/user/.local/cargo
ENV HISTFILE=/home/user/.local/state/bash/history
ENV HISTSIZE=10000
ENV HISTFILESIZE=10000
ENV HISTCONTROL=ignoreboth
# Drop these from history entirely (space-prefix also works for any command
# courtesy of ignoreboth above). Patterns are globs, anchored, colon-separated.
ENV HISTIGNORE=pass\ *:gpg\ --decrypt*:gpg\ -d*:mysql\ -u*:redis-cli\ -a*:docker\ login*:gh\ auth\ login*

WORKDIR /workspace

# The image keeps its own copy, which ./llmdev --version reads back to flag
# a build that went stale against the tree. It sits this low so a version
# bump costs two cheap layers and none of the install steps above.
COPY --chmod=644 VERSION /VERSION

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

USER user
ENTRYPOINT ["/entrypoint.sh"]
