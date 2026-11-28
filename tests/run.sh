#!/usr/bin/env bash
# tests/run.sh mariadb|postgres
#
# End-to-end check of the maia-web and maia-cron images against a real, freshly
# created database: first-time setup with maia-db-init, the web interface on
# two URL paths, a new administrator who then logs in, the maintenance scripts,
# and one message taught to SpamAssassin and looked up in the database.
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

secret=""
cleanup() {
    docker rm -f "$web" "$db" >/dev/null 2>&1 || true
    docker network rm "$net" >/dev/null 2>&1 || true
    if [ -n "$secret" ]; then rm -f "$secret"; fi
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

# Runs a command in a fresh maia-cron container (its entrypoint writes the
# configuration first).
cron() {
    docker run -i --rm --network "$net" \
        -e MAIA_DB_TYPE="$db_type" -e MAIA_DB_HOST="$db" -e MAIA_DB_PASSWORD="$pass" \
        -e MAIA_BASE_URL="https://mail.example.org/mail/" -e MAIA_BAYES_USER="$bayes_user" \
        -e MAIA_ADMIN_EMAIL="maia@example.org" -e MAIA_REINJECT_HOST="mx.example.org" \
        "$CRON_IMAGE" "$@"
}

# --- first-time setup ----------------------------------------------------------
# The database server was started a moment ago: maia-db-init has to wait for it.
note "first-time setup (maia-db-init) on an empty $kind database"
if cron maia-db-init </dev/null; then ok "maia-db-init"; else fail "maia-db-init"; fi

tables=$(echo "$table_count" | sql | tr -d '[:space:]')
if [ "${tables:-0}" -ge 28 ]; then ok "schema loaded ($tables tables)"; else fail "schema: only ${tables:-0} tables"; fi

row=$(echo "SELECT admin_email, reminder_login_url, smtp_server, smtp_port FROM maia_config WHERE id = 0;" \
    | sql | tr -s '[:space:]' ' ' | sed 's/ $//')
want="maia@example.org https://mail.example.org/mail/login.php mx.example.org 10025"
if [ "$row" = "$want" ]; then ok "starting values were written"; else fail "starting values: got '$row'"; fi

rules=$(echo "SELECT COUNT(*) FROM maia_sa_rules;" | sql | tr -d '[:space:]')
if [ "${rules:-0}" -gt 0 ]; then ok "SpamAssassin rule names loaded ($rules)"; else fail "no SpamAssassin rule names were loaded"; fi

if again=$(cron maia-db-init </dev/null 2>&1) && grep -q 'nothing to do' <<<"$again"; then
    ok "a second maia-db-init changes nothing"
else
    fail "a second maia-db-init should report nothing to do"
    echo "$again" | tail -n 5
fi

# --- maia-web ------------------------------------------------------------------
note "starting maia-web at /mail and /hosted-mail"
# The password reaches this container as a file, the way a Docker secret would.
secret=$(mktemp)
printf '%s\n' "$pass" >"$secret"
docker run -d --name "$web" --network "$net" -p 127.0.0.1::80 \
    -e MAIA_DB_TYPE="$db_type" -e MAIA_DB_HOST="$db" \
    -v "$secret:/run/secrets/maia-db-password:ro" \
    -e MAIA_DB_PASSWORD_FILE=/run/secrets/maia-db-password \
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
    -d 'username=nobody@example.com' -d 'pwd=wrong' -d 'super=' -d 'offset=0' \
    -d 'language=en' -d 'charset=UTF-8' -d 'submit=Login' "$base/hosted-mail/xlogin.php")
case "$got" in
    200) ok "a wrong password is refused" ;;
    *) fail "a login with a wrong password returned HTTP $got" ;;
esac

# The first administrator, created from the command line, can log in and
# reach the administration pages.
note "first administrator (maia-create-admin)"
admin=admin@example.org
if created=$(docker exec "$web" maia-create-admin --path /hosted-mail "$admin" 2>&1); then
    ok "maia-create-admin"
else
    fail "maia-create-admin"
    echo "$created" | tail -n 10
fi
admin_pw=$(sed -n 's/^  Password:  //p' <<<"$created")
jar=$(mktemp)
got=$(curl -s -o /dev/null -w '%{http_code}' -c "$jar" -b "$jar" \
    -d "username=$admin" --data-urlencode "pwd=$admin_pw" -d 'super=' -d 'offset=0' \
    -d 'language=en' -d 'charset=UTF-8' -d 'submit=Login' "$base/hosted-mail/xlogin.php")
case "$got" in
    30?) ok "the administrator can log in" ;;
    *) fail "the administrator's login returned HTTP $got" ;;
esac
got=$(curl -s -o /dev/null -w '%{http_code}' -b "$jar" "$base/hosted-mail/admindex.php")
case "$got" in
    200) ok "the administration pages open for that account" ;;
    *) fail "admindex.php returned HTTP $got for the administrator" ;;
esac
rm -f "$jar"
if docker exec "$web" maia-create-admin second@example.org >/dev/null 2>&1; then
    fail "a second maia-create-admin should be refused"
else
    ok "a second maia-create-admin is refused"
fi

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

# --- a damaged database is left alone ----------------------------------------------
# Last, because it breaks the database: with one table gone, maia-db-init must
# refuse to do anything.
note "maia-db-init on a database that holds only part of the schema"
echo "DROP TABLE bayes_seen;" | sql
if partial=$(cron maia-db-init </dev/null 2>&1); then
    fail "maia-db-init should refuse a database with a table missing"
elif grep -q 'missing: bayes_seen' <<<"$partial"; then
    ok "maia-db-init refuses and names the missing table"
else
    fail "maia-db-init failed, but not with the expected explanation:"
    echo "$partial" | tail -n 8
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
