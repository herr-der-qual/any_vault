#!/usr/bin/env bash
# Run as root:  sudo ./install.sh
#
# What it installs:
#   - base tools: git, curl, wget, ca-certificates, gnupg, rsync, nginx, openssl
#   - Node.js 22 + npm (NodeSource)
#   - Docker Engine + Compose plugin (get.docker.com)
#   - .env generated from .env.example if not exist yet
#

set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "Run as root: sudo ./install.sh" >&2; exit 1; }

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$ROOT_DIR/.env"
ENV_EXAMPLE="$ROOT_DIR/.env.example"
NODE_MAJOR="${NODE_MAJOR:-22}"

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
if [ -t 1 ]; then
    C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'
else
    C_RESET=''; C_BOLD=''; C_GREEN=''; C_YELLOW=''
fi

info() { printf '%s\n' "${C_BOLD}$*${C_RESET}"; }
ok()   { printf '%s\n' "${C_GREEN}[OK]${C_RESET} $*"; }
warn() { printf '%s\n' "${C_YELLOW}[WARN]${C_RESET} $*"; }
step() { printf '\n%s\n' "${C_BOLD}==>${C_RESET} ${C_YELLOW}$*${C_RESET}"; }

# ---------------------------------------------------------------------------
# Installers
# ---------------------------------------------------------------------------
install_base() {
    step "Installing base system packages (git, curl, rsync, nginx...)"
    apt update -y
    apt install -y git curl wget ca-certificates gnupg rsync nginx openssl
}

install_node() {
    step "Installing Node.js ${NODE_MAJOR} + npm"
    curl -fsSL "https://deb.nodesource.com/setup_${NODE_MAJOR}.x" | bash -
    apt install -y nodejs
}

install_docker() {
    step "Installing Docker Engine + Compose plugin"
    local tmp
    tmp="$(mktemp)"
    curl -fsSL https://get.docker.com -o "$tmp"
    sh "$tmp"
    rm -f "$tmp"

    # deploy.sh runs `docker compose` without sudo, so the deploy user needs
    # the docker group. SUDO_USER is set when the script is run via sudo.
    if [ -n "${SUDO_USER:-}" ]; then
        usermod -aG docker "$SUDO_USER"
        ok "Added '$SUDO_USER' to the 'docker' group (re-login to apply)."
    fi
}

setup_env() {
    if [ -f "$ENV_FILE" ]; then
        ok ".env already exists; leaving it untouched."
        return 0
    fi

    step "Generating .env from .env.example"
    local db_pass secret
    db_pass="$(openssl rand -hex 32)"
    secret="$(openssl rand -hex 50)"

    umask 077
    sed -e "s|^SECRET_KEY=.*|SECRET_KEY=${secret}|" \
        -e "s|^POSTGRES_PASSWORD=.*|POSTGRES_PASSWORD=${db_pass}|" \
        -e "s|^DB_PASSWORD=.*|DB_PASSWORD=${db_pass}|" \
        "$ENV_EXAMPLE" > "$ENV_FILE"
    chmod 600 "$ENV_FILE"
    ok "Created $ENV_FILE"
    warn "Review SITE_URL / ALLOWED_HOSTS / CSRF_TRUSTED_ORIGINS in .env before deploying."
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
info "Any Vault — bootstrap (install only; nothing is started)."

install_base
install_node
install_docker
setup_env

printf '\n%s\n' "${C_GREEN}All done.${C_RESET}"
printf '%s\n' "  node:    $(node -v 2>/dev/null || echo n/a)"
printf '%s\n' "  npm:     $(npm -v 2>/dev/null || echo n/a)"
printf '%s\n' "  docker:  $(docker --version 2>/dev/null || echo n/a)"
printf '%s\n' "  compose: $(docker compose version 2>/dev/null || echo n/a)"
printf '%s\n' "  nginx:   $(nginx -v 2>&1 || echo n/a)"
printf '\n%s\n' "Next step: review .env, then run ./deploy.sh to build and start the app."
