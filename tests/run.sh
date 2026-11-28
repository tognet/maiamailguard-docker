#!/usr/bin/env bash
# tests/run.sh mariadb|postgres
#
# End-to-end check of the maia-web and maia-cron images against a real, freshly
# created database: load upstream's schema, start the web interface on two URL
# paths, fetch pages, run the maintenance scripts, teach SpamAssassin one
# message and look for it in the database.
#
# Needs Docker and curl. The images to test are taken from WEB_IMAGE and
# CRON_IMAGE (defaults: maia-web:ci and maia-cron:ci).
set -euo pipefail

kind=${1:?usage: tests/run.sh mariadb|postgres}
WEB_IMAGE=${WEB_IMAGE:-maia-web:ci}
CRON_IMAGE=${CRON_IMAGE:-maia-cron:ci}
MARIADB_IMAGE=${MARIADB_IMAGE:-mariadb:11.8}
POSTGRES_IMAGE=${POSTGRES_IMAGE:-postgres:17}

net=maia-test-$kind
db=maia-test-$kind-db
web=maia-test-$kind-web
pass=maia-test-password
bayes_user=testscan
failures=0

note() { printf '\n=== %s\n' "$*"; }
ok()   { printf 'ok   - %s\n' "$*"; }
fail() { printf 'FAIL - %s\n' "$*"; failures=$((failures + 1)); }

cleanup() {
    docker rm -f "$web" "$db" >/dev/null 2>&1 || true
    docker network rm "$net" >/dev/null 2>&1 || true
}
trap cleanup EXIT
cleanup
docker network create "$net" >/dev/null

# --- database ----------------------------------------------------------------
case "$kind" in
    mariadb)
        db_type=mysql
        schema=maia-mysql.sql
        table_count="SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'maia';"
        docker run -d --name "$db" --network "$net" \
            -e MARIADB_DATABASE=maia -e MARIADB_USER=maia -e MARIADB_PASSWORD="$pass" \
            -e MARIADB_RANDOM_ROOT_PASSWORD=1 \
            "$MARIADB_IMAGE" --max-allowed-packet=64M >/dev/null
        # Reads SQL on stdin, prints bare values.
        sql() { docker exec -i "$db" mariadb --batch --skip-column-names -h 127.0.0.1 -u maia -p"$pass" maia; }
        ;;
    postgres)
        db_type=pgsql
        schema=maia-pgsql.sql
        table_count="SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'public';"
        docker run -d --name "$db" --network "$net" \
            -e POSTGRES_DB=maia -e POSTGRES_USER=maia -e POSTGRES_PASSWORD="$pass" \
            "$POSTGRES_IMAGE" >/dev/null
        sql() { docker exec -i -e PGPASSWORD="$pass" "$db" psql -X -q -t -A -F ' ' -v ON_ERROR_STOP=1 -h 127.0.0.1 -U maia -d maia; }
        ;;
    *)
        echo "usage: tests/run.sh mariadb|postgres" >&2
        exit 2
        ;;
esac

note "waiting for the $kind server"
for attempt in $(seq 1 60); do
    if echo 'SELECT 1;' | sql >/dev/null 2>&1; then
        break
    fi
    if [ "$attempt" = 60 ]; then
        docker logs "$db" 2>&1 | tail -n 40
        echo "the database did not come up" >&2
        exit 1
    fi
    sleep 2
done
ok "database is up"

note "loading upstream's schema ($schema)"
docker run --rm --entrypoint cat "$WEB_IMAGE" "/usr/share/maia/schema/$schema" | sql
tables=$(echo "$table_count" | sql | tr -d '[:space:]')
if [ "$tables" -ge 28 ]; then ok "schema loaded ($tables tables)"; else fail "schema: only $tables tables"; fi

# --- maia-web ------------------------------------------------------------------
note "starting maia-web at /mail and /hosted-mail"
docker run -d --name "$web" --network "$net" -p 127.0.0.1::80 \
    -e MAIA_DB_TYPE="$db_type" -e MAIA_DB_HOST="$db" -e MAIA_DB_PASSWORD="$pass" \
    -e MAIA_URL_PATH=/mail -e MAIA_EXTRA_PATHS=/hosted-mail \
    -e MAIA_DEFAULT_LANGUAGE=en -e MAIA_INSTANCE_HOSTED_MAIL_DEFAULT_LANGUAGE=de \
    -e MAIA_ADMIN_TOOLS=1 \
    "$WEB_IMAGE" >/dev/null
port=$(docker port "$web" 80/tcp | head -n 1 | sed 's/.*://')
base="http://127.0.0.1:$port"

for attempt in $(seq 1 30); do
    if curl -fsS -o /dev/null "$base/mail/favicon.ico" 2>/dev/null; then
        break
    fi
    if [ "$attempt" = 30 ]; then
        docker logs "$web" 2>&1 | tail -n 40
        echo "maia-web did not start answering" >&2
        exit 1
    fi
    sleep 1
done
ok "maia-web answers"

# status URL -> "CODE REDIRECT-TARGET"
status() { curl -s -o /dev/null -w '%{http_code} %{redirect_url}' "$1"; }

got=$(status "$base/")
case "$got" in
    30?\ */mail/) ok "/ redirects to /mail/" ;;
    *) fail "/ should redirect to /mail/, got: $got" ;;
