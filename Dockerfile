# syntax=docker/dockerfile:1.7

FROM debian:trixie-slim

# Pinned tool versions. Bump these deliberately so rebuilds stay reproducible.
ARG OPENCODE_VERSION=2.4.3
ARG MISE_VERSION=2026.11.15
ARG MICRO_VERSION=2.0.15
ARG ZELLIJ_VERSION=0.46.1
ARG TARGETARCH

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    TZ=Asia/Seoul

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# 1. Install dependencies
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        fish \
        git \
        gosu \
        iproute2 \
        less \
        openssh-client \
        openssh-server \
        sudo \
        tini \
        unzip \
        xz-utils \
    && rm -rf /var/lib/apt/lists/*

# 2. Install development tools
RUN install_home="$(mktemp -d)" \
    && curl -fsSL https://opencode.ai/v2/install \
        | HOME="${install_home}" bash -s -- --no-modify-path \
            --version "${OPENCODE_VERSION}" \
    && install -m 0755 \
        "${install_home}/.opencode/bin/opencode" \
        /usr/local/bin/opencode \
    && rm -rf "${install_home}" \
    && opencode --version

RUN curl -fsSL https://mise.run \
        | MISE_VERSION="v${MISE_VERSION}" MISE_INSTALL_PATH=/usr/local/bin/mise \
            MISE_INSTALL_HELP=0 sh \
    && mise --version \
    && ln -s /bin/true /usr/local/bin/xdg-open

# getmic.ro always installs the latest release, so fetch the pinned tarball.
RUN case "${TARGETARCH}" in \
        arm64) micro_platform=linux-arm64 ;; \
        amd64) micro_platform=linux64 ;; \
        *) echo "unsupported TARGETARCH: ${TARGETARCH}" >&2; exit 1 ;; \
    esac \
    && curl -fsSL \
        "https://github.com/micro-editor/micro/releases/download/v${MICRO_VERSION}/micro-${MICRO_VERSION}-${micro_platform}.tar.gz" \
        | tar -xz -C /usr/local/bin --strip-components=1 "micro-${MICRO_VERSION}/micro" \
    && micro -version

# The gnu builds include the web client used for the browser terminal.
RUN case "${TARGETARCH}" in \
        arm64) zellij_arch=aarch64 ;; \
        amd64) zellij_arch=x86_64 ;; \
        *) echo "unsupported TARGETARCH: ${TARGETARCH}" >&2; exit 1 ;; \
    esac \
    && curl -fsSL \
        "https://github.com/zellij-org/zellij/releases/download/v${ZELLIJ_VERSION}/zellij-${zellij_arch}-unknown-linux-gnu.tar.gz" \
        | tar -xz -C /usr/local/bin zellij \
    && zellij --version

# Automation uses bash; interactive users can start fish explicitly.
RUN groupadd --gid 1001 dev \
    && useradd --uid 1001 --gid 1001 --create-home --shell /bin/bash dev \
    && usermod --append --groups sudo dev \
    && passwd --delete dev \
    && printf 'dev ALL=(ALL) NOPASSWD:ALL\n' > /etc/sudoers.d/dev \
    && chmod 0440 /etc/sudoers.d/dev \
    && install -d -m 0755 /run/sshd /workspace /etc/devbox/ssh

# 3. Copy configuration files and scripts
COPY config/sshd_config /etc/ssh/sshd_config
COPY scripts/lib.sh /usr/local/lib/devbox/lib.sh
COPY scripts/healthcheck.sh /usr/local/bin/devbox-healthcheck
COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint

RUN chmod 0755 /usr/local/bin/docker-entrypoint /usr/local/bin/devbox-healthcheck \
    && chown -R dev:dev /home/dev /workspace

# 4. Set default environment variables
ENV HOME=/home/dev \
    USER=dev \
    SHELL=/bin/bash \
    EDITOR=micro \
    VISUAL=micro \
    PATH=/home/dev/.local/share/mise/shims:/home/dev/.local/bin:${PATH} \
    PUID=1001 \
    PGID=1001 \
    WORKSPACE_DIR=/workspace \
    MISE_CONFIG_DIR=/home/dev/.config/mise \
    MISE_DATA_DIR=/home/dev/.local/share/mise \
    MISE_CACHE_DIR=/home/dev/.cache/mise \
    MISE_STATE_DIR=/home/dev/.local/state/mise \
    ZELLIJ_WEB_PORT=8082 \
    OPENCODE_PORT=4096 \
    SSH_PORT=2222 \
    ENABLE_ZELLIJ_WEB=true \
    ENABLE_OPENCODE=true \
    ENABLE_SSH=true

# 5. Set working directory and expose ports
WORKDIR /workspace

EXPOSE 8082 4096 2222

# 6. Set healthcheck and entrypoint
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=5 \
    CMD ["devbox-healthcheck"]

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/docker-entrypoint"]
