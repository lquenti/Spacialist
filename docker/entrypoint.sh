#!/bin/sh
set -e

cd /var/www/html

# ---------------------------------------------------------------------------
# APP_ENV / APP_DEBUG / APP_URL / APP_KEY are Laravel environment variables
# (see config/app.php), not Apache settings. Apache always listens on :80
# inside the container; APP_PORT is the *published* host port and is used to
# derive a matching APP_URL. Sanctum (login/CSRF) compares the request origin
# against APP_URL, so these two must agree.
# ---------------------------------------------------------------------------
export APP_ENV="${APP_ENV:-local}"

if [ -z "${APP_URL:-}" ]; then
    export APP_URL="http://localhost:${APP_PORT:-80}"
fi

# Persist a generated APP_KEY in the storage volume so sessions stay valid
# across container restarts. Set APP_KEY in the environment to use your own.
APP_KEY_FILE="${APP_KEY_FILE:-/var/www/html/storage/app/.app_key}"
if [ -z "${APP_KEY:-}" ]; then
    if [ -f "$APP_KEY_FILE" ]; then
        APP_KEY="$(cat "$APP_KEY_FILE")"
    else
        APP_KEY="base64:$(head -c 32 /dev/urandom | base64 | tr -d '\n')"
        printf '%s\n' "$APP_KEY" > "$APP_KEY_FILE"
    fi
    export APP_KEY
fi

echo "Waiting for PostgreSQL at ${DB_HOST}:${DB_PORT} ..."
until php -r '
    try {
        new PDO(
            "pgsql:host=" . getenv("DB_HOST") . ";port=" . getenv("DB_PORT") . ";dbname=" . getenv("DB_DATABASE"),
            getenv("DB_USERNAME"),
            getenv("DB_PASSWORD")
        );
    } catch (Throwable $e) {
        exit(1);
    }
'; do
    sleep 2
done

# Cache the package manifest (needs bootstrap/cache to be writable).
php artisan package:discover --ansi

php artisan migrate --force

# ---------------------------------------------------------------------------
# Seeding (runs once per fresh database; the seeders insert fixed IDs and are
# NOT idempotent, so the empty `roles` table is used as the marker).
#
#   SPACIALIST_SEED=true  -> default admin account only (admin@localhost/admin)
#   SPACIALIST_SEED=demo  -> demo dataset instead (use on a FRESH db volume)
#   SPACIALIST_SEED=false -> no seeding at all
#
# To disable, comment out the whole `if` block below or set
# SPACIALIST_SEED=false in docker-compose.yml (or .env.docker).
# ---------------------------------------------------------------------------
if [ "${SPACIALIST_SEED:-true}" != "false" ]; then
    ROLE_COUNT="$(php -r '
        $pdo = new PDO(
            "pgsql:host=" . getenv("DB_HOST") . ";port=" . getenv("DB_PORT") . ";dbname=" . getenv("DB_DATABASE"),
            getenv("DB_USERNAME"),
            getenv("DB_PASSWORD")
        );
        echo (int) $pdo->query("SELECT count(*) FROM roles")->fetchColumn();
    ')"
    if [ "$ROLE_COUNT" = "0" ]; then
        if [ "${SPACIALIST_SEED}" = "demo" ]; then
            echo "Seeding demo data ..."
            php artisan db:seed --class=DemoSeeder --force
        else
            echo "Seeding default admin account ..."
            php artisan db:seed --force
        fi
    fi
fi

# The storage volume may be fresh and owned by root; make sure PHP can write.
chown -R www-data:www-data storage bootstrap/cache

exec "$@"