esac

for path in mail hosted-mail; do
    if page=$(curl -fsSL "$base/$path/login.php"); then
        if grep -q 'id="loginform"' <<<"$page"; then
            ok "/$path/login.php shows the login form"
        else
            fail "/$path/login.php has no login form"
            printf '%s\n' "$page" | sed -e 's/<[^>]*>/ /g' | grep -v '^[[:space:]]*$' | head -n 20
        fi
    else
        fail "/$path/login.php could not be fetched"
        page=""
    fi
    # The two paths were given different languages: the label of the password
    # field shows which settings a path used.
    case "$path" in
        mail) want="Password:" ;;
        *) want="Kennwort:" ;;
    esac
    if grep -q "$want" <<<"$page"; then
        ok "/$path uses its own settings (\"$want\")"
    else
        fail "/$path should show \"$want\""
    fi
done

for denied in config.php.dist themes/ocean_surf/templates/login.tpl locale/en/smtp.php; do
    got=$(status "$base/mail/$denied")
    case "$got" in
        403*) ok "/mail/$denied is not served" ;;
        *) fail "/mail/$denied should be refused, got: $got" ;;
    esac
done

if page=$(curl -fsS "$base/mail/admin/configtest.php"); then
    text=$(printf '%s\n' "$page" | sed -e 's/<\/tr>/\n/g' | sed -e 's/<[^>]*>/ /g' -e 's/[[:space:]]\+/ /g')
    # The image leaves mcrypt out on purpose (see WITH_MCRYPT in the Dockerfile).
    if grep 'FAILED' <<<"$text" | grep -v -i 'mcrypt' | sed 's/^/       /' | grep .; then
        fail "admin/configtest.php reports failures (above)"
    else
        ok "admin/configtest.php reports no failures"
    fi
else
    fail "admin/configtest.php could not be fetched"
fi

# A login with a wrong password goes through the database code.
got=$(curl -s -o /dev/null -w '%{http_code}' \
    -d 'address=nobody@example.com' -d 'pwd=wrong' -d 'super=' -d 'offset=0' \
    -d 'language=en' -d 'charset=UTF-8' -d 'submit=Login' "$base/hosted-mail/xlogin.php")
case "$got" in
    200 | 30?) ok "a wrong password is handled (HTTP $got)" ;;
    *) fail "login attempt returned HTTP $got" ;;
esac

if docker exec "$web" maia-web-healthcheck; then ok "health check passes"; else fail "health check fails"; fi

web_log=$(docker logs "$web" 2>&1)
if grep -E 'PHP (Fatal|Parse) error|Uncaught' <<<"$web_log"; then
    fail "PHP errors in the maia-web log (above)"
else
    ok "no PHP errors in the maia-web log"
fi
if grep -E 'PHP (Warning|Notice|Deprecated)' <<<"$web_log" | sort | uniq -c | head -n 20; then
    echo "note - PHP warnings in the maia-web log (above); not counted as a failure"
fi

# --- maia-cron -----------------------------------------------------------------
note "running the maintenance scripts"
cron() {
    docker run -i --rm --network "$net" \
        -e MAIA_DB_TYPE="$db_type" -e MAIA_DB_HOST="$db" -e MAIA_DB_PASSWORD="$pass" \
        -e MAIA_BASE_URL="http://localhost/mail/" -e MAIA_BAYES_USER="$bayes_user" \
        "$CRON_IMAGE" "$@"
}

for job in "stats-snapshot.pl" "expire-quarantine-cache.pl" "process-quarantine.pl --learn" \
           "send-quarantine-digests.pl" "send-quarantine-reminders.pl"; do
    # shellcheck disable=SC2086  # the job's arguments are meant to be split
    if cron maia-cron-run $job </dev/null; then ok "$job"; else fail "$job"; fi
done

note "SpamAssassin Bayes data in the Maia database"
as_maia="setpriv --reuid=maia --regid=maia --init-groups env HOME=/var/lib/maia"
message='From: sender@example.com
To: recipient@example.net
Subject: A test message for the Bayes database

Enough ordinary words in the body of this message for SpamAssassin to find
some tokens worth learning from it.
'
if learned=$(printf '%s' "$message" | cron sh -c "$as_maia sa-learn --spam" 2>&1); then
    echo "$learned" | tail -n 3
else
    echo "$learned" | tail -n 20
    fail "sa-learn could not learn a message"
fi
row=$(echo "SELECT username, spam_count FROM bayes_vars;" | sql | tr -s '[:space:]' ' ' | sed 's/ $//')
if [ "$row" = "$bayes_user 1" ]; then
    ok "the message was learned under the Bayes user '$bayes_user'"
else
    fail "bayes_vars should hold '$bayes_user 1', holds: '$row'"
fi

if cron maia-cron-run maiadbtool.pl --expire-bayes </dev/null; then
    ok "maiadbtool.pl --expire-bayes"
else
    fail "maiadbtool.pl --expire-bayes"
fi

# --- result --------------------------------------------------------------------
note "result for $kind"
if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed"
    echo "--- last lines of the maia-web log"
    docker logs "$web" 2>&1 | tail -n 30
    exit 1
fi
echo "all checks passed"
