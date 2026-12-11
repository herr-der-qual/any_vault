#!/bin/bash
set -e

cd "$(dirname "$0")"

# ---------------------------------------------------------------------------
# --from-step <name>: skip every step before the given one.
# Steps (in order): pull build-frontend publish-frontend deploy migrate collectstatic reload-nginx
#
# Example:
#   ./deploy.sh --from-step deploy          # skip git pull + frontend build + rsync
#   ./deploy.sh --from-step build-frontend  # start from the frontend build
# ---------------------------------------------------------------------------
STEPS="pull build-frontend publish-frontend deploy migrate collectstatic reload-nginx"
FROM_STEP="pull"

while [ $# -gt 0 ]; do
    case "$1" in
        --from-step)
            [ $# -ge 2 ] || { echo "Error: --from-step requires a step name" >&2; exit 1; }
            FROM_STEP="$2"
            shift 2
            ;;
        *)
            echo "Error: unknown argument '$1'" >&2
            exit 1
            ;;
    esac
done

case " $STEPS " in
    *" $FROM_STEP "*) ;;
    *)
        echo "Error: unknown step '$FROM_STEP'. Valid steps: $STEPS" >&2
        exit 1
        ;;
esac

# `enabled` flips to 1 once we reach FROM_STEP; `at <step>` returns true only
# for the target step and everything after it.
enabled=0
at() {
    if [ "$1" = "$FROM_STEP" ]; then
        enabled=1
    fi
    [ "$enabled" = "1" ]
}

if at pull; then
    echo "==> Pulling latest changes..."
    git pull
fi

if at build-frontend; then
    echo "==> Building frontend..."
    (cd frontend && npm ci && npm run build)
fi

if at publish-frontend; then
    echo "==> Publishing frontend to web root..."
    sudo mkdir -p /var/www/any-vault/html /var/www/any-vault/static /var/www/any-vault/media
    sudo rsync -a --delete frontend/dist/ /var/www/any-vault/html/
fi

if at deploy; then
    echo "==> Rebuilding and starting containers..."
    docker compose up --build -d --remove-orphans
fi

if at migrate; then
    echo "==> Running migrations..."
    docker compose exec -T backend python manage.py migrate
fi

if at collectstatic; then
    echo "==> Collecting static files..."
    docker compose exec -T backend python manage.py collectstatic --noinput
fi

if at reload-nginx; then
    echo "==> Reloading nginx..."
    sudo nginx -t && sudo systemctl reload nginx
fi

echo "==> Deploy complete!"
