# syntax=docker/dockerfile:1
FROM docker:cli AS docker-cli
FROM node:current-trixie-slim AS node
FROM debian:trixie-slim

ARG CODEX_VERSION=latest
ARG CLAUDE_VERSION=latest
ARG OPENCODE_VERSION=latest
ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 LC_ALL=C.UTF-8 \
    EDITOR=nvim VISUAL=nvim \
    CODEX_HOME=/home/agent/.codex \
    STARSHIP_CONFIG=/home/agent/.config/starship/starship.toml \
    DOCKER_HOST=tcp://dind:2375

RUN apt-get update && apt-get upgrade -y --no-install-recommends && apt-get install -y --no-install-recommends \
      bash zsh zsh-autosuggestions zsh-syntax-highlighting \
      openssh-server openssh-client ca-certificates curl wget git gnupg kitty-terminfo \
      socat \
      neovim tmux eza fastfetch starship jq ripgrep fd-find fzf less htop tree file procps \
      unzip zip tar xz-utils gzip bash-completion \
      python3 python3-venv python3-pip pipx \
      build-essential pkg-config make cmake \
      dnsutils netcat-openbsd tini \
    && rm -rf /var/lib/apt/lists/* \
    && printf 'export LANG=C.UTF-8\nexport LC_ALL=C.UTF-8\nexport DOCKER_HOST=tcp://dind:2375\nif [ "$(id -u)" -ne 0 ]; then\n  export PATH="$HOME/.local/bin:$HOME/.local/bin/scripts:$HOME/.npm-global/bin:$PATH"\nfi\n' >> /etc/zsh/zshenv \
    && printf 'if [ "$(id -u)" -ne 0 ]; then\n  case ":$PATH:" in\n    *":$HOME/.npm-global/bin:"*) ;;\n    *) export PATH="$HOME/.local/bin:$HOME/.local/bin/scripts:$HOME/.npm-global/bin:$PATH" ;;\n  esac\nfi\n' > /etc/profile.d/agent-path.sh \
    && chmod 0644 /etc/profile.d/agent-path.sh \
    && ln -s /usr/bin/fdfind /usr/local/bin/fd \
    && groupadd -r docker \
    && useradd --create-home --uid 10001 --shell /usr/bin/zsh -G docker agent \
    && passwd -d agent \
    && install -d -m 0700 -o agent -g agent /home/agent/.ssh /home/agent/.codex /home/agent/.codex-auth /home/agent/.claude /home/agent/.gemini \
    && install -d -m 0755 /run/sshd \
    && rm -f /etc/ssh/ssh_host_*key* \
    && mkdir -p /home/agent/workspace /home/agent/.config/starship /home/agent/.config/git /opt/agent-secrets \
    && ln -sf /home/agent/.config/git/config /home/agent/.gitconfig \
    && chown -R agent:agent /home/agent

COPY --from=docker-cli /usr/local/bin/docker /usr/local/bin/docker
COPY --from=docker-cli /usr/local/libexec/docker/cli-plugins/ /usr/local/libexec/docker/cli-plugins/
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules/npm/ /usr/local/lib/node_modules/npm/
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
    && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx \
    && node --version && npm --version \
    && docker --version && docker compose version && docker buildx version

# Prefer upstream releases for interactive tools, retaining Debian tools on other architectures.
RUN set -eu; \
    case "$(dpkg --print-architecture)" in \
      amd64) arch=x86_64; nvim_arch=x86_64 ;; \
      arm64) arch=aarch64; nvim_arch=arm64 ;; \
      *) exit 0 ;; \
    esac; \
    cd /tmp; \
    fetch() { curl -fsSL --retry 3 "https://github.com/$1/releases/latest/download/$2" -o "$2"; }; \
    fetch neovim/neovim "nvim-linux-$nvim_arch.tar.gz"; \
    tar -xzf "nvim-linux-$nvim_arch.tar.gz" -C /opt; \
    ln -s "/opt/nvim-linux-$nvim_arch/bin/nvim" /usr/local/bin/nvim; \
    fetch starship/starship "starship-$arch-unknown-linux-musl.tar.gz"; \
    tar -xzf "starship-$arch-unknown-linux-musl.tar.gz" -C /usr/local/bin starship; \
    if [ "$arch" = x86_64 ]; then \
      fetch eza-community/eza "eza_$arch-unknown-linux-musl.zip"; \
      unzip -q "eza_$arch-unknown-linux-musl.zip" -d /usr/local/bin; \
    fi; \
    fetch fastfetch-cli/fastfetch "fastfetch-linux-$(dpkg --print-architecture).deb"; \
    dpkg -i fastfetch-linux-*.deb; \
    rm -f nvim-linux-*.tar.gz starship-*.tar.gz eza_*.zip fastfetch-linux-*.deb; \
    nvim --version && starship --version && eza --version && fastfetch --version

# Resolve the stable GitHub CLI release for the target architecture.
RUN set -eu; \
    tag="$(curl -fsSL --retry 3 https://api.github.com/repos/cli/cli/releases/latest | jq -er '.tag_name')"; \
    version="${tag#v}"; \
    package="gh_${version}_linux_$(dpkg --print-architecture).deb"; \
    base="https://github.com/cli/cli/releases/download/$tag"; \
    cd /tmp; \
    curl -fsSL --retry 3 "$base/$package" -o "$package"; \
    curl -fsSL --retry 3 "$base/gh_${version}_checksums.txt" -o checksums.txt; \
    awk -v file="$package" '$2 == file' checksums.txt > gh.sha256; \
    sha256sum -c gh.sha256; \
    dpkg -i "$package"; \
    rm "$package" checksums.txt gh.sha256; \
    gh --version; \
    gh pr comment --help | grep -F -- '--attach'

# Build-time CLIs are installed into agent's writable npm prefix (~/.npm-global) so the
# unprivileged agent user can update them in place without root privileges or rebuilds.
# CODEX_VERSION, CLAUDE_VERSION, and OPENCODE_VERSION can be pinned using --build-arg or compose.yaml.
RUN install -d -m 0755 -o agent -g agent /home/agent/.npm-global /home/agent/.npm-global/bin /home/agent/.npm-global/lib \
    && printf 'prefix=/home/agent/.npm-global\n' > /home/agent/.npmrc \
    && chown agent:agent /home/agent/.npmrc \
    && chmod 0644 /home/agent/.npmrc \
    && npm install --global --allow-scripts=@opencode/cli,@anthropic-ai/claude-code --prefix /home/agent/.npm-global "@openai/codex@${CODEX_VERSION}" "@anthropic-ai/claude-code@${CLAUDE_VERSION}" "@opencode/cli@${OPENCODE_VERSION}" \
    && chown -R agent:agent /home/agent/.npm-global /home/agent/.codex /home/agent/.claude \
    && ln -sfn /home/agent/.npm-global/bin/codex /usr/local/bin/codex-cli \
    && ln -sfn /home/agent/.npm-global/bin/claude /usr/local/bin/claude \
    && ln -sfn /home/agent/.npm-global/bin/opencode /usr/local/bin/opencode \
    && /usr/local/bin/codex-cli --version \
    && /usr/local/bin/claude --version \
    && /usr/local/bin/opencode --version

# Node can ship an older npm major than the registry's current stable release.
RUN npm install --global --no-audit --no-fund npm@latest && npm --version

# Remote Oh My Zsh source (track updates explicitly by rebuilding).
RUN git clone --depth 1 https://github.com/ohmyzsh/ohmyzsh.git /opt/oh-my-zsh \
    && chmod -R a+rX /opt/oh-my-zsh

# Install Antigravity CLI as the unprivileged user at image build time.
# Review upstream installer before trusting it; the installed binary is baked into the image.
RUN curl -fsSL https://antigravity.google/cli/install.sh -o /tmp/agy-install.sh \
    && chmod 0644 /tmp/agy-install.sh \
    && su -s /bin/bash agent -c 'bash /tmp/agy-install.sh' \
    && test -x /home/agent/.local/bin/agy \
    && /home/agent/.local/bin/agy --version \
    && rm -f /tmp/agy-install.sh

COPY --chown=agent:agent --chmod=0600 ssh/authorized_keys /home/agent/.ssh/authorized_keys
COPY --chown=agent:agent --chmod=0644 config/agent.zshrc /home/agent/.zshrc
COPY --chown=agent:agent --chmod=0644 config/starship.toml /home/agent/.config/starship/starship.toml
COPY --chown=agent:agent --chmod=0644 config/codex.toml /home/agent/.codex/config.toml
COPY --chown=agent:agent config/claude /home/agent/.claude
RUN chmod 0755 /home/agent/.claude/statusline.sh 2>/dev/null || true
COPY --chown=agent:agent config/gemini /home/agent/.gemini
COPY --chown=agent:agent config/opencode /home/agent/.config/opencode
COPY --chown=agent:agent config/opencode-v2/plugins/agent-notify.js /home/agent/.config/opencode/plugins/agent-notify.js
COPY --chown=agent:agent --chmod=0644 config/tmux.conf /home/agent/.tmux.conf
COPY --chown=agent:agent config/nvim /home/agent/.config/nvim
RUN su -s /bin/bash agent -c 'nvim --headless -c "Lazy! restore" -c "TSInstallSync! bash python json yaml javascript typescript" -c "qa"' 2>/dev/null || true
COPY --chmod=0644 sshd_config /etc/ssh/sshd_config
COPY --chmod=0755 scripts/container-entrypoint.sh /usr/local/sbin/agent-entrypoint
COPY --chmod=0755 scripts/codex-wrapper.sh /usr/local/bin/codex
# gh wrapper loads the fine-grained token only for gh processes, not the entire shell.
COPY --chmod=0755 scripts/gh-wrapper.sh /usr/local/bin/gh
COPY --chmod=0755 scripts/agent-notify.sh /usr/local/bin/agent-notify
COPY --chmod=0755 scripts/agent-update.sh /usr/local/bin/agent-update
RUN install -d -m 0755 -o agent -g agent /home/agent/.local/bin \
    && ln -sfn /usr/local/bin/agent-notify /home/agent/.local/bin/agent-notify \
    && ln -sfn /usr/local/bin/codex /home/agent/.local/bin/codex \
    && chown -h agent:agent /home/agent/.local/bin/agent-notify /home/agent/.local/bin/codex
# All HTTPS Git operations on github.com use the same scoped gh token when present.
RUN git config --system credential.https://github.com.helper '!/usr/local/bin/gh auth git-credential'


WORKDIR /home/agent/workspace
EXPOSE 2222/tcp
ENTRYPOINT ["/usr/local/sbin/agent-entrypoint"]
