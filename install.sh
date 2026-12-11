#!/usr/bin/env bash
# Run as root:  sudo ./install.sh
#
# Installs:
#   - base tools: git, curl, wget, ca-certificates, gnupg, rsync, nginx, openssl
#   - Node.js 22 + npm (NodeSource)
#   - Docker Engine + Compose plugin (official apt repo; get.docker.com fallback)
#   - .env generated from .env.example if not exist yet
#
# Optionally obtain a Let's Encrypt certificate first (comma-separated domains):
#   sudo ./install.sh --cert any-vault.ru,www.any-vault.ru
#
# Optionally enable an nginx config from ./nginx (repeatable):
#   sudo ./install.sh --nginx lan.conf
#   sudo ./install.sh --nginx prod.conf
#

set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "Run as root: sudo ./install.sh" >&2; exit 1; }

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$ROOT_DIR/.env"
ENV_EXAMPLE="$ROOT_DIR/.env.example"
NODE_MAJOR="${NODE_MAJOR:-22}"

# ---------------------------------------------------------------------------
# Arguments
# ---------------------------------------------------------------------------
NGINX_CONFS=()
CERT_DOMAINS=""
while [ $# -gt 0 ]; do
    case "$1" in
        --nginx)
            if [ $# -lt 2 ]; then
                echo "Error: --nginx requires a value (e.g. lan.conf or prod.conf)" >&2
                exit 1
            fi
            NGINX_CONFS+=("$2")
            shift 2
            ;;
        --cert)
            if [ $# -lt 2 ]; then
                echo "Error: --cert requires a value (comma-separated domains)" >&2
                exit 1
            fi
            CERT_DOMAINS="$2"
            shift 2
            ;;
        *)
            echo "Error: unknown argument '$1'" >&2
            exit 1
            ;;
    esac
done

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

    local distro="" codename=""
    if [ -f /etc/os-release ]; then
        . /etc/os-release
        case "${ID:-}" in
            ubuntu|linuxmint)
                distro="ubuntu"
                codename="${UBUNTU_CODENAME:-noble}"
                ;;
            debian|raspbian)
                distro="debian"
                codename="${VERSION_CODENAME:-bookworm}"
                ;;
        esac
    fi

    if [ -z "$distro" ]; then
        # Unknown distro — fall back to the official convenience script.
        local tmp
        tmp="$(mktemp)"
        curl -fsSL https://get.docker.com -o "$tmp"
        sh "$tmp"
        rm -f "$tmp"
    else
        local arch
        arch="$(dpkg --print-architecture)"
        install -m 0755 -d /etc/apt/keyrings
        curl -fsSL "https://download.docker.com/linux/${distro}/gpg" -o /etc/apt/keyrings/docker.asc
        chmod a+r /etc/apt/keyrings/docker.asc
        echo "deb [arch=${arch} signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/${distro} ${codename} stable" \
            > /etc/apt/sources.list.d/docker.list
        apt-get update
        apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
    fi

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

issue_cert() {
    [ -n "$CERT_DOMAINS" ] || return 0

    step "Obtaining Let's Encrypt certificate"
    apt install -y certbot
    mkdir -p /var/www/certbot

    # Remove the stock site so the temporary challenge server owns port 80.
    if [ -e /etc/nginx/sites-enabled/default ] || [ -L /etc/nginx/sites-enabled/default ]; then
        rm -f /etc/nginx/sites-enabled/default
    fi

    # Temporary HTTP-only server that only serves the ACME challenge, so
    # certbot --webroot works before the real (TLS) config is enabled.
    cat > /etc/nginx/sites-enabled/000-acme.conf <<'EOF'
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name _;
    location /.well-known/acme-challenge/ {
        root /var/www/certbot;
    }
}
EOF

    if ! nginx -t; then
        warn "nginx -t failed for the temporary ACME config; skipping certificate step."
        rm -f /etc/nginx/sites-enabled/000-acme.conf
        return 0
    fi
    systemctl reload nginx

    local domains=()
    local d
    local args=()
    IFS=',' read -r -a domains <<< "$CERT_DOMAINS"
    for d in "${domains[@]}"; do
        d="${d// /}"
        args+=(-d "$d")
    done
    certbot certonly --webroot -w /var/www/certbot "${args[@]}"

    rm -f /etc/nginx/sites-enabled/000-acme.conf
    systemctl reload nginx
    ok "Certificate obtained."
}

setup_nginx() {
    [ ${#NGINX_CONFS[@]} -gt 0 ] || return 0

    local name src
    for name in "${NGINX_CONFS[@]}"; do
        name="${name#nginx/}"      # strip optional nginx/ prefix
        name="${name%.conf}"       # strip optional .conf suffix
        src="$ROOT_DIR/nginx/$name.conf"

        if [ ! -f "$src" ]; then
            warn "Unknown nginx config '$name' (no $src) — skipped."
            continue
        fi

        step "Enabling nginx config: nginx/$name.conf"
        ln -sf "$src" "/etc/nginx/sites-enabled/$name.conf"
        ok "Symlinked /etc/nginx/sites-enabled/$name.conf"
    done

    # The default site holds port 80 and would clash with prod.conf.
    if [ -e /etc/nginx/sites-enabled/default ] || [ -L /etc/nginx/sites-enabled/default ]; then
        rm -f /etc/nginx/sites-enabled/default
        ok "Removed default nginx site."
    fi

    if nginx -t; then
        systemctl reload nginx
        ok "nginx reloaded."
    else
        warn "nginx -t failed (see output above). For prod.conf, issue the Let's Encrypt cert first — see README.md."
    fi
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
info "Any Vault — bootstrap (install only; nothing is started)."

install_base
install_node
install_docker
setup_env
issue_cert
setup_nginx

printf '\n%s\n' "${C_GREEN}All done.${C_RESET}"
printf '%s\n' "  node:    $(node -v 2>/dev/null || echo n/a)"
printf '%s\n' "  npm:     $(npm -v 2>/dev/null || echo n/a)"
printf '%s\n' "  docker:  $(docker --version 2>/dev/null || echo n/a)"
printf '%s\n' "  compose: $(docker compose version 2>/dev/null || echo n/a)"
printf '%s\n' "  nginx:   $(nginx -v 2>&1 || echo n/a)"
printf '\n%s\n' "Next step: review .env, then run ./deploy.sh to build and start the app."
if [ ${#NGINX_CONFS[@]} -eq 0 ]; then
    printf '%s\n' "Tip: pass --nginx <conf> (e.g. lan.conf) to enable an nginx config — see README.md."
fi
