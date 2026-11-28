#!/usr/bin/env bash
# tests/compose.sh
#
# Brings up the standard compose.yaml the way its instructions say, with the
# images named by DATABASE_IMAGE, WEB_IMAGE, CRON_IMAGE and SCAN_IMAGE (defaults:
# maia-database:ci and so on), and checks that the result is a working
# installation. Also checks that examples/existing-database is a valid Compose
# file.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
export MAIA_WEB_IMAGE=${WEB_IMAGE:-maia-web:ci}
export MAIA_CRON_IMAGE=${CRON_IMAGE:-maia-cron:ci}
export MAIA_DATABASE_IMAGE=${DATABASE_IMAGE:-maia-database:ci}
failures=0

note() { printf '\n=== %s\n' "$*"; }
ok()   { printf 'ok   - %s\n' "$*"; }
fail() { printf 'FAIL - %s\n' "$*"; failures=$((failures + 1)); }

# --- examples/existing-database: valid Compose file -----------------------------
note "examples/existing-database"
cd "$root/examples/existing-database"
cp maia.env.example maia.env
if docker compose config --quiet; then ok "the Compose file is valid"; else fail "the Compose file is not valid"; fi
rm -f maia.env

# --- compose.yaml: a complete installation ---------------------------------------
note "compose.yaml"
cd "$root"
cp .env.example .env
cleanup() {
    docker compose down --volumes --remove-orphans >/dev/null 2>&1 || true
    rm -f "$root/.env"
}
trap cleanup EXIT

# "up" waits for the database container to set itself up and report healthy.
# The mail filter is left out here: its first start downloads ClamAV's
# signatures, and tests/run.sh already exercises it.
export MAIA_SCAN_IMAGE=${SCAN_IMAGE:-maia-scan:ci}
if docker compose config --quiet; then ok "the Compose file is valid"; else fail "the Compose file is not valid"; fi
if docker compose up --detach --no-build maia-web maia-cron; then
    ok "docker compose up"
else
    fail "docker compose up"
    docker compose logs --no-color | tail -n 60
    exit 1
fi
docker compose logs --no-color maia-database | grep -e 'maia-database:' -e 'maia-db-init:' | sed 's/^/     /'
if grep -q 'schema loaded' <<<"$(docker compose logs --no-color maia-database)"; then
    ok "maia-database loaded the schema into its empty volume"
else
    fail "maia-database did not report loading the schema"
fi

base=http://127.0.0.1:8080
for attempt in $(seq 1 30); do
    if curl -fsS -o /dev/null "$base/maia/favicon.ico" 2>/dev/null; then
        break
    fi
    if [ "$attempt" = 30 ]; then
        docker compose logs --no-color maia-web | tail -n 40
        echo "maia-web did not start answering" >&2
        exit 1
    fi
    sleep 1
done
if grep -q 'id="loginform"' <<<"$(curl -fsS "$base/maia/login.php")"; then
    ok "the login page is served at $base/maia/"
else
    fail "no login page at $base/maia/login.php"
fi

if created=$(docker compose exec -T maia-web maia-create-admin admin@example.org 2>&1) \
        && grep -q '^  Password:  ' <<<"$created"; then
    ok "maia-create-admin"
else
    fail "maia-create-admin"
    echo "$created" | tail -n 10
fi

if docker compose exec -T maia-cron maia-cron-run stats-snapshot.pl; then
    ok "a maintenance script runs in maia-cron"
else
    fail "stats-snapshot.pl failed in maia-cron"
fi

# Taking everything down and up again (the volume stays) must find the schema
# in place, leave it alone, and still know the administrator.
docker compose down >/dev/null 2>&1
if docker compose up --detach --no-build maia-web maia-cron >/dev/null 2>&1 \
        && grep -q 'nothing to do' <<<"$(docker compose logs --no-color maia-database)" \
        && [ "$(docker compose exec -T maia-database mariadb --batch --skip-column-names maia \
                -e "SELECT COUNT(*) FROM maia_users WHERE user_level = 'S'")" = 1 ]; then
    ok "down and up again keeps the database"
else
    fail "after down and up the database is not as it was"
    docker compose logs --no-color maia-database | tail -n 15
fi

docker compose ps --all

note "result for the examples"
if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed"
    exit 1
fi
echo "all checks passed"
