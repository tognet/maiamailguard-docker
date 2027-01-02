#!/usr/bin/env bash
# tests/run.sh maia-database|mariadb|postgres|postgres-text
#
#   maia-database  the project's own database container, which sets itself up
#   mariadb        a stock MariaDB server, set up with maia-db-init
#   postgres       a stock PostgreSQL server, set up with maia-db-init
#   postgres-text  the same, in an older layout: Maia's tables in a schema
#                  of their own, and the mail, its sender, its recipients and
#                  the addresses in text columns, as in databases made before
#                  the schema had bytea there. Part way through, the database
#                  is upgraded to the current layout with maiadbtool.pl.
#
# End-to-end check of the images against a real, freshly
# created database: first-time setup with maia-db-init, the web interface on
# two URL paths, a new administrator who then logs in, the maintenance scripts,
# one message taught to SpamAssassin and looked up in the database, and
# outgoing mail to a test mail server over STARTTLS and SSL with a login.
#
# Needs Docker, curl and openssl. The images to test are taken from WEB_IMAGE,
# CRON_IMAGE and SCAN_IMAGE (defaults: maia-web:ci, maia-cron:ci, maia-scan:ci).
# On FreeBSD the same suite runs with Podman and the FreeBSD images
# (tests/freebsd/suite.sh); tests/platform.sh has what differs.
set -euo pipefail

kind=${1:?usage: tests/run.sh maia-database|mariadb|postgres|postgres-text}
root=$(cd "$(dirname "$0")/.." && pwd)
# What differs between Linux and FreeBSD; it sets the helper images' names
# for FreeBSD before the defaults below.
# shellcheck source=platform.sh
. "$root/tests/platform.sh"
WEB_IMAGE=${WEB_IMAGE:-maia-web:ci}
CRON_IMAGE=${CRON_IMAGE:-maia-cron:ci}
SCAN_IMAGE=${SCAN_IMAGE:-maia-scan:ci}
# A maia-scan image built with MAIA_BUILD_DCC=1, if there is one to test.
SCAN_DCC_IMAGE=${SCAN_DCC_IMAGE:-}
# A maia-scan image built from a Maia source whose maiad has the 7-Zip decoder,
# if there is one to test.
SCAN_7ZIP_IMAGE=${SCAN_7ZIP_IMAGE:-}
# A maia-web image built from a Maia source whose web interface reads
# PostgreSQL's bytea columns, if there is one to test (PostgreSQL only).
WEB_FORK_IMAGE=${WEB_FORK_IMAGE:-}
# 1: a test left out because the Maia source lacks what it tests counts as a
# failure. The build workflow sets it for the pinned source, which has
# everything, and when another repository's workflow asks for it.
MAIA_TESTS_STRICT=${MAIA_TESTS_STRICT:-0}
MX_IMAGE=${MX_IMAGE:-maia-mx:ci}
DATABASE_IMAGE=${DATABASE_IMAGE:-maia-database:ci}
MARIADB_IMAGE=${MARIADB_IMAGE:-mariadb:11.8}
POSTGRES_IMAGE=${POSTGRES_IMAGE:-postgres:17}

PYTHON_IMAGE=${PYTHON_IMAGE:-python:3-alpine}

net=maia-test-$kind
db=maia-test-$kind-db
db2=maia-test-$kind-db2
web=maia-test-$kind-web
web2=maia-test-$kind-web2
sink=maia-test-$kind-smtp
scan=maia-test-$kind-scan
scan2=maia-test-$kind-scan2
scan3=maia-test-$kind-scan3
scan_pick=maia-test-$kind-scan-pick
scan_dcc=maia-test-$kind-scan-dcc
scan_7zip=maia-test-$kind-scan-7zip
scan_bayes=maia-test-$kind-scan-bayes
scan_crypt=maia-test-$kind-scan-crypt
scan_reg=maia-test-$kind-scan-reg
imap=maia-test-$kind-imap
imap_plain=maia-test-$kind-imap-plain
web_auth=maia-test-$kind-web-auth
web_fork=maia-test-$kind-web-fork
mx=maia-test-$kind-mx
dns_a=maia-test-$kind-dns-a
mx_alone=maia-test-$kind-mx-alone
dns_b=maia-test-$kind-dns-b
ch_scan=maia-test-$kind-ch-scan
ch_web=maia-test-$kind-ch-web
ch_dns=maia-test-$kind-ch-dns
ch_volume=maia-test-$kind-ch-rules
clean_scan=maia-test-$kind-clean-scan
from_scan=maia-test-$kind-from-scan
share_cron=maia-test-$kind-share-cron
# The test network has addresses of its own choosing, so that the mail server
# and the second filter can be told about each other by address, the way two
# hosts would be.
test_subnet=10.89.77.0/24
scan2_ip=10.89.77.24
mx_ip=10.89.77.25
db_volume=maia-test-$kind-data
pass=maia-test-password
bayes_user=testscan
failures=0

note() { printf '\n=== %s\n' "$*"; }
ok()   { printf 'ok   - %s\n' "$*"; }
fail() { printf 'FAIL - %s\n' "$*"; failures=$((failures + 1)); }
# skipped WHAT: a test left out because the Maia source lacks what it tests.
# Listed again at the end; with MAIA_TESTS_STRICT=1 each one is a failure.
skipped_tests=()
skipped() { printf 'note - %s\n' "$*"; skipped_tests+=("$*"); }

secret=""
certs=""
signatures=""
mx_local=""
own=""
web_own=""
cleanup() {
    docker rm -f -v "$web" "$web2" "$db" "$db2" "$sink" "$scan" "$scan2" "$scan3" "$scan_pick" "$mx" "$scan_7zip" "$scan_bayes" "$scan_crypt" "$scan_reg" "$web_fork" "$imap" "$imap_plain" "$web_auth" \
        "$dns_a" "$dns_b" "$mx_alone" "$ch_scan" "$ch_web" "$ch_dns" "$clean_scan" "$from_scan" "$share_cron" >/dev/null 2>&1 || true
    docker network rm "$net" >/dev/null 2>&1 || true
    docker volume rm "$db_volume" "$ch_volume" >/dev/null 2>&1 || true
    if [ -n "$secret" ]; then rm -f "$secret"; fi
    if [ -n "$certs" ]; then rm -rf "$certs"; fi
    if [ -n "$mx_local" ]; then rm -f "$mx_local"; fi
    if [ -n "$web_own" ]; then
        docker run --rm -v "$web_own:/own" "$PYTHON_IMAGE" sh -c 'rm -rf /own/* /own/.[!.]*' >/dev/null 2>&1 || true
        rmdir "$web_own" 2>/dev/null || true
    fi
    # The filter wrote its starter file here as root; a container removes it.
    if [ -n "$own" ]; then
        docker run --rm -v "$own:/own" "$PYTHON_IMAGE" sh -c 'rm -rf /own/*' >/dev/null 2>&1 || true
        rmdir "$own" 2>/dev/null || true
    fi
    # maia-share's folder: the containers may have written in it as root.
    if [ -n "${share_work:-}" ]; then
        docker run --rm -v "$share_work:/own" "$PYTHON_IMAGE" sh -c 'rm -rf /own/*' >/dev/null 2>&1 || true
        rmdir "$share_work" 2>/dev/null || true
    fi
    # maia-setup --import's folder: the containers wrote in it as root.
    if [ -n "${from_work:-}" ]; then
        docker run --rm -v "$from_work:/own" "$PYTHON_IMAGE" sh -c 'rm -rf /own/*' >/dev/null 2>&1 || true
        rmdir "$from_work" 2>/dev/null || true
    fi
    # The cleaner's folder: it wrote its copies there as root.
    if [ -n "${clean_dir:-}" ]; then
        docker run --rm -v "$clean_dir:/own" "$PYTHON_IMAGE" sh -c 'rm -rf /own/*' >/dev/null 2>&1 || true
        rmdir "$clean_dir" 2>/dev/null || true
    fi
    # The channel test's folder: the filter and the fixtures wrote in it as root.
    if [ -n "${ch_dir:-}" ]; then
        docker run --rm -v "$ch_dir:/own" "$PYTHON_IMAGE" sh -c 'rm -rf /own/*' >/dev/null 2>&1 || true
        rmdir "$ch_dir" 2>/dev/null || true
    fi
    # clamd's own user ends up owning this directory; a container removes it.
    if [ -n "$signatures" ]; then
        docker run --rm -v "$signatures:/signatures" "$PYTHON_IMAGE" sh -c 'rm -rf /signatures/*' >/dev/null 2>&1 || true
        rmdir "$signatures" 2>/dev/null || true
    fi
}
trap cleanup EXIT
cleanup
docker network create --subnet "$test_subnet" "$net" >/dev/null

# --- a mail server to send to ----------------------------------------------------
# tests/smtp-sink.py, known to the containers as smtp.test: port 2525 takes mail
# as it comes (the re-injection listener), 2587 wants STARTTLS and a login, 2465
# wants TLS from the start and a login. Its certificate is signed by a
# throwaway authority that the Maia containers are told to trust.
certs=$(mktemp -d)
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$certs/ca.key" -out "$certs/ca.crt" \
    -subj "/CN=Maia test CA" -days 2 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$certs/server.key" -out "$certs/server.csr" \
    -subj "/CN=smtp.test" 2>/dev/null
printf 'subjectAltName=DNS:smtp.test\n' >"$certs/san.ext"
openssl x509 -req -in "$certs/server.csr" -CA "$certs/ca.crt" -CAkey "$certs/ca.key" -CAcreateserial \
    -out "$certs/server.crt" -days 2 -extfile "$certs/san.ext" 2>/dev/null
chmod 0755 "$certs"
chmod 0644 "$certs"/*
docker run -d --name "$sink" --network "$net" --network-alias smtp.test \
    -v "$root/tests/smtp-sink.py:/smtp-sink.py:ro" -v "$root/tests/send-mail.py:/send-mail.py:ro" \
    -v "$root/tests/make-mail.py:/make-mail.py:ro" \
    -v "$certs:/certs:ro" \
    "$PYTHON_IMAGE" python /smtp-sink.py --cert /certs/server.crt --key /certs/server.key >/dev/null

# What every Maia container is told about outgoing mail.
mail_env=(
    -e MAIA_SMTP_HOST=smtp.test -e MAIA_SMTP_PORT=2587
    -e MAIA_SMTP_USER=maia -e MAIA_SMTP_PASSWORD=sink-password
    -e MAIA_SMTP_CA_FILE=/etc/maia/smtp-ca.crt
    -v "$certs/ca.crt:/etc/maia/smtp-ca.crt:ro"
)

# sink_saw ADDRESS MODE LOGIN: did the mail server receive a message for
# ADDRESS on its MODE port (plain, starttls, ssl), with LOGIN ('"maia"' or null)?
sink_saw() {
    [ -n "$(docker logs "$sink" 2>/dev/null | grep -F "\"to\": [\"$1\"]" \
        | grep -F "\"mode\": \"$2\"" | grep -F "\"login\": $3")" ]
}

# --- database ----------------------------------------------------------------
case "$kind" in
    maia-database)
        db_type=mysql
        table_count="SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'maia';"
        # A new container on the named volume, with the given password. The
        # starting values and the first domain go to the database container
        # itself.
        start_database() {
            docker run -d --name "$db" --network "$net" -v "$db_volume:/var/lib/mysql" \
                -e MAIA_DB_PASSWORD="$1" -e MAIA_MAIL_DOMAIN=First.Example \
                -e MAIA_ADMIN_EMAIL="maia@example.com" -e MAIA_BASE_URL="https://mail.example.com/mail/" \
                -e MAIA_REINJECT_HOST="smtp.test" -e MAIA_REINJECT_PORT=2525 \
                "$DATABASE_IMAGE" >/dev/null
        }
        start_database "$pass"
        # Inside the container root needs no password.
        sql() { docker exec -i "$db" mariadb --batch --skip-column-names maia; }
        ;;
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
    postgres|postgres-text)
        db_type=pgsql
        schema=maia-pgsql.sql
        table_count="SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = ANY (current_schemas(false));"
        docker run -d --name "$db" --network "$net" "${postgres_server_opts[@]}" \
            -e POSTGRES_DB=maia -e POSTGRES_USER=maia -e POSTGRES_PASSWORD="$pass" \
            "$POSTGRES_IMAGE" >/dev/null
        sql() { docker exec -i -e PGPASSWORD="$pass" "$db" psql -X -q -t -A -F ' ' -v ON_ERROR_STOP=1 -h 127.0.0.1 -U maia -d maia; }
        ;;
    *)
        echo "usage: tests/run.sh maia-database|mariadb|postgres|postgres-text" >&2
        exit 2
        ;;
esac

# Runs a command in a fresh maia-cron container (its entrypoint writes the
# configuration first).
# cron_extra holds more "docker run" options for single calls.
cron_extra=()
cron() {
    docker run -i --rm --network "$net" \
        -e MAIA_DB_TYPE="$db_type" -e MAIA_DB_HOST="$db" -e MAIA_DB_PASSWORD="$pass" \
        -e MAIA_BASE_URL="https://mail.example.com/mail/" -e MAIA_BAYES_USER="$bayes_user" \
        -e MAIA_ADMIN_EMAIL="maia@example.com" \
        -e MAIA_REINJECT_HOST="smtp.test" -e MAIA_REINJECT_PORT=2525 \
        "${mail_env[@]}" "${cron_extra[@]}" \
        "$CRON_IMAGE" "$@"
}

# --- first-time setup ----------------------------------------------------------
# db_healthy: has the maia-database container finished setting itself up?
db_healthy() { [ "$(docker inspect -f '{{.State.Health.Status}}' "$db" 2>/dev/null)" = "healthy" ]; }
wait_for_db() {
    for attempt in $(seq 1 90); do
        if db_healthy; then return 0; fi
        if [ "$(docker inspect -f '{{.State.Running}}' "$db" 2>/dev/null)" != "true" ]; then return 1; fi
        sleep 2
    done
    return 1
}

if [ "$kind" = maia-database ]; then
    note "first start of maia-database on an empty volume"
    if wait_for_db; then
        ok "maia-database set itself up and reports healthy"
    else
        fail "maia-database did not become healthy"
        docker logs "$db" 2>&1 | tail -n 40
        exit 1
    fi
    docker logs "$db" 2>&1 | grep -e 'maia-database:' -e 'maia-db-init:' | sed 's/^/     /'
else
    # The database server was started a moment ago: maia-db-init has to wait for it.
    note "first-time setup (maia-db-init) on an empty $kind database"
    # A server that has stopped since: its own output says why, and nothing
    # after this can run.
    stopped_db_server() {
        [ "$(docker inspect -f '{{.State.Running}}' "$db" 2>/dev/null)" != true ] || return 0
        fail "the database server ($kind) stopped; its output:"
        docker logs "$db" 2>&1 | tail -n 40 | sed 's/^/     /'
        exit 1
    }
    if [ "$kind" = postgres-text ]; then
        # Maia's tables in a schema named after the database user, which
        # PostgreSQL's search path looks in before public.
        for attempt in $(seq 1 30); do echo 'SELECT 1;' | sql >/dev/null 2>&1 && break; sleep 2; done
        if echo 'CREATE SCHEMA maia;' | sql; then
            ok "a schema named maia, after the database user, for Maia's tables"
        else
            fail "the schema maia could not be made"
            stopped_db_server
        fi
    fi
    cron_extra=(-e MAIA_MAIL_DOMAIN=First.Example)
    if cron maia-db-init </dev/null; then ok "maia-db-init"; else fail "maia-db-init"; stopped_db_server; fi
    cron_extra=()
fi

tables=$(echo "$table_count" | sql | tr -d '[:space:]')
if [ "${tables:-0}" -ge 28 ]; then ok "schema loaded ($tables tables)"; else fail "schema: only ${tables:-0} tables"; fi

# The older layout: in a PostgreSQL database made before the schema had bytea
# for them, the mail, its sender, its recipients and the addresses are text.
# The tests run against that until the database is upgraded, further on.
# The stored mail as bytes, for the checks that look into it.
pg_contents_bytes=contents
# The five columns, as (table, column) pairs for SQL.
pg_layout_columns="('users','email'), ('mailaddr','email'), ('maia_mail','sender_email'),
                   ('maia_mail','envelope_to'), ('maia_mail','contents')"
# pg_layout_count TYPE: how many of the five are of that type, in schema maia.
pg_layout_count() {
    echo "SELECT COUNT(*) FROM information_schema.columns WHERE table_schema = 'maia'
          AND (table_name, column_name) IN ($pg_layout_columns) AND data_type = '$1';" | sql | tr -d '[:space:]'
}
if [ "$kind" = postgres-text ]; then
    pg_contents_bytes="convert_to(contents, 'UTF8')"
    if echo "ALTER TABLE users ALTER COLUMN email TYPE text USING encode(email, 'escape');
             ALTER TABLE mailaddr ALTER COLUMN email TYPE text USING encode(email, 'escape');
             ALTER TABLE maia_mail ALTER COLUMN contents TYPE text USING encode(contents, 'escape'),
                                  ALTER COLUMN sender_email TYPE text USING encode(sender_email, 'escape'),
                                  ALTER COLUMN envelope_to TYPE text USING encode(envelope_to, 'escape');" | sql \
            && [ "$(pg_layout_count text)" = 5 ]; then
        ok "users.email, mailaddr.email and maia_mail's contents, sender_email and envelope_to are text, as in the older layout"
    else
        fail "the older layout's columns could not be made text"
    fi
fi

row=$(echo "SELECT admin_email, reminder_login_url, smtp_server, smtp_port FROM maia_config WHERE id = 0;" \
    | sql | tr -s '[:space:]' ' ' | sed 's/ $//')
want="maia@example.com https://mail.example.com/mail/login.php smtp.test 2525"
if [ "$row" = "$want" ]; then ok "starting values were written"; else fail "starting values: got '$row'"; fi

# --- filtering from the first message -------------------------------------------
policy_columns="virus_lover, spam_lover, banned_files_lover, bad_header_lover,
    bypass_virus_checks, bypass_spam_checks, bypass_banned_checks, bypass_header_checks,
    discard_viruses, discard_spam, discard_banned_files, discard_bad_headers,
    spam_modifies_subj, spam_tag_level, spam_tag2_level, spam_kill_level"
# One line, and whole numbers without the ".000" PostgreSQL prints for them.
one_line() { tr -s '[:space:]' ' ' | sed -E -e 's/^ //' -e 's/ $//' -e 's/([0-9])\.0+( |$)/\1\2/g'; }
row=$(echo "SELECT $policy_columns FROM policy WHERE policy_name = 'Default';" | sql | one_line)
if [ "$row" = "N N Y Y N N Y Y N N N N N 1 5 5" ]; then
    ok "the default policy filters: spam and viruses quarantined, headers from 1, spam from 5, the other two checks off"
else
    fail "the default policy after the first setup: '$row'"
fi
# domain_shape NAME: everything Maia keeps for a domain, with the name itself
# left out, on one line.
domain_shape() {
    echo "SELECT d.enable_user_autocreation, d.transport, d.reminders, d.charts, d.language, d.charset,
                 CASE WHEN d.routing_domain = '$1' THEN 'routing-ok' ELSE 'routing-wrong' END,
                 u.priority,
                 CASE WHEN p.policy_name = d.domain THEN 'policy-named' ELSE 'policy-not-named' END,
                 $(echo "$policy_columns" | sed 's/\([a-z0-9_][a-z0-9_]*\)/p.\1/g'),
                 mu.user_level, mu.reminders, mu.charts, mu.language, mu.charset, mu.auto_whitelist,
                 mu.items_per_page, mu.theme_id, mu.quarantine_digest_interval,
                 mu.truncate_subject, mu.truncate_email,
                 CASE WHEN u.maia_user_id = mu.id AND mu.primary_email_id = u.id AND u.maia_domain_id = d.id
                      THEN 'linked' ELSE 'not-linked' END
            FROM maia_domains d
            JOIN users u ON u.email = '@$1'
            JOIN policy p ON p.id = u.policy_id
            JOIN maia_users mu ON mu.user_name = d.domain
           WHERE d.domain = '@$1';" | sql | one_line
}
first_shape=$(domain_shape first.example)
case "$first_shape" in
    *" : "*"routing-ok 2 policy-named N N Y Y N N Y Y N N N N N 1 5 5 "*" linked")
        ok "MAIA_MAIL_DOMAIN was added as the first domain, in lower case, with a copy of that policy" ;;
    *) fail "the first domain after the setup: '$first_shape'" ;;
esac
row=$(echo "SELECT (SELECT discard_ham FROM maia_users WHERE user_name = '@first.example'),
                   (SELECT discard_ham FROM maia_users WHERE user_name = '@.');" | sql | one_line)
case "$row" in
    "Y Y" | "N N") ok "its default account keeps or discards clean mail as the system default does" ;;
    *) fail "discard_ham of the first domain and of the system default: '$row'" ;;
esac
# The largest message maiad takes, as the Maia source's schema sets it, and
# what the mail server here takes unless told otherwise (MAIA_MESSAGE_SIZE_LIMIT).
row=$(echo "SELECT size_limit FROM maia_config WHERE id = 0;" | sql | tr -d '[:space:]')
if [ "$db_type" = mysql ]; then size_schema=maia-mysql.sql; else size_schema=maia-pgsql.sql; fi
if docker run --rm --entrypoint grep "$CRON_IMAGE" -q -F '26214400' "/usr/share/maia/schema/$size_schema"; then
    if [ "$row" = 26214400 ]; then
        ok "a new database's maiad takes messages of up to 25 MB (maia_config.size_limit)"
    else
        fail "a new database's maia_config.size_limit is '$row', not 26214400"
    fi
else
    skipped "this Maia source's schema does not set the 25 MB message size limit"
fi

if [ "$kind" = maia-database ]; then
    # MAIA_START_FILTERING=0: a second, throw-away database that must start
    # as upstream's schema leaves it.
    docker run -d --name "$db2" --network "$net" -e MAIA_DB_PASSWORD="$pass" \
        -e MAIA_START_FILTERING=0 -e MAIA_MAIL_DOMAIN=first.example "$DATABASE_IMAGE" >/dev/null
    db2_healthy() { [ "$(docker inspect -f '{{.State.Health.Status}}' "$db2" 2>/dev/null)" = "healthy" ]; }
    for attempt in $(seq 1 90); do
        if db2_healthy; then break; fi
        sleep 2
    done
    row=$(echo "SELECT $policy_columns, (SELECT COUNT(*) FROM maia_domains), (SELECT COUNT(*) FROM policy)
                  FROM policy WHERE policy_name = 'Default';" \
          | docker exec -i "$db2" mariadb --batch --skip-column-names maia 2>&1 | one_line)
    if [ "$row" = "Y Y Y Y Y Y Y Y N N N N N 999 999 999 1 1" ]; then
        ok "with MAIA_START_FILTERING=0 a new database starts as upstream's: nothing filtered, no domain"
    else
        fail "MAIA_START_FILTERING=0: got '$row'"
        docker logs "$db2" 2>&1 | tail -n 10
    fi

    # Backup and restore, as docs/production.md has them: a dump of the first
    # database, loaded into this other one, must bring everything across.
    counts="SELECT (SELECT COUNT(*) FROM maia_domains), (SELECT COUNT(*) FROM policy), (SELECT COUNT(*) FROM users),
                   (SELECT spam_kill_level FROM policy WHERE policy_name = 'Default'),
                   (SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'maia');"
    sql2() { docker exec -i "$db2" mariadb --batch --skip-column-names maia; }
    before=$(echo "$counts" | sql2 | one_line)
    dump=$(mktemp)
    if docker exec "$db" mariadb-dump --single-transaction maia >"$dump" && [ -s "$dump" ] && sql2 <"$dump"; then
        want=$(echo "$counts" | sql | one_line)
        got=$(echo "$counts" | sql2 | one_line)
        if [ "$got" = "$want" ] && [ "$got" != "$before" ]; then
            ok "a dump of the database, loaded into another maia-database, brings everything across ($got)"
        else
            fail "after loading the dump the other database holds '$got', the first '$want' (before: '$before')"
        fi
    else
        fail "mariadb-dump, or loading its dump into another maia-database, failed"
    fi
    rm -f "$dump"
    docker rm -f -v "$db2" >/dev/null 2>&1 || true

    # The database's root account logs in through the server's socket file
    # only: over the network it is refused, with or without a password.
    note "maia-database: no root login over the network"
    for how in "no password" "the maia password"; do
        try=()
        if [ "$how" = "the maia password" ]; then try=("-p$pass"); fi
        if docker run --rm --network "$net" --entrypoint mariadb "$DATABASE_IMAGE" \
               -h "$db" -u root "${try[@]}" -e 'SELECT 1' >/dev/null 2>&1; then
            fail "root logged in to the database over the network ($how)"
        else
            ok "root over the network is refused ($how)"
        fi
    done
    if docker run --rm --network "$net" --entrypoint mariadb "$DATABASE_IMAGE" \
           -h "$db" -u maia "-p$pass" -e 'SELECT 1' maia >/dev/null 2>&1; then
        ok "while the maia account logs in over the network with its password"
    else
        fail "the maia account cannot log in over the network"
    fi
fi

# --- the example password ------------------------------------------------------
# change-this-password, from .env.example, is refused by every container: by
# the database before it sets the account to it, by the others before they
# connect, and by the Perl settings reader that scripts run by hand use.
note "the example password from .env.example is refused"
placeholder=(-e MAIA_DB_PASSWORD=change-this-password -e MAIA_DB_HOST=nowhere.invalid)
refused() {
    local what=$1 out status=0
    shift
    out=$(timeout 60 docker run --rm "${placeholder[@]}" "$@" 2>&1) || status=$?
    if [ "$status" != 0 ] && grep -q "still change-this-password" <<<"$out" && grep -q "maia-setup" <<<"$out"; then
        ok "$what stops with the example password and names ./maia-setup"
    else
        fail "$what with the example password: exit $status, '$(tail -n 3 <<<"$out")'"
    fi
}
if [ "$kind" = maia-database ]; then refused maia-database "$DATABASE_IMAGE"; fi
refused maia-cron "$CRON_IMAGE"
refused maia-web "$WEB_IMAGE"
refused maia-scan "$SCAN_IMAGE"
refused maia-mx -e MAIA_DELIVER_HOST=mail.example.com "$MX_IMAGE"
refused "maia-cron's Perl settings reader" --entrypoint perl "$CRON_IMAGE" \
    -I/usr/local/lib/maia -MMaiaDocker=db_settings -e 'db_settings()'

if [ "$kind" = maia-database ]; then
    # Rule names come from the mail filter here; that is checked further down.
    # A restart must find the schema in place and leave it alone.
    echo "INSERT INTO maia_languages (language_name, abbreviation, installed) VALUES ('Test marker', 'zz', 'N');" | sql
    marker="SELECT COUNT(*) FROM maia_languages WHERE abbreviation = 'zz';"
    docker restart "$db" >/dev/null
    if wait_for_db && [ "$(echo "$marker" | sql | tr -d '[:space:]')" = 1 ] \
            && grep -q 'nothing to do' <<<"$(docker logs "$db" 2>&1)"; then
        ok "a restart keeps the data and changes nothing"
    else
        fail "after a restart the database is not as it was"
        docker logs "$db" 2>&1 | tail -n 20
    fi

    # A new container on the same volume, as after an update of the image, with
    # a different password: the data stays and the account takes the new password.
    login() { docker exec -e MYSQL_PWD="$1" "$db" mariadb --protocol=tcp --skip-ssl-verify-server-cert -h 127.0.0.1 -u maia maia -e 'SELECT 1' >/dev/null 2>&1; }
    docker rm -f "$db" >/dev/null
    start_database "$pass-changed"
    if wait_for_db && [ "$(echo "$marker" | sql | tr -d '[:space:]')" = 1 ]; then
        ok "a new container on the same volume keeps the data"
    else
        fail "a new container on the same volume lost the data"
        docker logs "$db" 2>&1 | tail -n 20
    fi
    if login "$pass-changed" && ! login "$pass"; then
        ok "the account takes a changed MAIA_DB_PASSWORD"
    else
        fail "the account did not take the changed password"
    fi
    docker rm -f "$db" >/dev/null
    start_database "$pass"
    wait_for_db || fail "maia-database did not come back with the original password"
    echo "DELETE FROM maia_languages WHERE abbreviation = 'zz';" | sql
else
    rules=$(echo "SELECT COUNT(*) FROM maia_sa_rules;" | sql | tr -d '[:space:]')
    if [ "${rules:-0}" -gt 0 ]; then ok "SpamAssassin rule names loaded ($rules)"; else fail "no SpamAssassin rule names were loaded"; fi

    if again=$(cron maia-db-init </dev/null 2>&1) && grep -q 'nothing to do' <<<"$again"; then
        ok "a second maia-db-init changes nothing"
    else
        fail "a second maia-db-init should report nothing to do"
        echo "$again" | tail -n 5
    fi
fi

# --- maia-web ------------------------------------------------------------------
note "starting maia-web at /mail and /hosted-mail"
# The password reaches this container as a file, the way a Docker secret would.
secret=$(mktemp)
printf '%s\n' "$pass" >"$secret"
docker run -d --name "$web" --network "$net" -p 127.0.0.1::80 -p 127.0.0.1::443 \
    -e MAIA_DB_TYPE="$db_type" -e MAIA_DB_HOST="$db" \
    -v "$secret:/run/secrets/maia-db-password:ro" \
    -e MAIA_DB_PASSWORD_FILE=/run/secrets/maia-db-password \
    -e MAIA_URL_PATH=/mail -e MAIA_EXTRA_PATHS=/hosted-mail \
    -e MAIA_DEFAULT_LANGUAGE=en -e MAIA_INSTANCE_HOSTED_MAIL_DEFAULT_LANGUAGE=de \
    -e MAIA_INSTANCE_HOSTED_MAIL_INTERNAL_LOGIN=email \
    -e MAIA_ADMIN_TOOLS=1 \
    "${mail_env[@]}" \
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
    # And what each asks for, where Maia keeps the passwords: a name unless
    # MAIA_INTERNAL_LOGIN says the address, here for one path.
    if ! docker exec "$web" grep -q 'auth_internal_login' /var/www/maia/config.php.dist; then
        skipped "this Maia source's login page has no \$auth_internal_login"
        continue
    fi
    case "$path" in
        mail) want="Username:" ;;
        *) want="E-Mail-Adresse:" ;;
    esac
    if grep -q "$want" <<<"$page"; then
        ok "/$path asks for \"$want\" (MAIA_INTERNAL_LOGIN)"
    else
        fail "/$path should ask for \"$want\" (MAIA_INTERNAL_LOGIN)"
    fi
done

# --- the same site over HTTPS, straight from maia-web -------------------------------
tls_port=$(docker port "$web" 443/tcp | head -n 1 | sed 's/.*://')
tls_base="https://127.0.0.1:$tls_port"
if page=$(curl -ksS "$tls_base/mail/login.php") && grep -q 'id="loginform"' <<<"$page"; then
    ok "port 443 serves the login form over HTTPS"
else
    fail "no login form over HTTPS on port 443"
    docker logs "$web" 2>&1 | grep -i -e 'https' -e 'certificate' -e 'ssl' | tail -n 8
fi
got=$(curl -ks -o /dev/null -w '%{http_code} %{redirect_url}' "$tls_base/")
case "$got" in
    30?\ "$tls_base/mail/") ok "over HTTPS, / redirects to /mail/ on the same port, still HTTPS" ;;
    *) fail "over HTTPS / should redirect to $tls_base/mail/, got: $got" ;;
esac
# Maia marks its session cookie "Secure" when PHP sees the request as HTTPS.
# A page that needs a login starts the session (and sends the visitor on to
# the login page).
session_cookie() { curl -ksS -o /dev/null -D - "$@" | tr -d '\r' | grep -i '^set-cookie:' || true; }
secure_cookie() { grep -qi '; *secure' <<<"$(session_cookie "$@")"; }
if [ -z "$(session_cookie "$base/mail/welcome.php")" ]; then
    fail "welcome.php, asked for without a login, sets no session cookie to look at"
fi
if secure_cookie "$tls_base/mail/welcome.php"; then
    ok "over HTTPS the session cookie is marked Secure"
else
    fail "over HTTPS the session cookie is not marked Secure"
fi
if secure_cookie "$base/mail/welcome.php"; then
    fail "over plain HTTP the session cookie is marked Secure"
elif secure_cookie -H 'X-Forwarded-Proto: https' "$base/mail/welcome.php"; then
    ok "over plain HTTP it is not, unless a reverse proxy says the visitor came by HTTPS"
else
    fail "behind a reverse proxy (X-Forwarded-Proto: https) the session cookie is not marked Secure"
fi
served=$(openssl s_client -connect "127.0.0.1:$tls_port" </dev/null 2>/dev/null | openssl x509 -noout -fingerprint -sha256 2>/dev/null | sed 's/^[^=]*=//') || true
web_log=$(docker logs "$web" 2>&1)
if [ -n "$served" ] && grep -q -F "$served" <<<"$web_log"; then
    ok "the certificate is self-signed, and the log has the fingerprint a browser would show"
else
    fail "the served certificate's fingerprint ($served) is not in the log"
fi
if grep -q 'will be a different one after the container is re-created' <<<"$web_log"; then
    ok "without a folder to keep it in, the log says the certificate will not last"
else
    fail "a maia-web without its folder does not say that the certificate is temporary"
fi

if [ "$kind" = maia-database ]; then
    # With the folder (/opt/maia/web on a real host): the certificate is kept
    # there, and a certificate of your own in it is used.
    web_own=$(mktemp -d)
    chmod 0755 "$web_own"
    start_web2() {
        docker rm -f -v "$web2" >/dev/null 2>&1 || true
        docker run -d --name "$web2" --network "$net" \
            -e MAIA_DB_TYPE="$db_type" -e MAIA_DB_HOST="$db" -e MAIA_DB_PASSWORD="$pass" \
            -e MAIA_DIR=/opt/maia -e MAIA_BASE_URL=https://mailcp.example.com/maia \
            -v "$web_own:/etc/maia/web" "${mail_env[@]}" "$WEB_IMAGE" >/dev/null
        for attempt in $(seq 1 30); do
            if docker exec "$web2" maia-web-healthcheck 2>/dev/null; then return 0; fi
            sleep 1
        done
        return 1
    }
    # served2 FIELD: that field of the certificate web2 serves on port 443.
    served2() {
        docker exec "$web2" sh -c "openssl s_client -connect 127.0.0.1:443 </dev/null 2>/dev/null | openssl x509 -noout -$1" 2>/dev/null \
            | sed 's/^[^=]*=//' || true
    }
    in_folder() { docker run --rm -v "$web_own:/own" "$PYTHON_IMAGE" sh -c "$1"; }

    start_web2 || fail "a second maia-web, with its folder, did not start"
    first_print=$(served2 "fingerprint -sha256")
    names=$(docker exec "$web2" sh -c "openssl s_client -connect 127.0.0.1:443 </dev/null 2>/dev/null | openssl x509 -noout -ext subjectAltName" 2>/dev/null | tr -d '\n') || true
    if [ -n "$first_print" ] && in_folder "$stat_fns"'test -s /own/self-signed.pem && test -s /own/self-signed.key && [ "$(mode_of /own/self-signed.key)" = 600 ]' \
            && grep -q 'new file /opt/maia/web/self-signed.pem' <<<"$(docker logs "$web2" 2>&1)"; then
        ok "with the folder, the self-signed certificate and its key (mode 600) are kept there, and the log names them"
    else
        fail "the self-signed certificate was not kept in the web folder"
        docker logs "$web2" 2>&1 | grep 'maia:' | tail -n 8
    fi
    case "$names" in
        *DNS:mailcp.example.com*) ok "it carries the name from MAIA_BASE_URL" ;;
        *) fail "the self-signed certificate's names: '$names'" ;;
    esac
    start_web2 || fail "the second maia-web did not start again"
    if [ -n "$first_print" ] && [ "$(served2 "fingerprint -sha256")" = "$first_print" ]; then
        ok "a new container on the same folder serves the same certificate"
    else
        fail "a new container made a new certificate: $(served2 "fingerprint -sha256") in place of $first_print"
    fi

    cp "$certs/server.crt" "$web_own/fullchain.pem"
    cp "$certs/server.key" "$web_own/privkey.pem"
    chmod 0600 "$web_own/privkey.pem"
    real_print=$(openssl x509 -in "$certs/server.crt" -noout -fingerprint -sha256 | sed 's/^[^=]*=//')
    docker restart "$web2" >/dev/null
    for attempt in $(seq 1 30); do docker exec "$web2" maia-web-healthcheck 2>/dev/null && break; sleep 1; done
    if [ "$(served2 "fingerprint -sha256")" = "$real_print" ] \
            && grep -q 'HTTPS with your certificate, /opt/maia/web/fullchain.pem' <<<"$(docker logs "$web2" 2>&1)"; then
        ok "fullchain.pem and privkey.pem in the folder are served after a restart, and the log says so"
    else
        fail "the certificate from the folder is not the one served"
        docker logs "$web2" 2>&1 | grep 'maia:' | tail -n 6
    fi

    # A key that does not belong to the certificate: HTTPS and the rest of the
    # site must go on, with the self-signed certificate and a clear message.
    cp "$certs/ca.key" "$web_own/privkey.pem"
    docker restart "$web2" >/dev/null
    for attempt in $(seq 1 30); do docker exec "$web2" maia-web-healthcheck 2>/dev/null && break; sleep 1; done
    if [ "$(served2 "fingerprint -sha256")" = "$first_print" ] \
            && grep -q 'are not a certificate and its' <<<"$(docker logs "$web2" 2>&1)"; then
        ok "with a key that does not fit, the self-signed certificate is served again and the log says why"
    else
        fail "a mismatched key: served $(served2 "fingerprint -sha256"), self-signed is $first_print"
        docker logs "$web2" 2>&1 | grep 'maia:' | tail -n 6
    fi
    docker rm -f -v "$web2" >/dev/null 2>&1 || true
fi

# (a template of the redesigned pages, or of the old ones in a source without them)
login_tpl=themes/common/templates/login.tpl
docker exec "$web" test -e "/var/www/maia/$login_tpl" || login_tpl=themes/ocean_surf/templates/login.tpl
for denied in config.php.dist "$login_tpl" locale/en/smtp.php; do
    got=$(status "$base/mail/$denied")
    case "$got" in
        403*) ok "/mail/$denied is not served" ;;
        *) fail "/mail/$denied should be refused, got: $got" ;;
    esac
done

text="" rows=""
if page=$(curl -fsS "$base/mail/admin/configtest.php"); then
    text=$(printf '%s\n' "$page" | sed -e 's/<\/tr>/\n/g' | sed -e 's/<[^>]*>/ /g' -e 's/[[:space:]]\+/ /g')
    # One line per row of the page's table: " NAME STATUS : what it found".
    rows=$(printf '%s\n' "$page" | tr '\n' ' ' | awk '{ gsub(/<tr/, "\n<tr"); gsub(/<[^>]*>/, " "); gsub(/[ \t]+/, " "); print }')
    failed_rows=$(grep 'FAILED' <<<"$rows" || true)
    if [ -n "$failed_rows" ]; then
        sed 's/^/       /' <<<"$failed_rows"
        fail "admin/configtest.php reports failures (above)"
    else
        ok "admin/configtest.php reports no failures"
    fi
    # PHP's mcrypt extension, which decrypts mail stored encrypted
    if grep -q -i 'mcrypt [a-z ]*version [0-9]' <<<"$text"; then
        ok "admin/configtest.php finds PHP's mcrypt extension"
    else
        fail "admin/configtest.php does not find PHP's mcrypt extension"
        grep -i -o 'mcrypt.\{0,120\}' <<<"$text" | head -n 2
    fi
else
    fail "admin/configtest.php could not be fetched"
fi

# The PEAR modules Maia loads: installed by Composer from the lock file in
# Maia's source (files/composer), with no PEAR installer in the image.
if modules=$(docker exec "$web" maia-web-modules 2>&1); then
    ok "maia-web-modules: the image has the modules of its lock file, and every file Maia loads is found"
    grep '^module ' <<<"$modules" | sed 's/^/       /'
else
    sed 's/^/       /' <<<"$modules"
    fail "maia-web-modules reports a problem with the PEAR modules (above)"
fi
# Nothing of PHP's settings loads them: Maia does, in core.php.
prepend=$(docker exec "$web" php -r 'echo ini_get("auto_prepend_file");' 2>&1)
if [ -z "$prepend" ]; then
    ok "PHP's auto_prepend_file is not set: Maia loads the modules itself"
else
    fail "PHP's auto_prepend_file is set: $prepend"
fi
if docker exec "$web" sh -c 'command -v pear || command -v pecl' >/dev/null 2>&1; then
    fail "the image has a PEAR installer: $(docker exec "$web" sh -c 'command -v pear; command -v pecl' | tr '\n' ' ')"
else
    ok "the image has no PEAR installer (pear, pecl)"
fi
# Under Apache: the page says where it finds the modules, and names versions
# that only Composer's loader knows.
log_version=$(awk '$1 == "module" && $2 == "pear/log" { print $3 }' <<<"$modules")
if grep -q '^ *PEAR modules from OK : Composer, in /usr/share/maia/vendor *$' <<<"$rows" \
        && [ -n "$log_version" ] && grep -q "^ *PEAR::Log OK : $log_version *\$" <<<"$rows"; then
    ok "admin/configtest.php, run by Apache, finds the modules in Composer's folder and names PEAR Log $log_version and the others' versions"
    grep '^ *PEAR' <<<"$rows" | sed 's/^/       /'
else
    grep '^ *PEAR' <<<"$rows" | sed 's/^/       /'
    fail "admin/configtest.php, run by Apache, does not find the modules in /usr/share/maia/vendor, or does not name PEAR Log ${log_version:-(version unknown)}"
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
admin=admin@example.com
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
# The virus and rule charts are drawn with GD. They used PEAR's Image_Graph,
# which no current install has, and ended in a fatal error (the web log is
# checked for those below). Sources from before the change skip this.
if docker exec "$web" test -f /var/www/maia/chart_bars.php; then
    sql <<'SQL'
INSERT INTO maia_viruses (virus_name, count) VALUES ('Maia.Test.Chart-Virus', 2);
INSERT INTO maia_sa_rules (rule_name, rule_count) VALUES ('MAIA_TEST_CHART_RULE', 3);
SQL
    for chart in chart_virus.php chart_rules.php; do
        for size in '?thumb=1' ''; do
            png=$(mktemp)
            got=$(curl -s -o "$png" -w '%{http_code} %{content_type}' -b "$jar" "$base/hosted-mail/$chart$size" || true)
            if [ "$got" = "200 image/png" ] && [ "$(head -c 8 "$png" | od -An -tx1 | tr -d ' \n')" = 89504e470d0a1a0a ]; then
                ok "$chart$size is a PNG drawn with GD"
            else
                fail "$chart$size answered '$got' and not a PNG"
                head -c 400 "$png" | tr -d '\r' | sed 's/^/       /'
            fi
            rm -f "$png"
        done
    done
    sql <<'SQL'
DELETE FROM maia_viruses WHERE virus_name = 'Maia.Test.Chart-Virus';
DELETE FROM maia_sa_rules WHERE rule_name = 'MAIA_TEST_CHART_RULE';
SQL
    # The statistics chart: the administrator's own, and an account with
    # no statistics at all, which draws the "nothing yet" text from the
    # language files (it was a fixed Dutch sentence).
    for query in '?thumb=1' '?id=999999'; do
        png=$(mktemp)
        got=$(curl -s -o "$png" -w '%{http_code} %{content_type}' -b "$jar" "$base/hosted-mail/chart_stats.php$query" || true)
        if [ "$got" = "200 image/png" ] && [ "$(head -c 8 "$png" | od -An -tx1 | tr -d ' \n')" = 89504e470d0a1a0a ]; then
            ok "chart_stats.php$query is a PNG"
        else
            fail "chart_stats.php$query answered '$got' and not a PNG"
            head -c 400 "$png" | tr -d '\r' | sed 's/^/       /'
        fi
        rm -f "$png"
    done
else
    skipped "this Maia source draws the virus and rule charts with PEAR's Image_Graph"
fi
rm -f "$jar"
if docker exec "$web" maia-create-admin second@example.com >/dev/null 2>&1; then
    fail "a second maia-create-admin should be refused"
else
    ok "a second maia-create-admin is refused"
fi

# The public statistics page (public.php) is off unless config.php enables
# it, and draws without PHP warnings when it is. It is turned on in the copy
# of config.local.php that maia-web reads on every request, and that copy is
# put back as it was afterwards. Sources from before the change skip this.
if docker exec "$web" grep -q 'enable_public_stats' /var/www/maia/public.php 2>/dev/null; then
    got=$(curl -s --max-time 60 -o /dev/null -w '%{http_code}' "$base/hosted-mail/public.php" || true)
    if [ "$got" = 404 ]; then
        ok "public.php answers 404 while config.php does not enable it"
    else
        fail "public.php answered HTTP $got with \$enable_public_stats not set"
    fi
    local_conf=/var/lib/maia/config.local.php
    had_local=$(docker exec "$web" sh -c "if [ -e $local_conf ]; then echo yes; fi")
    if [ "$had_local" = yes ]; then
        docker exec "$web" cp -p "$local_conf" "$local_conf.public-test"
        docker exec "$web" sh -c "printf '\n<?php \$enable_public_stats = true;\n' >>$local_conf"
    else
        docker exec "$web" sh -c "printf '<?php\n\$enable_public_stats = true;\n' >$local_conf && chmod 0644 $local_conf"
    fi
    # The page is in the instance's default language (German for
    # /hosted-mail in these tests): its heading comes from that language.
    site_lang=$(docker exec "$web" sh -c 'printf %s "${MAIA_INSTANCE_HOSTED_MAIL_DEFAULT_LANGUAGE:-${MAIA_DEFAULT_LANGUAGE:-en}}"' 2>/dev/null || true)
    heading=$(docker exec "$web" php -r '$lang = array(); include "/var/www/maia/locale/'"${site_lang:-en}"'/display.php"; echo $lang["header_systemwide"];' 2>/dev/null || true)
    since=$(date -u +%Y-%m-%dT%H:%M:%S)
    sleep 1
    # (a time limit: a page that never answers fails here, not at the job's)
    page=$(curl -s --max-time 60 -w '\n%{http_code}' "$base/hosted-mail/public.php" || true)
    sleep 1
    php_lines=$(docker logs --since "$since" "$web" 2>&1 | grep -E 'PHP (Fatal|Parse|Warning|Notice|Deprecated)' || true)
    if [ "$(tail -n 1 <<<"$page")" = 200 ] && [ -n "$heading" ] && grep -qF "$heading" <<<"$page" && ! grep -q 'list-cache.php' <<<"$page" \
            && [ -z "$php_lines" ]; then
        ok "with \$enable_public_stats = true, public.php shows the statistics of all users ('$heading'), with no links into mail lists and no PHP warnings"
    else
        fail "public.php with \$enable_public_stats = true: HTTP $(tail -n 1 <<<"$page"), heading '$heading' ($site_lang) found $(grep -cF "${heading:-no heading}" <<<"$page") times, $(grep -c 'list-cache.php' <<<"$page") links into mail lists, $(grep -c . <<<"$php_lines") PHP log lines"
        head -n 10 <<<"$php_lines" | sed 's/^/       /'
        sed 's/<[^>]*>/ /g' <<<"$page" | tr -s ' \t' ' ' | grep -v '^ *$' | head -n 15 | sed 's/^/       /'
    fi
    if [ "$had_local" = yes ]; then
        docker exec "$web" mv "$local_conf.public-test" "$local_conf"
    else
        docker exec "$web" rm -f "$local_conf"
    fi
else
    skipped "this Maia source shows public.php to anyone, with no setting"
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

# The login's cookie, which the pages send again and again: out of reach of a
# script in a page (HttpOnly) every time, and dropped at the logout by a line
# with the folder that it came with, or the browser would keep it.
if ! docker exec "$web" grep -q 'function login_cookie(' /var/www/maia/core.php; then
    skipped "this Maia source does not mark the login's cookie HttpOnly on every page"
else
    cookie_jar=$(mktemp)
    curl -s -o /dev/null -c "$cookie_jar" -b "$cookie_jar" -d "username=$admin" --data-urlencode "pwd=$admin_pw" -d 'super=' -d 'offset=0' \
        -d 'charset=UTF-8' -d 'submit=Login' "$base/hosted-mail/xlogin.php" || true
    cookie_page=$(session_cookie -b "$cookie_jar" -c "$cookie_jar" "$base/hosted-mail/welcome.php")
    cookie_out=$(session_cookie -b "$cookie_jar" -c "$cookie_jar" "$base/hosted-mail/logout.php")
    cookie_path() { sed -n 's/.*; *[Pp]ath=\([^;]*\).*/\1/p' <<<"$1" | sort -u; }
    if [ -n "$cookie_page" ] && ! grep -v -i -q '; *httponly' <<<"$cookie_page"; then
        ok "the login's cookie is marked HttpOnly on a page after the login"
    else
        fail "the login's cookie on a page after the login: ${cookie_page:-none}"
    fi
    if grep -q -i -e 'max-age=0' -e '=deleted' <<<"$cookie_out" && [ -n "$(cookie_path "$cookie_page")" ] \
            && [ "$(cookie_path "$(grep -i -e 'max-age=0' -e '=deleted' <<<"$cookie_out")")" = "$(cookie_path "$cookie_page")" ]; then
        ok "the logout has the browser drop it, by the same folder ($(cookie_path "$cookie_page"))"
    else
        fail "the logout's cookie: ${cookie_out:-none}; a page's: ${cookie_page:-none}"
    fi
    rm -f "$cookie_jar"
fi

# The Welcome page in every language, as the first administrator: no PHP
# warnings or errors in maia-web's log for those requests. The Japanese
# strings filled in an unset $user_name when they were loaded, two warnings
# on every Welcome page. Sources that still have those strings skip this.
if docker exec "$web" grep -q 'blocked_prefix.*user_name' /var/www/maia/locale/ja/welcome.php 2>/dev/null; then
    skipped "this Maia source's Japanese Welcome strings fill in an unset \$user_name"
else
    since=$(date -u +%Y-%m-%dT%H:%M:%S)
    sleep 1
    languages=$(docker exec "$web" sh -c 'cd /var/www/maia/locale && for d in */; do [ -f "$d/welcome.php" ] && echo "${d%/}"; done')
    shown=0
    for language in $languages; do
        ljar=$(mktemp)
        curl -s -o /dev/null -c "$ljar" -b "$ljar" \
            -d "username=$admin" --data-urlencode "pwd=$admin_pw" -d 'super=' -d 'offset=0' \
            -d "language=$language" -d 'charset=UTF-8' -d 'submit=Login' "$base/hosted-mail/xlogin.php" || true
        if [ "$(curl -s -o /dev/null -w '%{http_code}' -b "$ljar" "$base/hosted-mail/welcome.php" || true)" = 200 ]; then
            shown=$((shown + 1))
        fi
        rm -f "$ljar"
    done
    sleep 1
    php_lines=$(docker logs --since "$since" "$web" 2>&1 | grep -E 'PHP (Fatal|Parse|Warning|Notice|Deprecated)' || true)
    count=$(wc -w <<<"$languages")
    if [ "$count" -gt 1 ] && [ "$shown" = "$count" ] && [ -z "$php_lines" ]; then
        ok "the Welcome page in all $count languages, with no PHP warnings or errors"
    else
        fail "the Welcome page in $count languages: $shown shown, $(grep -c . <<<"$php_lines") PHP log lines"
        head -n 10 <<<"$php_lines" | sed 's/^/       /'
    fi
fi

# --- outgoing mail from the web interface ------------------------------------------
# maia-mail-check sends through the same smtp_send() the interface uses.
note "outgoing mail from the web interface"
if docker exec "$web" maia-mail-check --send web-starttls@example.net; then
    ok "maia-mail-check --send (STARTTLS, login)"
else
    fail "maia-mail-check --send (STARTTLS, login)"
fi
if sink_saw web-starttls@example.net starttls '"maia"'; then
    ok "that message arrived encrypted and with the login"
else
    fail "the STARTTLS message did not arrive as expected"
fi

if docker exec -e MAIA_SMTP_SECURITY=ssl -e MAIA_SMTP_PORT=2465 "$web" \
        maia-mail-check --send web-ssl@example.net >/dev/null \
        && sink_saw web-ssl@example.net ssl '"maia"'; then
    ok "SSL with a login works too"
else
    fail "the SSL message did not arrive as expected"
fi

if docker exec "$web" maia-mail-check --send-rescue web-rescue@example.net >/dev/null \
        && sink_saw web-rescue@example.net plain null; then
    ok "rescued mail still goes to the re-injection listener"
else
    fail "the rescue-route message did not arrive at the re-injection listener"
fi

if docker exec -e MAIA_SMTP_PASSWORD=wrong "$web" maia-mail-check --send web-bad@example.net >/dev/null 2>&1; then
    fail "a wrong mail password should be reported"
elif sink_saw web-bad@example.net starttls '"maia"'; then
    fail "mail was accepted with a wrong password"
else
    ok "a wrong mail password is reported and nothing is sent"
fi

# --- an outgoing mail server is required --------------------------------------------
# Without MAIA_SMTP_HOST neither container may start: nothing of Maia's own is
# to be sent through the inbound mail server.
note "MAIA_SMTP_HOST is required"
for image in "$WEB_IMAGE" "$CRON_IMAGE"; do
    if refused=$(timeout 60 docker run --rm --network "$net" \
            -e MAIA_DB_TYPE="$db_type" -e MAIA_DB_HOST="$db" -e MAIA_DB_PASSWORD="$pass" \
            "$image" 2>&1); then
        fail "$image started without MAIA_SMTP_HOST"
    elif grep -q 'MAIA_SMTP_HOST is not set' <<<"$refused"; then
        ok "$image does not start without MAIA_SMTP_HOST, and says why"
    else
        fail "$image stopped without MAIA_SMTP_HOST, but not with the expected explanation:"
        echo "$refused" | tail -n 6
    fi
done

# --- maia-cron -----------------------------------------------------------------
note "running the maintenance scripts"
for job in "stats-snapshot.pl" "expire-quarantine-cache.pl" "process-quarantine.pl --learn" \
           "send-quarantine-digests.pl" "send-quarantine-reminders.pl"; do
    # shellcheck disable=SC2086  # the job's arguments are meant to be split
    if cron maia-cron-run $job </dev/null; then ok "$job"; else fail "$job"; fi
done

note "outgoing mail from the maintenance scripts"
if cron maia-mail-check --send cron-starttls@example.net </dev/null; then
    ok "maia-mail-check --send (STARTTLS, login)"
else
    fail "maia-mail-check --send (STARTTLS, login)"
fi
if sink_saw cron-starttls@example.net starttls '"maia"'; then
    ok "that message arrived encrypted and with the login"
else
    fail "the STARTTLS message did not arrive as expected"
fi

cron_extra=(-e MAIA_SMTP_SECURITY=ssl -e MAIA_SMTP_PORT=2465)
if cron maia-mail-check --send cron-ssl@example.net </dev/null >/dev/null \
        && sink_saw cron-ssl@example.net ssl '"maia"'; then
    ok "SSL with a login works too"
else
    fail "the SSL message did not arrive as expected"
fi
cron_extra=()

# The tokens of the test items: 64 letters and digits, as real ones are. The
# digest script drops a token with anything else in it, and PostgreSQL fills a
# shorter one up with spaces.
item_token=$(printf 'digesttesttoken%049d' 1)
item_token_2=$(printf 'digesttesttoken%049d' 2)

# A real digest: give the administrator one quarantined message and a digest
# interval, then run upstream's script.
sql <<SQL
UPDATE maia_users SET quarantine_digest_interval = 1 WHERE user_name = '$admin';
INSERT INTO maia_mail (received_date, size, sender_email, envelope_to, subject, contents, score)
    VALUES (CURRENT_TIMESTAMP, 100, 'spammer@example.net', '$admin', 'A test message for the digest', 'x', 9.5);
INSERT INTO maia_mail_recipients (mail_id, recipient_id, type, token)
    SELECT MAX(m.id), (SELECT id FROM maia_users WHERE user_name = '$admin'), 'S', '$item_token'
    FROM maia_mail m;
SQL
if cron maia-cron-run send-quarantine-digests.pl </dev/null; then ok "send-quarantine-digests.pl with a digest due"; else fail "send-quarantine-digests.pl with a digest due"; fi
if sink_saw "$admin" starttls '"maia"'; then
    ok "the digest arrived encrypted and with the login"
else
    fail "no digest arrived for $admin"
    docker logs "$sink" 2>&1 | tail -n 8
fi

# What follows depends on the Maia source the images were built from: a digest
# with a plain-text part, and links that ask before they act. An older source
# has neither, and those checks are then left out.
has_text_part=0; has_confirm_page=0
if docker exec "$web" test -f /var/lib/maia/templates/digest-text.tpl; then has_text_part=1; fi
if docker exec "$web" sh -c 'test -f /var/www/maia/themes/common/templates/digest-confirm.tpl || test -f /var/www/maia/themes/ocean_surf/templates/digest-confirm.tpl'; then has_confirm_page=1; fi

# The digest has a plain-text part in front of the HTML one, and the text
# part carries the links.
if [ "$has_text_part" = 1 ]; then
digest_record=$(docker logs "$sink" 2>/dev/null | grep -F "\"to\": [\"$admin\"]" | grep -F 'Quarantine Digest' | tail -n 1)
if grep -q -F '"type": "multipart/alternative"' <<<"$digest_record" && grep -q -F '"parts": ["text/plain", "text/html"]' <<<"$digest_record"; then
    ok "the digest is multipart/alternative: plain text, then HTML"
else
    fail "the digest is not plain text plus HTML"
    echo "       $(cut -c1-600 <<<"$digest_record")"
fi
if grep -q -F 'rescue.php?id=' <<<"$digest_record" && grep -q -F "token=${item_token}&user_token=" <<<"$digest_record" \
        && grep -q -F 'viewer.php?id=' <<<"$digest_record" && grep -q -F 'confirm.php?id=' <<<"$digest_record" && ! grep -q -F 'wblist' <<<"$digest_record"; then
    ok "the text part has the release, view and confirm-all links, whole, and no whitelist link"
else
    fail "the text part of the digest lacks its links"
    echo "       $(cut -c1-1500 <<<"$digest_record")"
fi

else
    skipped "this Maia source sends the digest as HTML only; its plain-text part is not tested"
fi

# The links in that digest. Opening one must change nothing: it shows a page
# with a form, and only the form, sent with the session's form token, acts.
note "links in the digest ask before they act"
admin_id=$(echo "SELECT id FROM maia_users WHERE user_name = '$admin';" | sql | tr -d '[:space:]')
digest_token=$(echo "SELECT token FROM maia_tokens WHERE token_system = 'digest' AND data = '$admin_id' ORDER BY expires DESC LIMIT 1;" | sql | tr -d '[:space:]')
sql <<SQL
INSERT INTO maia_mail (received_date, size, sender_email, envelope_to, subject, contents, score)
    VALUES (CURRENT_TIMESTAMP, 100, 'second@example.net', '$admin', 'A second test message', 'x', 9.5);
INSERT INTO maia_mail_recipients (mail_id, recipient_id, type, token)
    SELECT MAX(m.id), $admin_id, 'S', '${item_token_2}' FROM maia_mail m;
SQL
item_type() { echo "SELECT COALESCE(MAX(type), 'none') FROM maia_mail_recipients WHERE token = '$1';" | sql | tr -d '[:space:]'; }
listed() { echo "SELECT COUNT(*) FROM mailaddr WHERE email = 'spammer@example.net';" | sql | tr -d '[:space:]'; }
link="$base/hosted-mail/rescue.php?id=$admin_id&euid=$admin_id&token=${item_token}&user_token=$digest_token&type=spam"
all_link="$base/hosted-mail/confirm.php?id=$admin_id&euid=$admin_id&ts=2099-01-01%2000%3A00%3A00&token=$digest_token&report_spam=true"
djar=$(mktemp)
form_field() { sed -n "s/.*name=\"$1\" value=\"\([^\"]*\)\".*/\1/p" | head -n 1; }
form_action() { sed -n 's/.*<form method="post" action="\([^"]*\)".*/\1/p' | head -n 1 | sed 's/&amp;/\&/g'; }
show_page() { { head -c 3000 <<<"$1" | tr -d '\r' | grep -v '^[[:space:]]*$' | tail -n 30; } || true; }
if [ "$has_confirm_page" != 1 ]; then
    skipped "this Maia source acts on a digest link as soon as it is opened; the confirmation page is not tested"
elif [ -z "$admin_id" ] || [ -z "$digest_token" ]; then
    fail "no digest token was stored for $admin (user '$admin_id')"
else
    # 1. Opening the link, with no session, signs in by the tokens and asks.
    page=$(curl -s -L -c "$djar" -b "$djar" "$link" || true)
    if grep -q 'name="digestconfirm"' <<<"$page" && grep -q -F 'A test message for the digest' <<<"$page" \
            && grep -q -F 'spammer@example.net' <<<"$page" && [ "$(item_type "$item_token")" = S ]; then
        ok "opening a release link shows the message and a form, and releases nothing"
    else
        fail "the release link did not show its confirmation page, or acted at once (item is now '$(item_type "$item_token")')"
        show_page "$page"
    fi
    if grep -q 'name="wblist"' <<<"$page" && ! grep -q 'name="wblist"[^>]*checked' <<<"$page"; then
        ok "the page offers to allow the sender, not ticked"
    else
        fail "the release page has no unticked box for allowing the sender"
    fi
    # 2. The whitelist link: the same page with the box ticked, nothing done.
    page=$(curl -s -L -c "$djar" -b "$djar" "$link&wblist=true" || true)
    if grep -q 'name="wblist"[^>]*checked' <<<"$page" && [ "$(item_type "$item_token")" = S ] && [ "$(listed)" = 0 ]; then
        ok "opening a whitelist link ticks the box, releases nothing and lists nobody"
    else
        fail "the whitelist link: box not ticked, or it acted (item '$(item_type "$item_token")', sender listed $(listed) times)"
        show_page "$page"
    fi
    # 3. The form without the session's token is refused.
    action=$(form_action <<<"$page")
    got=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' -c "$djar" -b "$djar" -d 'wblist=true' -d 'digest_confirm=x' "$base/hosted-mail/$action" || true)
    if grep -q 'login.php' <<<"$got" && [ "$(item_type "$item_token")" = S ] && [ "$(listed)" = 0 ]; then
        ok "the form without the session's form token is refused and changes nothing"
    else
        fail "a POST without the form token answered '$got' (item '$(item_type "$item_token")', sender listed $(listed) times)"
    fi
    # 3b. A release the mail server does not take leaves the message in the
    # list and says why. The page used to count every message it tried as
    # rescued, whatever the delivery answered. (Maia sources from before the
    # fix skip this.)
    if docker exec "$web" grep -q -F 'function rescued(' /var/www/maia/rescue.php 2>/dev/null; then
        smtp_port_was=$(echo "SELECT smtp_port FROM maia_config WHERE id = 0;" | sql | tr -d '[:space:]')
        echo "UPDATE maia_config SET smtp_port = 1 WHERE id = 0;" | sql
        page=$(curl -s -L -c "$djar" -b "$djar" "$link" || true)
        ufid=$(form_field ufid <<<"$page"); action=$(form_action <<<"$page")
        answer=$(curl -s -L -c "$djar" -b "$djar" --data-urlencode "ufid=$ufid" -d 'digest_confirm=x' "$base/hosted-mail/$action" || true)
        echo "UPDATE maia_config SET smtp_port = ${smtp_port_was:-2525} WHERE id = 0;" | sql
        if [ -n "$ufid" ] && [ "$(item_type "$item_token")" = S ] && ! grep -q -F 'items were rescued' <<<"$answer" \
                && grep -q -F 'Failed to connect' <<<"$answer"; then
            ok "a release the mail server does not take stays in the list, and the page shows the error instead of 'rescued'"
        else
            fail "an undelivered release: item '$(item_type "$item_token")', 'rescued' on the page $(grep -c -F 'items were rescued' <<<"$answer") times, the error $(grep -c -F 'Failed to connect' <<<"$answer") times (form token of ${#ufid} characters)"
            show_page "$answer"
        fi
    else
        skipped "this Maia source counts an undelivered release as rescued"
    fi
    # 4. The form as the page sends it releases the message and lists the sender.
    page=$(curl -s -L -c "$djar" -b "$djar" "$link&wblist=true" || true)
    ufid=$(form_field ufid <<<"$page"); action=$(form_action <<<"$page")
    answer=$(curl -s -i -c "$djar" -b "$djar" --data-urlencode "ufid=$ufid" -d 'wblist=true' -d 'digest_confirm=x' "$base/hosted-mail/$action" || true)
    if [ -n "$ufid" ] && [ "$(item_type "$item_token")" != S ] && [ "$(listed)" -ge 1 ]; then
        ok "sending the form releases the message and adds the sender to the allowed list"
    else
        fail "sending the form did not act (form token of ${#ufid} characters, action '$action', item '$(item_type "$item_token")', sender listed $(listed) times)"
        show_page "$answer"
    fi
    # 5. The same link afterwards has nothing left to do.
    page=$(curl -s -L -c "$djar" -b "$djar" "$link" || true)
    if ! grep -q 'name="digestconfirm"' <<<"$page" && grep -q -F 'nothing to do' <<<"$page"; then
        ok "the link, opened again, says there is nothing left to do"
    else
        fail "the used link does not say that there is nothing left to do"
        show_page "$page"
    fi
    # 6. "Confirm all remaining items" asks too, in the other theme.
    echo "UPDATE maia_users SET theme_id = (SELECT id FROM maia_themes WHERE path = 'desert_sand') WHERE id = $admin_id;" | sql
    page=$(curl -s -L -c "$djar" -b "$djar" "$all_link" || true)
    if grep -q 'name="digestconfirm"' <<<"$page" && grep -q 'desert_sand' <<<"$page" && [ "$(item_type "$item_token_2")" = S ]; then
        ok "opening the confirm-all link shows a form (Desert Sand theme) and confirms nothing"
    else
        fail "the confirm-all link did not show its confirmation page, or acted at once (item '$(item_type "$item_token_2")')"
        show_page "$page"
    fi
    ufid=$(form_field ufid <<<"$page"); action=$(form_action <<<"$page")
    answer=$(curl -s -i -c "$djar" -b "$djar" --data-urlencode "ufid=$ufid" -d 'digest_confirm=x' "$base/hosted-mail/$action" || true)
    if [ -n "$ufid" ] && [ "$(item_type "$item_token_2")" != S ]; then
        ok "sending that form confirms the remaining item"
    else
        fail "sending the confirm-all form did not act (action '$action', item '$(item_type "$item_token_2")')"
        show_page "$answer"
    fi
    echo "UPDATE maia_users SET theme_id = (SELECT id FROM maia_themes WHERE path = 'ocean_surf') WHERE id = $admin_id;" | sql
fi
rm -f "$djar"

note "SpamAssassin Bayes data in the Maia database"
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
# Expiry is the schedule's job, so SpamAssassin is told not to do it by
# itself while it scans.
if cron grep -q '^bayes_auto_expire 0$' "$sa_etc/10_maia_bayes.cf" </dev/null; then
    ok "SpamAssassin is told to leave Bayes expiry to the schedule"
else
    fail "bayes_auto_expire 0 is not in the generated Bayes settings"
fi

# --- linking an address to another account ------------------------------------------
# maiadbtool.pl --link-address merges the address's old account into the other
# account. It used to move mail by the address's id instead of the account's,
# so the mail of whichever account had that id moved instead; and a message
# both accounts held stopped the merge halfway, in the web interface too.
# The accounts here get ids above 900000 so that the linked address's id can be
# a bystander's account id; neither database counts that high in this test.
if docker run --rm --entrypoint grep "$CRON_IMAGE" -q 'owns other addresses too' /var/lib/maia/scripts/maiadbtool.pl; then
    note "linking an address to another account"
    link_domain=$(echo "SELECT maia_domain_id FROM users WHERE email = '$admin';" | sql | tr -d '[:space:]')
    # link_account ACCOUNT_ID ADDRESS_ID ADDRESS: an account owning that address
    link_account() {
        sql <<SQL
INSERT INTO policy (policy_name) VALUES ('$3');
INSERT INTO users (id, priority, policy_id, email, maia_user_id, maia_domain_id)
  VALUES ($2, 7, (SELECT id FROM policy WHERE policy_name = '$3'), '$3', $1, $link_domain);
INSERT INTO maia_users (id, user_name, primary_email_id) VALUES ($1, '$3', $2);
INSERT INTO maia_stats (user_id) VALUES ($1);
SQL
    }
    link_value() { echo "$1" | sql | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//'; }
    link_account 900101 900201 link-bystander@example.com
    link_account 900102 900101 link-old@example.com           # address id = the bystander's account id
    link_account 900103 900203 link-target@example.com
    link_account 900104 900204 link-two@example.com
    echo "INSERT INTO users (id, priority, policy_id, email, maia_user_id, maia_domain_id)
          VALUES (900205, 7, (SELECT id FROM policy WHERE policy_name = 'link-two@example.com'),
                  'link-two-alias@example.com', 900104, $link_domain);" | sql
    link_account 900105 900206 link-web@example.com
    sql <<SQL
INSERT INTO maia_mail_recipients (mail_id, recipient_id, type, token) VALUES
  (900001, 900102, 'S', 'link-old-1'), (900002, 900101, 'S', 'link-bystander-2'),
  (900003, 900102, 'S', 'link-old-3'), (900003, 900103, 'S', 'link-target-3'),
  (900004, 900105, 'S', 'link-web-4'), (900004, 900103, 'S', 'link-target-4');
INSERT INTO wblist (rid, sid, wb) VALUES
  (900102, 900001, 'W'), (900102, 900002, 'B'), (900103, 900002, 'W'),
  (900105, 900003, 'B'), (900103, 900003, 'W');
INSERT INTO maia_domain_admins (domain_id, admin_id) VALUES ($link_domain, 900102);
SQL
    # left_under ID: that account's rows left anywhere
    left_under() {
        link_value "SELECT (SELECT COUNT(*) FROM maia_mail_recipients WHERE recipient_id = $1)
                         + (SELECT COUNT(*) FROM wblist WHERE rid = $1)
                         + (SELECT COUNT(*) FROM maia_stats WHERE user_id = $1)
                         + (SELECT COUNT(*) FROM maia_domain_admins WHERE admin_id = $1)
                         + (SELECT COUNT(*) FROM maia_users WHERE id = $1);"
    }

    cron maia-cron-run maiadbtool.pl --link-address link-old@example.com --link-account link-target@example.com \
        </dev/null >/dev/null 2>&1 || true
    if [ "$(link_value "SELECT maia_user_id FROM users WHERE email = 'link-old@example.com';")" = 900103 ] \
            && [ "$(link_value "SELECT recipient_id FROM maia_mail_recipients WHERE mail_id = 900001;")" = 900103 ] \
            && [ "$(link_value "SELECT wb FROM wblist WHERE rid = 900103 AND sid = 900001;")" = W ] \
            && [ "$(link_value "SELECT COUNT(*) FROM maia_domain_admins WHERE admin_id = 900103;")" = 1 ] \
            && [ "$(left_under 900102)" = 0 ]; then
        ok "maiadbtool.pl --link-address moves the old account's mail, list and domain administration, and leaves nothing behind"
    else
        fail "maiadbtool.pl --link-address: address owner $(link_value "SELECT maia_user_id FROM users WHERE email = 'link-old@example.com';"), mail 900001 under $(link_value "SELECT recipient_id FROM maia_mail_recipients WHERE mail_id = 900001;"), $(left_under 900102) rows left under the old account (900103 and 0 expected)"
    fi
    if [ "$(link_value "SELECT recipient_id FROM maia_mail_recipients WHERE mail_id = 900002;")" = 900101 ]; then
        ok "the mail of the account whose id is the linked address's id stays where it is"
    else
        fail "the mail of the account whose id is the linked address's id moved to $(link_value "SELECT recipient_id FROM maia_mail_recipients WHERE mail_id = 900002;")"
    fi
    if [ "$(link_value "SELECT COUNT(*) FROM maia_mail_recipients WHERE mail_id = 900003;")" = 1 ] \
            && [ "$(link_value "SELECT recipient_id FROM maia_mail_recipients WHERE mail_id = 900003;")" = 900103 ] \
            && [ "$(link_value "SELECT wb FROM wblist WHERE rid = 900103 AND sid = 900002;")" = W ]; then
        ok "a message and a list entry both accounts held are kept once, the account's own"
    else
        fail "a message or list entry both accounts held: $(link_value "SELECT COUNT(*) FROM maia_mail_recipients WHERE mail_id = 900003;") copies of the message, list entry '$(link_value "SELECT wb FROM wblist WHERE rid = 900103 AND sid = 900002;")' (1 and W expected)"
    fi

    link_out=$(cron maia-cron-run maiadbtool.pl --link-address link-two@example.com --link-account link-target@example.com \
                   </dev/null 2>&1) || true
    if grep -q 'owns other addresses too' <<<"$link_out" \
            && [ "$(link_value "SELECT COUNT(*) FROM users WHERE maia_user_id = 900104;")" = 2 ] \
            && [ "$(link_value "SELECT COUNT(*) FROM maia_users WHERE id = 900104;")" = 1 ]; then
        ok "linking the address of an account that owns another is refused, and nothing changes"
    else
        fail "linking the address of an account that owns another was not refused:"; tail -n 3 <<<"$link_out"
    fi

    # The web interface: an administrator links link-web@ to link-target@,
    # which already holds one of its messages and one of its list entries.
    link_jar=$(mktemp)
    curl -s -o /dev/null -c "$link_jar" -b "$link_jar" \
        -d "username=$admin" --data-urlencode "pwd=$admin_pw" -d 'super=' -d 'offset=0' \
        -d 'language=en' -d 'charset=UTF-8' -d 'submit=Login' "$base/hosted-mail/xlogin.php"
    link_ufid=$(curl -s -b "$link_jar" "$base/hosted-mail/adminusers.php" | sed -n 's/.*name="ufid" value="\([^"]*\)".*/\1/p' | head -n 1)
    curl -s -o /dev/null -b "$link_jar" -c "$link_jar" --data-urlencode "ufid=$link_ufid" \
        -d "email[]=900206" -d "user=900103" -d "button_link=Link" "$base/hosted-mail/xadminusers.php"
    rm -f "$link_jar"
    if [ "$(link_value "SELECT maia_user_id FROM users WHERE email = 'link-web@example.com';")" = 900103 ] \
            && [ "$(link_value "SELECT COUNT(*) FROM maia_mail_recipients WHERE mail_id = 900004;")" = 1 ] \
            && [ "$(link_value "SELECT wb FROM wblist WHERE rid = 900103 AND sid = 900003;")" = W ] \
            && [ "$(left_under 900105)" = 0 ]; then
        ok "the web interface links an address whose account shares a message and a list entry with the other"
    else
        fail "the web interface's link: address owner $(link_value "SELECT maia_user_id FROM users WHERE email = 'link-web@example.com';"), $(link_value "SELECT COUNT(*) FROM maia_mail_recipients WHERE mail_id = 900004;") copies of the shared message, $(left_under 900105) rows left under the old account (900103, 1 and 0 expected; form token '${link_ufid:0:8}')"
    fi

    # Out of the way of the tests that follow.
    sql <<SQL
DELETE FROM maia_mail_recipients WHERE mail_id BETWEEN 900001 AND 900004;
DELETE FROM wblist WHERE rid BETWEEN 900101 AND 900105;
DELETE FROM maia_domain_admins WHERE admin_id BETWEEN 900101 AND 900105;
DELETE FROM maia_stats WHERE user_id BETWEEN 900101 AND 900105;
DELETE FROM maia_stats_history WHERE user_id BETWEEN 900101 AND 900105;
DELETE FROM maia_users WHERE id BETWEEN 900101 AND 900105;
DELETE FROM policy WHERE id IN (SELECT policy_id FROM users WHERE id BETWEEN 900101 AND 900206);
DELETE FROM users WHERE id BETWEEN 900101 AND 900206;
SQL
else
    skipped "this Maia source's maiadbtool.pl --link-address is not tested (it has not got the fix)"
fi

# --- administration pages that used to stop with a fatal error -----------------------
# The domain settings page (every database), the allow/block list (PostgreSQL,
# whose addresses are bytea) and a domain administrator acting as a user of
# the domain (every database) answered HTTP 500 with an empty page. A domain,
# its administrator and a user are made here, with ids above 910000, and
# each page is used as each of them.
note "administration pages that used to stop with a fatal error"
has_fix() { docker exec "$web" grep -q -F -- "$2" "/var/www/maia/$1" 2>/dev/null; }
wp_pw=webpages-test
sql <<SQL
INSERT INTO policy (id, policy_name) VALUES (910001, '@web-pages.example'),
  (910002, 'wp-admin@web-pages.example'), (910003, 'wp-user@web-pages.example');
INSERT INTO maia_domains (id, domain, routing_domain) VALUES (910001, '@web-pages.example', 'web-pages.example');
INSERT INTO users (id, priority, policy_id, email, maia_user_id, maia_domain_id) VALUES
  (910001, 5, 910001, '@web-pages.example', 910001, 910001),
  (910002, 7, 910002, 'wp-admin@web-pages.example', 910002, 0),
  (910003, 7, 910003, 'wp-user@web-pages.example', 910003, 0);
INSERT INTO maia_users (id, user_name, primary_email_id, user_level, password) VALUES
  (910001, '@web-pages.example', 910001, 'U', NULL),
  (910002, 'wp-admin@web-pages.example', 910002, 'A', MD5('$wp_pw')),
  (910003, 'wp-user@web-pages.example', 910003, 'U', MD5('$wp_pw'));
INSERT INTO maia_stats (user_id) VALUES (910001), (910002), (910003);
INSERT INTO maia_domain_admins (domain_id, admin_id) VALUES (910001, 910002);
INSERT INTO mailaddr (id, priority, email) VALUES (910001, 5, 'wp-domain-rule@partner.example'),
  (910002, 5, 'wp-own-rule@friend.example');
INSERT INTO wblist (rid, sid, wb) VALUES (910001, 910001, 'W'), (910003, 910002, 'B');
SQL
# wp_login JAR USER PASSWORD
wp_login() {
    curl -s -o /dev/null -c "$1" -b "$1" -d "username=$2" --data-urlencode "pwd=$3" -d 'super=' -d 'offset=0' \
        -d 'language=en' -d 'charset=UTF-8' -d 'submit=Login' "$base/hosted-mail/xlogin.php"
}
wp_super=$(mktemp); wp_admin=$(mktemp); wp_user=$(mktemp)
wp_login "$wp_super" "$admin" "$admin_pw"
wp_login "$wp_admin" wp-admin@web-pages.example "$wp_pw"
wp_login "$wp_user" wp-user@web-pages.example "$wp_pw"

# Maia had an older domain settings page that nothing linked to, and through
# which a domain administrator could change anyone's filter settings. It is
# tested only where the source still has it. ("test ! -e" and not "! test -e":
# a container that does not answer is no proof that the page is gone.)
if docker exec "$web" test ! -e /var/www/maia/xdomainsettings.php; then
    ok "the old domain settings page is gone"
elif ! has_fix domainsettings.php '$sth = $dbh->prepare($select);'; then
    skipped "this Maia source's domainsettings.php still stops with a fatal error, so the domain settings page is not tested"
else
    page=$(curl -s -w '\nHTTP %{http_code}' -b "$wp_super" "$base/hosted-mail/domainsettings.php?domain=910001")
    if grep -q '^HTTP 200$' <<<"$page" && grep -q 'name="update_domain"' <<<"$page" \
            && grep -q 'name="grant"' <<<"$page" && grep -q 'wp-admin@web-pages.example' <<<"$page"; then
        ok "the domain settings page opens for the superadmin, with the domain's administrator"
    else
        fail "the domain settings page for the superadmin: $(tail -n 1 <<<"$page")"
    fi
    page=$(curl -s -w '\nHTTP %{http_code}' -b "$wp_admin" "$base/hosted-mail/domainsettings.php?domain=910001")
    if grep -q '^HTTP 200$' <<<"$page" && grep -q 'name="update_domain"' <<<"$page" && ! grep -q 'name="grant"' <<<"$page"; then
        ok "it opens for the domain administrator, without the administrators' part"
        ufid=$(form_field ufid <<<"$page")
        curl -s -o /dev/null -b "$wp_admin" -c "$wp_admin" --data-urlencode "ufid=$ufid" -d 'domain_id=910001' \
            -d 'policy=910001' -d 'spam=yes' -d 'spam_destiny=quarantine' -d 'level1=2.5' -d 'level2=6.5' -d 'level3=10' \
            -d 'update_domain=Update' "$base/hosted-mail/xdomainsettings.php"
        if [ "$(echo "SELECT COUNT(*) FROM policy WHERE id = 910001 AND spam_tag2_level = 6.5;" | sql | tr -d '[:space:]')" = 1 ]; then
            ok "the domain administrator saves the domain's settings"
        else
            fail "the domain administrator's save did not reach the domain's policy (form token '${ufid:0:8}')"
        fi
    else
        fail "the domain settings page for the domain administrator: $(tail -n 1 <<<"$page")"
    fi
fi

if ! has_fix wblist.php 'array_fill'; then
    skipped "this Maia source's wblist.php still takes the domains from the addresses in SQL, so the allow/block list is not tested"
else
    page=$(curl -s -w '\nHTTP %{http_code}' -b "$wp_user" "$base/hosted-mail/wblist.php")
    if grep -q '^HTTP 200$' <<<"$page" && grep -q 'wp-domain-rule@partner.example' <<<"$page" \
            && grep -q 'wp-own-rule@friend.example' <<<"$page"; then
        ok "the allow/block list opens for a user, with the user's entry and the domain's"
    else
        fail "the allow/block list for a user: $(tail -n 1 <<<"$page"), the user's entry $(grep -c 'wp-own-rule@friend.example' <<<"$page"), the domain's $(grep -c 'wp-domain-rule@partner.example' <<<"$page")"
    fi
fi

# The fix is execute(array($id)); since the takeover fix, may_act_as() decides instead.
if ! has_fix ximpersonate.php 'execute(array($id))' && ! has_fix maia_db/user_management.php 'function may_act_as('; then
    skipped "this Maia source's ximpersonate.php still stops with a fatal error, so a domain administrator acting as a user is not tested"
else
    got=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' -b "$wp_admin" -c "$wp_admin" \
        "$base/hosted-mail/ximpersonate.php?id=910003")
    page=$(curl -s -b "$wp_admin" "$base/hosted-mail/wblist.php")
    if [[ "$got" == 30?*/index.php* ]] && grep -q 'wp-own-rule@friend.example' <<<"$page"; then
        ok "the domain administrator acts as a user of the domain, and sees that user's list"
    else
        fail "the domain administrator acting as a user: $got"
    fi
fi

rm -f "$wp_super" "$wp_admin" "$wp_user"
sql <<SQL
DELETE FROM wblist WHERE rid BETWEEN 910001 AND 910003;
DELETE FROM mailaddr WHERE id BETWEEN 910001 AND 910002;
DELETE FROM maia_domain_admins WHERE domain_id = 910001;
DELETE FROM maia_stats WHERE user_id BETWEEN 910001 AND 910003;
DELETE FROM maia_users WHERE id BETWEEN 910001 AND 910003;
DELETE FROM users WHERE id BETWEEN 910001 AND 910003;
DELETE FROM maia_domains WHERE id = 910001;
DELETE FROM policy WHERE id BETWEEN 910001 AND 910003;
SQL

# --- a domain administrator cannot take over the superadmin's account -----------------
# Acting as an account opens its Settings page, which sets a new password
# without asking for the old one. ximpersonate.php used to let a domain
# administrator act as any account with an address in their domain, the
# superadmin's included, and so give the superadmin a password of their
# choosing. A domain, its administrator, a second administrator, a
# superadmin and a user, all with addresses in the domain, are made here
# with ids above 910010. Each password change goes through the form as a
# browser sends it; the database says whether it took.
note "a domain administrator cannot take over the superadmin's account"
to_pw=takeover-test
sql <<SQL
INSERT INTO policy (id, policy_name) VALUES (910011, '@takeover.example'),
  (910012, 'to-admin@takeover.example'), (910013, 'to-super@takeover.example'),
  (910014, 'to-admin2@takeover.example'), (910015, 'to-user@takeover.example');
INSERT INTO maia_domains (id, domain, routing_domain) VALUES (910011, '@takeover.example', 'takeover.example');
INSERT INTO users (id, priority, policy_id, email, maia_user_id, maia_domain_id) VALUES
  (910011, 5, 910011, '@takeover.example', 910011, 910011),
  (910012, 7, 910012, 'to-admin@takeover.example', 910012, 0),
  (910013, 7, 910013, 'to-super@takeover.example', 910013, 0),
  (910014, 7, 910014, 'to-admin2@takeover.example', 910014, 0),
  (910015, 7, 910015, 'to-user@takeover.example', 910015, 0);
INSERT INTO maia_users (id, user_name, primary_email_id, user_level, password) VALUES
  (910011, '@takeover.example', 910011, 'U', NULL),
  (910012, 'to-admin@takeover.example', 910012, 'A', MD5('$to_pw')),
  (910013, 'to-super@takeover.example', 910013, 'S', MD5('$to_pw')),
  (910014, 'to-admin2@takeover.example', 910014, 'A', MD5('$to_pw')),
  (910015, 'to-user@takeover.example', 910015, 'U', MD5('$to_pw'));
INSERT INTO maia_stats (user_id) VALUES (910011), (910012), (910013), (910014), (910015);
INSERT INTO maia_domain_admins (domain_id, admin_id) VALUES (910011, 910012), (910011, 910014);
SQL
# to_act ID: the domain administrator asks to act as account ID; prints where it was sent
to_act() {
    curl -s -o /dev/null -w '%{http_code} %{redirect_url}' -b "$to_admin" -c "$to_admin" \
        "$base/hosted-mail/ximpersonate.php?id=$1"
}
# to_set_password LOGIN PASSWORD: the Settings page's login form, sent as the
# domain administrator's session currently stands
to_set_password() {
    _ufid=$(curl -s -b "$to_admin" -c "$to_admin" "$base/hosted-mail/settings.php" | form_field ufid)
    curl -s -o /dev/null -b "$to_admin" -c "$to_admin" --data-urlencode "ufid=$_ufid" -d 'change_login_info=1' \
        --data-urlencode "new_login_name=$1" --data-urlencode "new_password=$2" \
        --data-urlencode "confirm_new_password=$2" "$base/hosted-mail/xsettings.php"
}
# to_password_is ID PASSWORD: whether account ID's password is PASSWORD
to_password_is() {
    [ "$(echo "SELECT COUNT(*) FROM maia_users WHERE id = $1 AND password = MD5('$2');" | sql | tr -d '[:space:]')" = 1 ]
}

if ! has_fix maia_db/user_management.php 'function may_act_as('; then
    skipped "this Maia source still lets a domain administrator act as the superadmin's account, so the takeover is not tested"
else
    to_admin=$(mktemp)
    wp_login "$to_admin" to-admin@takeover.example "$to_pw"

    # Allowed, and the form works: the domain administrator sets a user's password.
    got=$(to_act 910015)
    to_set_password to-user@takeover.example changed-by-admin
    if [[ "$got" == 30?*/index.php* ]] && to_password_is 910015 changed-by-admin; then
        ok "a domain administrator acts as a user of the domain, and can still set that user's password"
    else
        fail "the domain administrator acting as a user and setting the password: $got"
    fi
    # Still acting as that user, who is now made an administrator.
    echo "UPDATE maia_users SET user_level = 'A' WHERE id = 910015;" | sql
    to_set_password to-user@takeover.example after-promotion
    if to_password_is 910015 changed-by-admin; then
        ok "once that user is made an administrator, the same session can no longer change the password"
    else
        fail "the domain administrator changed the password of a user made an administrator while acting as them"
    fi

    # The superadmin last: the form below is sent as this attempt left the session.
    got_admin=$(to_act 910014)
    got_super=$(to_act 910013)
    if [[ "$got_super" == 30?*/admindex.php* ]] && [[ "$got_admin" == 30?*/admindex.php* ]]; then
        ok "a domain administrator is refused the superadmin's account and another administrator's"
    else
        fail "a domain administrator asking to act as the superadmin: $got_super, as another administrator: $got_admin"
    fi
    to_set_password to-super@takeover.example taken-over
    if to_password_is 910013 "$to_pw" && to_password_is 910012 "$to_pw"; then
        ok "the superadmin's password stays as it was after the domain administrator sends the Settings form"
    else
        fail "the superadmin's password changed: a domain administrator can take over the superadmin's account"
    fi
    rm -f "$to_admin"
fi

sql <<SQL
DELETE FROM maia_domain_admins WHERE domain_id = 910011;
DELETE FROM maia_stats WHERE user_id BETWEEN 910011 AND 910015;
DELETE FROM maia_users WHERE id BETWEEN 910011 AND 910015;
DELETE FROM users WHERE id BETWEEN 910011 AND 910015;
DELETE FROM maia_domains WHERE id = 910011;
DELETE FROM policy WHERE id BETWEEN 910011 AND 910015;
SQL

# --- deleting an account in the web interface -------------------------------------
# Admin > Users, Delete Users removes an account and the rows which point at
# it. Since Maia 1.0.2a it left the account's statistics history behind:
# rows of an account which no longer exists. The account here has id 920101.
note "deleting an account in the web interface"
if ! has_fix maia_db/user_management.php 'DELETE FROM maia_stats_history WHERE user_id'; then
    skipped "this Maia source's Delete Users leaves the statistics history behind, so that is not tested"
else
    sql <<SQL
INSERT INTO policy (policy_name) VALUES ('deleted-user@example.com');
INSERT INTO users (id, priority, policy_id, email, maia_user_id, maia_domain_id)
  VALUES (920101, 7, (SELECT id FROM policy WHERE policy_name = 'deleted-user@example.com'), 'deleted-user@example.com', 920101, 0);
INSERT INTO maia_users (id, user_name, primary_email_id) VALUES (920101, 'deleted-user@example.com', 920101);
INSERT INTO maia_stats (user_id) VALUES (920101);
INSERT INTO maia_stats_history (user_id, type, taken_at) VALUES (920101, 'H', CURRENT_TIMESTAMP), (920101, 'D', CURRENT_TIMESTAMP);
SQL
    # left_of_deleted: the account's rows left anywhere
    left_of_deleted() {
        echo "SELECT (SELECT COUNT(*) FROM maia_users WHERE id = 920101)
                   + (SELECT COUNT(*) FROM users WHERE id = 920101)
                   + (SELECT COUNT(*) FROM policy WHERE policy_name = 'deleted-user@example.com')
                   + (SELECT COUNT(*) FROM maia_stats WHERE user_id = 920101),
                     (SELECT COUNT(*) FROM maia_stats_history WHERE user_id = 920101);" \
            | sql | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//'
    }
    del_before=$(left_of_deleted)
    del_jar=$(mktemp)
    wp_login "$del_jar" "$admin" "$admin_pw"
    del_ufid=$(curl -s -b "$del_jar" "$base/hosted-mail/adminusers.php" | form_field ufid)
    curl -s -o /dev/null -b "$del_jar" -c "$del_jar" --data-urlencode "ufid=$del_ufid" \
        -d "del_user[]=920101" -d "button_delete_user=Delete" "$base/hosted-mail/xadminusers.php"
    rm -f "$del_jar"
    del_after=$(left_of_deleted)
    if [ "$del_before" = "4 2" ] && [ "$del_after" = "0 0" ]; then
        ok "Delete Users removes the account, its address, policy, statistics and statistics history"
    else
        fail "Delete Users: the account's rows, and its statistics history rows, '$del_after' after ('$del_before' before; '0 0' expected; form token '${del_ufid:0:8}')"
    fi
    sql <<SQL
DELETE FROM maia_stats_history WHERE user_id = 920101;
DELETE FROM maia_stats WHERE user_id = 920101;
DELETE FROM maia_users WHERE id = 920101;
DELETE FROM users WHERE id = 920101;
DELETE FROM policy WHERE policy_name = 'deleted-user@example.com';
SQL
fi

# --- SpamAssassin's sender reputation (TxRep) ---------------------------------------
# The table is not in upstream's schema; the first-time setup added it.
if echo "SELECT COUNT(*) FROM txrep;" | sql >/dev/null 2>&1; then
    ok "the first-time setup created the txrep table"
else
    fail "there is no txrep table in the database"
fi
txrep_conf=$(cron sh -c "cat $sa_etc/maia.pre; grep -v password $sa_etc/10_maia_txrep.cf" </dev/null 2>&1)
if grep -q '^loadplugin Mail::SpamAssassin::Plugin::TxRep$' <<<"$txrep_conf" && grep -q '^use_txrep 1$' <<<"$txrep_conf" \
        && grep -q "^user_awl_sql_override_username $bayes_user\$" <<<"$txrep_conf"; then
    ok "TxRep is loaded and kept in the Maia database, under the same name as Bayes"
else
    fail "the generated TxRep settings:"; echo "$txrep_conf"
fi
# SpamAssassin counts right in that table (tests/txrep-count.pl): with the
# settings written for it, and, where the images carry SpamAssassin's own fix
# for its release (spamassassin.pin names it), without them too.
txrep_count=$(cat "$root/tests/txrep-count.pl")
if count_out=$(cron perl -e "$txrep_count" "$sa_etc" </dev/null 2>&1) \
        && grep -q ' 0 by signer, 0 wrong$' <<<"$count_out"; then
    ok "TxRep counts a sender's mail right, however it is signed"
else
    fail "TxRep's counts: $(tail -n 8 <<<"$count_out")"
fi
# (its version is the release's, or with the tag of these fixes after it)
sa_fix=$(cron sh -c 'pin=/usr/share/doc/spamassassin/spamassassin.pin
    [ "$(perl -MMail::SpamAssassin -e "print Mail::SpamAssassin::Version()" | sed "s/-maia[0-9]*\$//")" != "$(sed -n s/^VERSION=//p $pin)" ] \
        || echo "fix: $(sed -n s/^PATCH=//p $pin)"' </dev/null 2>/dev/null | sed -n 's/^fix: //p')
if [ -z "$sa_fix" ]; then
    echo "     SpamAssassin has no fix from spamassassin.pin here: its own counting is not tested"
elif count_out=$(cron perl -e "$txrep_count" "$sa_etc" as-it-comes </dev/null 2>&1) \
        && grep -q ' [1-9][0-9]* by signer, 0 wrong$' <<<"$count_out"; then
    ok "with $sa_fix, SpamAssassin counts right by signer as well"
else
    fail "SpamAssassin's counts by signer, with $sa_fix: $(tail -n 8 <<<"$count_out")"
fi
# Mail that passed two relays, learned as spam and then as ham: a fix of
# Maia's own, in the patch since the one of 20261228.
sa_fix_date=$(cron sed -n 's/^PATCH_TAG=maia\([0-9]*\)$/\1/p' /usr/share/doc/spamassassin/spamassassin.pin </dev/null 2>/dev/null | tail -n 1)
if [ -z "$sa_fix" ] || [ "${sa_fix_date:-0}" -lt 20261228 ]; then
    skipped "SpamAssassin has no fix here for what TxRep learns of mail that passed several relays"
elif count_out=$(cron perl -e "$txrep_count" "$sa_etc" learn </dev/null 2>&1) \
        && grep -q '^learned: .* 0 of the other relay; ' <<<"$count_out"; then
    ok "mail that passed two relays, learned as spam and then as ham, changes the record of the relay its scan went by, and no other"
else
    fail "TxRep, learning mail that passed two relays: $(tail -n 10 <<<"$count_out")"
fi
cron_extra=(-e MAIA_TXREP_USER=vscan)
names_conf=$(cron sh -c "grep -h override_username $sa_etc/10_maia_bayes.cf $sa_etc/10_maia_txrep.cf" </dev/null 2>/dev/null)
cron_extra=()
if [ "$names_conf" = "bayes_sql_override_username $bayes_user
user_awl_sql_override_username vscan" ]; then
    ok "MAIA_TXREP_USER gives the sender reputation a name of its own, as an older installation may have it"
else
    fail "with MAIA_TXREP_USER=vscan: $names_conf"
fi
cron_extra=(-e MAIA_TXREP_SQL=0)
off=$(cron ls "$sa_etc" </dev/null 2>&1)
cron_extra=()
if grep -q -e '10_maia_txrep.cf' -e 'maia.pre' <<<"$off"; then
    fail "MAIA_TXREP_SQL=0 still writes TxRep settings"
else
    ok "MAIA_TXREP_SQL=0 leaves TxRep out"
fi
# A Bayes database for each account: MAIA_PER_USER_BAYES reaches maia.conf,
# and is ignored, with a word in the log, without MAIA_BAYES_SQL.
cron_extra=(-e MAIA_PER_USER_BAYES=1)
per_user_on=$(cron sh -c 'grep "^\$sa_per_user_bayes" /etc/maia/maia.conf' </dev/null 2>&1)
cron_extra=(-e MAIA_PER_USER_BAYES=1 -e MAIA_BAYES_SQL=0)
per_user_nosql=$(cron sh -c 'grep "^\$sa_per_user_bayes" /etc/maia/maia.conf' </dev/null 2>&1)
cron_extra=()
per_user_off=$(cron sh -c 'grep "^\$sa_per_user_bayes" /etc/maia/maia.conf' </dev/null 2>&1)
if grep -q '^\$sa_per_user_bayes = 1;' <<<"$per_user_on" && grep -q '^\$sa_per_user_bayes = 0;' <<<"$per_user_off" \
        && grep -q '^\$sa_per_user_bayes = 0;' <<<"$per_user_nosql" \
        && grep -q 'MAIA_PER_USER_BAYES is ignored' <<<"$per_user_nosql"; then
    ok "MAIA_PER_USER_BAYES reaches maia.conf, and is ignored without MAIA_BAYES_SQL, which the log says"
else
    fail "MAIA_PER_USER_BAYES in maia.conf:"; printf '%s\n--\n%s\n--\n%s\n' "$per_user_on" "$per_user_off" "$per_user_nosql"
fi
# Old entries: one sender last seen 200 days ago and one seen now; the weekly
# job, run by hand with its default of 120 days, removes the first only.
if [ "$db_type" = mysql ]; then
    echo "INSERT INTO txrep (username, email, ip, msgcount, totscore, signedby, last_hit) VALUES
          ('$bayes_user', 'old@example.net', '192.0.2', 3, 1.5, '', NOW() - INTERVAL 200 DAY),
          ('$bayes_user', 'new@example.net', '192.0.2', 3, 1.5, '', NOW());" | sql
else
    echo "INSERT INTO txrep (username, email, ip, msgcount, totscore, signedby, last_hit) VALUES
          ('$bayes_user', 'old@example.net', '192.0.2', 3, 1.5, '', now() - INTERVAL '200 day'),
          ('$bayes_user', 'new@example.net', '192.0.2', 3, 1.5, '', now());" | sql
fi
expired=$(cron maia-cron-run maia-txrep-expire.pl 120 </dev/null 2>&1) || true
left=$(echo "SELECT email FROM txrep WHERE email LIKE '%@example.net' ORDER BY email;" | sql | tr -s '[:space:]' ' ' | sed 's/ $//')
if [ "$left" = "new@example.net" ] && grep -q 'removed 1 sender' <<<"$expired"; then
    ok "the clean-up removes a sender not seen for 200 days and keeps one seen today"
else
    fail "after the clean-up txrep holds '$left'; it said: $expired"
fi
echo "DELETE FROM txrep WHERE email LIKE '%@example.net';" | sql

# --- your own SpamAssassin files ---------------------------------------------------------
# A folder as /opt/maia/spamassassin might hold it: a rule file, a .pre that
# stands in for one of the image's, a file under a name the image keeps for
# itself, one with a name that cannot be used, and one SpamAssassin cannot
# make sense of. A container started with it says what it does with each.
own=$(mktemp -d)
mkdir "$own/sa-files"
printf '%s\n' 'score BAYES_99 4.5' >"$own/sa-files/local.cf"
printf '%s\n' 'header MAIA_TEST_EXTRA Subject =~ /never/' 'score MAIA_TEST_EXTRA 0.1' >"$own/sa-files/70_extra.cf"
printf '%s\n' '# mine, with nothing switched on' >"$own/sa-files/v343.pre"
printf '%s\n' 'use_bayes 0' >"$own/sa-files/10_maia_bayes.cf"
printf '%s\n' 'score BAYES_00 -1' >"$own/sa-files/my rules.cf"
printf '%s\n' 'this is not something SpamAssassin knows' >"$own/sa-files/99_broken.cf"
chmod 0755 "$own" "$own/sa-files"
chmod 0644 "$own/sa-files"/*
cron_extra=(-e MAIA_DIR=/opt/maia -v "$own/sa-files:/etc/maia/spamassassin")
files_log=$(cron sh -c "echo '--- installed:'; ls $sa_etc; echo '--- v343.pre:'; cat $sa_etc/v343.pre; echo '--- bayes:'; grep -c use_bayes $sa_etc/10_maia_bayes.cf" </dev/null 2>&1)
cron_extra=()
check_files() { # TEXT PATTERN
    if grep -q -e "$2" <<<"$files_log"; then ok "$1"; else fail "$1"; fi
}
check_files "a rule file of your own is used, and named by its path on the host" 'using your SpamAssassin file /opt/maia/spamassassin/70_extra.cf'
check_files "a .pre of yours takes the place of the image's, and the log says so" "using your /opt/maia/spamassassin/v343.pre in place of the image's v343.pre"
check_files "and it is your text that is installed" '^# mine, with nothing switched on$'
check_files "a file under a name the image writes itself is refused" '10_maia_bayes.cf is not used: this image writes a file of that name itself'
check_files "a file name with a space is refused" 'my rules.cf is not used'
check_files "SpamAssassin's complaint about a broken file is in the log" 'spamassassin --lint: .*99_broken.cf'
check_files "and the container starts all the same" '^--- installed:$'
if [ "$(sed -n '/^--- bayes:/{n;p;}' <<<"$files_log")" = 1 ] && grep -q '^use_bayes 1' <<<"$(cron grep use_bayes "$sa_etc/10_maia_bayes.cf" </dev/null 2>&1)"; then
    ok "the image's own Bayes settings are what stays in place"
else
    fail "the generated Bayes settings were replaced"
fi
# Inside one container: when your file is gone from the folder, the image's
# own comes back at the next start.
cron_extra=(-e MAIA_DIR=/opt/maia -v "$own/sa-files:/etc/maia/spamassassin")
restored=$(cron sh -c '. /usr/local/lib/maia/common.sh
    rm /etc/maia/spamassassin/v343.pre /etc/maia/spamassassin/70_extra.cf
    MAIA_SA_LINT=0 maia_spamassassin_files >/dev/null 2>&1
    cmp -s "$MAIA_SPAMASSASSIN_ETC/v343.pre" /usr/share/maia/spamassassin-dist/v343.pre && echo pre-restored
    [ ! -e "$MAIA_SPAMASSASSIN_ETC/70_extra.cf" ] && echo extra-removed' </dev/null 2>&1)
cron_extra=()
if grep -q pre-restored <<<"$restored" && grep -q extra-removed <<<"$restored"; then
    ok "a file taken out of the folder is taken out of SpamAssassin, and the image's own comes back"
else
    fail "after removing files from the folder: $(tail -n 3 <<<"$restored")"
    cron ls /usr/share/maia/spamassassin-dist </dev/null 2>&1 | tail -n 20
fi
docker run --rm -v "$own:/own" "$PYTHON_IMAGE" sh -c 'rm -rf /own/*' >/dev/null 2>&1 || true
rmdir "$own" 2>/dev/null || true
own=""

# --- maia-scan: the mail filter ------------------------------------------------------
# Three messages go in over LMTP, the way a mail server hands them over: a clean
# one, one with the GTUBE spam test line and one with the EICAR virus test file.
# The clean one must come out at the re-injection listener; the other two must
# end up in the quarantine and nowhere else.
#
# Kept away from the network for the test: clamd gets one hand-made signature
# (for the EICAR file) instead of the real signature download, and SpamAssassin
# runs its local tests only.
note "the mail filter (maia-scan)"
signatures=$(mktemp -d)
printf '44d88612fea8a8f36de82e1278abb02f:68:Maia-Test-Eicar\n' >"$signatures/maia-test.hdb"
# ... and the signature for the text inside the image's RAR self-test archive.
cat "$root/scan/selftest/rar-member.hdb" >>"$signatures/maia-test.hdb"
# ... and one for the test marker of tests/make-mail.py, found anywhere in a
# file (written in two parts, so that this file itself does not carry it).
printf 'Maia-Test-Marker:0:*:%s\n' "$(printf '%s' "MAIA-REGRESSION-" "MARKER-5f1c9e07d2a4" | od -An -tx1 | tr -d ' \n')" \
    >"$signatures/maia-test.ndb"
chmod 0755 "$signatures"
chmod 0644 "$signatures"/*
scan_env=(
    -e MAIA_DB_TYPE="$db_type" -e MAIA_DB_HOST="$db" -e MAIA_DB_PASSWORD="$pass"
    -e MAIA_BAYES_USER="$bayes_user" -e MAIA_MAIL_DOMAIN=example.com
    -e MAIA_CLAMAV_UPDATE=0 -e MAIA_SA_UPDATE=0 -e MAIA_SA_LOCAL_TESTS_ONLY=1
    -e MAIA_SCAN_LOG_LEVEL=2
    # The watch on maiad looks every 2 seconds here, where a host has it at 30.
    -e MAIA_SCAN_CHECK_SECONDS=2
    # No nightly restart: a run between 02:00 and 05:00 UTC could have it in
    # the middle of any test. The filters it is tested with set it themselves.
    -e MAIA_SCAN_RESTART_AT=off
    -v "$signatures:/var/lib/clamav"
)
# wait_for_scan NAME: until clamd and maiad both answer, or the container stops.
wait_for_scan() {
    local attempt
    for attempt in $(seq 1 90); do
        if docker exec "$1" maia-scan-healthcheck 2>/dev/null; then return 0; fi
        if [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" != "true" ]; then return 1; fi
        sleep 2
    done
    return 1
}
# wait_until SECONDS COMMAND...: until the command succeeds.
wait_until() {
    local seconds=$1 waited=0
    shift
    until "$@"; do
        waited=$((waited + 2))
        if [ "$waited" -ge "$seconds" ]; then return 1; fi
        sleep 2
    done
}

# The folders for the administrator's own files, as compose.yaml mounts them
# from /opt/maia. "scan" is empty, as on a first start. "spamassassin" already
# holds a local.cf, with a rule that fires on the spam test message below.
own=$(mktemp -d)
mkdir "$own/scan" "$own/spamassassin"
cat >"$own/spamassassin/local.cf" <<'CF'
header   MAIA_TEST_OWN_RULE Subject =~ /Maia GTUBE test/
describe MAIA_TEST_OWN_RULE A rule from the administrator's own local.cf
score    MAIA_TEST_OWN_RULE 0.1
# U+3400 in UTF-8: SpamAssassin's rules see it only if a GB18030 text that
# holds it was decoded in full.
body     MAIA_TEST_GB18030 /\xe3\x90\x80/
describe MAIA_TEST_GB18030 A rarer ideograph from a text in GB18030
score    MAIA_TEST_GB18030 0.1
CF
# Beside it, the three kinds of file a rule set of one's own can consist of: a
# plugin (.pm), the line that loads it (.pre), and a rule that needs it (.cf).
cat >"$own/spamassassin/MaiaTestPlugin.pm" <<'PM'
package MaiaTestPlugin;
use strict;
use warnings;
use Mail::SpamAssassin::Plugin;
our @ISA = qw(Mail::SpamAssassin::Plugin);
sub new {
    my ($class, $main) = @_;
    my $self = $class->SUPER::new($main);
    bless($self, $class);
    $self->register_eval_rule('maia_test_eval');
    return $self;
}
sub maia_test_eval { return 1; }
1;
PM
echo "loadplugin MaiaTestPlugin $sa_etc/MaiaTestPlugin.pm" >"$own/spamassassin/own.pre"
cat >"$own/spamassassin/90_own_rules.cf" <<'CF'
ifplugin MaiaTestPlugin
header   MAIA_TEST_OWN_PLUGIN eval:maia_test_eval()
describe MAIA_TEST_OWN_PLUGIN A rule that needs the administrator's own plugin
score    MAIA_TEST_OWN_PLUGIN 0.1
endif
CF
# Rules for tests/regressions.sh, which sends several messages at once that
# fire all of them, to see what maiad's processes make of rules they record
# at the same moment; and two that fire together, for the score maiad
# writes back for each (ZZ_ to be the last of a message's rules).
for i in $(seq -w 1 40); do
    printf 'header   MAIA_TEST_HIT_RACE_%s Subject =~ /Maia rule-hit race/\nscore    MAIA_TEST_HIT_RACE_%s 1\n' "$i" "$i"
done >"$own/spamassassin/80_maia_hit_race.cf"
printf 'header   %s Subject =~ /Maia rule score test/\nscore    %s 3\n' \
    MAIA_TEST_SCORE_CHANGED MAIA_TEST_SCORE_CHANGED ZZ_MAIA_TEST_SCORE_LAST ZZ_MAIA_TEST_SCORE_LAST \
    >"$own/spamassassin/81_maia_rule_score.cf"
chmod 0755 "$own" "$own/scan" "$own/spamassassin"
chmod 0644 "$own/spamassassin"/*
own_rule_before=$(cksum <"$own/spamassassin/local.cf")

# This first filter hands its mail straight to the test mail server, a fixed
# address, as with a Postfix of your own.
docker run -d --name "$scan" --network "$net" "${scan_env[@]}" \
    -e MAIA_REINJECT_HOST=smtp.test -e MAIA_REINJECT_PORT=2525 \
    -e MAIA_SCAN_ALLOW="$test_subnet" \
    -e MAIA_DIR=/opt/maia \
    -v "$own/scan:/etc/maia/scan" -v "$own/spamassassin:/etc/maia/spamassassin" \
    "$SCAN_IMAGE" >/dev/null

# One more filter, only to see the nightly restart happen: its time is set to
# three minutes from now, and it is looked at again at the end of this section.
# Once per run of the whole suite is enough, the database plays no part in it.
nightly_at=""
if [ "$kind" = maia-database ] && [ "$(date -u +%H%M)" -lt 2355 ]; then
    nightly_at=$(date -u -d '+3 minutes' +%H:%M)
    docker run -d --name "$scan3" --network "$net" "${scan_env[@]}" \
        -e MAIA_SCAN_RESTART_AT="$nightly_at" "$SCAN_IMAGE" >/dev/null
fi
# And one that is not told a time, only to see at its start that it picks one.
if [ "$kind" = maia-database ]; then
    docker run -d --name "$scan_pick" --network "$net" "${scan_env[@]}" \
        -e MAIA_SCAN_RESTART_AT= "$SCAN_IMAGE" >/dev/null
fi

# And, where an image with DCC built in was made, a filter from that image.
dcc_tested=0
if [ "$kind" = maia-database ] && [ -n "$SCAN_DCC_IMAGE" ]; then
    if docker image inspect "$SCAN_DCC_IMAGE" >/dev/null 2>&1; then
        dcc_tested=1
        # This container is removed here and on the way out, before the
        # general cleanup takes the network away.
        docker rm -f -v "$scan_dcc" >/dev/null 2>&1 || true
        trap 'docker rm -f -v "$scan_dcc" >/dev/null 2>&1 || true; cleanup' EXIT
        docker run -d --name "$scan_dcc" --network "$net" "${scan_env[@]}" "$SCAN_DCC_IMAGE" >/dev/null
    else
        echo "note - there is no image $SCAN_DCC_IMAGE (its build failed or was left out), so DCC is not tested"
    fi
fi

# And, where an image was made from a Maia source with the 7-Zip decoder, a
# filter from that image.
sevenzip_tested=0
if { [ "$kind" = maia-database ] || [ "$db_type" = pgsql ]; } && [ -n "$SCAN_7ZIP_IMAGE" ]; then
    if docker image inspect "$SCAN_7ZIP_IMAGE" >/dev/null 2>&1; then
        sevenzip_tested=1
        docker rm -f -v "$scan_7zip" >/dev/null 2>&1 || true
        # Like the first filter, it takes mail from the test network and hands
        # it on to the test mail server.
        docker run -d --name "$scan_7zip" --network "$net" "${scan_env[@]}" \
            -e MAIA_REINJECT_HOST=smtp.test -e MAIA_REINJECT_PORT=2525 \
            -e MAIA_SCAN_ALLOW="$test_subnet" \
            "$SCAN_7ZIP_IMAGE" >/dev/null
    else
        echo "note - there is no image $SCAN_7ZIP_IMAGE (its build failed or was left out), so the 7-Zip decoder is not tested"
    fi
fi

scan_up=0
if wait_for_scan "$scan"; then scan_up=1; fi
if [ "$kind" = maia-database ]; then
    pick_said() { pick_log=$(docker logs "$scan_pick" 2>&1); grep -q 'nightly restart of maiad' <<<"$pick_log"; }
    wait_until 180 pick_said || true
    if grep -q -E 'nightly restart of maiad at 0[234]:[0-5][0-9] \(a random time' <<<"$pick_log"; then
        ok "a time between 02:00 and 05:00 is picked for the nightly restart: $(grep -o -E 'nightly restart of maiad at [0-9:]+' <<<"$pick_log")"
    else
        fail "no nightly restart time between 02:00 and 05:00 in the log: $(tail -n 3 <<<"$pick_log")"
    fi
    docker rm -f -v "$scan_pick" >/dev/null 2>&1 || true
fi
if [ "$scan_up" = 1 ]; then
    ok "clamd and maiad are up"

    # maiad is started as root, so it lives where only root can change it:
    # /usr/local/sbin/maiad, root's, with every directory above it root's and
    # not writable by group or others. Nothing is at its old path in the
    # maia user's home, and the maiad running is the one in /usr/local/sbin:
    # each line it logs carries the path it was started from.
    if layout=$(docker exec "$scan" sh -c "$stat_fns"'
            if [ -e /var/lib/maia/maiad ] || [ -L /var/lib/maia/maiad ]; then
                echo "something is at /var/lib/maia/maiad"; exit 1
            fi
            for p in /usr/local/sbin/maiad /usr/local/sbin /usr/local /usr /; do
                if [ -L "$p" ]; then echo "$p is a symbolic link"; exit 1; fi
                if [ "$(uid_of "$p")" != 0 ]; then echo "$p is not owned by root"; exit 1; fi
                if [ $(( 0$(mode_of "$p") & 022 )) != 0 ]; then echo "$p is writable by group or others"; exit 1; fi
            done' 2>&1); then
        ok "maiad is /usr/local/sbin/maiad, and only root can change or replace it"
    else
        fail "maiad's place in the image: $layout"
    fi
    scan_log=$(docker logs "$scan" 2>&1)
    if grep -E -q ' /usr/local/sbin/maiad\[[0-9]+\]: starting\.  /usr/local/sbin/maiad at ' <<<"$scan_log"; then
        ok "the maiad running was started as /usr/local/sbin/maiad"
    else
        fail "the filter's log has no start line from /usr/local/sbin/maiad"
    fi
    # configtest.pl checks the same on hosts that install Maia themselves
    # (docs/maiad-install-path.txt in the Maia source), and has nothing to
    # report here either.
    if docker exec "$scan" grep -q 'maiad_layout_warnings' /var/lib/maia/scripts/configtest.pl; then
        configtest=$(docker exec -u maia "$scan" /var/lib/maia/scripts/configtest.pl 2>&1 || true)
        if grep -q '^maiad install path *: OK$' <<<"$configtest"; then
            ok "configtest.pl reports maiad's install path as OK"
        else
            fail "configtest.pl does not report maiad's install path as OK: $(grep 'maiad install path' <<<"$configtest" | tr '\n' ' ')"
        fi
    else
        skipped "this Maia source's configtest.pl does not check where maiad is installed"
    fi
    # SpamAssassin asks Pyzor and Razor about every message: their plugins are
    # loaded, on FreeBSD as on Linux.
    plugins=$(docker exec "$scan" maia-as-maia spamassassin --lint -D plugin 2>&1 || true)
    if grep -q 'plugin: loading Mail::SpamAssassin::Plugin::Pyzor ' <<<"$plugins" \
            && grep -q 'plugin: loading Mail::SpamAssassin::Plugin::Razor2 ' <<<"$plugins"; then
        ok "SpamAssassin in the filter loads its Pyzor and Razor plugins"
    else
        fail "SpamAssassin in the filter does not load Pyzor and Razor: $(grep -i -e pyzor -e razor <<<"$plugins" | head -n 4 | tr '\n' '|')"
    fi
    # And it checks mail against the DMARC policy of the domain it says it is
    # from: tests/dmarc-check.sh, inside the filter.
    docker exec "$scan" mkdir -p /tmp/dmarc-check
    docker exec -i "$scan" sh -c 'cat >/tmp/dmarc-check/dns-stub.pl' <"$root/tests/dns-stub.pl"
    docker exec -i "$scan" sh -c 'cat >/tmp/dmarc-check/check.sh' <"$root/tests/dmarc-check.sh"
    dmarc_said=$(docker exec "$scan" sh /tmp/dmarc-check/check.sh 2>&1 || true)
    if [ "$(head -n 4 <<<"$dmarc_said")" = $'example.com DMARC_REJECT\nexample.net DMARC_QUAR\nexample.edu DMARC_NONE\nexample.org DMARC_PASS' ]; then
        ok "SpamAssassin in the filter tells mail that fails its domain's DMARC policy from mail that passes"
    else
        fail "SpamAssassin in the filter does not check DMARC: $(tr '\n' '|' <<<"$dmarc_said") $(docker exec "$scan" sh -c 'head -n 12 /tmp/dmarc-check/dmarc.log; tail -n 3 /tmp/dmarc-check/scan.err' 2>&1 | tr '\n' '|')"
    fi
    if [ "$(tail -n +5 <<<"$dmarc_said")" = $'example.com DMARC_REJECT KAM_DMARC_REJECT=2\nexample.net DMARC_QUAR KAM_DMARC_QUARANTINE=1.5' ]; then
        ok "KAM's rules add 2 and 1.5 points to mail that fails DMARC, not their own 7 and 4"
    else
        fail "the scores of KAM's DMARC rules are not the image's: $(tail -n +5 <<<"$dmarc_said" | tr '\n' '|')"
    fi
    docker exec "$scan" rm -rf /tmp/dmarc-check
    # Its Message size limit row, with MySQL and MariaDB: maiad's limit
    # against the server's max_allowed_packet (64M in both test servers).
    if [ "$db_type" = mysql ] && docker exec "$scan" grep -q 'Message size limit' /var/lib/maia/scripts/configtest.pl; then
        configtest=$(docker exec -u maia "$scan" /var/lib/maia/scripts/configtest.pl 2>&1 || true)
        size_now=$(echo "SELECT size_limit FROM maia_config WHERE id = 0;" | sql | tr -d '[:space:]')
        if grep -q "^Message size limit *: OK ($size_now bytes; max_allowed_packet 67108864)\$" <<<"$configtest"; then
            ok "configtest.pl's Message size limit row: OK, maiad's limit under max_allowed_packet (64 MB)"
        else
            fail "configtest.pl's Message size limit row: $(grep 'Message size limit' <<<"$configtest" | tr '\n' ' ')"
        fi
    elif [ "$db_type" = mysql ]; then
        skipped "this Maia source's configtest.pl has no Message size limit row"
    fi

    # On Linux, SpamAssassin is the release the images were built from (the
    # spamassassin.pin they keep: Maia's, or this repository's copy), with the
    # tag of the fixes that are added to it, where that file has one, the same
    # in the filter and in maia-cron, and Debian's is not there.
    if [ "$MAIA_OS" != FreeBSD ]; then
        for image in "$SCAN_IMAGE" "$CRON_IMAGE"; do
            sa_wanted=$(docker run --rm --entrypoint sed "$image" -n -e 's/^VERSION=//p' -e 's/^PATCH_TAG=/-/p' \
                /usr/share/doc/spamassassin/spamassassin.pin 2>&1 | tr -d '\n') || true
            sa_said=$(docker run --rm --entrypoint sh "$image" -c '
                perl -MMail::SpamAssassin -e "print Mail::SpamAssassin::Version(), qq(\n)"
                dpkg -s spamassassin >/dev/null 2>&1 && echo "and a package of it"
                ls /usr/share/spamassassin/72_active.cf /usr/share/doc/spamassassin/LICENSE >/dev/null || echo "files missing"' 2>&1) || true
            if [ -n "$sa_wanted" ] && [ "$sa_said" = "$sa_wanted" ]; then
                ok "SpamAssassin in $image is $sa_wanted, the release its spamassassin.pin names"
            else
                fail "SpamAssassin in $image is not ${sa_wanted:-(no VERSION in its spamassassin.pin)}: $sa_said"
            fi
        done
    fi
    # Mail that is HTML alone: rules see its text and its links. (Since 4.0.3
    # that hangs on one line of v403.pre; without it no rule sees any.)
    html_message=$'From: sender@example.net\nTo: admin@example.com\nSubject: Maia HTML test\nMessage-ID: <maia-html-test@example.net>\nDate: Fri, 25 Dec 2026 20:00:00 -0500\nMIME-Version: 1.0\nContent-Type: text/html; charset=utf-8\n\n<html><body><p>Some <b>words</b> to find</p><a href="http://html-link.example.net/x">here</a></body></html>\n'
    html_report=$(printf '%s' "$html_message" | docker exec -i "$scan" maia-as-maia spamassassin -L -t \
        --cf='use_bayes 0' --cf='use_txrep 0' --cf='body MAIA_TEST_HTML_TEXT /Some words to find/' \
        --cf='uri MAIA_TEST_HTML_LINK /html-link\.example\.net/' 2>/dev/null || true)
    if grep -q MAIA_TEST_HTML_TEXT <<<"$html_report" && grep -q MAIA_TEST_HTML_LINK <<<"$html_report"; then
        ok "SpamAssassin's rules see the text and the links of mail that is HTML alone"
    else
        fail "SpamAssassin's rules do not see HTML mail: $(grep -o 'MAIA_TEST_HTML_[A-Z]*' <<<"$html_report" | sort -u | tr '\n' ' ')"
    fi

    # On Linux, ClamAV is built from the release the Dockerfile names, and
    # clamd, running, answers with that version.
    if [ "$MAIA_OS" != FreeBSD ]; then
        clamav_wanted=$(sed -n 's/^ARG CLAMAV_VERSION=//p' "$root/Dockerfile")
        clamav_said=$(docker exec "$scan" perl -MIO::Socket::UNIX -e '
            my $s = IO::Socket::UNIX->new(Peer => "/run/clamav/clamd.ctl") or die "clamd socket: $!\n";
            print $s "VERSION\n"; print <$s>;' 2>&1 || true)
        if [ -n "$clamav_wanted" ] && grep -Eq "^ClamAV ${clamav_wanted//./\\.}(/|\$)" <<<"$clamav_said"; then
            ok "clamd is ClamAV $clamav_wanted, built from its source"
        else
            fail "clamd is not ClamAV ${clamav_wanted:-(no CLAMAV_VERSION in the Dockerfile)}: $clamav_said"
        fi
    fi
    # ClamAV's RAR support: clamd, as it runs in the container, has to find the
    # text inside the RAR self-test archive, and the license text of that
    # support has to be in the image.
    rar_answer=$(docker exec "$scan" perl -MIO::Socket::UNIX -e '
        my $s = IO::Socket::UNIX->new(Peer => "/run/clamav/clamd.ctl") or die "clamd socket: $!\n";
        print $s "SCAN /usr/share/maia/selftest/rar-member.rar\n"; print <$s>;' 2>&1 || true)
    if grep -q 'Maia-Selftest-Rar-Member.*FOUND' <<<"$rar_answer"; then
        ok "clamd finds a signature inside a RAR archive"
    else
        fail "clamd does not look inside a RAR archive: $rar_answer"
    fi
    # unrar itself belongs in the image exactly when this maiad can read its
    # listing; with any other maiad it would make RAR attachments vanish.
    if docker exec "$scan" sh -c "
            if grep -q '^sub do_unrar_members' /usr/local/sbin/maiad; then
                [ -x $unrar_program ] && grep -q -i unrar $unrar_license
            else
                [ ! -e $unrar_program ]
            fi"; then
        ok "the unrar program is in the image only with a maiad that can use it"
    else
        fail "the unrar program and this maiad do not go together"
    fi
    if docker exec "$scan" sh -c "grep -q -i unrar $clamav_rar_license"; then
        ok "the license text of ClamAV's RAR support is in the image"
    else
        fail "the license text of ClamAV's RAR support is not in the image"
    fi
    # A maiad with the 7-Zip decoder needs the program and the $sevenzip
    # setting; a maiad without it does not know that setting and would not
    # start with a maiad.conf that has it.
    if docker exec "$scan" sh -c '
            if grep -q "^sub do_7zip" /usr/local/sbin/maiad; then
                { command -v 7zz || command -v 7z; } >/dev/null && grep -q "^[$]sevenzip" /etc/maia/maiad.conf
            else
                ! grep -q "^[$]sevenzip" /etc/maia/maiad.conf
            fi'; then
        ok "7-Zip and the \$sevenzip setting are there exactly for a maiad with the 7-Zip decoder"
    else
        fail "7-Zip, the \$sevenzip setting and this maiad do not go together"
    fi

    scan_log=$(docker logs "$scan" 2>&1)
    if [ -s "$own/scan/maiad.local.conf" ] && grep -q 'maia: new file /opt/maia/scan/maiad.local.conf' <<<"$scan_log"; then
        ok "the empty scan folder got its starter file, named in the log by its path on the host"
    else
        fail "no starter maiad.local.conf in the scan folder"
    fi
    if grep -q 'using your filter settings' <<<"$scan_log"; then
        fail "the untouched starter maiad.local.conf is reported as settings"
    else
        ok "the untouched starter file is not reported as settings"
    fi
    if grep -q 'using your SpamAssassin file /opt/maia/spamassassin/local.cf' <<<"$scan_log" \
            && [ "$(cksum <"$own/spamassassin/local.cf")" = "$own_rule_before" ]; then
        ok "a local.cf that is already in the spamassassin folder is used and left as it is"
    else
        fail "the local.cf in the spamassassin folder was not taken up, or was changed"
    fi

    # The administrator's account gets a real protection level: by default a new
    # Maia account lets everything through.
    sql <<SQL
UPDATE policy SET virus_lover = 'N', spam_lover = 'N', banned_files_lover = 'N', bad_header_lover = 'N',
       bypass_virus_checks = 'N', bypass_spam_checks = 'N', bypass_banned_checks = 'N', bypass_header_checks = 'N',
       spam_tag_level = -999, spam_tag2_level = 5, spam_kill_level = 5
 WHERE id = (SELECT policy_id FROM users WHERE email = '$admin');
SQL

    lmtp() { docker exec "$sink" python /send-mail.py --host "$scan" --to "$admin" "$@"; }
    lmtp --kind clean --subject "Maia clean test" || fail "the clean message could not be handed over"
    # The GTUBE message also fires MAIA_TEST_OWN_RULE. Taking its row out of
    # maia_sa_rules makes it a rule Maia has not seen before, which maiad
    # adds while it stores the message. With PostgreSQL that used to fail
    # (DBD::Pg's last_insert_id under maiad's taint checks), and the message
    # was refused for now (451) the first time.
    echo "DELETE FROM maia_sa_rules WHERE rule_name = 'MAIA_TEST_OWN_RULE';" | sql
    rules_before=$(echo "SELECT COALESCE(MAX(id), 0) FROM maia_sa_rules;" | sql | tr -d '[:space:]')
    spam_answer=$(lmtp --kind spam --subject "Maia GTUBE test") || fail "the spam message could not be handed over"
    new_rule=$(echo "SELECT COUNT(*) FROM maia_sa_rules WHERE rule_name = 'MAIA_TEST_OWN_RULE' AND id > $rules_before;" | sql | tr -d '[:space:]')
    if grep -q '^answer: 2' <<<"$spam_answer" && [ "$new_rule" = 1 ]; then
        ok "a spam that fires a rule Maia has not seen before is accepted the first time, and the rule is added"
    else
        fail "a spam that fires a rule Maia has not seen before: ${spam_answer:-no answer}, rule added: $new_rule"
    fi
    lmtp --kind virus --subject "Maia EICAR test" || fail "the virus message could not be handed over"

    # sink_subject SUBJECT: did the mail server receive a message with that subject?
    sink_subject() { [ -n "$(docker logs "$sink" 2>/dev/null | grep -F "\"subject\": \"$1\"")" ]; }
    # quarantined SUBJECT TYPES: how many quarantine entries of those types?
    quarantined() {
        echo "SELECT COUNT(*) FROM maia_mail m JOIN maia_mail_recipients r ON r.mail_id = m.id
               WHERE m.subject = '$1' AND r.type IN ($2);" | sql | tr -d '[:space:]'
    }

    if sink_subject "Maia clean test"; then
        ok "the clean message came back out to the mail server"
    else
        fail "the clean message did not reach the re-injection listener"
    fi

    if [ "$(quarantined 'Maia GTUBE test' "'S','P'")" = 1 ]; then
        ok "the GTUBE message is in the spam quarantine"
    else
        fail "the GTUBE message is not in the spam quarantine"
    fi
    if sink_subject "Maia GTUBE test"; then fail "the GTUBE message was delivered"; else ok "the GTUBE message was not delivered"; fi
    own_rule=$(echo "SELECT COUNT(*) FROM maia_sa_rules_triggered t JOIN maia_sa_rules r ON r.id = t.rule_id
                      JOIN maia_mail m ON m.id = t.mail_id
                     WHERE r.rule_name = 'MAIA_TEST_OWN_RULE' AND m.subject = 'Maia GTUBE test';" | sql | tr -d '[:space:]')
    if [ "$own_rule" = 1 ]; then
        ok "the rule from the administrator's own local.cf fired on that message"
    else
        fail "the rule from the spamassassin folder's local.cf did not fire (count: $own_rule)"
    fi
    own_plugin=$(echo "SELECT COUNT(*) FROM maia_sa_rules_triggered t JOIN maia_sa_rules r ON r.id = t.rule_id
                        JOIN maia_mail m ON m.id = t.mail_id
                       WHERE r.rule_name = 'MAIA_TEST_OWN_PLUGIN' AND m.subject = 'Maia GTUBE test';" | sql | tr -d '[:space:]')
    if [ "$own_plugin" = 1 ]; then
        ok "so did a rule from another .cf that needs a plugin of the administrator's own, loaded by a .pre"
    else
        fail "the rule that needs the folder's own plugin did not fire (count: $own_plugin)"
        docker logs "$scan" 2>&1 | grep -i -e MaiaTestPlugin -e 'lint' | tail -n 5
    fi

    # --- Chinese text in GB18030 -------------------------------------------------
    # Subject and body hold the euro sign and U+3400, which GBK lacks: right
    # only with Encode::HanExtra, which maiad loads itself and SpamAssassin is
    # given by the image's maia-encodings.pre.
    gb_subject="价格 € 㐀 Maia GB18030 test"
    lmtp --kind gb18030-spam --subject "$gb_subject" || fail "the GB18030 message could not be handed over"
    gb_stored() {
        case "$db_type" in
            pgsql) echo "SELECT encode(convert_to(subject, 'UTF8'), 'hex') FROM maia_mail WHERE subject LIKE '%Maia GB18030 test';" ;;
            *)     echo "SELECT LOWER(HEX(subject)) FROM maia_mail WHERE subject LIKE '%Maia GB18030 test';" ;;
        esac | sql | tr -d '[:space:]'
    }
    gb_want=$(printf '%s' "$gb_subject" | od -An -tx1 | tr -d ' \n')
    gb_there() { [ -n "$(gb_stored)" ]; }
    if wait_until 60 gb_there && [ "$(gb_stored)" = "$gb_want" ]; then
        ok "a subject in GB18030 is stored as written, euro sign and rarer ideograph included"
    else
        fail "the GB18030 subject is stored as '$(gb_stored)', expected '$gb_want'"
    fi
    gb_rule=$(echo "SELECT COUNT(*) FROM maia_sa_rules_triggered t JOIN maia_sa_rules r ON r.id = t.rule_id
                     JOIN maia_mail m ON m.id = t.mail_id
                    WHERE r.rule_name = 'MAIA_TEST_GB18030' AND m.subject LIKE '%Maia GB18030 test';" | sql | tr -d '[:space:]')
    if [ "$gb_rule" = 1 ]; then
        ok "SpamAssassin's rules saw the GB18030 body decoded in full (a rule for U+3400 fired)"
    else
        fail "the rule for U+3400 did not fire on the GB18030 message (count: $gb_rule)"
    fi
    # The same message by SpamAssassin's own command, in the filter, with this
    # image's settings and without maia-encodings.pre: is it the image's plugin
    # that makes the difference, or would SpamAssassin load the module itself?
    # gb_decoded SETTINGS: what SpamAssassin, in the filter, logs about decoding
    # the GB18030 message, reading its settings from that folder.
    gb_decoded() {
        docker exec "$sink" python /send-mail.py --host x --to "$admin" --kind gb18030-spam --subject x --print \
            | docker exec -i -u maia "$scan" sh -c '
                  spamassassin --siteconfigpath="$1" -D message -L -t >/dev/null 2>/tmp/gb.log
                  grep -o "message: decoded as [a-z-]* *charset [A-Za-z0-9-]*" /tmp/gb.log | sort -u | tr "\n" " "' sh "$1"
    }
    with=$(gb_decoded "$sa_etc")
    # The settings files only: sa-update's key folder is root's alone.
    docker exec -u maia "$scan" sh -c "rm -rf /tmp/sa-site && mkdir /tmp/sa-site \
        && find $sa_etc -maxdepth 1 -type f -exec cp {} /tmp/sa-site/ \; \
        && rm /tmp/sa-site/maia-encodings.pre" || fail "the settings without maia-encodings.pre could not be put together"
    without=$(gb_decoded /tmp/sa-site)
    echo "     SpamAssassin, with the image's settings: ${with:-nothing logged}"
    echo "     SpamAssassin, without maia-encodings.pre: ${without:-nothing logged}"
    case "$with" in
        *"charset gb18030"*) ok "SpamAssassin decodes GB18030 text as GB18030" ;;
        *) fail "SpamAssassin does not decode GB18030 text as GB18030: $with" ;;
    esac
    case "$without" in
        *"charset gb18030"*) fail "SpamAssassin decodes GB18030 in full without the image's plugin too: maia-encodings.pre is not needed" ;;
        *) ok "without the image's plugin it does not: SpamAssassin does not load Encode::HanExtra itself" ;;
    esac
    # maia-cron's SpamAssassin, which learns from mail people confirm, gets the
    # module too.
    if docker run --rm --entrypoint spamassassin "$CRON_IMAGE" -D maia --lint 2>&1 | grep -q 'Encode::HanExtra loaded'; then
        ok "maia-cron's SpamAssassin loads Encode::HanExtra as well"
    else
        fail "maia-cron's SpamAssassin does not load Encode::HanExtra"
    fi
    senders=$(echo "SELECT COUNT(*) FROM txrep WHERE username = '$bayes_user';" | sql | tr -d '[:space:]')
    if [ "${senders:-0}" -ge 1 ]; then
        ok "SpamAssassin keeps the senders' reputation in the txrep table ($senders so far, under '$bayes_user')"
    else
        fail "the filter scanned mail but wrote nothing to the txrep table"
        docker logs "$scan" 2>&1 | grep -i -e txrep -e welcomelist | tail -n 5
    fi
    # The spam test message scores a thousand points, and reputation works as
    # it should: mail from the same sender would now be pulled toward that.
    # The messages that follow are judged afresh.
    echo "DELETE FROM txrep;" | sql

    if [ "$(quarantined 'Maia EICAR test' "'V'")" = 1 ]; then
        ok "the EICAR message is in the virus quarantine"
    else
        fail "the EICAR message is not in the virus quarantine"
    fi
    if sink_subject "Maia EICAR test"; then fail "the EICAR message was delivered"; else ok "the EICAR message was not delivered"; fi

    rules=$(echo "SELECT COUNT(*) FROM maia_sa_rules;" | sql | tr -d '[:space:]')
    if [ "${rules:-0}" -gt 0 ]; then
        ok "the filter's SpamAssassin rule names are in the database ($rules)"
    else
        fail "the filter loaded no SpamAssassin rule names"
    fi

    echo "quarantine now holds (subject, type):"
    echo "SELECT m.subject, r.type FROM maia_mail m JOIN maia_mail_recipients r ON r.mail_id = m.id ORDER BY m.id;" | sql | sed 's/^/     /'

    # Regression tests for fixes to maiad and Maia's scripts (tests/regressions.sh).
    . "$root/tests/regressions.sh"

    # --- limits on maiad -----------------------------------------------------------
    # maiad_master: the process ID of maiad's master process, as the supervisor has it.
    maiad_master() { docker exec "$scan" cat /run/maia/maiad.supervised.pid 2>/dev/null; }
    # Each line: "maiad PID address-space-limit oom_score_adj" for every maiad
    # process, and "clamd PID - oom_score_adj". On FreeBSD, which has no
    # /proc in a container, procstat gives the limit, in its own units:
    # "expected" is what it shows for 1G, set as maia-scan-run sets it. FreeBSD
    # has no preference for whom to stop when memory runs out ("-").
    if [ "$MAIA_OS" = FreeBSD ]; then
        processes=$(docker exec "$scan" bash -c '
            . /usr/local/lib/maia/platform.sh
            vm() { awk '\''$3 == "vmemoryuse" { print $4 }'\''; }
            echo "expected - $(bash -c '\''ulimit -v 1048576; exec procstat -l $$'\'' | vm) -"
            for p in $(maia_pids_of maiad); do echo "maiad $p $(procstat -l "$p" | vm) -"; done
            for p in $(maia_pids_of clamd); do echo "clamd $p - -"; done')
        memory_limit=$(awk '$1 == "expected" { print $3 }' <<<"$processes")
    else
        processes=$(docker exec "$scan" sh -c '
            for p in /proc/[0-9]*; do
                name=$(cat "$p/comm" 2>/dev/null) || continue
                case "$name" in
                    maiad*) echo "maiad ${p#/proc/} $(awk "/Max address space/ {print \$4}" "$p/limits") $(cat "$p/oom_score_adj")" ;;
                    clamd) echo "clamd ${p#/proc/} - $(cat "$p/oom_score_adj")" ;;
                esac
            done')
        memory_limit=1073741824
    fi
    children=$(grep -c '^maiad ' <<<"$processes" || true)
    if [ "$children" = 9 ]; then
        ok "maiad runs its master and 8 processes, the default"
    else
        fail "expected maiad's master and 8 processes, found $children maiad processes"
        echo "$processes" | sed 's/^/     /'
    fi
    if [ -n "$memory_limit" ] && [ "$(grep '^maiad ' <<<"$processes" | awk '{print $3}' | sort -u)" = "$memory_limit" ]; then
        ok "every maiad process is limited to 1G of memory (MAIA_SCAN_TASK_MEMORY)"
    else
        fail "address space limits of maiad's processes: $(grep '^maiad ' <<<"$processes" | awk '{print $3}' | sort -u | tr '\n' ' '), not ${memory_limit:-known}"
    fi
    if [ "$MAIA_OS" = FreeBSD ]; then
        echo "note - FreeBSD has no out-of-memory preference for a process: whether maiad or clamd goes first at the container's memory ceiling is not set"
    elif [ "$(grep '^maiad ' <<<"$processes" | awk '{print $4}' | sort -u)" = 700 ] \
            && [ "$(grep '^clamd ' <<<"$processes" | awk '{print $4}')" = 0 ]; then
        ok "at the container's memory ceiling the kernel would pick a maiad process before clamd"
    else
        fail "out-of-memory preferences: $(tr '\n' ';' <<<"$processes")"
    fi
    scan_log=$(docker logs "$scan" 2>&1)
    if grep -q -F 'no nightly restart of maiad (MAIA_SCAN_RESTART_AT=off)' <<<"$scan_log"; then
        ok "MAIA_SCAN_RESTART_AT=off leaves the nightly restart out"
    else
        fail "a filter with MAIA_SCAN_RESTART_AT=off does not say that there is no nightly restart"
    fi

    # --- the health check ------------------------------------------------------------
    healthy() { [ "$(docker inspect -f '{{.State.Health.Status}}' "$scan" 2>/dev/null)" = healthy ]; }
    if docker exec "$scan" maia-scan-probe && wait_until 45 healthy; then
        ok "the probe gets through its dialogue with maiad, and Docker reports the filter healthy"
    else
        fail "health: $(docker inspect -f '{{.State.Health.Status}}' "$scan" 2>&1), $(docker exec "$scan" maia-scan-healthcheck 2>&1)"
    fi
    probe_users=$(echo "SELECT COUNT(*) FROM users WHERE email LIKE '%maia-scan-probe%';" | sql | tr -d '[:space:]')
    if [ "$probe_users" = 0 ]; then ok "the probe leaves nothing in the database"; else fail "the probe's address is in the users table"; fi

    # --- maiad started again in place ---------------------------------------------------
    # wait_restart BEFORE: until maiad has a new master and answers the probe.
    wait_restart() {
        local before=$1 attempt now
        for attempt in $(seq 1 45); do
            sleep 2
            now=$(maiad_master)
            if [ -n "$now" ] && [ "$now" != "$before" ] && docker exec "$scan" maia-scan-probe --quiet; then return 0; fi
        done
        return 1
    }
    # When new SpamAssassin rules arrive, maiad alone is started again. Ask for
    # that the way the updater does and see the filter answer again.
    before=$(maiad_master)
    docker exec "$scan" sh -c 'echo "new SpamAssassin rules have arrived" >/run/maia/restart-maiad && kill -TERM "$(cat /run/maia/maiad.supervised.pid)"'
    if wait_restart "$before" && grep -q 'starting maiad again: new SpamAssassin rules' <<<"$(docker logs "$scan" 2>&1)" \
            && [ "$(docker inspect -f '{{.State.Running}}' "$scan")" = "true" ]; then
        ok "maiad starts again in place for new rules; clamd keeps running"
    else
        fail "maiad did not come back after a rules reload"
    fi

    # --- maiad failing message after message ----------------------------------------------
    # clamd's socket is closed to maiad, so every message fails where the virus
    # scan should happen; clamd itself runs on, and the supervisor still
    # reaches it as root.
    failures_now() { docker exec "$scan" sh -c 'head -n 1 /run/maia/failures 2>/dev/null' | tr -d '[:space:]'; }
    before=$(maiad_master)
    docker exec "$scan" chmod 000 /run/clamav/clamd.ctl
    answer=$(lmtp --kind clean --subject "Maia failing 1" 2>&1) || true
    if grep -q '^answer: 45' <<<"$answer"; then
        ok "a message maiad cannot scan is refused for now, for the mail server to try again: ${answer#answer: }"
    else
        fail "with clamd out of maiad's reach the message got: $answer"
    fi
    sleep 1
    if [ "$(failures_now)" = 1 ]; then
        ok "and it is counted from maiad's log"
    else
        fail "after one failed message the count is '$(failures_now)'"
        docker logs "$scan" 2>&1 | grep -i -e trouble -e 'failing 1' | tail -n 5
    fi
    lmtp --kind clean --subject "Maia failing 2" >/dev/null 2>&1
    lmtp --kind clean --subject "Maia failing 3" >/dev/null 2>&1
    if wait_restart "$before" && grep -q 'maia-scan: maiad failed on its last 3 messages; the last error: .*TROUBLE' <<<"$(docker logs "$scan" 2>&1)"; then
        ok "after three failed messages in a row maiad is started again, and the log says why"
    else
        fail "three failed messages in a row did not get maiad started again"
        docker logs "$scan" 2>&1 | grep 'maia-scan:' | tail -n 8
    fi
    # Still broken: three more failures. This time maiad stays as it is.
    before=$(maiad_master)
    for n in 4 5 6; do lmtp --kind clean --subject "Maia failing $n" >/dev/null 2>&1; done
    held() { grep -q 'did not help, so that is not repeated before' <<<"$(docker logs "$scan" 2>&1)"; }
    if wait_until 30 held && [ "$(maiad_master)" = "$before" ]; then
        ok "when that does not help, it is not repeated within the hour, and the log says so"
    else
        fail "three more failures: no back-off message, or maiad was started yet again"
        docker logs "$scan" 2>&1 | grep 'maia-scan:' | tail -n 8
    fi
    if docker exec "$scan" maia-scan-healthcheck >/dev/null 2>&1; then
        fail "the health check calls a filter healthy that fails every message"
    else
        ok "meanwhile the health check reports the filter unhealthy: $(docker exec "$scan" maia-scan-healthcheck 2>&1 | cut -c1-90)"
    fi
    # Repaired: the next message goes through and the count is back at zero.
    docker exec "$scan" chmod 666 /run/clamav/clamd.ctl
    health_ok() { docker exec "$scan" maia-scan-healthcheck >/dev/null 2>&1; }
    if lmtp --kind clean --subject "Maia working again" && sleep 1 && [ "$(failures_now)" = 0 ] \
            && wait_until 20 health_ok; then
        ok "once a message goes through again, the count is back at zero and the filter healthy"
    else
        fail "after the repair: count '$(failures_now)', health: $(docker exec "$scan" maia-scan-healthcheck 2>&1)"
    fi

    # --- the nightly restart ------------------------------------------------------------
    if [ -n "$nightly_at" ]; then
        third() { docker exec "$scan3" "$@"; }
        nightly_log() { docker logs "$scan3" 2>&1; }
        if wait_for_scan "$scan3" && grep -q "nightly restart of maiad at $nightly_at\$" <<<"$(nightly_log)"; then
            ok "a filter told MAIA_SCAN_RESTART_AT=$nightly_at says so at its start"
        else
            fail "the filter for the nightly restart did not come up, or does not name $nightly_at"
        fi
        if ! grep -q 'starting maiad again: the nightly restart' <<<"$(nightly_log)"; then
            # Not there yet: something left in the work folder has to be gone afterwards.
            third touch /var/lib/maia/tmp/left-from-yesterday 2>/dev/null || true
        fi
        nightly_done() { grep -q 'starting maiad again: the nightly restart' <<<"$(nightly_log)"; }
        nightly_up() { third maia-scan-probe --quiet; }
        if wait_until 240 nightly_done && wait_until 90 nightly_up; then
            ok "at $nightly_at maiad is started again in place, and answers afterwards"
        else
            fail "no nightly restart at $nightly_at (now $(date -u +%H:%M:%S))"
            nightly_log | grep 'maia-scan:' | tail -n 8
        fi
        if third test -e /var/lib/maia/tmp/left-from-yesterday; then
            fail "the nightly restart left maiad's work folder as it was"
        else
            ok "maiad's work folder is cleared on the way"
        fi
        if [ "$(nightly_log | grep -c 'starting maiad again: the nightly restart')" = 1 ]; then
            ok "once, not again and again"
        else
            fail "the nightly restart happened $(nightly_log | grep -c 'starting maiad again: the nightly restart') times"
        fi
        docker rm -f -v "$scan3" >/dev/null 2>&1 || true
    else
        echo "note - the nightly restart is tested with maia-database only (and not in the last minutes before midnight UTC)"
    fi

    # --- DCC, in an image built with it ---------------------------------------------------
    if docker run --rm --entrypoint sh "$SCAN_IMAGE" -c "command -v dccproc || ls /var/dcc $sa_etc/*dcc* 2>/dev/null | grep ." >/dev/null 2>&1; then
        fail "the ordinary filter image has DCC in it"
    else
        ok "the ordinary filter image has no DCC in it"
    fi
    if [ "$dcc_tested" = 1 ]; then
        with_dcc() { docker exec "$scan_dcc" "$@"; }
        # asked: what SpamAssassin, run as maiad's user, says about DCC for one message.
        asked() {
            with_dcc sh -c 'printf "%s\n" "From: sender@example.net" "To: admin@example.com" "Subject: a test for DCC" "" \
                    "This is a test message with enough ordinary words in its body for a checksum." >/tmp/dcc-test.eml
                maia-as-maia spamassassin -D dcc -t </tmp/dcc-test.eml 2>&1 | grep "dbg: dcc: "' 2>&1
        }
        dcc_socket() { with_dcc test -S /var/dcc/dccifd; }
        if wait_for_scan "$scan_dcc" && with_dcc dccproc -V >/dev/null 2>&1 \
                && grep -q 'maia-scan: dccifd started' <<<"$(docker logs "$scan_dcc" 2>&1)" && wait_until 30 dcc_socket; then
            ok "a filter built with DCC has dccproc, and keeps dccifd running: $(with_dcc dccproc -V 2>&1 | head -n 1)"
        else
            fail "the filter built with DCC did not come up with dccifd"
            docker logs "$scan_dcc" 2>&1 | grep -i -e dcc -e 'maia-scan:' | tail -n 10
        fi
        answer=$(asked)
        if grep -q 'dcc: dccifd ' <<<"$answer" && ! grep -q 'dcc: dccifd is not available' <<<"$answer"; then
            ok "SpamAssassin there asks DCC through dccifd"
        else
            fail "SpamAssassin does not find dccifd:"; echo "$answer" | tail -n 8
        fi
        echo "note - what DCC answered (it needs UDP port 6277 out to the Internet): $(grep -E 'dcc: (dccifd parsed|dccifd got|check|failed|.*X-DCC)' <<<"$answer" | sed 's/^.*dbg: dcc: //' | tail -n 2 | tr '\n' ';')"
        # dccifd is stopped: until the supervisor has it back, SpamAssassin
        # falls back to running dccproc for the message.
        with_dcc sh -c 'kill "$(cat /run/maia/dccifd.pid)"' || fail "dccifd could not be stopped for the test"
        sleep 1
        answer=$(asked)
        if grep -q 'dcc: dccifd is not available' <<<"$answer" && grep -q 'dcc: dccproc ' <<<"$answer"; then
            ok "with dccifd gone, SpamAssassin runs dccproc for the message"
        else
            fail "without dccifd SpamAssassin did not turn to dccproc:"; echo "$answer" | tail -n 8
        fi
        if wait_until 40 dcc_socket && grep -q 'maia-scan: dccifd stopped' <<<"$(docker logs "$scan_dcc" 2>&1)" \
                && [ "$(docker inspect -f '{{.State.Running}}' "$scan_dcc")" = "true" ]; then
            ok "dccifd is started again, and the filter kept running meanwhile"
        else
            fail "dccifd did not come back after it was stopped"
            docker logs "$scan_dcc" 2>&1 | grep -i -e dcc | tail -n 8
        fi
        docker rm -f -v "$scan_dcc" >/dev/null 2>&1 || true
    fi

    # --- the 7-Zip decoder, in an image whose maiad has it ------------------------------
    # The EICAR file again, this time compressed into an .lzma file. ClamAV
    # does not open that format, so the message is only caught if maiad
    # unpacks the attachment with 7-Zip before the scan.
    if [ "$sevenzip_tested" = 1 ]; then
        if wait_for_scan "$scan_7zip" \
                && docker exec "$scan_7zip" grep -q '^sub do_7zip' /usr/local/sbin/maiad; then
            ok "a filter from the image with the 7-Zip decoder started"
            docker exec "$sink" python /send-mail.py --host "$scan_7zip" --to "$admin" \
                --kind lzma-virus --subject "Maia LZMA EICAR test" \
                || fail "the message with the .lzma attachment could not be handed over"
            lzma_caught() { [ "$(quarantined 'Maia LZMA EICAR test' "'V'")" = 1 ]; }
            if wait_until 60 lzma_caught; then
                ok "a virus inside an .lzma file, which ClamAV does not open, is found once maiad unpacks it with 7-Zip"
            else
                fail "the EICAR file inside an .lzma attachment was not found"
                docker logs "$scan_7zip" 2>&1 | grep -i -e 7zip -e 7-zip -e sevenzip -e 'Decoding of' | tail -n 8
                docker logs "$scan_7zip" 2>&1 | tail -n 15
            fi
            if sink_subject "Maia LZMA EICAR test"; then fail "the message with the .lzma attachment was delivered"; else ok "that message was not delivered"; fi

            # --- PostgreSQL: mail is stored and read back byte for byte ------------
            # The schema keeps the mail itself in bytea columns. A message with
            # backslashes and raw 8-bit text goes through the filter from the
            # newer Maia source, which binds such values as binary: an older
            # maiad is refused by the database over the backslashes and
            # answers 451. Then the web interface has to show and release
            # exactly what was sent. The older layout, with the mail in a text
            # column, keeps ASCII as it was sent, backslashes included, but not
            # raw 8-bit text (docs/database-layout.txt in the Maia
            # source): there only the ASCII part is checked.
            if [ "$db_type" = pgsql ]; then
                bytes_line='MAIA-BYTES C:\Users\tog let’s café'
                bytes_json=$(python3 -c 'import json, sys; print(json.dumps(sys.argv[1]))' "$bytes_line")
                if [ "$kind" = postgres-text ]; then
                    want_line='MAIA-BYTES C:\Users\tog'
                    want_what='its ASCII text and backslashes'
                    want_json=$(python3 -c 'import json, sys; print(json.dumps(sys.argv[1]))' "$want_line")
                    marked_want="\"marked\": [${want_json%\"}"
                    # "C:\Users\tog", as the bytes sent
                    want_bytes="position('\\x433a5c55736572735c746f67'::bytea in $pg_contents_bytes) > 0"
                else
                    want_line=$bytes_line
                    want_what='its bytes'
                    marked_want="\"marked\": [$bytes_json]"
                    # "let’s" as UTF-8, and "C:\Users\tog", each as the bytes sent
                    want_bytes="position('\\x6c6574e2809973'::bytea in $pg_contents_bytes) > 0
                                AND position('\\x433a5c55736572735c746f67'::bytea in $pg_contents_bytes) > 0"
                fi
                if docker exec "$sink" python /send-mail.py --host "$scan_7zip" --to "$admin" \
                        --kind 8bit-virus --subject "Maia stored bytes test"; then
                    ok "a message with backslashes and 8-bit text is accepted on PostgreSQL"
                else
                    fail "the message with backslashes and 8-bit text was not accepted"
                    { docker logs "$scan_7zip" 2>&1 | grep -i -e bytea -e TROUBLE | tail -n 5; } || true
                fi
                bytes_stored() { [ "$(quarantined 'Maia stored bytes test' "'V'")" = 1 ]; }
                wait_until 60 bytes_stored || true
                exact=$(echo "SELECT COUNT(*) FROM maia_mail WHERE subject = 'Maia stored bytes test'
                               AND $want_bytes;" | sql | tr -d '[:space:]')
                if [ "$exact" = 1 ]; then
                    ok "it is in the quarantine with $want_what as they were sent"
                else
                    fail "the message is not stored with $want_what as they were sent (matching rows: $exact)"
                fi
                if [ "$kind" = postgres-text ]; then
                    echo "note - the older layout does not keep raw 8-bit text as it was sent: the 8-bit part is not checked"
                fi
                bytes_id=$(echo "SELECT id FROM maia_mail WHERE subject = 'Maia stored bytes test';" | sql | tr -d '[:space:]')
                admin_id=$(echo "SELECT id FROM maia_users WHERE user_name = '$admin';" | sql | tr -d '[:space:]')
                bytes_token=$(echo "SELECT token FROM maia_mail_recipients WHERE mail_id = ${bytes_id:-0};" | sql | tr -d '[:space:]')

                # pg_pages BASE: log in, then fetch the virus quarantine and the
                # message. Sets list_ok and view_ok to 1 where the page shows
                # what it should; leaves the session in $pg_jar.
                pg_jar=$(mktemp)
                pg_pages() {
                    local page
                    list_ok=0; view_ok=0
                    : >"$pg_jar"
                    curl -s -o /dev/null -c "$pg_jar" -b "$pg_jar" \
                        -d "username=$admin" --data-urlencode "pwd=$admin_pw" -d 'super=' -d 'offset=0' \
                        -d 'language=en' -d 'charset=UTF-8' -d 'submit=Login' "$1/hosted-mail/xlogin.php" || true
                    page=$(curl -s -b "$pg_jar" "$1/hosted-mail/list-cache.php?cache_type=virus" || true)
                    if grep -q -F 'Maia stored bytes' <<<"$page" && grep -q -F 'sender@example.net' <<<"$page"; then list_ok=1; fi
                    page=$(curl -s -b "$pg_jar" "$1/hosted-mail/view.php?id=$bytes_id&cache_type=virus" || true)
                    if grep -q -F "$want_line" <<<"$page"; then view_ok=1; fi
                }

                # For information: the web interface of the image under test.
                pg_pages "$base"
                echo "note - $WEB_IMAGE on PostgreSQL: quarantine list $([ "$list_ok" = 1 ] && echo shown || echo 'NOT shown'), message text $([ "$view_ok" = 1 ] && echo 'shown as sent' || echo 'NOT shown as sent')"

                if [ -n "$WEB_FORK_IMAGE" ] && docker image inspect "$WEB_FORK_IMAGE" >/dev/null 2>&1; then
                    docker rm -f -v "$web_fork" >/dev/null 2>&1 || true
                    docker run -d --name "$web_fork" --network "$net" -p 127.0.0.1::80 \
                        -e MAIA_DB_TYPE="$db_type" -e MAIA_DB_HOST="$db" -e MAIA_DB_PASSWORD="$pass" \
                        -e MAIA_URL_PATH=/mail -e MAIA_EXTRA_PATHS=/hosted-mail \
                        -e MAIA_DEFAULT_LANGUAGE=en \
                        "${mail_env[@]}" \
                        "$WEB_FORK_IMAGE" >/dev/null
                    fork_up() { docker exec "$web_fork" maia-web-healthcheck 2>/dev/null; }
                    if wait_until 120 fork_up; then
                        fork_base="http://127.0.0.1:$(docker port "$web_fork" 80/tcp | head -n 1 | sed 's/.*://')"
                        pg_pages "$fork_base"
                        if [ "$list_ok" = 1 ]; then
                            ok "the quarantine list shows the message and its sender (web interface that reads bytea)"
                        else
                            fail "the quarantine list does not show the message and its sender"
                            { curl -s -b "$pg_jar" "$fork_base/hosted-mail/list-cache.php?cache_type=virus" | grep -i -e error -e warning -e resource | head -n 5; } || true
                        fi
                        if [ "$view_ok" = 1 ]; then
                            ok "the message viewer shows $want_what as they were sent"
                        else
                            fail "the message viewer does not show the text as it was sent"
                            { curl -s -b "$pg_jar" "$fork_base/hosted-mail/view.php?id=$bytes_id&cache_type=virus" | grep -i -e MAIA-BYTES -e error -e warning | head -n 5; } || true
                        fi
                        # Release it, the way the link in a digest does. Where
                        # the link opens a page that asks first, send that
                        # page's form; an older Maia source acts on the link itself.
                        rescue_answer=$(curl -s -i -c "$pg_jar" -b "$pg_jar" \
                            "$fork_base/hosted-mail/rescue.php?id=$admin_id&euid=$admin_id&token=$bytes_token&type=virus" || true)
                        if grep -q 'name="digestconfirm"' <<<"$rescue_answer"; then
                            rescue_ufid=$(sed -n 's/.*name="ufid" value="\([^"]*\)".*/\1/p' <<<"$rescue_answer" | head -n 1)
                            rescue_action=$(sed -n 's/.*<form method="post" action="\([^"]*\)".*/\1/p' <<<"$rescue_answer" | head -n 1 | sed 's/&amp;/\&/g')
                            rescue_answer=$(curl -s -i -c "$pg_jar" -b "$pg_jar" --data-urlencode "ufid=$rescue_ufid" -d 'digest_confirm=x' \
                                "$fork_base/hosted-mail/$rescue_action" || true)
                        fi
                        released() { docker logs "$sink" 2>/dev/null | grep -F '"subject": "Maia stored bytes test"' | grep -q -F "$marked_want"; }
                        if wait_until 30 released; then
                            ok "released from the quarantine, the message arrives with $want_what as they were sent"
                        else
                            fail "the released message did not arrive with $want_what intact"
                            echo "       ids: user '$admin_id', mail '$bytes_id', token of ${#bytes_token} characters"
                            { head -c 1500 <<<"$rescue_answer" | tr -d '\r' | grep -v '^$' | head -n 25; } || true
                            { docker logs "$sink" 2>/dev/null | grep -F 'Maia stored bytes test' | tail -n 2; } || true
                            { docker logs "$web_fork" 2>&1 | tail -n 12; } || true
                        fi
                    else
                        fail "the web interface from $WEB_FORK_IMAGE did not start"
                        docker logs "$web_fork" 2>&1 | tail -n 12
                    fi
                    docker rm -f -v "$web_fork" >/dev/null 2>&1 || true
                else
                    skipped "there is no image for WEB_FORK_IMAGE, so reading stored mail back through the web interface is not tested"
                fi
                rm -f "$pg_jar"
            fi
        else
            fail "the filter from $SCAN_7ZIP_IMAGE did not start, or its maiad has no 7-Zip decoder"
            docker logs "$scan_7zip" 2>&1 | tail -n 12
        fi
        docker rm -f -v "$scan_7zip" >/dev/null 2>&1 || true
    fi

    # --- a Bayes database for each account, in a maiad that has it ------------------
    # One more filter, started with MAIA_PER_USER_BAYES=1. The
    # administrator's own Bayes database is taught that a gardening newsletter
    # is spam; a second account has no database of its own. A newsletter to
    # both must then be scanned twice: with the administrator's database, which
    # calls it spam, and with the site-wide one, which does not; and stored
    # once for each of them.
    if docker exec "$scan" grep -q '^\$sa_per_user_bayes' /usr/share/maia/maiad.conf.tmpl; then
        bayes_dir=$(mktemp -d)
        mkdir "$bayes_dir/scan" "$bayes_dir/spamassassin"
        # Two rules that make one test message spam beyond doubt, in header
        # and body, which is what SpamAssassin wants before it learns a
        # message by itself.
        cat >"$bayes_dir/spamassassin/maia-bayes-test.cf" <<'CF'
header   MAIA_TEST_CLEAR_HEADER Subject =~ /Maia own Bayes clear spam/
score    MAIA_TEST_CLEAR_HEADER 5
body     MAIA_TEST_CLEAR_BODY /maiabayesclearspam/
score    MAIA_TEST_CLEAR_BODY 9
CF
        chmod -R u=rwX,go=rX "$bayes_dir"
        second=second-bayes@example.com
        bayes_subject="Maia own Bayes test"
        garden=gardenia,quarterly,brochure,petunia,trellis,mulch,seedling,greenhouse,perennial,compost
        boats=invoice,boatyard,repair,harbor,anchor,dockside,propeller,rigging,mooring,keel
        docker rm -f -v "$scan_bayes" >/dev/null 2>&1 || true
        docker run -d --name "$scan_bayes" --network "$net" "${scan_env[@]}" \
            -e MAIA_REINJECT_HOST=smtp.test -e MAIA_REINJECT_PORT=2525 \
            -e MAIA_SCAN_ALLOW="$test_subnet" -e MAIA_PER_USER_BAYES=1 \
            -v "$bayes_dir/scan:/etc/maia/scan" -v "$bayes_dir/spamassassin:/etc/maia/spamassassin" \
            "$SCAN_IMAGE" >/dev/null
        bayes_up=0
        if wait_for_scan "$scan_bayes"; then bayes_up=1; fi
        # (read into a variable first: with pipefail, a grep -q that stops
        # reading early makes "docker logs" fail)
        bayes_start=$(docker logs "$scan_bayes" 2>&1 | grep 'SpamControl: ' || true)
        if [ "$bayes_up" = 1 ] && grep -q 'a Bayes database for each account is in use' <<<"$bayes_start"; then
            ok "with MAIA_PER_USER_BAYES=1, maiad says a Bayes database for each account is in use"

            # A second account with an address of its own, on the
            # administrator's policy; spam from 3.5 for both, so that what
            # the administrator's database adds is enough.
            admin_policy=$(echo "SELECT policy_id FROM users WHERE email = '$admin';" | sql | tr -d '[:space:]')
            admin_domain=$(echo "SELECT maia_domain_id FROM users WHERE email = '$admin';" | sql | tr -d '[:space:]')
            echo "INSERT INTO users (priority, policy_id, email, maia_user_id, maia_domain_id)
                  VALUES (7, $admin_policy, '$second', 0, $admin_domain);" | sql
            second_address=$(echo "SELECT id FROM users WHERE email = '$second';" | sql | tr -d '[:space:]')
            echo "INSERT INTO maia_users (user_name, primary_email_id) VALUES ('$second', $second_address);" | sql
            sql <<SQL
UPDATE users SET maia_user_id = (SELECT id FROM maia_users WHERE user_name = '$second')
 WHERE email = '$second';
INSERT INTO maia_stats (user_id) SELECT id FROM maia_users WHERE user_name = '$second';
UPDATE policy SET spam_kill_level = 3.5 WHERE id = $admin_policy;
SQL
            admin_id=$(echo "SELECT maia_user_id FROM users WHERE email = '$admin';" | sql | tr -d '[:space:]')
            second_id=$(echo "SELECT maia_user_id FROM users WHERE email = '$second';" | sql | tr -d '[:space:]')

            seed_out=$(docker exec -i -u maia "$scan_bayes" perl - "maia-user-$admin_id" "$garden" "$boats" \
                           <"$root/tests/seed-bayes.pl" 2>&1 || true)
            if grep -q "^taught maia-user-$admin_id" <<<"$seed_out" \
                    && [ "$(echo "SELECT COUNT(*) FROM bayes_vars WHERE username = 'maia-user-$admin_id' AND spam_count >= 200 AND ham_count >= 200;" | sql | tr -d '[:space:]')" = 1 ]; then
                ok "the administrator's own Bayes database (maia-user-$admin_id) is taught"
            else
                fail "the administrator's own Bayes database could not be taught"
                echo "$seed_out" | tail -n 8
            fi

            docker exec "$sink" python /send-mail.py --host "$scan_bayes" --from newsletter@example.org \
                --to "$admin,$second" --kind newsletter --subject "$bayes_subject" \
                || fail "the newsletter could not be handed over"

            # bayes_entries ACCOUNT TYPES: that account's entries for the newsletter, of those types
            bayes_entries() {
                echo "SELECT COUNT(*) FROM maia_mail m JOIN maia_mail_recipients r ON r.mail_id = m.id
                      WHERE m.subject = '$bayes_subject' AND r.recipient_id = $1 AND r.type IN ($2);" | sql | tr -d '[:space:]'
            }
            bayes_rule_hits() {
                echo "SELECT COUNT(*) FROM maia_sa_rules_triggered t JOIN maia_sa_rules s ON s.id = t.rule_id
                        JOIN maia_mail m ON m.id = t.mail_id JOIN maia_mail_recipients r ON r.mail_id = m.id
                      WHERE s.rule_name = 'BAYES_99' AND m.subject = '$bayes_subject' AND r.recipient_id = $1;" | sql | tr -d '[:space:]'
            }
            bayes_quarantined() { [ "$(bayes_entries "$admin_id" "'S','P'")" = 1 ]; }
            if wait_until 90 bayes_quarantined; then
                ok "the newsletter is in the administrator's spam quarantine"
            else
                fail "the newsletter is not in the administrator's spam quarantine"
            fi
            if [ "$(bayes_rule_hits "$admin_id")" = 1 ]; then
                ok "it was scanned with the administrator's own Bayes database (BAYES_99)"
            else
                fail "the administrator's copy of the newsletter has no BAYES_99"
            fi
            # sink_newsletter ADDRESS: did the mail server receive the newsletter for that address?
            sink_newsletter() { [ -n "$(docker logs "$sink" 2>/dev/null | grep -F "\"subject\": \"$bayes_subject\"" | grep -F "$1")" ]; }
            bayes_delivered() { sink_newsletter "$second"; }
            if wait_until 30 bayes_delivered; then
                ok "the same newsletter was delivered to the second account"
            else
                fail "the newsletter was not delivered to the second account"
            fi
            if sink_newsletter "$admin"; then
                fail "the newsletter was delivered to the administrator as well"
            else
                ok "and not to the administrator"
            fi
            if [ "$(bayes_entries "$second_id" "'S','P'")" = 0 ] && [ "$(bayes_rule_hits "$second_id")" = 0 ]; then
                ok "for the second account it is not spam, and has no BAYES_99"
            else
                fail "the second account's copy of the newsletter counts as spam or has BAYES_99"
            fi
            items=$(echo "SELECT COUNT(*) FROM maia_mail WHERE subject = '$bayes_subject';" | sql | tr -d '[:space:]')
            if [ "$items" = 1 ] || [ "$items" = 2 ]; then
                # The second account's item is gone again if that account does not keep clean mail.
                ok "the newsletter is stored separately for the two ($items item(s) kept)"
            else
                fail "expected 1 or 2 stored items for the newsletter, found $items"
            fi
            bayes_log=$(docker logs "$scan_bayes" 2>&1 | grep 'spam_scan: ' || true)
            if grep -qF "Bayes of maia-user-$admin_id for <$admin>" <<<"$bayes_log" \
                    && grep -F "site-wide Bayes for" <<<"$bayes_log" | grep -qF "<$second> (not enough learned yet)"; then
                ok "maiad's log names the Bayes database used for each of them"
            else
                fail "maiad's log does not name the Bayes database used for each recipient"
                echo "$bayes_log" | tail -n 6
            fi
            # To the site-wide database the newsletter is clear ham, which
            # SpamAssassin learns by itself; maiad passes it on to the second
            # account's own database, which is how that gets started.
            bayes_ham_started() {
                [ "$(echo "SELECT COUNT(*) FROM bayes_vars WHERE username = 'maia-user-$second_id' AND ham_count = 1 AND spam_count = 0;" | sql | tr -d '[:space:]')" = 1 ]
            }
            if wait_until 30 bayes_ham_started; then
                ok "a ham that SpamAssassin learned by itself is learned by the second account's own database too"
            else
                fail "the second account's own Bayes database did not learn the newsletter as ham"
            fi

            # The same with a message that is spam beyond doubt, for the
            # second account alone.
            docker exec "$sink" python /send-mail.py --host "$scan_bayes" --from bulk@example.org \
                --to "$second" --kind clear-spam --subject "Maia own Bayes clear spam" \
                || fail "the clear spam could not be handed over"
            bayes_started() {
                [ "$(echo "SELECT COUNT(*) FROM bayes_vars WHERE username = 'maia-user-$second_id' AND ham_count = 1 AND spam_count = 1;" | sql | tr -d '[:space:]')" = 1 ]
            }
            if wait_until 90 bayes_started; then
                ok "a spam that SpamAssassin learned by itself is learned by the second account's own database too"
            else
                fail "the second account's own Bayes database did not learn the clear spam"
                docker logs "$scan_bayes" 2>&1 | grep -e 'spam_scan: ' -e 'autolearn' | tail -n 6
            fi
            bayes_log=$(docker logs "$scan_bayes" 2>&1 | grep 'spam_scan: ' || true)
            if grep -qF "autolearn=spam by $bayes_user, also learned by maia-user-$second_id" <<<"$bayes_log"; then
                ok "and maiad's log says so"
            else
                fail "maiad's log does not say which databases learned the clear spam"
            fi
            echo "the filter's own account of it:"
            sed 's/^.*spam_scan: /     /' <<<"$bayes_log"

            # The administrator confirms the quarantined newsletter as spam.
            # process-quarantine.pl, run with MAIA_PER_USER_BAYES=1, must
            # teach it to the administrator's own
            # database as well as to the site-wide one.
            if docker run --rm --entrypoint grep "$CRON_IMAGE" -q '^\$sa_per_user_bayes' /usr/share/maia/maia.conf.tmpl; then
                bayes_count() {  # bayes_count USER COLUMN
                    echo "SELECT COALESCE(MAX($2), 0) FROM bayes_vars WHERE username = '$1';" | sql | tr -d '[:space:]'
                }
                cron_extra=(-e MAIA_PER_USER_BAYES=1 -e MAIA_PQ_LOG_LEVEL=debug)
                # First whatever earlier tests left confirmed, so that what
                # follows counts the newsletter alone.
                cron maia-cron-run process-quarantine.pl --learn </dev/null >/dev/null 2>&1 || true
                own_before=$(bayes_count "maia-user-$admin_id" spam_count)
                site_before=$(bayes_count "$bayes_user" spam_count)
                newsletter_id=$(echo "SELECT m.id FROM maia_mail m JOIN maia_mail_recipients r ON r.mail_id = m.id
                                      WHERE m.subject = '$bayes_subject' AND r.recipient_id = $admin_id;" | sql | tr -d '[:space:]')
                echo "UPDATE maia_mail_recipients SET type = 'C'
                      WHERE recipient_id = $admin_id AND mail_id = $newsletter_id;" | sql
                pq_out=$(cron maia-cron-run process-quarantine.pl --learn </dev/null 2>&1) || true
                cron_extra=()
                own_after=$(bayes_count "maia-user-$admin_id" spam_count)
                site_after=$(bayes_count "$bayes_user" spam_count)
                if [ "$own_after" = $((own_before + 1)) ]; then
                    ok "a confirmed spam is learned by the administrator's own Bayes database ($own_before -> $own_after)"
                else
                    fail "the administrator's own Bayes database did not learn the confirmed spam ($own_before -> $own_after)"
                    echo "$pq_out" | tail -n 15
                fi
                if [ "$site_after" = $((site_before + 1)) ]; then
                    ok "and by the site-wide one ($site_before -> $site_after)"
                else
                    fail "the site-wide Bayes database did not learn the confirmed spam ($site_before -> $site_after)"
                fi
                if grep -q "A Bayes database for each account is in use" <<<"$pq_out" \
                        && grep -q "Learned email $newsletter_id as spam for maia-user-$admin_id" <<<"$pq_out"; then
                    ok "process-quarantine.pl says a Bayes database for each account is in use, and what it taught"
                else
                    fail "process-quarantine.pl does not say a Bayes database for each account is in use, or what it taught"
                    echo "$pq_out" | tail -n 15
                fi
                if grep -q 'uninitialized value' <<<"$pq_out"; then
                    fail "process-quarantine.pl warns of an uninitialized value"
                    grep 'uninitialized value' <<<"$pq_out" | sort -u
                fi
            else
                skipped "this Maia source's process-quarantine.pl has no \$sa_per_user_bayes, so confirmations are not tested"
            fi

            # maiadbtool.pl --expire-bayes expires every account's own Bayes
            # database as well as the site-wide one. The test databases are far
            # below the size SpamAssassin removes tokens at, so what shows is
            # the time of the expiry, recorded for each of them.
            if docker run --rm --entrypoint grep "$CRON_IMAGE" -q 'expire_account_bayes' /var/lib/maia/scripts/maiadbtool.pl; then
                last_expire() {
                    echo "SELECT COALESCE(MAX(last_expire), 0) FROM bayes_vars WHERE username = '$1';" | sql | tr -d '[:space:]'
                }
                admin_expire_before=$(last_expire "maia-user-$admin_id")
                expire_out=$(cron maia-cron-run maiadbtool.pl --expire-bayes </dev/null 2>&1) || true
                if grep -q "Expiring tokens from the Bayes databases of 2 accounts" <<<"$expire_out" \
                        && [ "$(last_expire "maia-user-$admin_id")" -gt "$admin_expire_before" ] \
                        && [ "$(last_expire "maia-user-$second_id")" -gt 0 ]; then
                    ok "maiadbtool.pl --expire-bayes expires both accounts' own Bayes databases, and says so"
                else
                    fail "maiadbtool.pl --expire-bayes did not expire the accounts' own Bayes databases"
                    echo "$expire_out" | tail -n 8
                fi
            else
                skipped "this Maia source's maiadbtool.pl does not expire accounts' Bayes databases"
            fi

            # The statistics page shows how far a user's own Bayes database has
            # learned, when $sa_per_user_bayes is set in the web's config.php.
            # It is set in the copy of config.local.php that maia-web reads on
            # every request, and that copy is put back as it was afterwards.
            if docker exec "$web" grep -q 'text_bayes_own_active' /var/www/maia/locale/en/stats.php 2>/dev/null; then
                local_conf=/var/lib/maia/config.local.php
                had_local=$(docker exec "$web" sh -c "if [ -e $local_conf ]; then echo yes; fi")
                if [ "$had_local" = yes ]; then
                    docker exec "$web" cp -p "$local_conf" "$local_conf.bayes-test"
                    docker exec "$web" sh -c "printf '\n<?php \$sa_per_user_bayes = true;\n' >>$local_conf"
                else
                    docker exec "$web" sh -c "printf '<?php\n\$sa_per_user_bayes = true;\n' >$local_conf && chmod 0644 $local_conf"
                fi
                stats_jar=$(mktemp)
                curl -s -o /dev/null -c "$stats_jar" -b "$stats_jar" \
                    -d "username=$admin" --data-urlencode "pwd=$admin_pw" -d 'super=' -d 'offset=0' \
                    -d 'language=en' -d 'charset=UTF-8' -d 'submit=Login' "$base/hosted-mail/xlogin.php"
                stats_page() { curl -s -b "$stats_jar" "$base/hosted-mail/stats.php$1"; }
                bayes_counts() {  # bayes_counts USER: "ham spam"
                    echo "SELECT ham_count, spam_count FROM bayes_vars WHERE username = '$1';" | sql | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//'
                }
                read -r admin_ham admin_spam <<<"$(bayes_counts "maia-user-$admin_id")"
                read -r second_ham second_spam <<<"$(bayes_counts "maia-user-$second_id")"
                own_page=$(stats_page "")
                if grep -qF "Personal spam filter: active. $admin_ham legitimate and $admin_spam spam messages learned." <<<"$own_page"; then
                    ok "the administrator's statistics page shows their own Bayes database as active, with its counts"
                else
                    fail "the administrator's statistics page does not show their own Bayes database as active ($admin_ham ham, $admin_spam spam)"
                    grep -o 'Personal spam filter[^<]*' <<<"$own_page" | head -n 2
                fi
                second_expected="Personal spam filter: learning. $(( second_ham < 200 ? second_ham : 200 )) of 200 legitimate and $(( second_spam < 200 ? second_spam : 200 )) of 200 spam messages learned."
                if grep -qF "$second_expected" <<<"$(stats_page "?id=$second_id")"; then
                    ok "the second account's statistics page, seen by the administrator, shows its database as learning"
                else
                    fail "the second account's statistics page does not say: $second_expected"
                    stats_page "?id=$second_id" | grep -o 'Personal spam filter[^<]*' | head -n 2
                fi
                if stats_page "?id=0" | grep -q 'Personal spam filter'; then
                    fail "the system-wide statistics page shows a personal spam filter line"
                else
                    ok "the system-wide statistics page has no personal spam filter line"
                fi
                # Back as it was: the line is gone with the setting.
                if [ "$had_local" = yes ]; then
                    docker exec "$web" mv "$local_conf.bayes-test" "$local_conf"
                else
                    docker exec "$web" rm -f "$local_conf"
                fi
                if stats_page "" | grep -q 'Personal spam filter'; then
                    fail "without \$sa_per_user_bayes the statistics page still shows the personal spam filter line"
                else
                    ok "without \$sa_per_user_bayes the statistics page has no personal spam filter line"
                fi
                # maia-web's config.php takes the setting from MAIA_PER_USER_BAYES,
                # and leaves it off without SpamAssassin's Bayes data in SQL.
                web_setting() {
                    docker exec "$@" -w /var/www/maia "$web" php -r \
                        'require "config.php"; echo empty($sa_per_user_bayes) ? "off" : "on";' 2>&1 | tail -n 1
                }
                if [ "$(web_setting -e MAIA_PER_USER_BAYES=1)" = on ] && [ "$(web_setting)" = off ] \
                        && [ "$(web_setting -e MAIA_PER_USER_BAYES=1 -e MAIA_BAYES_SQL=0)" = off ]; then
                    ok "maia-web sets \$sa_per_user_bayes from MAIA_PER_USER_BAYES, and not without MAIA_BAYES_SQL"
                else
                    fail "maia-web's \$sa_per_user_bayes: '$(web_setting -e MAIA_PER_USER_BAYES=1)' with MAIA_PER_USER_BAYES=1 (on expected), '$(web_setting)' without (off expected), '$(web_setting -e MAIA_PER_USER_BAYES=1 -e MAIA_BAYES_SQL=0)' without MAIA_BAYES_SQL (off expected)"
                fi
                rm -f "$stats_jar"
            else
                skipped "this Maia source's web interface has no personal spam filter line"
            fi

            # Deleting an account deletes its own Bayes database; merging one
            # account into another moves it if the other has none of its own,
            # and discards it otherwise; --expire-bayes removes the databases
            # of accounts that no longer exist. One case of each goes through
            # maiadbtool.pl and one through the web interface.
            if docker exec "$web" grep -q 'function delete_user_bayes' /var/www/maia/maia_db/user_management.php 2>/dev/null; then
                bayes_id_of() { echo "SELECT id FROM bayes_vars WHERE username = '$1';" | sql | tr -d '[:space:]'; }
                account_of() { echo "SELECT maia_user_id FROM users WHERE email = '$1';" | sql | tr -d '[:space:]'; }
                counts_of() { echo "SELECT ham_count, spam_count FROM bayes_vars WHERE username = '$1';" | sql | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//'; }
                # bayes_rows ID: that database's rows in all four Bayes tables
                bayes_rows() {
                    echo "SELECT (SELECT COUNT(*) FROM bayes_token WHERE id = $1) + (SELECT COUNT(*) FROM bayes_seen WHERE id = $1)
                               + (SELECT COUNT(*) FROM bayes_expire WHERE id = $1) + (SELECT COUNT(*) FROM bayes_vars WHERE id = $1);" \
                        | sql | tr -d '[:space:]'
                }
                # make_account ADDRESS: an account owning that one address, with a policy of its own
                make_account() {
                    sql <<SQL
INSERT INTO policy (policy_name) VALUES ('$1');
INSERT INTO users (priority, policy_id, email, maia_user_id, maia_domain_id)
  VALUES (7, (SELECT id FROM policy WHERE policy_name = '$1'), '$1', 0, $admin_domain);
INSERT INTO maia_users (user_name, primary_email_id) VALUES ('$1', (SELECT id FROM users WHERE email = '$1'));
UPDATE users SET maia_user_id = (SELECT id FROM maia_users WHERE user_name = '$1') WHERE email = '$1';
INSERT INTO maia_stats (user_id) SELECT id FROM maia_users WHERE user_name = '$1';
SQL
                }
                # fake_bayes ACCOUNT HAM SPAM: a small Bayes database of that account's
                # own, its tokens and seen messages copied from the administrator's
                admin_bayes=$(bayes_id_of "maia-user-$admin_id")
                fake_bayes() {
                    echo "INSERT INTO bayes_vars (username, ham_count, spam_count, token_count) VALUES ('maia-user-$1', $2, $3, 50);" | sql
                    local b; b=$(bayes_id_of "maia-user-$1")
                    sql <<SQL
INSERT INTO bayes_token (id, token, spam_count, ham_count, atime)
  SELECT $b, token, spam_count, ham_count, atime FROM bayes_token WHERE id = $admin_bayes ORDER BY token LIMIT 50;
INSERT INTO bayes_seen (id, msgid, flag)
  SELECT $b, msgid, flag FROM bayes_seen WHERE id = $admin_bayes ORDER BY msgid LIMIT 5;
SQL
                    echo "$b"
                }
                second_counts=$(counts_of "maia-user-$second_id")
                admin_counts=$(counts_of "maia-user-$admin_id")

                # maiadbtool.pl --delete-address
                make_account third-bayes@example.com
                third_bayes=$(fake_bayes "$(account_of third-bayes@example.com)" 5 6)
                if [ "$(bayes_rows "$third_bayes")" -gt 50 ] \
                        && cron maia-cron-run maiadbtool.pl --delete-address third-bayes@example.com </dev/null >/dev/null \
                        && [ "$(bayes_rows "$third_bayes")" = 0 ]; then
                    ok "maiadbtool.pl --delete-address deletes the account's own Bayes database"
                else
                    fail "maiadbtool.pl --delete-address left the account's own Bayes database ($(bayes_rows "$third_bayes") rows)"
                fi

                # the web interface: log in, read the form token
                bayes_jar=$(mktemp)
                curl -s -o /dev/null -c "$bayes_jar" -b "$bayes_jar" \
                    -d "username=$admin" --data-urlencode "pwd=$admin_pw" -d 'super=' -d 'offset=0' \
                    -d 'language=en' -d 'charset=UTF-8' -d 'submit=Login' "$base/hosted-mail/xlogin.php"
                ufid=$(curl -s -b "$bayes_jar" "$base/hosted-mail/adminusers.php" | sed -n 's/.*name="ufid" value="\([^"]*\)".*/\1/p' | head -n 1)
                admin_post() { curl -s -o /dev/null -b "$bayes_jar" -c "$bayes_jar" --data-urlencode "ufid=$ufid" "$@" "$base/hosted-mail/xadminusers.php"; }

                # the web interface: delete an account
                make_account fourth-bayes@example.com
                fourth_id=$(account_of fourth-bayes@example.com)
                fourth_bayes=$(fake_bayes "$fourth_id" 5 6)
                admin_post -d "del_user[]=$fourth_id" -d "button_delete_user=Delete"
                if [ -z "$(account_of fourth-bayes@example.com)" ] && [ "$(bayes_rows "$fourth_bayes")" = 0 ]; then
                    ok "deleting an account in the web interface deletes its own Bayes database"
                else
                    fail "deleting an account in the web interface left it or its Bayes database ($(bayes_rows "$fourth_bayes") rows; ufid '${ufid:0:8}')"
                fi

                # the web interface: merge into an account with no Bayes database of its own
                make_account fifth-bayes@example.com
                make_account sixth-bayes@example.com
                fifth_id=$(account_of fifth-bayes@example.com)
                sixth_id=$(account_of sixth-bayes@example.com)
                fifth_bayes=$(fake_bayes "$fifth_id" 7 8)
                fifth_address=$(echo "SELECT id FROM users WHERE email = 'fifth-bayes@example.com';" | sql | tr -d '[:space:]')
                admin_post -d "email[]=$fifth_address" -d "user=$sixth_id" -d "button_link=Link"
                if [ "$(account_of fifth-bayes@example.com)" = "$sixth_id" ] \
                        && [ "$(bayes_id_of "maia-user-$sixth_id")" = "$fifth_bayes" ] \
                        && [ "$(counts_of "maia-user-$sixth_id")" = "7 8" ] \
                        && [ -z "$(bayes_id_of "maia-user-$fifth_id")" ]; then
                    ok "merging an account into one without a Bayes database moves its database there"
                else
                    fail "merging an account into one without a Bayes database did not move its database (now: '$(counts_of "maia-user-$sixth_id")')"
                fi
                rm -f "$bayes_jar"

                # maiadbtool.pl --link-address: merge into an account that has one
                make_account seventh-bayes@example.com
                seventh_bayes=$(fake_bayes "$(account_of seventh-bayes@example.com)" 1 1)
                cron maia-cron-run maiadbtool.pl --link-address seventh-bayes@example.com --link-account "$second" </dev/null >/dev/null || true
                if [ "$(account_of seventh-bayes@example.com)" = "$second_id" ] \
                        && [ "$(bayes_rows "$seventh_bayes")" = 0 ] \
                        && [ "$(counts_of "maia-user-$second_id")" = "$second_counts" ]; then
                    ok "merging an account into one with a Bayes database of its own discards the old database and keeps that one"
                else
                    fail "merging into an account with its own Bayes database: $(bayes_rows "$seventh_bayes") old rows left, counts now '$(counts_of "maia-user-$second_id")' (were '$second_counts')"
                fi

                # --expire-bayes removes the database of an account that no longer exists
                orphan_bayes=$(fake_bayes 999999 3 3)
                expire_out=$(cron maia-cron-run maiadbtool.pl --expire-bayes </dev/null 2>&1) || true
                if [ "$(bayes_rows "$orphan_bayes")" = 0 ] \
                        && grep -qE 'Removed the Bayes databases? of [0-9]+ deleted accounts?' <<<"$expire_out"; then
                    ok "maiadbtool.pl --expire-bayes removes the Bayes databases of accounts that no longer exist, and says so"
                else
                    fail "maiadbtool.pl --expire-bayes left the Bayes database of a deleted account ($(bayes_rows "$orphan_bayes") rows)"
                    echo "$expire_out" | tail -n 5
                fi
                if [ "$(counts_of "maia-user-$admin_id")" = "$admin_counts" ] && [ "$(counts_of "maia-user-$second_id")" = "$second_counts" ]; then
                    ok "the other accounts' Bayes databases are untouched"
                else
                    fail "the other accounts' Bayes databases changed"
                fi
            else
                skipped "this Maia source does not clean up an account's own Bayes database"
            fi

            # Back to how the rest of the tests expect things.
            echo "UPDATE policy SET spam_kill_level = 5 WHERE id = $admin_policy;" | sql
        else
            fail "the filter with \$sa_per_user_bayes set did not start, or a Bayes database for each account is not in use"
            echo "$bayes_start" | tail -n 8
            docker logs "$scan_bayes" 2>&1 | tail -n 12
        fi
        docker rm -f -v "$scan_bayes" >/dev/null 2>&1 || true
        rm -rf "$bayes_dir"
    else
        skipped "this Maia source has no \$sa_per_user_bayes, so a Bayes database for each account is not tested"
    fi

    # --- the older layout upgraded to the current one ---------------------------
    # postgres-text only. maiadbtool.pl --upgrade-layout (--upgrade-pg-layout
    # in older sources) makes the older layout's text columns bytea, and gives
    # back the bytes stored in them. A message with raw 8-bit text is stored
    # first, while they are text; after the upgrade it has to read back as it
    # was sent. The filter is stopped for the upgrade and started again, as the
    # steps in the Maia source's docs/database-layout.txt say. The rest of the
    # tests, mail stored encrypted among them, then run against the upgraded
    # database.
    pg_still_text=0
    layout_check=--check-layout layout_upgrade=--upgrade-layout
    if [ "$kind" = postgres-text ] \
            && ! docker run --rm --entrypoint grep "$CRON_IMAGE" -q -F 'upgrade-layout' /var/lib/maia/scripts/maiadbtool.pl; then
        layout_check=--check-pg-layout layout_upgrade=--upgrade-pg-layout
    fi
    if [ "$kind" = postgres-text ] \
            && ! docker run --rm --entrypoint grep "$CRON_IMAGE" -q -F -e "${layout_upgrade#--}" /var/lib/maia/scripts/maiadbtool.pl; then
        pg_still_text=1
        skipped "this Maia source's maiadbtool.pl can not upgrade the older layout, so the upgrade is not tested"
    elif [ "$kind" = postgres-text ]; then
        upgrade_line='MAIA-BYTES C:\Users\tog let’s café'
        upgrade_json=$(python3 -c 'import json, sys; print(json.dumps(sys.argv[1]))' "$upgrade_line")
        # "let’s" as UTF-8, and "C:\Users\tog", each as the bytes sent
        upgrade_exact() {
            echo "SELECT COUNT(*) FROM maia_mail WHERE subject = '$1'
                  AND position('\\x6c6574e2809973'::bytea in contents) > 0
                  AND position('\\x433a5c55736572735c746f67'::bytea in contents) > 0;" | sql | tr -d '[:space:]'
        }
        docker exec "$sink" python /send-mail.py --host "$scan" --to "$admin" \
            --kind 8bit-virus --subject "Maia upgrade bytes test" || true
        upgrade_stored() { [ "$(quarantined 'Maia upgrade bytes test' "'V'")" = 1 ]; }
        if wait_until 60 upgrade_stored; then
            ok "a message with raw 8-bit text is quarantined while the columns are text"
        else
            fail "the message with raw 8-bit text was not quarantined before the upgrade"
        fi

        layout_rc=0
        layout_out=$(cron maia-cron-run maiadbtool.pl $layout_check </dev/null 2>&1) || layout_rc=$?
        if [ "$layout_check" = --check-layout ]; then
            # Exit 2: an upgrade is needed, and nothing is in the way.
            layout_text=$({ grep -c -E 'users: email to bytea|mailaddr: email to bytea|maia_mail: sender_email, envelope_to and contents to bytea' <<<"$layout_out"; } || true)
            layout_found() { [ "$layout_rc" = 2 ] && [ "$layout_text" = 3 ] && ! grep -q 'In the way' <<<"$layout_out"; }
        else
            layout_text=$({ grep -c 'text, to be made bytea' <<<"$layout_out"; } || true)
            layout_found() { [ "$layout_rc" = 0 ] && [ "$layout_text" = 5 ] && grep -q -F 'maia.maia_mail.contents: text' <<<"$layout_out"; }
        fi
        if layout_found; then
            ok "maiadbtool.pl $layout_check finds the five text columns in the schema maia, and nothing in the way"
        else
            fail "maiadbtool.pl $layout_check: exit $layout_rc, $layout_text line(s) for the text columns"
            sed 's/^.*\] //' <<<"$layout_out" | tail -n 15
        fi

        docker stop --time 30 "$scan" >/dev/null
        upgrade_rc=0
        upgrade_out=$(cron maia-cron-run maiadbtool.pl $layout_upgrade </dev/null 2>&1) || upgrade_rc=$?
        if [ "$upgrade_rc" = 0 ] && [ "$(pg_layout_count bytea)" = 5 ] && grep -q 'Upgraded:' <<<"$upgrade_out"; then
            ok "maiadbtool.pl $layout_upgrade makes them bytea"
        else
            fail "maiadbtool.pl $layout_upgrade: exit $upgrade_rc, $(pg_layout_count bytea) of the five columns bytea"
            sed 's/^.*\] //' <<<"$upgrade_out" | tail -n 15
        fi
        pg_contents_bytes=contents
        if cron maia-cron-run maiadbtool.pl $layout_check </dev/null 2>&1 | grep -q 'has the current layout'; then
            ok "afterwards $layout_check reports the current layout"
        else
            fail "afterwards $layout_check does not report the current layout"
        fi
        docker start "$scan" >/dev/null
        if wait_for_scan "$scan"; then
            ok "the filter starts again after the upgrade"
        else
            fail "the filter did not start again after the upgrade"
            docker logs "$scan" 2>&1 | tail -n 12
        fi

        # The message stored before the upgrade: its bytes, the viewer, and
        # releasing it.
        if [ "$(upgrade_exact 'Maia upgrade bytes test')" = 1 ]; then
            ok "the message stored before the upgrade now holds the bytes that were sent"
        else
            fail "the message stored before the upgrade does not hold the bytes that were sent"
        fi
        upgrade_id=$(echo "SELECT id FROM maia_mail WHERE subject = 'Maia upgrade bytes test';" | sql | tr -d '[:space:]')
        upgrade_admin=$(echo "SELECT id FROM maia_users WHERE user_name = '$admin';" | sql | tr -d '[:space:]')
        upgrade_token=$(echo "SELECT token FROM maia_mail_recipients WHERE mail_id = ${upgrade_id:-0};" | sql | tr -d '[:space:]')
        upgrade_jar=$(mktemp)
        curl -s -o /dev/null -c "$upgrade_jar" -b "$upgrade_jar" \
            -d "username=$admin" --data-urlencode "pwd=$admin_pw" -d 'super=' -d 'offset=0' \
            -d 'language=en' -d 'charset=UTF-8' -d 'submit=Login' "$base/hosted-mail/xlogin.php" || true
        upgrade_page=$(curl -s -b "$upgrade_jar" "$base/hosted-mail/view.php?id=$upgrade_id&cache_type=virus" || true)
        if grep -q -F "$upgrade_line" <<<"$upgrade_page"; then
            ok "the message viewer shows its 8-bit text and backslashes as they were sent"
        else
            fail "the message viewer does not show the text of the message stored before the upgrade as it was sent"
            { grep -i -e MAIA-BYTES -e error -e warning <<<"$upgrade_page" | head -n 5; } || true
        fi
        upgrade_answer=$(curl -s -i -c "$upgrade_jar" -b "$upgrade_jar" \
            "$base/hosted-mail/rescue.php?id=$upgrade_admin&euid=$upgrade_admin&token=$upgrade_token&type=virus" || true)
        if grep -q 'name="digestconfirm"' <<<"$upgrade_answer"; then
            upgrade_ufid=$(sed -n 's/.*name="ufid" value="\([^"]*\)".*/\1/p' <<<"$upgrade_answer" | head -n 1)
            upgrade_action=$(sed -n 's/.*<form method="post" action="\([^"]*\)".*/\1/p' <<<"$upgrade_answer" | head -n 1 | sed 's/&amp;/\&/g')
            curl -s -o /dev/null -c "$upgrade_jar" -b "$upgrade_jar" --data-urlencode "ufid=$upgrade_ufid" -d 'digest_confirm=x' \
                "$base/hosted-mail/$upgrade_action" || true
        fi
        upgrade_released() { docker logs "$sink" 2>/dev/null | grep -F '"subject": "Maia upgrade bytes test"' | grep -q -F "\"marked\": [$upgrade_json]"; }
        if wait_until 30 upgrade_released; then
            ok "released from the quarantine, it arrives with the bytes that were sent"
        else
            fail "the message stored before the upgrade, released, did not arrive with the bytes that were sent"
            { docker logs "$sink" 2>/dev/null | grep -F 'Maia upgrade bytes test' | tail -n 2; } || true
        fi
        rm -f "$upgrade_jar"

        # New mail, through the filter started again: stored byte for byte.
        # (Soon after its start the filter may restart maiad in place for new
        # SpamAssassin rules, and refuse a connection meanwhile: the message
        # is sent again until one is accepted.)
        upgraded_sent() {
            docker exec "$sink" python /send-mail.py --host "$scan" --to "$admin" \
                --kind 8bit-virus --subject "Maia upgraded bytes test" >/dev/null 2>&1
        }
        upgraded_stored() { local n; n=$(quarantined 'Maia upgraded bytes test' "'V'"); [ "${n:-0}" -ge 1 ]; }
        if wait_until 120 upgraded_sent && wait_until 60 upgraded_stored; then
            upgraded_rows=$(echo "SELECT COUNT(*) FROM maia_mail WHERE subject = 'Maia upgraded bytes test';" | sql | tr -d '[:space:]')
            if [ "$(upgrade_exact 'Maia upgraded bytes test')" = "$upgraded_rows" ]; then
                ok "mail stored after the upgrade holds the bytes that were sent"
            else
                fail "mail stored after the upgrade does not hold the bytes that were sent"
                { docker logs "$scan" 2>&1 | grep -i -e bytea | tail -n 5; } || true
            fi
        else
            fail "the message for after the upgrade was not accepted and quarantined"
            { docker logs --since 5m "$scan" 2>&1 | tail -n 12; } || true
        fi
    fi

    # --- mail stored encrypted ($key_file, MAIA_KEY_FILE) -----------------------
    # One more filter, started with a key. What it stores must be encrypted in
    # the database; the web interface must show it and release it as it was
    # sent; process-quarantine.pl must decrypt a confirmed spam before
    # SpamAssassin learns it; and mail stored encrypted by the old code
    # (Crypt::CBC 2.x, which 3.x refuses) must still be read. (With
    # postgres-text, the database has been upgraded to the current layout by
    # now: the older one can not hold encrypted mail.)
    if [ "$pg_still_text" = 1 ]; then
        echo "note - mail stored encrypted is not tested on the older layout, which can not hold it"
    elif docker exec "$scan" grep -q 'must hold a 56-byte key' /usr/local/sbin/maiad; then
        crypt_dir=$(mktemp -d)
        mkdir "$crypt_dir/keys" "$crypt_dir/scan" "$crypt_dir/spamassassin"
        # A fixed key: the old-format message below was encrypted with it.
        printf '%s' 'maia-docker-test-key-for-mail-stored-encrypted-012345678' >"$crypt_dir/keys/blowfish.key"
        chmod 0600 "$crypt_dir/keys/blowfish.key"
        # SpamAssassin learns nothing by itself here: what it learns from the
        # spam below is learned by process-quarantine.pl.
        echo 'bayes_auto_learn 0' >"$crypt_dir/spamassassin/maia-crypt-test.cf"
        chmod -R go+rX "$crypt_dir/scan" "$crypt_dir/spamassassin"
        crypt_key_env=(-e MAIA_KEY_FILE=/etc/maia/keys/blowfish.key -v "$crypt_dir/keys:/etc/maia/keys:ro")

        # generate-key.pl makes a key maiad accepts: 56 base64 characters, a new one each time
        # (after a marker: the entrypoint may print to standard output first)
        new_key() { cron sh -c 'printf "KEY:"; /var/lib/maia/scripts/generate-key.pl' </dev/null 2>/dev/null | sed -n 's/^.*KEY://p'; }
        key_a=$(new_key || true)
        key_b=$(new_key || true)
        if [ "${#key_a}" = 56 ] && grep -qE '^[A-Za-z0-9+/]{56}$' <<<"$key_a" && [ "$key_a" != "$key_b" ]; then
            ok "generate-key.pl makes a 56-byte key, a different one each time"
        else
            fail "generate-key.pl did not make a 56-byte key (${#key_a} bytes), or made the same twice"
        fi

        docker rm -f -v "$scan_crypt" >/dev/null 2>&1 || true
        docker run -d --name "$scan_crypt" --network "$net" "${scan_env[@]}" "${crypt_key_env[@]}" \
            -e MAIA_REINJECT_HOST=smtp.test -e MAIA_REINJECT_PORT=2525 -e MAIA_SCAN_ALLOW="$test_subnet" \
            -v "$crypt_dir/scan:/etc/maia/scan" -v "$crypt_dir/spamassassin:/etc/maia/spamassassin" \
            "$SCAN_IMAGE" >/dev/null
        if wait_for_scan "$scan_crypt"; then
            crypt_log=$(docker logs "$scan_crypt" 2>&1)
            if grep -q 'mail is stored encrypted, with the key in' <<<"$crypt_log" \
                    && docker exec "$scan_crypt" grep -q "^\$key_file = '/run/maia-key/blowfish.key';" /etc/maia/maiad.conf \
                    && [ "$(docker exec "$scan_crypt" sh -c "$stat_fns"'owner_mode_of /run/maia-key/blowfish.key')" = "maia 400" ]; then
                ok "with MAIA_KEY_FILE the filter reads its own copy of the key, readable by maiad alone"
            else
                fail "the filter with MAIA_KEY_FILE has no copy of the key, or maiad.conf does not name it"
                grep -i 'key' <<<"$crypt_log" | tail -n 5
            fi

            # The spam is written to a file first and sent from there: the
            # id SpamAssassin gives a message it learned is made from that file.
            docker exec "$sink" sh -c "python /send-mail.py --host x --to '$admin' --kind spam \
                --subject 'Maia encrypted spam test' --print >/tmp/crypt-spam.eml"
            docker exec "$sink" cat /tmp/crypt-spam.eml >"$crypt_dir/spam.eml"
            docker exec "$sink" python -c "import smtplib; smtplib.LMTP('$scan_crypt', 10024).sendmail('sender@example.net', ['$admin'], open('/tmp/crypt-spam.eml', 'rb').read())" \
                || fail "the spam could not be handed to the filter with the key"
            docker exec "$sink" python /send-mail.py --host "$scan_crypt" --to "$admin" \
                --kind 8bit-virus --subject "Maia encrypted bytes test" \
                || fail "the virus with 8-bit text could not be handed to the filter with the key"
            crypt_stored() { [ "$(quarantined 'Maia encrypted spam test' "'S'")" = 1 ] \
                             && [ "$(quarantined 'Maia encrypted bytes test' "'V'")" = 1 ]; }
            wait_until 60 crypt_stored || true

            # stored_encrypted SUBJECT TEXT: is it stored encrypted, without TEXT in clear?
            stored_encrypted() {
                if [ "$db_type" = pgsql ]; then
                    echo "SELECT COUNT(*) FROM maia_mail WHERE subject = '$1'
                          AND substring(contents from 1 for 8) = 'RandomIV'::bytea
                          AND position('$2'::bytea in contents) = 0;" | sql | tr -d '[:space:]'
                else
                    echo "SELECT COUNT(*) FROM maia_mail WHERE subject = '$1'
                          AND LEFT(contents, 8) = 'RandomIV' AND LOCATE('$2', contents) = 0;" | sql | tr -d '[:space:]'
                fi
            }
            if [ "$(stored_encrypted 'Maia encrypted spam test' 'XJS*C4JDBQADN1')" = 1 ] \
                    && [ "$(stored_encrypted 'Maia encrypted bytes test' 'MAIA-BYTES')" = 1 ]; then
                ok "the quarantined spam and virus are stored encrypted"
            else
                fail "the spam and virus are not both stored encrypted (spam $(quarantined 'Maia encrypted spam test' "'S'"), virus $(quarantined 'Maia encrypted bytes test' "'V'") quarantined)"
                { docker logs "$scan_crypt" 2>&1 | grep -i -e error -e TROUBLE -e encrypt | tail -n 5; } || true
            fi
            crypt_admin=$(echo "SELECT id FROM maia_users WHERE user_name = '$admin';" | sql | tr -d '[:space:]')
            crypt_virus=$(echo "SELECT id FROM maia_mail WHERE subject = 'Maia encrypted bytes test';" | sql | tr -d '[:space:]')
            crypt_spam=$(echo "SELECT id FROM maia_mail WHERE subject = 'Maia encrypted spam test';" | sql | tr -d '[:space:]')

            # The old format: a message Crypt::CBC 2.33 encrypted with maiad's
            # old options and this key, stored as a virus for the administrator.
            old_b64='UmFuZG9tSVaI8sSj1YVMDAvzx43cl6fjDhDc7tCVExjlzUzMxtqbRhMCUjusn97hOW9gOSrCGWw0ONecf7iOoZ7dVl3P7fqABJpuDqz5Mp/eG08tWJdDzPbk1udnydo//jjYg8BaljZoaGwDIUljTlpwZ/7nT9Tg/s25zdROEVl0sbcXjXlI+MHlmqwQdkBZxd2Ajv2Jtx65QbdfkLpkuxGsRtgQLpK6uFOzLEMC2tsPVX89qWthntJwC6deZZKVx+ETHknlYXlyEuhrZz63TK7EGyEYJl/P1r7TMDS8cPU='
            if [ "$db_type" = pgsql ]; then old_contents="decode('$old_b64', 'base64')"; else old_contents="FROM_BASE64('$old_b64')"; fi
            sql <<SQL
INSERT INTO maia_mail (received_date, size, sender_email, envelope_to, subject, contents)
  SELECT received_date, size, sender_email, envelope_to, 'Maia old encrypted test', $old_contents
  FROM maia_mail WHERE id = ${crypt_virus:-0};
INSERT INTO maia_mail_recipients (mail_id, recipient_id, type, token)
  SELECT id, $crypt_admin, 'V', 'maia-old-encrypted-test-token' FROM maia_mail WHERE subject = 'Maia old encrypted test';
SQL
            crypt_old=$(echo "SELECT id FROM maia_mail WHERE subject = 'Maia old encrypted test';" | sql | tr -d '[:space:]')

            # The web interface: its own copy of the key, as its entrypoint
            # makes it, and maia-cron points the key file setting at it.
            docker cp "$crypt_dir/keys/blowfish.key" "$web:/tmp/maia-test.key"
            docker exec -e MAIA_KEY_FILE=/tmp/maia-test.key "$web" \
                sh -c '. /usr/local/lib/maia/common.sh; maia_install_key "$MAIA_WEB_USER"' >/dev/null 2>&1 || true
            cron_extra=("${crypt_key_env[@]}")
            key_init=$(cron maia-db-init --txrep </dev/null 2>&1) || true
            cron_extra=()
            if grep -q 'reads the key for encrypted mail from /run/maia-key/blowfish.key' <<<"$key_init" \
                    && [ "$(echo "SELECT key_file FROM maia_config WHERE id = 0;" | sql | tr -d '[:space:]')" = /run/maia-key/blowfish.key ]; then
                ok "maia-cron points the web interface's key file setting at the containers' copy of the key"
            else
                fail "the web interface's key file setting was not set from MAIA_KEY_FILE"
                tail -n 5 <<<"$key_init"
            fi

            crypt_jar=$(mktemp)
            curl -s -o /dev/null -c "$crypt_jar" -b "$crypt_jar" \
                -d "username=$admin" --data-urlencode "pwd=$admin_pw" -d 'super=' -d 'offset=0' \
                -d 'language=en' -d 'charset=UTF-8' -d 'submit=Login' "$base/hosted-mail/xlogin.php" || true
            view_page() { curl -s -b "$crypt_jar" "$base/hosted-mail/view.php?id=$1&cache_type=virus" || true; }
            page=$(view_page "${crypt_virus:-0}")
            if grep -q -F 'MAIA-BYTES' <<<"$page" && ! grep -q -F 'cannot be decrypted' <<<"$page"; then
                ok "the web interface decrypts and shows a message stored encrypted"
            else
                fail "the web interface does not show the message stored encrypted"
                { grep -i -o -e 'cannot be decrypted[^<]*' -e 'RandomIV.\{0,20\}' <<<"$page" | head -n 3; } || true
                { docker logs "$web" 2>&1 | grep -i -e decrypt -e mcrypt -e 'PHP Fatal' | tail -n 5; } || true
            fi
            page=$(view_page "${crypt_old:-0}")
            if grep -q -F 'MAIA-OLD-FORMAT stored by Crypt::CBC 2.x' <<<"$page"; then
                ok "and one stored encrypted by the old code (Crypt::CBC 2.x)"
            else
                fail "the web interface does not show the message stored encrypted by the old code"
            fi

            # Release it, the way the link in a digest does: it must arrive
            # with the bytes that were sent, not encrypted.
            crypt_token=$(echo "SELECT token FROM maia_mail_recipients WHERE mail_id = ${crypt_virus:-0};" | sql | tr -d '[:space:]')
            crypt_answer=$(curl -s -i -c "$crypt_jar" -b "$crypt_jar" \
                "$base/hosted-mail/rescue.php?id=$crypt_admin&euid=$crypt_admin&token=$crypt_token&type=virus" || true)
            if grep -q 'name="digestconfirm"' <<<"$crypt_answer"; then
                crypt_ufid=$(sed -n 's/.*name="ufid" value="\([^"]*\)".*/\1/p' <<<"$crypt_answer" | head -n 1)
                crypt_action=$(sed -n 's/.*<form method="post" action="\([^"]*\)".*/\1/p' <<<"$crypt_answer" | head -n 1 | sed 's/&amp;/\&/g')
                crypt_answer=$(curl -s -i -c "$crypt_jar" -b "$crypt_jar" --data-urlencode "ufid=$crypt_ufid" -d 'digest_confirm=x' \
                    "$base/hosted-mail/$crypt_action" || true)
            fi
            crypt_bytes_json=$(python3 -c 'import json, sys; print(json.dumps(sys.argv[1]))' 'MAIA-BYTES C:\Users\tog let’s café')
            # (logs read into a variable first: with pipefail, a grep -q that stops
            # reading early makes "docker logs" fail)
            crypt_released() {
                local sink_log
                sink_log=$(docker logs "$sink" 2>/dev/null | grep -F '"subject": "Maia encrypted bytes test"' || true)
                grep -q -F "\"marked\": [$crypt_bytes_json]" <<<"$sink_log"
            }
            if wait_until 30 crypt_released; then
                ok "released from the quarantine, it arrives decrypted, with the bytes that were sent"
            else
                fail "the released message did not arrive decrypted with its bytes intact"
                { docker logs "$sink" 2>/dev/null | grep -F 'Maia encrypted bytes test' | tail -n 2; } || true
            fi
            rm -f "$crypt_jar"

            # process-quarantine.pl: the administrator confirms the spam. What
            # SpamAssassin learns must be the stored message itself, decrypted:
            # SpamAssassin names a learned message by its To and Date headers
            # and its body (bayes_seen). The name expected is worked out from
            # the stored message as the web interface's own code decrypts it,
            # which the release above shows to be exact.
            # sa_name FILE: SpamAssassin's name for the message in FILE (worked out
            # in the running filter: "docker exec" runs no entrypoint, which
            # could read standard input first)
            sa_name() {
                docker exec -i "$scan_crypt" perl -MMail::SpamAssassin -e '
                    my $sa = Mail::SpamAssassin->new({ dont_copy_prefs => 1, local_tests_only => 1 });
                    my $m = $sa->parse(do { local $/; <STDIN> });
                    print $m->generate_msgid(), "\n"; $m->finish;' <"$1" 2>/dev/null | tail -n 1 || true
            }
            if [ "$db_type" = pgsql ]; then
                spam_b64=$(echo "SELECT encode(contents, 'base64') FROM maia_mail WHERE id = ${crypt_spam:-0};" | sql | tr -d '[:space:]')
            else
                # (TO_BASE64 breaks its lines, which the client prints as "\n" in batch mode)
                spam_b64=$(echo "SELECT REPLACE(TO_BASE64(contents), CHAR(10), '') FROM maia_mail WHERE id = ${crypt_spam:-0};" | sql | tr -d '[:space:]')
            fi
            printf '%s' "$spam_b64" | docker exec -i -w /var/www/maia "$web" php -r '
                require "./encrypt.php";
                echo decrypt_text("maia-docker-test-key-for-mail-stored-encrypted-012345678",
                                  base64_decode(stream_get_contents(STDIN)));' >"$crypt_dir/spam-stored.eml" 2>/dev/null || true
            crypt_msgid=$(sa_name "$crypt_dir/spam-stored.eml")
            if ! grep -q 'XJS\*C4JDBQADN1' "$crypt_dir/spam-stored.eml"; then
                fail "the web interface's code does not decrypt the stored spam (${#spam_b64} base64 characters)"
            fi
            seen_as() { echo "SELECT COUNT(*) FROM bayes_seen WHERE msgid = '$1';" | sql | tr -d '[:space:]'; }
            seen_all() { echo "SELECT msgid FROM bayes_seen ORDER BY msgid;" | sql; }
            cron_extra=("${crypt_key_env[@]}")
            # first whatever earlier tests left confirmed
            cron maia-cron-run process-quarantine.pl --learn </dev/null >/dev/null 2>&1 || true
            seen_before=$(seen_as "$crypt_msgid")
            seen_list_before=$(seen_all)
            echo "UPDATE maia_mail_recipients SET type = 'C' WHERE recipient_id = $crypt_admin AND mail_id = ${crypt_spam:-0};" | sql
            cron_extra=("${crypt_key_env[@]}" -e MAIA_PQ_LOG_LEVEL=debug-email)
            pq_out=$(cron maia-cron-run process-quarantine.pl --learn </dev/null 2>&1) || true
            cron_extra=()
            if [ -n "$crypt_msgid" ] && [ "$seen_before" = 0 ] && [ "$(seen_as "$crypt_msgid")" = 1 ] \
                    && grep -q 'Email is encrypted' <<<"$pq_out"; then
                ok "process-quarantine.pl decrypts a confirmed spam, and SpamAssassin learns the message as it was stored"
            else
                fail "process-quarantine.pl did not learn the stored spam as it was stored (seen as $crypt_msgid: $seen_before before, $(seen_as "$crypt_msgid") after)"
                echo "     newly seen: $(comm -13 <(echo "$seen_list_before") <(seen_all) | tr '\n' ' ')"
                echo "     the message as sent would be: $(sa_name "$crypt_dir/spam.eml")"
                diff <(tr -d '\r' <"$crypt_dir/spam.eml") <(tr -d '\r' <"$crypt_dir/spam-stored.eml") | head -n 12 || true
                tail -n 15 <<<"$pq_out"
            fi

            # Unset again: maia-cron takes the setting back, and the web
            # interface's copy goes.
            key_init=$(cron maia-db-init --txrep </dev/null 2>&1) || true
            docker exec "$web" rm -rf /run/maia-key /tmp/maia-test.key
            key_setting=$(echo "SELECT COALESCE(key_file, '') FROM maia_config WHERE id = 0;" | sql | tr -d '[:space:]')
            if grep -q 'MAIA_KEY_FILE is unset' <<<"$key_init" && [ -z "$key_setting" ]; then
                ok "without MAIA_KEY_FILE, maia-cron takes the web interface's key file setting back"
            else
                fail "without MAIA_KEY_FILE the web interface's key file setting stays ('$key_setting')"
                tail -n 3 <<<"$key_init"
            fi
            # Without the key, the web interface says so instead of showing ciphertext.
            crypt_jar=$(mktemp)
            curl -s -o /dev/null -c "$crypt_jar" -b "$crypt_jar" \
                -d "username=$admin" --data-urlencode "pwd=$admin_pw" -d 'super=' -d 'offset=0' \
                -d 'language=en' -d 'charset=UTF-8' -d 'submit=Login' "$base/hosted-mail/xlogin.php" || true
            page=$(view_page "${crypt_old:-0}")
            rm -f "$crypt_jar"
            if grep -q -F 'cannot be decrypted' <<<"$page" && ! grep -q -F 'RandomIV' <<<"$page"; then
                ok "without the key, the web interface shows a notice instead of the encrypted text"
            else
                fail "without the key, the web interface does not say it cannot decrypt the message"
            fi
        else
            fail "the filter with MAIA_KEY_FILE did not start"
            docker logs "$scan_crypt" 2>&1 | tail -n 12
        fi
        docker rm -f -v "$scan_crypt" >/dev/null 2>&1 || true

        # A key file that is not a key: the filter must refuse to start, and say why.
        head -c 45 "$crypt_dir/keys/blowfish.key" >"$crypt_dir/keys/short.key"
        chmod 0600 "$crypt_dir/keys/short.key"
        docker run -d --name "$scan_crypt" --network "$net" "${scan_env[@]}" \
            -e MAIA_KEY_FILE=/etc/maia/keys/short.key -v "$crypt_dir/keys:/etc/maia/keys:ro" \
            -e MAIA_SCAN_ALLOW="$test_subnet" "$SCAN_IMAGE" >/dev/null
        short_key_said() { grep -q 'must hold a 56-byte key' <<<"$(docker logs "$scan_crypt" 2>&1)"; }
        if wait_until 180 short_key_said && ! docker exec "$scan_crypt" maia-scan-healthcheck >/dev/null 2>&1; then
            ok "a key file that is not a 56-byte key stops the filter, with a message that says so"
        else
            fail "the filter with a 45-byte key did not refuse it with a message"
            docker logs "$scan_crypt" 2>&1 | tail -n 8
        fi
        docker rm -f -v "$scan_crypt" >/dev/null 2>&1 || true
        docker run --rm -v "$crypt_dir:/own" "$PYTHON_IMAGE" sh -c 'rm -rf /own/*' >/dev/null 2>&1 || true
        rm -rf "$crypt_dir" 2>/dev/null || true
    else
        skipped "this Maia source's maiad does not check its key file, so mail stored encrypted is not tested"
    fi

    # For information only: can this container fetch SpamAssassin rule updates
    # from the Internet? Not counted, since it depends on servers elsewhere.
    update_status=0
    docker exec "$scan" sa-update >/dev/null 2>&1 || update_status=$?
    case "$update_status" in
        0) echo "note - sa-update fetched and installed new rules" ;;
        1) echo "note - sa-update ran; no newer rules than the image's" ;;
        *) echo "note - sa-update could not fetch rules here (status $update_status)" ;;
    esac

    # "docker stop" must end the container in an orderly way.
    docker stop --time 30 "$scan" >/dev/null
    code=$(docker inspect -f '{{.State.ExitCode}}' "$scan")
    if [ "$code" = 0 ]; then ok "the filter stops cleanly"; else fail "the filter stopped with status $code"; fi
else
    fail "maia-scan did not come up"
fi
if [ "$failures" -gt 0 ] || [ "$scan_up" != 1 ]; then
    echo "--- maia-scan log"
    docker logs "$scan" 2>&1 | tail -n 80
fi

# --- rows which point at nothing: --check-data and --repair-data --------------------
# Nothing in the database keeps its ids valid, so a row deleted by hand leaves
# others pointing at nothing. The web interface then refuses a login, though
# the password is right, when an account was deleted by hand and added again:
# "Possible case mixup rejected", or in later Maia sources "Maia has this
# address under another account". maiadbtool.pl --check-data lists such rows and what --repair-data
# does about them; --repair-data makes those repairs. Accounts, addresses and
# policies with ids from 920001 are made here, each broken the way a hand-made
# change breaks it. Earlier tests may leave repairs of their own (the
# statistics history of an account deleted in the web interface): the checks
# below look at these rows only, apart from the last, after the repair.
note "rows which point at nothing: maiadbtool.pl --check-data and --repair-data"
if ! docker run --rm --entrypoint grep "$CRON_IMAGE" -q -F 'check-data' /var/lib/maia/scripts/maiadbtool.pl; then
    skipped "this Maia source's maiadbtool.pl has no --check-data, so rows which point at nothing are not tested"
else
    data_pw=data-test-pw
    data_value() { echo "$1" | sql | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//'; }
    # data_login ADDRESS: ok, or the message the login page shows
    data_login() {
        local jar page
        jar=$(mktemp)
        page=$(curl -s -c "$jar" -b "$jar" -w '\n%{redirect_url}' -d "username=$1" --data-urlencode "pwd=$data_pw" \
                   -d 'super=' -d 'offset=0' -d 'language=en' -d 'charset=UTF-8' -d 'submit=Login' \
                   "$base/hosted-mail/xlogin.php")
        rm -f "$jar"
        case "$(tail -n 1 <<<"$page")" in
            *index.php*) echo ok ;;
            # Desert Sand, the MySQL schema's default theme, puts the reason
            # on a line of its own. Where the page words it otherwise: its text.
            *) page=$(sed 's/<[^>]*>/ /g' <<<"$page" | tr -s ' \n\t' ' ')
               grep -o -m 1 'Login for user[^)]*)' <<<"$page" || printf '%s\n' "${page:0:600}" ;;
        esac
    }
    # Every row made here, to see whether the check changed any.
    data_rows() {
        data_value "SELECT (SELECT COUNT(*) FROM maia_users WHERE id BETWEEN 920001 AND 920006)
                         + (SELECT COUNT(*) FROM users WHERE id BETWEEN 920001 AND 920007)
                         + (SELECT COUNT(*) FROM policy WHERE policy_name LIKE 'data-%')
                         + (SELECT COUNT(*) FROM wblist WHERE rid = 920001)
                         + (SELECT COUNT(*) FROM maia_mail_recipients WHERE recipient_id = 920001)
                         + (SELECT COUNT(*) FROM maia_stats WHERE user_id = 920001),
                         (SELECT SUM(maia_user_id + policy_id) FROM users WHERE id BETWEEN 920001 AND 920007);"
    }
    sql <<SQL
INSERT INTO policy (policy_name) VALUES ('data-plain@example.com'), ('data-gone@example.com'),
  ('data-policy@example.com'), ('data-named@example.com'), ('data-named2@example.com');
INSERT INTO mailaddr (id, email) VALUES (920001, 'data-sender@example.com');
INSERT INTO users (id, priority, policy_id, email, maia_user_id, maia_domain_id) VALUES
  (920001, 7, (SELECT id FROM policy WHERE policy_name = 'data-plain@example.com'), 'data-plain@example.com', 920001, 0),
  (920003, 7, (SELECT id FROM policy WHERE policy_name = 'data-gone@example.com'), 'data-gone@example.com', 920003, 0),
  (920005, 7, 999999999, 'data-policy@example.com', 920005, 0),
  (920006, 7, (SELECT id FROM policy WHERE policy_name = 'data-named2@example.com'), 'data-named2@example.com', 920006, 0),
  (920007, 7, (SELECT id FROM policy WHERE policy_name = 'data-named@example.com'), 'data-named@example.com', 920005, 0);
INSERT INTO maia_users (id, user_name, primary_email_id, password) VALUES
  (920001, 'data-plain@example.com', 920001, MD5('$data_pw')),
  (920004, 'data-shell@example.com', 920099, NULL),
  (920005, 'data-policy@example.com', 920005, NULL),
  (920006, 'data-named@example.com', 920006, NULL);
INSERT INTO maia_stats (user_id) VALUES (920001);
INSERT INTO wblist (rid, sid, wb) VALUES (920001, 920001, 'B');
INSERT INTO maia_mail_recipients (mail_id, recipient_id, type, token) VALUES (920001, 920001, 'S', 'data-920001');
SQL
    # Rows put in with ids of their own leave PostgreSQL's sequences behind,
    # which --check-layout reports, and --check-data then waits for: moved on
    # here, as --upgrade-layout would.
    if [ "$db_type" = pgsql ]; then
        for data_table in users maia_users mailaddr; do
            echo "SELECT setval(pg_get_serial_sequence('$data_table', 'id'), (SELECT MAX(id) FROM $data_table));" | sql >/dev/null
        done
    fi
    # The account is deleted by hand, then added again by hand with a new id:
    # its address still points at the old one.
    data_before=$(data_login data-plain@example.com)
    sql <<SQL
DELETE FROM maia_users WHERE id = 920001;
INSERT INTO maia_users (id, user_name, primary_email_id, password)
  VALUES (920002, 'data-plain@example.com', 920001, MD5('$data_pw'));
SQL
    [ "$db_type" = pgsql ] && echo "SELECT setval(pg_get_serial_sequence('maia_users', 'id'), 920006);" | sql >/dev/null
    data_broken=$(data_login data-plain@example.com)
    if [ "$data_before" = ok ] && grep -q -e 'Possible case mixup rejected' -e 'Maia has this address under another account' <<<"$data_broken"; then
        ok "an account deleted and added again by hand can not log in, and the page says why: \"$(grep -o -e 'Possible case mixup rejected' -e 'Maia has this address under another account' <<<"$data_broken" | head -n 1)\""
    else
        fail "the account deleted and added again by hand: login before '$data_before', after '$data_broken'"
    fi

    data_rows_before=$(data_rows)
    data_rc=0
    data_out=$(cron maia-cron-run maiadbtool.pl --check-data </dev/null 2>&1) || data_rc=$?
    data_missing=()
    for data_want in "address 'data-plain@example.com' belongs to account id 920001, which no longer exists: link it to account 'data-plain@example.com' (id 920002)" \
                     "address 'data-gone@example.com' belongs to account id 920003, which no longer exists, and no account is named after it or has it as its primary address: remove it, and its policy" \
                     "Account 'data-shell@example.com' (id 920004) owns no address, and holds nothing else: remove it" \
                     "address 'data-policy@example.com' (id 999999999) no longer exists: give it back the policy named after it" \
                     "Account 'data-named@example.com' (id 920006) is named after the address 'data-named@example.com', which belongs to account 'data-policy@example.com' (id 920005)"; do
        grep -q -F "$data_want" <<<"$data_out" || data_missing+=("$data_want")
    done
    if [ "$data_rc" = 1 ] && [ ${#data_missing[@]} = 0 ] && [ "$(data_rows)" = "$data_rows_before" ]; then
        ok "maiadbtool.pl --check-data lists each repair and what is left for a person (exit 1), and changes nothing"
    else
        fail "maiadbtool.pl --check-data: exit $data_rc (1 expected), rows $(data_rows) ($data_rows_before before), not listed: ${data_missing[*]}"
        tail -n 12 <<<"$data_out"
    fi

    data_rc=0
    data_out=$(cron maia-cron-run maiadbtool.pl --repair-data </dev/null 2>&1) || data_rc=$?
    data_state=$(data_value "SELECT (SELECT maia_user_id FROM users WHERE id = 920001),
                                    (SELECT COUNT(*) FROM wblist WHERE rid = 920001)
                                  + (SELECT COUNT(*) FROM maia_mail_recipients WHERE recipient_id = 920001)
                                  + (SELECT COUNT(*) FROM maia_stats WHERE user_id = 920001),
                                    (SELECT COUNT(*) FROM users WHERE id = 920003)
                                  + (SELECT COUNT(*) FROM policy WHERE policy_name = 'data-gone@example.com'),
                                    (SELECT COUNT(*) FROM maia_users WHERE id = 920004),
                                    (SELECT policy_id - (SELECT id FROM policy WHERE policy_name = 'data-policy@example.com')
                                       FROM users WHERE id = 920005),
                                    (SELECT COUNT(*) FROM maia_users WHERE id = 920006);")
    if [ "$data_rc" = 1 ] && [ "$data_state" = "920002 0 0 0 0 1" ] \
            && grep -q 'Left for a person, unchanged' <<<"$data_out"; then
        ok "maiadbtool.pl --repair-data makes the repairs and leaves the rest (exit 1)"
    else
        fail "maiadbtool.pl --repair-data: exit $data_rc (1 expected); address owner, leftovers, gone address, shell, policy, named account: $data_state ('920002 0 0 0 0 1' expected)"
        tail -n 12 <<<"$data_out"
    fi
    data_after=$(data_login data-plain@example.com)
    if [ "$data_after" = ok ]; then
        ok "the repaired account logs in again"
    else
        fail "the repaired account still can not log in: $data_after"
    fi

    # What it left for a person, done the first way it gives: then nothing
    # is left anywhere in the database.
    data_fix=$(grep -o -E "UPDATE maia_users SET user_name = 'data-named2@example.com' WHERE id = 920006;" <<<"$data_out" | head -n 1)
    [ -n "$data_fix" ] && echo "$data_fix" | sql
    data_rc=0
    data_out=$(cron maia-cron-run maiadbtool.pl --check-data </dev/null 2>&1) || data_rc=$?
    if [ -n "$data_fix" ] && [ "$data_rc" = 0 ] && grep -q 'Nothing to repair' <<<"$data_out"; then
        ok "after the change it gives for the rest, --check-data finds nothing to repair (exit 0)"
    else
        fail "after the change it gives for the rest ('$data_fix'): --check-data exit $data_rc (0 expected)"
        tail -n 12 <<<"$data_out"
    fi

    # Out of the way of the tests that follow.
    sql <<SQL
DELETE FROM maia_mail_recipients WHERE recipient_id BETWEEN 920001 AND 920006;
DELETE FROM wblist WHERE rid BETWEEN 920001 AND 920006;
DELETE FROM mailaddr WHERE id = 920001;
DELETE FROM maia_stats WHERE user_id BETWEEN 920001 AND 920006;
DELETE FROM maia_users WHERE id BETWEEN 920001 AND 920006;
DELETE FROM users WHERE id BETWEEN 920001 AND 920007;
DELETE FROM policy WHERE policy_name LIKE 'data-%';
SQL
fi

# --- addresses sharing a policy ---------------------------------------------------
# Maia gives each address a policy of its own, but addresses can share one:
# amavisd-new's own design shares policies, and a database set up or changed
# by hand may do so. Deleting an address or an account in the web interface,
# or with maiadbtool.pl --delete-address, deleted the address's policy even
# when another address still used it: that address was left with no settings,
# and maiad gave it its domain's or the system's defaults. Adding an address
# in the web interface took the policy of that name it found first, so an
# older one of the same name won over the one just made. And shared between
# accounts, a change one account makes to its settings changes the other's
# too: --check-data reports that and --repair-data gives the address a copy
# of its own. Accounts, addresses and policies here have ids (or names) from
# 930001 (share-...).
note "addresses sharing a policy"
sp_value() { echo "$1" | sql | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//'; }
sql <<SQL
INSERT INTO policy (policy_name, spam_tag_level, spam_tag2_level, spam_kill_level, discard_spam, spam_modifies_subj)
  VALUES ('share-a@example.com', 3.25, 13.5, 21, 'Y', 'N');
INSERT INTO policy (policy_name) VALUES ('share-c@example.com'), ('share-d@example.com'), ('share-f@example.com');
INSERT INTO policy (policy_name, spam_tag2_level) VALUES ('share-new@example.com', 77);
INSERT INTO users (id, priority, policy_id, email, maia_user_id, maia_domain_id) VALUES
  (930001, 7, (SELECT id FROM policy WHERE policy_name = 'share-a@example.com'), 'share-a@example.com', 930001, 0),
  (930002, 7, (SELECT id FROM policy WHERE policy_name = 'share-a@example.com'), 'share-b@example.com', 930002, 0),
  (930003, 7, (SELECT id FROM policy WHERE policy_name = 'share-c@example.com'), 'share-c@example.com', 930003, 0),
  (930004, 7, (SELECT id FROM policy WHERE policy_name = 'share-a@example.com'), 'share-c-alias@example.com', 930003, 0),
  (930005, 7, (SELECT id FROM policy WHERE policy_name = 'share-d@example.com'), 'share-d@example.com', 930005, 0),
  (930006, 7, (SELECT id FROM policy WHERE policy_name = 'share-a@example.com'), 'share-e@example.com', 930006, 0),
  (930007, 7, (SELECT id FROM policy WHERE policy_name = 'share-a@example.com'), 'share-g@example.com', 930007, 0),
  (930008, 7, (SELECT id FROM policy WHERE policy_name = 'share-a@example.com'), 'share-a2@example.com', 930001, 0),
  (930009, 7, (SELECT id FROM policy WHERE policy_name = 'share-f@example.com'), 'share-f@example.com', 930009, 0);
INSERT INTO maia_users (id, user_name, primary_email_id) VALUES
  (930001, 'share-a@example.com', 930001), (930002, 'share-b@example.com', 930002),
  (930003, 'share-c@example.com', 930003), (930005, 'share-d@example.com', 930005),
  (930006, 'share-e@example.com', 930006), (930007, 'share-g@example.com', 930007),
  (930009, 'share-f@example.com', 930009);
INSERT INTO maia_stats (user_id) VALUES (930001), (930002), (930003), (930005), (930006), (930007), (930009);
SQL
# Rows put in with ids of their own leave PostgreSQL's sequences behind, which
# --check-data waits for: moved on here, as --upgrade-layout would.
if [ "$db_type" = pgsql ]; then
    for sp_table in users maia_users; do
        echo "SELECT setval(pg_get_serial_sequence('$sp_table', 'id'), (SELECT MAX(id) FROM $sp_table));" | sql >/dev/null
    done
fi
sp_shared=$(sp_value "SELECT id FROM policy WHERE policy_name = 'share-a@example.com';")
# sp_on IDS: the policy of each of these addresses, in order ("-" for one gone)
sp_on() {
    local id out=""
    for id in "$@"; do
        out+=" $(sp_value "SELECT COALESCE(MAX(policy_id), -1) FROM users WHERE id = $id;")"
    done
    sed 's/^ //; s/-1/-/g' <<<"$out"
}

if ! has_fix maia_db/addresses.php 'AND NOT EXISTS (SELECT 1 FROM users WHERE users.policy_id = ?)'; then
    skipped "this Maia source's web interface deletes a policy other addresses still use, so that is not tested"
else
    sp_jar=$(mktemp)
    wp_login "$sp_jar" "$admin" "$admin_pw"
    sp_ufid=$(curl -s -b "$sp_jar" "$base/hosted-mail/adminusers.php" | form_field ufid)
    # Delete Users: an account on the shared policy, and one with its own.
    curl -s -o /dev/null -b "$sp_jar" -c "$sp_jar" --data-urlencode "ufid=$sp_ufid" -d "del_user[]=930002" \
        -d "del_user[]=930005" -d "button_delete_user=Delete" "$base/hosted-mail/xadminusers.php"
    # Delete Email Address: another account's address on the shared policy,
    # not its account's primary address.
    sp_ufid=$(curl -s -b "$sp_jar" "$base/hosted-mail/adminusers.php" | form_field ufid)
    curl -s -o /dev/null -b "$sp_jar" -c "$sp_jar" --data-urlencode "ufid=$sp_ufid" -d "delete_email[]=930004" \
        -d "button_delete_email=Delete" "$base/hosted-mail/xadminusers.php"
    sp_left=$(sp_on 930001 930002 930004 930005 930006 930007 930008)
    sp_policies=$(sp_value "SELECT (SELECT COUNT(*) FROM policy WHERE id = $sp_shared),
                                   (SELECT COUNT(*) FROM policy WHERE policy_name = 'share-d@example.com');")
    if [ "$sp_left" = "$sp_shared - - - $sp_shared $sp_shared $sp_shared" ] && [ "$sp_policies" = "1 0" ]; then
        ok "deleting an account or an address in the web interface keeps a policy other accounts' addresses still use, and removes one no other address uses"
    else
        fail "web deletion: policies of the addresses '$sp_left' ('$sp_shared - - - $sp_shared $sp_shared $sp_shared' expected); the shared policy and the deleted account's own: '$sp_policies' ('1 0' expected)"
    fi
    rm -f "$sp_jar"
fi

if ! has_fix maia_db/addresses.php 'SELECT MAX(id) AS id FROM policy WHERE policy_name'; then
    skipped "this Maia source's web interface gives a new address the first policy of its name, so that is not tested"
else
    # An older policy named after the address is there already, with a level
    # of 77: the new address must have the policy made for it.
    sp_jar=$(mktemp)
    wp_login "$sp_jar" "$admin" "$admin_pw"
    sp_ufid=$(curl -s -b "$sp_jar" "$base/hosted-mail/adminusers.php" | form_field ufid)
    curl -s -o /dev/null -b "$sp_jar" -c "$sp_jar" --data-urlencode "ufid=$sp_ufid" \
        --data-urlencode "new_email=share-new@example.com" -d "button_add=Add" "$base/hosted-mail/xadminusers.php"
    rm -f "$sp_jar"
    sp_new=$(sp_value "SELECT (SELECT COUNT(*) FROM policy WHERE policy_name = 'share-new@example.com'),
                              (SELECT p.spam_tag2_level FROM users u, policy p
                                 WHERE u.email = 'share-new@example.com' AND p.id = u.policy_id),
                              (SELECT COUNT(*) FROM users WHERE email = 'share-new@example.com'
                                 AND policy_id = (SELECT MAX(id) FROM policy WHERE policy_name = 'share-new@example.com'));")
    if [[ "$sp_new" == "2 "* ]] && [[ "$sp_new" == *" 1" ]] && ! [[ "$sp_new" == "2 77"* ]]; then
        ok "an address added in the web interface gets the policy made for it, not an older one of the same name"
    else
        fail "the address added beside an older policy of its name: policies of that name, its level, on the newest: '$sp_new' ('2 <not 77> 1' expected)"
    fi
fi
# (the older one, unused, is not what the data check below is about)
echo "DELETE FROM policy WHERE policy_name = 'share-new@example.com'
        AND NOT EXISTS (SELECT 1 FROM users WHERE users.policy_id = policy.id);" | sql

if ! docker run --rm --entrypoint grep "$CRON_IMAGE" -q -F 'which another address still uses' /var/lib/maia/scripts/maiadbtool.pl; then
    skipped "this Maia source's maiadbtool.pl --delete-address deletes a policy other addresses still use, so that is not tested"
else
    sp_out=$(cron maia-cron-run maiadbtool.pl --delete-address share-e@example.com </dev/null 2>&1 || true)
    cron maia-cron-run maiadbtool.pl --delete-address share-f@example.com </dev/null >/dev/null 2>&1 || true
    sp_left=$(sp_on 930001 930006 930009)
    sp_policies=$(sp_value "SELECT (SELECT COUNT(*) FROM policy WHERE id = $sp_shared),
                                   (SELECT COUNT(*) FROM policy WHERE policy_name = 'share-f@example.com');")
    if [ "$sp_left" = "$sp_shared - -" ] && [ "$sp_policies" = "1 0" ] \
            && grep -q -F "Keeping policy id '$sp_shared', which another address still uses" <<<"$sp_out"; then
        ok "maiadbtool.pl --delete-address keeps a policy other addresses still use, and says so; it removes one no other address uses"
    else
        fail "maiadbtool.pl --delete-address: policies of the addresses '$sp_left' ('$sp_shared - -' expected), the shared policy and the deleted address's own '$sp_policies' ('1 0' expected)"
        tail -n 5 <<<"$sp_out"
    fi
fi

if ! docker run --rm --entrypoint grep "$CRON_IMAGE" -q -F 'shares the policy' /var/lib/maia/scripts/maiadbtool.pl; then
    skipped "this Maia source's maiadbtool.pl --check-data does not look at policies shared between accounts, so that is not tested"
else
    # Left now on the shared policy: share-a@ and share-a2@ (one account, which
    # the policy is named after) and share-g@ (another account).
    sp_rc=0
    sp_out=$(cron maia-cron-run maiadbtool.pl --check-data </dev/null 2>&1) || sp_rc=$?
    sp_left=$(sp_on 930001 930007 930008)
    if [ "$sp_rc" = 2 ] && [ "$sp_left" = "$sp_shared $sp_shared $sp_shared" ] \
            && grep -q -F "The address 'share-g@example.com' of account 'share-g@example.com' (id 930007) shares the policy 'share-a@example.com' (id $sp_shared) with another account's address" <<<"$sp_out" \
            && ! grep -q -F "'share-a2@example.com' of account" <<<"$sp_out" && ! grep -q -F "'share-a@example.com' of account" <<<"$sp_out"; then
        ok "maiadbtool.pl --check-data reports an address sharing its policy with another account's (exit 2), not one sharing it within its account, and changes nothing"
    else
        fail "maiadbtool.pl --check-data on a policy shared between accounts: exit $sp_rc (2 expected), policies '$sp_left'"
        tail -n 8 <<<"$sp_out"
    fi
    sp_rc=0
    sp_out=$(cron maia-cron-run maiadbtool.pl --repair-data </dev/null 2>&1) || sp_rc=$?
    sp_copy=$(sp_value "SELECT COUNT(*) FROM policy a, policy b, users u
                          WHERE a.id = $sp_shared AND u.id = 930007 AND b.id = u.policy_id AND b.id <> a.id
                            AND b.policy_name = 'share-g@example.com' AND b.spam_tag_level = a.spam_tag_level
                            AND b.spam_tag2_level = a.spam_tag2_level AND b.spam_kill_level = a.spam_kill_level
                            AND b.discard_spam = a.discard_spam AND b.spam_modifies_subj = a.spam_modifies_subj;")
    sp_left=$(sp_on 930001 930008)
    if [ "$sp_rc" = 0 ] && [ "$sp_copy" = 1 ] && [ "$sp_left" = "$sp_shared $sp_shared" ] \
            && grep -q -F "Repaired: the address 'share-g@example.com' of account 'share-g@example.com' (id 930007) has a copy of its own" <<<"$sp_out"; then
        ok "maiadbtool.pl --repair-data gives that address a copy of its own, with the same settings, and the other account keeps the policy (exit 0)"
    else
        fail "maiadbtool.pl --repair-data on a policy shared between accounts: exit $sp_rc (0 expected), a copy with the same settings: $sp_copy (1 expected), the other account's policies '$sp_left'"
        tail -n 8 <<<"$sp_out"
    fi
fi

# Out of the way of the tests that follow.
sql <<SQL
DELETE FROM maia_stats WHERE user_id IN (SELECT id FROM maia_users WHERE user_name LIKE 'share-%');
DELETE FROM maia_users WHERE user_name LIKE 'share-%';
DELETE FROM users WHERE email LIKE 'share-%';
DELETE FROM policy WHERE policy_name LIKE 'share-%';
SQL

# --- maia-mx: the inbound mail server ---------------------------------------------------
# The whole path a message takes: in by SMTP on port 25 of maia-mx, over LMTP to
# a filter, back to maia-mx on port 10025, and on to the final mail server (the
# test mail server again, on its plain port).
#
# The mail server and the filter know each other by address only and trust
# nobody else, as on two hosts; the filter is not told where to send filtered
# mail and has to hand it back to where it came from.
note "the inbound mail server (maia-mx)"
if [ "$scan_up" = 1 ]; then
    # Two domains, added the way an administrator would from the command line.
    # The second has a destination of its own (the Transport setting of the
    # web interface): the test mail server's other port.
    if cron maia-cron-run maiadbtool.pl --add-domain @example.com,@routed.example </dev/null; then
        ok "maiadbtool.pl --add-domain"
    else
        fail "maiadbtool.pl --add-domain"
    fi
    # A domain added by Maia's own tool must look like the one the first
    # setup added.
    tool_shape=$(domain_shape example.com)
    if [ -n "$tool_shape" ] && [ "$tool_shape" = "$(domain_shape first.example)" ]; then
        ok "the domain from the first setup is what Maia's own tool makes of a domain"
    else
        fail "the first domain differs from one added by maiadbtool.pl:"
        echo "     first setup: $(domain_shape first.example)"
        echo "     maiadbtool:  $tool_shape"
    fi
    echo "UPDATE maia_domains SET transport = 'smtp:[smtp.test]:2526' WHERE domain = '@routed.example';" | sql

    # --- blocklists at the SMTP door ----------------------------------------------
    # mx_rbls LISTS [docker run options]: the client restrictions Postfix ends
    # up with, then what the configuration step said.
    mx_rbls() {
        local lists=$1
        shift
        docker run --rm --network none "$@" --entrypoint sh \
            -e MAIA_DB_HOST=db.invalid -e MAIA_DB_PASSWORD=x -e MAIA_MX_HOSTNAME=mx.example.com \
            -e MAIA_DELIVER_HOST=mail.example.com -e MAIA_MX_RBLS="$lists" "$MX_IMAGE" \
            -c 'maia-mx-configure 2>/tmp/said; status=$?; postconf -h smtpd_client_restrictions; cat /tmp/said; exit $status' 2>&1
    }
    if [ "$kind" = maia-database ]; then
        # The largest message, unless MAIA_MESSAGE_SIZE_LIMIT says otherwise:
        # 25 MB, what a new database's maiad takes.
        out=$(docker run --rm --network none --entrypoint sh \
            -e MAIA_DB_HOST=db.invalid -e MAIA_DB_PASSWORD=x -e MAIA_MX_HOSTNAME=mx.example.com \
            -e MAIA_DELIVER_HOST=mail.example.com "$MX_IMAGE" \
            -c 'maia-mx-configure 2>/dev/null; postconf -h message_size_limit' 2>&1) || true
        if [ "$out" = 26214400 ]; then
            ok "maia-mx takes messages of up to 25 MB unless told otherwise, as a new database's maiad does"
        else
            fail "maia-mx's message_size_limit without MAIA_MESSAGE_SIZE_LIMIT: $out"
        fi
        # The kinds of database this Postfix can read, listed slowly. The list
        # went through a pipe to grep -q, which stops at the line it looks
        # for: when the list was not all written by then, maia-mx said it was
        # built for another database, and did not start.
        # shellcheck disable=SC2016  # expanded in the container
        out=$(docker run --rm --network none --entrypoint bash \
            -e MAIA_DB_HOST=db.invalid -e MAIA_DB_PASSWORD=x -e MAIA_MX_HOSTNAME=mx.example.com \
            -e MAIA_DELIVER_HOST=mail.example.com "$MX_IMAGE" -c '
                printf() {
                    if [ -n "${lookup_types:-}" ] && [ "${2:-}" = "$lookup_types" ]; then
                        while IFS= read -r line; do builtin printf "%s\n" "$line"; sleep 0.05; done <<<"$2"
                    else
                        builtin printf "$@"
                    fi
                }
                export -f printf
                maia-mx-configure 2>&1 >/dev/null; echo "exit $?"' 2>&1) || true
        if grep -q -x 'exit 0' <<<"$out"; then
            ok "maia-mx finds its kind of database in Postfix's list, however slowly the list is written"
        else
            fail "maia-mx, with Postfix's list of databases written slowly: $(tail -n 3 <<<"$out" | tr '\n' ' ')"
        fi
        out=$(mx_rbls "zen.spamhaus.org bl.example.net") || true
        if grep -q -x 'permit_mynetworks, reject_rbl_client zen.spamhaus.org=127.0.0.\[2..11\], reject_rbl_client bl.example.net' <<<"$out" \
                && grep -q 'zen.spamhaus.org is asked as zen.spamhaus.org=127.0.0.\[2..11\]' <<<"$out"; then
            ok "a Spamhaus list named by itself counts only real listings, and the log says so; another list is asked as written"
        else
            fail "MAIA_MX_RBLS with a bare Spamhaus list: $out"
        fi
        out=$(mx_rbls "zen.spamhaus.org=127.0.0.[4..7] bl.example.net=127.0.0.2,dnsbl.example.org=127.0.0.[2;9]") || true
        if grep -q -x 'permit_mynetworks, reject_rbl_client zen.spamhaus.org=127.0.0.\[4..7\], reject_rbl_client bl.example.net=127.0.0.2, reject_rbl_client dnsbl.example.org=127.0.0.\[2;9\]' <<<"$out" \
                && ! grep -q 'is asked as' <<<"$out"; then
            ok "the answers that count can be named for any list, and yours for Spamhaus are kept"
        else
            fail "MAIA_MX_RBLS with answers named: $out"
        fi
        # Spamhaus refusing the resolver, played by an entry in /etc/hosts for
        # its test address.
        out=$(mx_rbls "zen.spamhaus.org" --add-host 2.0.0.127.zen.spamhaus.org:127.255.255.254) || true
        if grep -q 'zen.spamhaus.org answers 127.255.255.254 to this container, which is an error' <<<"$out" \
                && grep -q 'reject_rbl_client zen.spamhaus.org=127.0.0.\[2..11\]' <<<"$out"; then
            ok "when Spamhaus refuses the resolver, the start says so, and the list refuses nobody"
        else
            fail "a Spamhaus error answer at start: $out"
        fi
        out=$(mx_rbls "zen.spamhaus.org" --add-host 2.0.0.127.zen.spamhaus.org:127.0.0.2) || true
        if grep -q 'which is an error' <<<"$out"; then fail "a real listing of the test address is called an error"; else ok "a real answer for the test address draws no warning"; fi
        for bad in "zen.spamhaus.org=" "zen.spamhaus.org=listed" "bl.example.net=127.0.0.2=3" "=127.0.0.2" "bad_name!"; do
            if out=$(mx_rbls "$bad"); then
                fail "MAIA_MX_RBLS='$bad' was accepted"
            elif grep -q 'MAIA_MX_RBLS' <<<"$out"; then
                ok "MAIA_MX_RBLS='$bad' is refused with a message that names the setting"
            else
                fail "MAIA_MX_RBLS='$bad' stopped the start without naming the setting: $out"
            fi
        done
    fi

    # --- DNS resolvers of your own (MAIA_DNS_RESOLVERS) ------------------------------
    # Two stub resolvers on the test network, which print every question they
    # get: A answers the blocklists' test entries as listed, B with the lists'
    # refusals. whoami.maia-test tells which one answered. Neither knows any
    # other name, so a name only the host's resolvers know does not resolve
    # through them. B takes UDP alone and refuses TCP, as some resolvers do:
    # nothing here may depend on TCP.
    #
    # On Linux, Docker's "dns:" (compose.dns.yaml) gives a container a
    # resolver for everything outside Maia's network. FreeBSD has no "dns:":
    # under Podman a container given one no longer finds the others by name.
    # There the containers read MAIA_DNS_RESOLVERS instead, and the mail
    # server asks those resolvers through dnsmasq of its own (docs/mail.md: DNS
    # resolvers for the blocklists). The checks follow each system's way.
    if [ "$kind" = maia-database ]; then
        note "DNS resolvers of your own for the filter and the mail server"
        for stub in "$dns_a good 192.0.2.10 1" "$dns_b refuse 192.0.2.11 0"; do
            read -r name mode whoami tcp <<<"$stub"
            docker run -d --name "$name" --network "$net" --entrypoint perl \
                -e STUB_MODE="$mode" -e STUB_ADDRESS="$whoami" -e STUB_TCP="$tcp" \
                -v "$root/tests/dns-stub.pl:/usr/local/bin/dns-stub.pl:ro" \
                "$SCAN_IMAGE" /usr/local/bin/dns-stub.pl >/dev/null
        done
        sleep 2
        dns_a_ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$dns_a")
        dns_b_ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$dns_b")
        # dns_a_opts: the options that give a container stub A for everything
        # outside Maia's network: Docker's "dns:" on Linux; none on FreeBSD,
        # where a filter's container keeps Podman's resolver.
        dns_a_opts=()
        if [ "$MAIA_OS" != FreeBSD ]; then dns_a_opts=(--dns "$dns_a_ip"); fi
        # in_dns OPTIONS... -- COMMAND...: a filter container, with dns_a_opts.
        in_dns() {
            local options=()
            while [ "$1" != -- ]; do options+=("$1"); shift; done
            shift
            docker run --rm --network "$net" "${dns_a_opts[@]}" "${options[@]}" --entrypoint "$1" "$SCAN_IMAGE" "${@:2}" 2>&1
        }
        # resolve NAME: what a container that asks stub A for everything
        # outside Maia's network finds for NAME. On Linux a filter container
        # with "dns:"; on FreeBSD the mail server with MAIA_DNS_RESOLVERS,
        # through its dnsmasq (maia-mx-dns).
        if [ "$MAIA_OS" = FreeBSD ]; then
            resolver_set="with MAIA_DNS_RESOLVERS set, the mail server"
            # (dnsmasq logs to the standard error it was started with: left out.)
            resolve() {
                docker run --rm --network "$net" -e MAIA_DNS_RESOLVERS="$dns_a_ip" --entrypoint sh "$MX_IMAGE" \
                    -c 'exec 2>/dev/null; maia-mx-dns >/dev/null && getent hosts "$1"' sh "$1" 2>&1
            }
        else
            resolver_set="with dns: set, a filter container"
            resolve() { in_dns -- getent hosts "$1"; }
        fi
        if [ "$(resolve whoami.maia-test | awk '{print $1}')" = 192.0.2.10 ]; then
            ok "$resolver_set asks the resolver named for a name outside Maia's network"
        else
            fail "$resolver_set, whoami.maia-test: $(resolve whoami.maia-test)"
        fi
        if [ -n "$(resolve "$db")" ]; then
            ok "and the database's container name still resolves"
        else
            fail "$resolver_set does not find the database's name $db"
        fi
        if docker run --rm --network "$net" --entrypoint getent "$SCAN_IMAGE" hosts github.com >/dev/null 2>&1; then
            if resolve github.com >/dev/null; then
                fail "$resolver_set still finds a name only the host's resolvers know"
            else
                ok "and the host's resolvers are left out: a name only they know does not resolve"
            fi
        else
            echo "skip - github.com does not resolve on this machine at all; the host's resolvers cannot be told apart"
        fi
        # The check at the filter's start.
        if [ "$MAIA_OS" = FreeBSD ]; then
            echo "note - on FreeBSD a filter's container keeps Podman's resolver (no \"dns:\"), so the start-time check with no resolvers named is not tested against a resolver of the test's"
        else
            out=$(in_dns -- maia-scan-dns-check)
            if grep -q "this container's resolver (the host's, through Docker) reaches Spamhaus and URIBL as it should" <<<"$out"; then
                ok "the start-time check, with no resolvers named: the container's resolver reaches both lists"
            else
                fail "the start-time check through the container's resolver: $out"
            fi
        fi
        out=$(in_dns -e MAIA_DNS_RESOLVERS="$dns_b_ip" -- maia-scan-dns-check)
        if grep -q "Spamhaus refuses the resolver $dns_b_ip: its test entry comes back as 127.255.255.254" <<<"$out" \
                && grep -q "URIBL refuses the resolver $dns_b_ip: its test entry comes back as 127.0.0.1" <<<"$out" \
                && grep -q 'MAIA_DNS_RESOLVERS in .env' <<<"$out"; then
            ok "a resolver the lists refuse is named in the log, with what to do"
        else
            fail "the start-time check with a refused resolver: $out"
        fi
        out=$(in_dns -e MAIA_DNS_RESOLVERS="$dns_a_ip 192.0.2.1" -- maia-scan-dns-check)
        if grep -q "the resolver $dns_a_ip reaches Spamhaus and URIBL as it should" <<<"$out" \
                && grep -q "the resolver 192.0.2.1 does not answer" <<<"$out"; then
            ok "each resolver named is checked: one that answers well, one that does not answer"
        else
            fail "the start-time check with two resolvers: $out"
        fi
        out=$(in_dns -e MAIA_DNS_RESOLVERS=192.0.2.1 -e MAIA_SA_LOCAL_TESTS_ONLY=1 -- maia-scan-dns-check)
        if [ -z "$out" ]; then ok "with SpamAssassin's network tests off, nothing is checked"; else fail "checked with network tests off: $out"; fi
        # SpamAssassin asks the resolvers in MAIA_DNS_RESOLVERS itself: a link
        # in a message is looked up at stub B, past the container's resolver
        # (stub A). Its Bayes data is still in the database, found by name.
        before_a=$(docker logs "$dns_a" 2>&1 | wc -l)
        out=$(printf '%s\n' 'From: sender@example.com' 'To: recipient@example.com' 'Subject: links' '' \
                'See https://maia-dns-direct-check.com/page for more.' \
            | docker run -i --rm --network "$net" "${dns_a_opts[@]}" "${scan_env[@]}" -e MAIA_DNS_RESOLVERS="$dns_b_ip" \
                "$SCAN_IMAGE" sh -c "cat $sa_etc/10_maia_dns.cf; $as_maia spamassassin -t -D bayes,dns 2>&1 >/dev/null | grep -i -e 'bayes: .*connect' -e 'dns: .*nameserver' | head -n 5; $as_maia sa-learn --dump magic | head -n 2" 2>&1)
        echo "$out" | sed 's/^/     /' | head -n 14
        if grep -q "^dns_server $dns_b_ip:53\$" <<<"$out" && grep -q "SpamAssassin asks these DNS resolvers itself: $dns_b_ip" <<<"$out"; then
            ok "MAIA_DNS_RESOLVERS becomes SpamAssassin's dns_server, and the start says so"
        else
            fail "SpamAssassin's dns_server: $out"
        fi
        # (logs read into a variable first: with pipefail, a grep -q that stops
        # reading early makes "docker logs" fail)
        dns_b_log=$(docker logs "$dns_b" 2>&1)
        if grep -q 'maia-dns-direct-check.com' <<<"$dns_b_log"; then
            ok "SpamAssassin looks up a message's link at the resolver named"
        else
            fail "the link was not looked up at $dns_b_ip: $(docker logs "$dns_b" 2>&1 | tail -n 5)"
        fi
        dns_a_log=$(docker logs "$dns_a" 2>&1 | tail -n +"$((before_a + 1))")
        if [ "$MAIA_OS" = FreeBSD ]; then
            echo "note - on FreeBSD the filter's container resolver is Podman's, not stub A: that SpamAssassin goes past it is not tested"
        elif grep -q 'maia-dns-direct-check.com' <<<"$dns_a_log"; then
            fail "SpamAssassin's lookup of the link also went through the container's resolver"
        else
            ok "past the container's resolver, which never saw it"
        fi
        if grep -q 'non-token data: nspam' <<<"$out"; then
            ok "and SpamAssassin still reaches its Bayes data in the database by the database's name"
        else
            fail "SpamAssassin's Bayes data in the database, with resolvers named: $out"
        fi
        out=$(docker run --rm --network none "${scan_env[@]}" -e MAIA_DNS_RESOLVERS=127.0.0.1 "$SCAN_IMAGE" true 2>&1) && status=0 || status=$?
        if [ "$status" != 0 ] && grep -q 'MAIA_DNS_RESOLVERS.*loopback' <<<"$out"; then
            ok "a loopback address in MAIA_DNS_RESOLVERS stops the filter, with the reason"
        else
            fail "MAIA_DNS_RESOLVERS=127.0.0.1: exit $status, $out"
        fi
        # The mail server, given the refused resolver the way compose.dns.yaml
        # gives it on Linux, and MAIA_DNS_RESOLVERS on FreeBSD, where its
        # entrypoint starts dnsmasq for it first.
        if [ "$MAIA_OS" = FreeBSD ]; then
            mx_dns=(-e MAIA_DNS_RESOLVERS="$dns_b_ip"); mx_dns_first='maia-mx-dns >/dev/null && '
        else
            mx_dns=(--dns "$dns_b_ip"); mx_dns_first=''
        fi
        out=$(docker run --rm --network "$net" "${mx_dns[@]}" --entrypoint sh \
                -e MAIA_DB_HOST=db.invalid -e MAIA_DB_PASSWORD=x -e MAIA_MX_HOSTNAME=mx.example.com \
                -e MAIA_DELIVER_HOST=mail.example.com -e MAIA_MX_RBLS=zen.spamhaus.org "$MX_IMAGE" \
                -c "${mx_dns_first}maia-mx-configure 2>&1 >/dev/null" 2>&1) || true
        if grep -q 'zen.spamhaus.org answers 127.255.255.254 to this container' <<<"$out" && grep -q 'MAIA_DNS_RESOLVERS' <<<"$out" \
                && grep -q '2.0.0.127.zen.spamhaus.org' <<<"$(docker logs "$dns_b" 2>&1)"; then
            ok "the mail server asks the resolver it is given, and a refusal there names MAIA_DNS_RESOLVERS"
        else
            fail "the mail server with a refused resolver: $out"
        fi
        docker rm -f "$dns_b" >/dev/null 2>&1 || true
    fi

    docker run -d --name "$scan2" --network "$net" --ip "$scan2_ip" "${scan_env[@]}" \
        -e MAIA_SCAN_ALLOW="$mx_ip" \
        "$SCAN_IMAGE" >/dev/null

    # The mail server is given a certificate (the test mail server's will do),
    # so it offers STARTTLS. The first of its two filters is not there, as one
    # whose container is stopped: everything below goes to the second.
    # A setting of the administrator's own, applied last: here it keeps the test
    # from depending on DNS outside the test network.
    mx_local=$(mktemp)
    printf '%s\n' '# test settings' 'smtpd_sender_restrictions = reject_non_fqdn_sender' >"$mx_local"
    chmod 0644 "$mx_local"
    docker run -d --name "$mx" --network "$net" --ip "$mx_ip" \
        -e MAIA_DB_TYPE="$db_type" -e MAIA_DB_HOST="$db" -e MAIA_DB_PASSWORD="$pass" \
        -e MAIA_MX_HOSTNAME=mx.example.com -e MAIA_MAIL_DOMAIN=example.com \
        -e MAIA_SCAN_HOST="no-such-filter $scan2" -e MAIA_MX_TRUSTED="$scan2_ip" \
        -e MAIA_DELIVER_HOST=smtp.test -e MAIA_DELIVER_PORT=2525 \
        -e MAIA_MESSAGE_SIZE_LIMIT=1M \
        -v "$mx_local:/etc/maia/postfix-main.local.cf:ro" \
        -v "$certs/server.crt:/etc/maia/tls/fullchain.pem:ro" \
        -v "$certs/server.key:/etc/maia/tls/privkey.pem:ro" \
        "$MX_IMAGE" >/dev/null

    mx_answers() { docker exec "$sink" python -c "import socket; socket.create_connection(('$mx_ip', 25), 3).close()" 2>/dev/null; }
    if wait_for_scan "$scan2" && wait_until 60 mx_answers; then
        ok "maia-mx and its filter are up"

        # smtp ARGS...: one message to port 25, from a host that is nobody special.
        smtp() { docker exec "$sink" python /send-mail.py --protocol smtp --host "$mx_ip" "$@"; }
        # expect CODE TEXT ARGS...: the answer to that message starts with CODE.
        expect() {
            local code=$1 text=$2 answer
            shift 2
            answer=$(smtp "$@" 2>&1) || true
            case "$answer" in
                "answer: $code"*) ok "$text" ;;
                *) fail "$text; got: $answer" ;;
            esac
        }
        # arrived SUBJECT MODE: the final mail server got it, on that port.
        arrived() { [ -n "$(docker logs "$sink" 2>/dev/null | grep -F "\"subject\": \"$1\"" | grep -F "\"mode\": \"$2\"")" ]; }

        expect 250 "a clean message for a known recipient is accepted, over STARTTLS" \
            --to "$admin" --subject "Maia MX clean test" --starttls --retries 10
        if wait_until 90 arrived "Maia MX clean test" plain; then
            ok "it went through the second filter, as the first is not there, and reached the final mail server"
        else
            fail "the clean message did not reach the final mail server"
        fi
        mx_check=$(docker exec "$mx" maia-mx-check 2>&1) || true
        if grep -q "^warn filter 1 of 2 does not answer at no-such-filter:10024" <<<"$mx_check" \
                && grep -q "^ok filter 2 of 2 answers at $scan2:10024" <<<"$mx_check" \
                && grep -q "^ok mail that comes in goes to the filter, \[no-such-filter\]:10024; when that cannot take it, to \[$scan2\]:10024" <<<"$mx_check" \
                && ! grep -q "could not hand filtered mail back" <<<"$mx_check"; then
            ok "maia-setup --check asks both filters, and finds that the second may hand mail back"
        else
            fail "maia-mx-check with two filters: $(grep -i filter <<<"$mx_check")"
        fi

        expect 550 "a recipient the final mail server does not know is refused at once" \
            --to nouser@example.com --subject "Maia MX unknown test" --retries 10
        expect 554 "a domain that is not in Maia is refused" \
            --to someone@elsewhere.example --subject "Maia MX relay test"
        expect 554 "a subdomain of a Maia domain is refused" \
            --to "admin@sub.example.com" --subject "Maia MX subdomain test"
        expect 552 "a message over the size limit is refused" \
            --to "$admin" --subject "Maia MX size test" --pad-kb 1500

        expect 250 "a message for the domain with its own Transport is accepted" \
            --to someone@routed.example --subject "Maia MX routed test" --retries 10
        if wait_until 90 arrived "Maia MX routed test" alt; then
            ok "it was delivered to that domain's own destination"
        else
            fail "the message for routed.example did not reach its own destination"
        fi

        # Each domain's Transport, as Postfix reads it (maia-mx-transports): at
        # start, then with one that is a host name by itself, as an older Maia
        # database may hold.
        if grep -E -q 'maia: the Transports of [1-9][0-9]* domain\(s\) with a route of their own can be used' <<<"$(docker logs "$mx" 2>&1)"; then
            ok "at start, maia-mx found the domains' Transports usable, and said so"
        else
            fail "maia-mx's start did not report the Transports: $(docker logs "$mx" 2>&1 | grep 'maia: .*Transport' | head -n 3)"
        fi
        echo "UPDATE maia_domains SET transport = 'smtp.test' WHERE domain = '@routed.example';" | sql
        if transports=$(docker exec "$mx" maia-mx-transports 2>&1); then transports_status=0; else transports_status=$?; fi
        if [ "$transports_status" = 1 ] && grep -q "the Transport of routed.example is 'smtp.test'" <<<"$transports" \
                && grep -q "'smtp.test' is not one of its delivery services" <<<"$transports" \
                && grep -q 'smtp:\[mail.routed.example\]:25' <<<"$transports"; then
            ok "a Transport that is a host name by itself is named, with how to write it (status 1)"
        else
            fail "maia-mx-transports with an unusable Transport: status $transports_status: $transports"
        fi
        echo "UPDATE maia_domains SET transport = 'smtp:[smtp.test]:2526' WHERE domain = '@routed.example';" | sql
        if transports=$(docker exec "$mx" maia-mx-transports 2>&1); then
            ok "corrected, it can be used again (status 0)"
        else
            fail "maia-mx-transports after the correction: $transports"
        fi

        expect 250 "a message with the EICAR test file is accepted for filtering" \
            --to "$admin" --subject "Maia MX EICAR test" --kind virus --retries 10
        in_virus_quarantine() { [ "$(quarantined 'Maia MX EICAR test' "'V'")" = 1 ]; }
        if wait_until 90 in_virus_quarantine; then
            ok "the filter quarantined it"
        else
            fail "the EICAR message is not in the virus quarantine"
        fi
        if sink_subject "Maia MX EICAR test"; then fail "the EICAR message was delivered"; else ok "and it was not delivered"; fi

        # The domain of the first setup: nobody added it, nobody has an account
        # in it, and nobody set a policy.
        expect 250 "mail for the domain of the first setup is accepted, though nobody added it by hand" \
            --to newcomer@first.example --subject "Maia first clean test" --retries 10
        if wait_until 90 arrived "Maia first clean test" plain; then
            ok "it went through the filter and to MAIA_DELIVER_HOST"
        else
            fail "the clean message for first.example did not reach the final mail server"
        fi
        expect 250 "spam for it is accepted for filtering" \
            --to newcomer@first.example --subject "Maia first GTUBE test" --kind spam --retries 10
        expect 250 "and so is a virus" \
            --to newcomer@first.example --subject "Maia first EICAR test" --kind virus --retries 10
        first_caught() {
            [ "$(quarantined 'Maia first GTUBE test' "'S','P'")" = 1 ] && [ "$(quarantined 'Maia first EICAR test' "'V'")" = 1 ]
        }
        if wait_until 90 first_caught; then
            ok "both are in the quarantine, with no policy set by anyone"
        else
            fail "first.example: spam quarantined $(quarantined 'Maia first GTUBE test' "'S','P'"), virus $(quarantined 'Maia first EICAR test' "'V'") (1 and 1 expected)"
        fi
        if sink_subject "Maia first GTUBE test" || sink_subject "Maia first EICAR test"; then
            fail "spam or a virus for first.example was delivered"
        else
            ok "and neither was delivered"
        fi

        # Port 10025 delivers anything, so it must be closed to everyone but the
        # filter; and the filter must be closed to everyone but the mail server.
        expect 554 "port 10025 refuses a host that is not trusted" \
            --port 10025 --to "$admin" --subject "Maia MX 10025 test"
        if docker exec "$sink" python /send-mail.py --host "$scan2_ip" --to "$admin" \
                --subject "Maia MX filter test" >/dev/null 2>&1; then
            fail "the filter took mail from a host that is not its mail server"
        else
            ok "the filter refuses a host that is not its mail server"
        fi

        # With no filter left, mail waits.
        mx_bounces() { docker logs "$mx" 2>&1 | grep -c -E 'status=bounced|sender non-delivery'; }
        bounces=$(mx_bounces) || true
        docker stop --time 30 "$scan2" >/dev/null
        expect 250 "with every filter stopped, mail is still accepted" \
            --to "$admin" --subject "Maia MX waiting test" --retries 10
        mx_waits() { grep -q 'mail waits in the queue because no filter took it: 1 of 1' <<<"$(docker exec "$mx" maia-mx-check 2>&1)"; }
        if wait_until 60 mx_waits && [ "$(mx_bounces)" = "$bounces" ]; then
            ok "it waits in the queue, and nothing goes back to the sender"
        else
            docker exec "$mx" postqueue -p || true
            fail "the message without a filter: $(docker logs "$mx" 2>&1 | grep -e 'postfix/maia' -e 'postfix/lmtp' -e bounce | tail -n 5)"
        fi
        docker start "$scan2" >/dev/null
        # Asked to try again until the filter is up, so not one of the waits
        # above: the log has the "up" of its first start.
        mx_retried() { docker exec "$mx" postqueue -f; arrived "Maia MX waiting test" plain; }
        if wait_until 180 mx_retried; then
            ok "once a filter is back, it is filtered and delivered"
        else
            fail "the message that waited did not arrive: $(docker exec "$mx" postqueue -p 2>&1 | tail -n 5)"
        fi

        mx_log=$(docker logs "$mx" 2>&1)
        if grep -E ' (fatal|panic):' <<<"$mx_log"; then
            fail "fatal errors in the maia-mx log (above)"
        else
            ok "no fatal errors in the maia-mx log"
        fi
        if grep -E ' warning:' <<<"$mx_log" | sed -E 's/^.*postfix/postfix/' | sort | uniq -c | head -n 15; then
            echo "note - warnings in the maia-mx log (above); not counted as a failure"
        fi

        # A container's name is gone while it is stopped. Where the resolver
        # then says that there is no such name (stub A does), that is an error
        # for good to Postfix by itself, and it returns the message to its
        # sender. Here it waits. (On FreeBSD a name without a dot is asked of
        # Podman's resolver, whatever others are named.)
        if [ "$kind" = maia-database ]; then
            if [ "$MAIA_OS" = FreeBSD ]; then mx_dns=(); else mx_dns=(--dns "$dns_a_ip"); fi
            docker run -d --name "$mx_alone" --network "$net" "${mx_dns[@]}" \
                -e MAIA_DB_TYPE="$db_type" -e MAIA_DB_HOST="$db" -e MAIA_DB_PASSWORD="$pass" \
                -e MAIA_MX_HOSTNAME=mx.example.com -e MAIA_MAIL_DOMAIN=example.com \
                -e MAIA_SCAN_HOST=no-such-filter -e MAIA_MX_TRUSTED="$scan2_ip" \
                -e MAIA_DELIVER_HOST=smtp.test -e MAIA_DELIVER_PORT=2525 \
                -v "$mx_local:/etc/maia/postfix-main.local.cf:ro" "$MX_IMAGE" >/dev/null
            mx_alone_ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$mx_alone")
            alone_took() {
                docker exec "$sink" python /send-mail.py --protocol smtp --host "$mx_alone_ip" --to "$admin" \
                    --subject "Maia MX no filter test" 2>&1 | grep -q '^answer: 250'
            }
            alone_said() { docker logs "$mx_alone" 2>&1 | grep -E 'postfix/lmtp.*status=' >/dev/null; }
            if wait_until 60 alone_took && wait_until 30 alone_said; then
                alone_log=$(docker logs "$mx_alone" 2>&1)
                # What Podman's resolver says of it decides the last two numbers.
                if [ "$MAIA_OS" = FreeBSD ]; then dsn='4\.[0-9.]+'; else dsn='4\.4\.4'; fi
                if grep -E -q "postfix/lmtp.*dsn=$dsn, status=deferred \(.*(not found|look up host)" <<<"$alone_log" \
                        && ! grep -q -E 'status=bounced|sender non-delivery' <<<"$alone_log"; then
                    ok "a filter whose name does not exist has mail wait as well ($(grep -o -E 'dsn=[0-9.]+' <<<"$alone_log" | tail -n 1)), and nothing goes back to the sender"
                else
                    fail "a filter whose name does not exist: $(grep -E 'status=|non-delivery' <<<"$alone_log" | tail -n 5)"
                fi
            else
                fail "the mail server without a filter took no mail: $(docker logs "$mx_alone" 2>&1 | tail -n 10)"
            fi
            docker rm -f -v "$mx_alone" "$dns_a" >/dev/null 2>&1 || true
        fi

        docker stop --time 30 "$mx" >/dev/null
        code=$(docker inspect -f '{{.State.ExitCode}}' "$mx")
        if [ "$code" = "$mx_stop_status" ]; then
            ok "the mail server stops cleanly (status $code)"
        else
            fail "the mail server stopped with status $code, not $mx_stop_status"
        fi
    else
        fail "maia-mx or its filter did not come up"
    fi
    if [ "$failures" -gt 0 ]; then
        echo "--- maia-mx log"
        docker logs "$mx" 2>&1 | tail -n 80
        echo "--- second maia-scan log"
        docker logs "$scan2" 2>&1 | grep -v -e '-> Limits:' -e 'support enabled' | tail -n 60
    fi
    docker rm -f -v "$mx" "$scan2" >/dev/null 2>&1 || true
else
    fail "skipped, because the mail filter did not come up"
fi

# --- SpamAssassin update channels of your own (maia-sa-update) -------------------
# Channels served here: a stub resolver answers their TXT records
# (VERSION.CHANNEL and mirrors.CHANNEL), and a web server serves their mirror
# lists, archives and signatures, which tests/sa-channel-fixtures.sh makes with
# throwaway keys. The filter's channel.d holds five files, read in this order:
#   10_broken.conf       no CHANNELURL                      not used, said why
#   20_forged.conf       its update signed by another key   refused, by name
#   30_unreachable.conf  its mirror list cannot be fetched  fails, by name
#   40_wrongid.conf      KEYID not its key's                not used, said why
#   50_good.conf         one rule, MAIA_TEST_CHANNEL        installed; the rule fires
# SpamAssassin's own channel fails here (the stub does not know it), which
# must stop none of them. The filter is given the stub as its resolver
# ("dns:"), and the database by its address, which needs no name.
#
# Its rules folder is a volume of its own, left empty (nocopy), as it is at a
# Linux filter's first start: SpamAssassin's own rules are not there yet, and
# the channels must wait. Then those rules are put there (the image's own,
# signed with the test key, installed as sa-update installs an update), and
# the channels run.
if [ "$kind" = maia-database ]; then
    note "SpamAssassin update channels of your own"
    ch_dir=$(mktemp -d)
    chmod 0777 "$ch_dir"
    mkdir -p "$ch_dir/fx/srv" "$ch_dir/spamassassin"
    chmod 0777 "$ch_dir/fx" "$ch_dir/fx/srv" "$ch_dir/spamassassin"
    docker rm -f -v "$ch_scan" "$ch_web" "$ch_dns" >/dev/null 2>&1 || true
    docker volume rm "$ch_volume" >/dev/null 2>&1 || true
    docker volume create "$ch_volume" >/dev/null
    docker run -d --name "$ch_web" --network "$net" -v "$ch_dir:/ch:ro" \
        "$PYTHON_IMAGE" python -m http.server 8080 --directory /ch/fx/srv >/dev/null
    ch_web_ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$ch_web")
    ch_db_ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$db")
    if docker run --rm -v "$ch_dir:/ch" -v "$root/tests/sa-channel-fixtures.sh:/usr/local/bin/sa-channel-fixtures.sh:ro" \
            --entrypoint bash "$SCAN_IMAGE" /usr/local/bin/sa-channel-fixtures.sh /ch/fx "$ch_web_ip" 8080 \
            >"$ch_dir/fixtures.log" 2>&1; then
        ch_txt=""
        for ch in good forged; do
            ch_txt+="mirrors.$ch.channel.maia-test http://$ch_web_ip:8080/$ch/MIRRORED.BY"$'\n'"*.$ch.channel.maia-test 100"$'\n'
        done
        ch_txt+="mirrors.unreachable.channel.maia-test http://$ch_web_ip:1/MIRRORED.BY"$'\n'"*.unreachable.channel.maia-test 100"
        docker run -d --name "$ch_dns" --network "$net" --entrypoint perl -e STUB_TXT="$ch_txt" \
            -v "$root/tests/dns-stub.pl:/usr/local/bin/dns-stub.pl:ro" \
            "$SCAN_IMAGE" /usr/local/bin/dns-stub.pl >/dev/null
        sleep 2
        ch_dns_ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$ch_dns")
        cp -R "$ch_dir/fx/channel.d" "$ch_dir/spamassassin/"
        fpr_a=$(cat "$ch_dir/fx/fpr-a")
        ch_env=()
        for arg in "${scan_env[@]}"; do
            case "$arg" in
                MAIA_SA_UPDATE=0) arg=MAIA_SA_UPDATE=1 ;;
                "MAIA_DB_HOST=$db") arg=MAIA_DB_HOST=$ch_db_ip ;;
            esac
            ch_env+=("$arg")
        done
        ch_opts=(--network "$net" --dns "$ch_dns_ip" "${ch_env[@]}" -e MAIA_DIR=/opt/maia
                 -v "$ch_volume:/var/lib/spamassassin:nocopy" -v "$ch_dir/spamassassin:/etc/maia/spamassassin")
        # update_dirs: the folders in the rules volume named after a SpamAssassin version
        update_dirs() {
            docker run --rm -v "$ch_volume:/v:nocopy" --entrypoint sh "$SCAN_IMAGE" \
                -c 'find /v -mindepth 1 -maxdepth 1 -name "[0-9]*"' 2>/dev/null
        }

        # 1. SpamAssassin's own rules are not there: the channels wait.
        out=$(docker run --rm "${ch_opts[@]}" "$SCAN_IMAGE" maia-sa-update 2>&1) || true
        if grep -q "SpamAssassin's own channel (updates.spamassassin.org) could not be checked" <<<"$out" \
                && grep -q "your channels (forged.channel.maia-test, unreachable.channel.maia-test, good.channel.maia-test) wait until SpamAssassin's own rules have arrived" <<<"$out" \
                && ! grep -q 'new rules from channel' <<<"$out"; then
            ok "without SpamAssassin's own rules in the update folder, the channels wait, and the log says why"
        else
            printf '%s\n' "$out" | grep 'maia-scan:' | sed 's/^/       /'
            fail "without SpamAssassin's own rules, the channels did not wait (above)"
        fi
        if [ -z "$(update_dirs)" ]; then
            ok "and the update folder SpamAssassin's failed download left is gone, so SpamAssassin keeps the rules it has"
        else
            fail "an update folder without SpamAssassin's own rules was left: $(update_dirs | tr '\n' ' ')"
        fi
        if grep -q '10_broken.conf is not used: it has no CHANNELURL= line' <<<"$out" \
                && grep -q "40_wrongid.conf is not used: its key is $fpr_a and not KEYID DEADBEEF" <<<"$out"; then
            ok "a channel file without CHANNELURL, and one whose KEYID is not its key's, are not used, and the log names each and says why"
        else
            fail "the broken channel files were not reported as expected"
        fi

        # 2. Those rules arrive; the filter starts and runs the channels.
        if docker run --rm -v "$ch_volume:/var/lib/spamassassin:nocopy" -v "$ch_dir:/ch:ro" --entrypoint sh "$SCAN_IMAGE" \
                -c 'sa-update --gpghomedir /tmp/keys --import /ch/fx/a.pub && sa-update --gpghomedir /tmp/keys --gpgkey "$(cat /ch/fx/fpr-a)" --install /ch/fx/default/100.tar.gz' \
                >"$ch_dir/install.log" 2>&1; then
            docker run -d --name "$ch_scan" "${ch_opts[@]}" "$SCAN_IMAGE" >/dev/null
            if wait_for_scan "$ch_scan"; then
                ok "with channels that fail, the filter starts all the same"
            else
                fail "the filter with channels of its own did not come up"
            fi
            ch_log=$(docker logs "$ch_scan" 2>&1)
            if grep -q 'new rules from channel good.channel.maia-test (/opt/maia/spamassassin/channel.d/50_good.conf)' <<<"$ch_log"; then
                ok "the channel's update is fetched, its signature checked, and installed; the log names it"
            else
                grep 'maia-scan:' <<<"$ch_log" | sed 's/^/       /' | tail -n 20
                fail "the good channel's rules were not installed"
            fi
            if grep -q 'channel forged.channel.maia-test (/opt/maia/spamassassin/channel.d/20_forged.conf) could not be updated' <<<"$ch_log" \
                    && grep -q "channel 'forged.channel.maia-test': GPG validation failed" <<<"$ch_log"; then
                ok "an update signed with a key that is not the channel's is refused, and the log says so"
            else
                fail "the forged channel's refusal is not in the log"
            fi
            if grep -q 'channel unreachable.channel.maia-test (/opt/maia/spamassassin/channel.d/30_unreachable.conf) could not be updated' <<<"$ch_log"; then
                ok "a channel that cannot be reached fails by name, and the channels after it run"
            else
                fail "the unreachable channel's failure is not in the log"
            fi
            installed=$(docker exec "$ch_scan" sh -c 'ls "$(perl -MMail::SpamAssassin -e "print Mail::SpamAssassin->new->sed_path(q(__local_state_dir__/__version__))")"' 2>&1)
            if grep -qx 'good_channel_maia-test.cf' <<<"$installed" && ! grep -qx 'forged_channel_maia-test.cf' <<<"$installed"; then
                ok "the good channel's rules are in the update folder, and the forged one's are not"
            else
                fail "the update folder holds: $(tr '\n' ' ' <<<"$installed")"
            fi
            ch_message=$'From: sender@example.net\nTo: admin@example.com\nSubject: Maia channel test\nMessage-ID: <maia-channel-test@example.net>\nDate: Wed, 16 Dec 2026 23:00:00 -0500\n\nThis carries MAIA-CHANNEL-RULE-4b8e.\n'
            ch_report() {
                printf '%s' "$ch_message" | docker exec -i "$ch_scan" maia-as-maia spamassassin -L -t --cf='use_bayes 0' --cf='use_txrep 0' 2>/dev/null
            }
            if grep -q 'MAIA_TEST_CHANNEL' <<<"$(ch_report)"; then
                ok "SpamAssassin uses the channel's rule: MAIA_TEST_CHANNEL fires on a message"
            else
                fail "the channel's rule MAIA_TEST_CHANNEL did not fire"
            fi
            if docker exec "$ch_scan" gpg --homedir "$sa_etc/sa-update-keys" --batch --list-keys "$fpr_a" >/dev/null 2>&1; then
                fail "the channel's key is in sa-update's own keyring"
            else
                ok "the channel's key stays in a keyring of its own, not in sa-update's"
            fi
            if [ -f "$ch_dir/spamassassin/channel.d/KAM_channel.conf.example" ] && ! grep -q 'kam.sa-channels' <<<"$ch_log"; then
                ok "KAM's channel file arrives in channel.d as an example, switched off"
            else
                fail "KAM's example channel file did not arrive, or is in use"
            fi
            # The first filter's folder had no channel.d: the filter made it.
            own_owner=$(ls -ldn "$own/spamassassin" | awk '{print $3":"$4}')
            channel_owner=$(ls -ldn "$own/spamassassin/channel.d" 2>/dev/null | awk '{print $3":"$4}')
            if [ -f "$own/spamassassin/channel.d/KAM_channel.conf.example" ] && [ "$channel_owner" = "$own_owner" ]; then
                ok "channel.d, made by the filter, belongs to whoever owns the folder it is in ($own_owner)"
            else
                fail "channel.d belongs to ${channel_owner:-nobody}, the folder it is in to $own_owner"
            fi

            # 3. Again: nothing new.
            status=0
            out=$(docker exec "$ch_scan" maia-sa-update 2>&1) || status=$?
            if [ "$status" = 1 ] && grep -q 'channel good.channel.maia-test (/opt/maia/spamassassin/channel.d/50_good.conf): its rules are current' <<<"$out"; then
                ok "run again, it finds nothing newer and says so (status 1: maiad is not restarted)"
            else
                fail "run again: status $status; $(grep 'good.channel' <<<"$out" | tr '\n' ' ')"
            fi

            # 4. A rules file of yours with the name of one the channel brings.
            printf '# a copy kept by hand\n' >"$ch_dir/spamassassin/72_maia_test_channel.cf"
            out=$(docker exec "$ch_scan" maia-sa-update 2>&1) || true
            if grep -q 'warning: your /opt/maia/spamassassin/72_maia_test_channel.cf has the name of a file channel good.channel.maia-test brings' <<<"$out"; then
                ok "a rules file of yours with the name of one the channel brings is named in the log: yours would win"
            else
                fail "no warning for a file of yours with a channel file's name"
            fi
            rm -f "$ch_dir/spamassassin/72_maia_test_channel.cf"

            # 5. The channel's file goes: its rules go.
            rm -f "$ch_dir/spamassassin/channel.d/50_good.conf"
            status=0
            out=$(docker exec "$ch_scan" maia-sa-update 2>&1) || status=$?
            installed=$(docker exec "$ch_scan" sh -c 'ls "$(perl -MMail::SpamAssassin -e "print Mail::SpamAssassin->new->sed_path(q(__local_state_dir__/__version__))")"' 2>&1)
            if [ "$status" = 0 ] && grep -q 'removed the rules of channel good.channel.maia-test' <<<"$out" \
                    && ! grep -q 'good_channel_maia-test' <<<"$installed" && grep -qx 'updates_spamassassin_org.cf' <<<"$installed"; then
                ok "when a channel's file is taken away, its rules are removed (status 0: maiad restarts), and SpamAssassin's own stay"
            else
                fail "a channel whose file is gone: status $status; the update folder holds $(tr '\n' ' ' <<<"$installed")"
            fi
            if grep -q 'MAIA_TEST_CHANNEL' <<<"$(ch_report)"; then
                fail "the removed channel's rule still fires"
            else
                ok "and its rule no longer fires"
            fi
            if [ "$failures" -gt 0 ]; then
                echo "--- channel test filter log"
                docker logs "$ch_scan" 2>&1 | grep 'maia' | tail -n 40
            fi
        else
            tail -n 20 "$ch_dir/install.log"
            fail "SpamAssassin's own rules could not be installed into the test volume"
        fi
    else
        tail -n 20 "$ch_dir/fixtures.log"
        fail "the test channels could not be made"
    fi
    docker rm -f -v "$ch_scan" "$ch_web" "$ch_dns" >/dev/null 2>&1 || true
    docker volume rm "$ch_volume" >/dev/null 2>&1 || true
fi

# --- maia-sa-clean: SpamAssassin files from an earlier installation ----------------
# A folder as an older installation leaves it (tests/sa-old-fixture.sh), made
# ready by maia-sa-clean in the filter's image: what it leaves out, changes and
# carries over, what it says for .env, that it changes nothing of the old
# folder and refuses the filter's own, and that a filter given the result
# reads it without a complaint and runs its rule.
if [ "$kind" = maia-database ]; then
    note "maia-sa-clean: SpamAssassin files from an earlier installation"
    clean_dir=$(mktemp -d)
    chmod 0777 "$clean_dir"
    sh "$root/tests/sa-old-fixture.sh" "$clean_dir/old"
    clean_before=$(cd "$clean_dir/old" && cat local.cf dnswl.cf v310.pre | cksum)
    clean_rc=0
    clean_out=$(docker run --rm --network "$net" "${scan_env[@]}" -v "$clean_dir/old:/old" \
                    "$SCAN_IMAGE" maia-sa-clean /old 2>&1) || clean_rc=$?
    cleaned=$clean_dir/old/cleaned
    clean_local=$(cat "$cleaned/local.cf" 2>/dev/null) || clean_local=""
    clean_report=$(cat "$cleaned/REPORT.txt" 2>/dev/null) || clean_report=""
    if [ "$clean_rc" = 0 ] && grep -q 'reads the result without a complaint' <<<"$clean_report" \
            && [ "$(cd "$cleaned" && LC_ALL=C ls | tr '\n' ' ')" = "KAM.cf MaiaOldTest.pm REPORT.txt local.cf oldplugin.pre " ]; then
        ok "maia-sa-clean writes cleaned copies beside the old files, with a report, and SpamAssassin reads them without a complaint"
    else
        fail "maia-sa-clean: status $clean_rc; written: $(ls "$cleaned" 2>/dev/null | tr '\n' ' ')"
        tail -n 30 <<<"$clean_out"
    fi
    if ! grep -q -e '^bayes_' -e '^user_awl' -e '^dcc_path' -e '^pyzor_path' -e '^dns_server' -e '^auto_whitelist' \
                -e 'MAIA_OLD_GONE_RULE' -e '^pyzor_max' <<<"$clean_local" \
            && grep -q -x 'required_score 4.5' <<<"$clean_local"; then
        ok "the old host's database, tool and resolver settings are left out, and an unreadable line and a score of a rule that is gone; the rest stays"
    else
        fail "the cleaned local.cf:"
        sed 's/^/     /' <<<"$clean_local"
    fi
    if grep -q -x 'pyzor_count_min 1' <<<"$clean_local" && grep -q -x 'score USER_IN_WELCOMELIST -6.0' <<<"$clean_local" \
            && grep -q -x 'score MAIA_OLD_PLUGIN_RULE 1.0' <<<"$clean_local" \
            && grep -q -x 'score RCVD_IN_DNSWL_HI -42' <<<"$clean_local" \
            && grep -q 'left out: SpamAssassin has its rules itself now (RCVD_IN_DNSWL_HI)' <<<"$clean_report"; then
        ok "a deprecated setting and a renamed rule take their new names, a score inside ifplugin stays, and a rule file SpamAssassin has itself is left out with its own score carried to local.cf"
    else
        fail "renames, ifplugin and the carried score: $(grep -e pyzor -e WELCOMELIST -e PLUGIN_RULE -e DNSWL <<<"$clean_local" | tr '\n' '|'); the report: $(grep -i -e pyzor -e WHITELIST <<<"$clean_report" | tr '\n' '|')"
    fi
    if grep -q -x "loadplugin MaiaOldTest $sa_etc/MaiaOldTest.pm" "$cleaned/oldplugin.pre" \
            && grep -q 'v310.pre' <<<"$clean_report" && grep -q 'Mail::SpamAssassin::Plugin::AWL' <<<"$clean_report" \
            && grep -q "KAM.cf (written)" <<<"$clean_report" && grep -q "Turn on KAM's update channel instead" <<<"$clean_report" \
            && grep -q 'Not read by SpamAssassin, so left out: FuzzyOcr.words, local.cf.sample' <<<"$clean_report" \
            && grep -q 'Folders, which SpamAssassin does not read, left out: archived/' <<<"$clean_report"; then
        ok "a plugin of the old host's comes along with its path made the image's; SpamAssassin's own .pre files stay behind, with the plugins they loaded named; KAM.cf comes with advice; what SpamAssassin does not read is named"
    else
        fail "plugins, .pre files, KAM.cf and the rest: $(cat "$cleaned/oldplugin.pre" 2>/dev/null)"
        sed 's/^/     /' <<<"$clean_report"
    fi
    if grep -q '^  MAIA_BAYES_USER=vscan ' <<<"$clean_report" && grep -q '^  MAIA_DNS_RESOLVERS=192.0.2.53 ' <<<"$clean_report" \
            && ! grep -q '^  MAIA_TXREP_USER=' <<<"$clean_report"; then
        ok "the report gives the lines for .env that do what the left-out settings did (MAIA_BAYES_USER, MAIA_DNS_RESOLVERS)"
    else
        fail "the settings for .env: $(grep '^  MAIA_' <<<"$clean_report" | tr '\n' '|')"
    fi
    if grep -q 'left out: bayes_sql_password (not shown) -- ' <<<"$clean_report" && ! grep -q 'old-password' <<<"$clean_report$clean_out"; then
        ok "a password in a line that is left out is not shown"
    else
        fail "the database password in what maia-sa-clean says: $(grep password <<<"$clean_report")"
    fi
    if [ "$(cd "$clean_dir/old" && cat local.cf dnswl.cf v310.pre | cksum)" = "$clean_before" ]; then
        ok "the old files are as they were"
    else
        fail "maia-sa-clean changed the old files"
    fi
    clean_rc=0
    clean_out=$(docker run --rm --network "$net" "${scan_env[@]}" -v "$clean_dir/old:/etc/maia/spamassassin" \
                    "$SCAN_IMAGE" maia-sa-clean /etc/maia/spamassassin 2>&1) || clean_rc=$?
    if [ "$clean_rc" = 1 ] && grep -q 'is the folder the filter reads your SpamAssassin files from' <<<"$clean_out"; then
        ok "it refuses the folder the filter reads its files from"
    else
        fail "maia-sa-clean on the filter's own folder: status $clean_rc; $(tail -n 2 <<<"$clean_out")"
    fi
    # A filter with the cleaned copies as its own files.
    mkdir "$clean_dir/own" "$clean_dir/own/spamassassin" "$clean_dir/own/scan"
    if cp "$cleaned/local.cf" "$cleaned/oldplugin.pre" "$cleaned/MaiaOldTest.pm" "$cleaned/KAM.cf" "$clean_dir/own/spamassassin/"; then
        chmod -R a+rX "$clean_dir/own"
        docker rm -f -v "$clean_scan" >/dev/null 2>&1 || true
        docker run -d --name "$clean_scan" --network "$net" "${scan_env[@]}" -e MAIA_DIR=/opt/maia \
            -v "$clean_dir/own/spamassassin:/etc/maia/spamassassin" -v "$clean_dir/own/scan:/etc/maia/scan" "$SCAN_IMAGE" >/dev/null
        if wait_for_scan "$clean_scan"; then
            clean_log=$(docker logs "$clean_scan" 2>&1)
            clean_message=$'From: sender@example.net\nTo: admin@example.com\nSubject: Maia old rule test\nMessage-ID: <maia-old-rule@example.net>\nDate: Thu, 17 Dec 2026 12:00:00 -0500\n\nOld rules.\n'
            clean_hits=$(printf '%s' "$clean_message" | docker exec -i "$clean_scan" maia-as-maia spamassassin -L -t --cf='use_bayes 0' --cf='use_txrep 0' 2>/dev/null) || true
            if ! grep -q 'spamassassin --lint' <<<"$clean_log" && grep -q 'MAIA_OLD_OWN_RULE' <<<"$clean_hits"; then
                ok "a filter given the cleaned files starts without a complaint from SpamAssassin, and the old host's rule fires"
            else
                fail "the filter with the cleaned files: $(grep 'spamassassin --lint' <<<"$clean_log" | head -n 5 | tr '\n' '|')"
            fi

            # maia-scan-check, which maia-setup --check runs in the filter: on
            # those files, then on the old ones put in their place, and on a
            # maiad.local.conf with mistakes.
            # scan_says TEXT PATTERN...: it has a line like each of them (one that begins with !: none).
            scan_says() {
                local text=$1 said pattern
                shift
                said=$(docker exec "$clean_scan" maia-scan-check 2>&1) || true
                for pattern in "$@"; do
                    case "$pattern" in
                        !*) if grep -q -e "${pattern#!}" <<<"$said"; then fail "$text: it says '${pattern#!}'"; sed 's/^/     /' <<<"$said"; return; fi ;;
                        *) if ! grep -q -e "$pattern" <<<"$said"; then fail "$text: no line like '$pattern'"; sed 's/^/     /' <<<"$said"; return; fi ;;
                    esac
                done
                ok "$text"
            }
            scan_says "maia-scan-check has nothing against the cleaned files, but for KAM's rules by hand" \
                "^warn /opt/maia/spamassassin/KAM.cf: a copy of KAM's rules, which go stale. Turn on KAM's update channel instead" \
                '!^bad' '!spamassassin/local.cf' '!complains' '!changed since' '!was not looked at' '!were not looked at' \
                '^note SpamAssassin is set not to use the network'
            if docker run --rm --entrypoint test "$SCAN_IMAGE" -s /usr/local/lib/maia/maia-check.pl; then
                scan_says "it asks clamd as maiad does, and says how old its signatures are, or that it does not say" \
                    '^\(ok\|warn\) clamd (ClamAV .*signatures' '!^bad'
            else
                skipped "this Maia source has no upgrade/check.pl: clamd is not asked by maia-scan-check"
            fi
            cp "$clean_dir/old/local.cf" "$clean_dir/old/dnswl.cf" "$clean_dir/old/v310.pre" "$clean_dir/own/spamassassin/"
            rm -f "$clean_dir/own/scan/maiad.local.conf"
            # shellcheck disable=SC2016 # Perl's variables
            printf '%s\n' '$enable_db = 1;' '$max_servers = 3;' '$sa_spam_subject_tg = "x";' 'my $mine = 1;' >"$clean_dir/own/scan/maiad.local.conf"
            # (Only what was written here: the container's own files there can be root's.)
            chmod a+r "$clean_dir/own/spamassassin/local.cf" "$clean_dir/own/spamassassin/dnswl.cf" \
                "$clean_dir/own/spamassassin/v310.pre" "$clean_dir/own/scan/maiad.local.conf"
            # shellcheck disable=SC2016 # Perl's variables
            scan_says "and on an old host's it names what is out of date, what the image sets itself, and what has not been read yet" \
                '^warn /opt/maia/spamassassin has changed since the filter started, which goes by the old files: dnswl.cf, local.cf, v310.pre' \
                '^warn /opt/maia/spamassassin/v310.pre: one of SpamAssassin.s own .pre files, which the image has in their current version' \
                '^warn /opt/maia/spamassassin/dnswl.cf: SpamAssassin has its rules itself now (RCVD_IN_DNSWL_HI)' \
                '^warn /opt/maia/spamassassin/local.cf: line [0-9]*: bayes_sql_dsn .* the image keeps Bayes data and sender reputation in the Maia database itself' \
                '^note /opt/maia/spamassassin/local.cf: and [0-9]* more lines like these' '^do maia-sa-clean writes cleaned copies' '!old-password'
            # shellcheck disable=SC2016 # Perl's variables
            scan_says "a maiad.local.conf with a misspelled setting would stop the filter; one without effect, and one that .env has" \
                '^bad /opt/maia/scan/maiad.local.conf sets $sa_spam_subject_tg, which maiad does not have: the filter does not start with it' \
                '^warn /opt/maia/scan/maiad.local.conf sets $enable_db, which has no effect any more' \
                '^warn /opt/maia/scan/maiad.local.conf sets $max_servers, so MAIA_SCAN_PROCESSES in .env does not count' '!mine'
            # shellcheck disable=SC2016 # Perl's variables
            printf '%s\n' '$sa_timeout = 30' '$max_requests = 5;' >"$clean_dir/own/scan/maiad.local.conf"
            scan_says "one that is not valid Perl, with the line" \
                '^bad /opt/maia/scan/maiad.local.conf cannot be read, and would stop the filter at its next start: .*maiad.local.conf line 2'
        else
            fail "the filter with the cleaned files did not come up"
            docker logs "$clean_scan" 2>&1 | tail -n 15
        fi
    else
        fail "the cleaned copies were not there to start a filter with"
    fi
    docker rm -f -v "$clean_scan" >/dev/null 2>&1 || true
fi

# --- maia-setup --import: an earlier installation's settings, in these images --------
# maia-setup --import reads an earlier installation's files on the host
# (setup/import.awk, tests/setup.sh), and its choices rest on a table of
# what Maia's templates ship with and of the settings maiad and the web
# interface know (setup/maia-defaults.txt). Here: that table against the Maia
# source these images are built from, and the settings it takes over from a
# Maia 1.0.4 installation in the images themselves: the filter starts with
# them (maiad.conf runs under "use strict"), and the scripts and the web
# interface read theirs.
if [ "$kind" = maia-database ]; then
    note "maia-setup --import: an earlier installation's settings, in these images"
    from_work=$(mktemp -d)
    chmod 0777 "$from_work"
    awk_from() { LC_ALL=C awk -f "$root/setup/import.awk" "$@"; }
    docker run --rm --entrypoint cat "$SCAN_IMAGE" /usr/local/sbin/maiad >"$from_work/maiad"
    docker run --rm --entrypoint cat "$SCAN_IMAGE" /usr/share/maia/maiad.conf.tmpl >"$from_work/maiad.conf.tmpl"
    docker run --rm --entrypoint cat "$CRON_IMAGE" /usr/share/maia/maia.conf.tmpl >"$from_work/maia.conf.tmpl"
    docker run --rm --entrypoint cat "$WEB_IMAGE" /var/www/maia/config.php.dist >"$from_work/config.php.dist"
    from_table=$(grep -v '^#' "$root/setup/maia-defaults.txt" | LC_ALL=C sort -u)
    from_known=$( { awk_from -v mode=maiad-vars "$from_work/maiad"
                    awk_from -v mode=defaults -v with_knows=1 role=web "$from_work/config.php.dist" | grep '^K'; } | LC_ALL=C sort -u)
    from_defaults=$(awk_from -v mode=defaults role=maiad "$from_work/maiad.conf.tmpl" role=maia "$from_work/maia.conf.tmpl" \
                        role=web "$from_work/config.php.dist" | LC_ALL=C sort -u)
    from_missing=$(LC_ALL=C comm -23 <(printf '%s\n' "$from_defaults") <(printf '%s\n' "$from_table"))
    # maiad's settings exactly: one it does not declare stops it. The web
    # interface's list may be ahead of this source: there, one that nothing
    # reads yet does no harm, and the next Maia can be tested before the pin
    # moves.
    from_known_diff=$( { diff <(grep $'^K\tmaiad\t' <<<"$from_known") <(grep $'^K\tmaiad\t' <<<"$from_table") || true
                         LC_ALL=C comm -23 <(grep $'^K\tweb\t' <<<"$from_known") <(grep $'^K\tweb\t' <<<"$from_table"); } )
    if [ -n "$from_known" ] && [ -z "$from_known_diff" ] && [ -z "$from_missing" ]; then
        ok "setup/maia-defaults.txt has this source's template values, and the settings its maiad and web interface know"
    else
        # A Maia source other than the pinned one may differ; the pinned one
        # may not (MAIA_TESTS_STRICT=1). After a repin, make the K lines again
        # and add the D lines, as the table's head says.
        skipped "setup/maia-defaults.txt does not match this Maia source: settings known $(head -n 6 <<<"$from_known_diff" | tr '\t\n' ' |'); template values missing $(head -n 4 <<<"$from_missing" | cut -c1-80 | tr '\t\n' ' |')"
    fi

    sh "$root/tests/import-fixture.sh" "$from_work/old" freebsd-1.0.4
    mkdir -p "$from_work/out" "$from_work/own/scan" "$from_work/own/cron" "$from_work/own/web"
    (cd "$from_work/old" && awk_from -v out="$from_work/out" -v defaults="$root/setup/maia-defaults.txt" maia.conf maiad.conf config.php)
    for part in scan:maiad.local.conf cron:maia.local.conf web:config.local.php; do
        { cat "$root/opt-maia/${part%%:*}/${part#*:}"; echo; cat "$from_work/out/${part%%:*}"; } >"$from_work/own/${part%%:*}/${part#*:}"
    done
    chmod -R a+rX "$from_work/own"
    docker rm -f -v "$from_scan" >/dev/null 2>&1 || true
    docker run -d --name "$from_scan" --network "$net" "${scan_env[@]}" -e MAIA_DIR=/opt/maia \
        -v "$from_work/own/scan:/etc/maia/scan" "$SCAN_IMAGE" >/dev/null
    if wait_for_scan "$from_scan"; then
        from_conf=$(docker exec "$from_scan" cat /etc/maia/maiad.conf 2>/dev/null)
        if grep -q '^\$MAXFILES = 3000;' <<<"$from_conf" && grep -q "^\$sa_spam_subject_tag = '\[SPAM\] ';" <<<"$from_conf" \
                && grep -q "this site's own list" <<<"$from_conf"; then
            ok "a filter given the maiad.local.conf that --import writes for Maia 1.0.4's settings starts, with them in its maiad.conf"
        else
            fail "the filter with --import's maiad.local.conf: $(grep -e MAXFILES -e sa_spam_subject_tag <<<"$from_conf" | tr '\n' '|')"
        fi
    else
        fail "a filter given the maiad.local.conf that --import writes did not come up"
        docker logs "$from_scan" 2>&1 | tail -n 15
    fi
    docker rm -f -v "$from_scan" >/dev/null 2>&1 || true
    # shellcheck disable=SC2016 # Perl's variables
    from_cron=$(cron_extra=(-v "$from_work/own/cron:/etc/maia/cron")
        cron perl -e 'do "/etc/maia/maia.conf" or die "maia.conf: $@ $!\n"; print "$workers $autolearn_ham_threshold $autolearn_spam_threshold $report_options\n"' 2>&1 | tail -n 1)
    if [ "$from_cron" = "4 -5 10 0" ]; then
        ok "the scripts read the maia.local.conf that --import writes"
    else
        fail "maia.conf with --import's maia.local.conf: $from_cron"
    fi
    cat >"$from_work/web-check.php" <<'PHP'
<?php
chdir('/var/www/maia');
require 'config.php';
echo $chart_font, "\n";
PHP
    chmod a+r "$from_work/web-check.php"
    from_web=$(docker run --rm --entrypoint sh -e MAIA_DB_HOST=db.example.net -v "$from_work/own/web:/etc/maia/web:ro" \
        -v "$from_work/web-check.php:/tmp/web-check.php:ro" "$WEB_IMAGE" \
        -c 'php -l /etc/maia/web/config.local.php >/dev/null && php /tmp/web-check.php' 2>&1 | tail -n 1)
    if [ "$from_web" = /usr/local/share/fonts/site.ttf ]; then
        ok "the web interface reads the config.local.php that --import writes"
    else
        fail "config.php with --import's config.local.php: $from_web"
    fi
fi

# --- your own files: old templates, and files with a mistake in them ---------------
# Templates an earlier image put into the folder and nobody edited become
# Maia's current ones (tests/templates-update.sh). A main.local.cf,
# master.local.cf or maia.local.conf that cannot be read stops its container,
# with the file's path on the host and the line; what Postfix only wonders
# about goes to the log.
if [ "$kind" = maia-database ]; then
    note "your own files: old templates, and files with a mistake in them"
    templates_out=$(docker run --rm -i --entrypoint sh "$CRON_IMAGE" -s <"$root/tests/templates-update.sh" 2>&1) || true
    while IFS= read -r line; do
        case "$line" in "ok   - "*) ok "${line#ok   - }" ;; *) fail "${line#FAIL - }" ;; esac
    done <<<"${templates_out:-tests/templates-update.sh said nothing}"
    # The list of checksums is Maia's own: it has to know the templates that
    # are current now, or the next change to them reaches nobody.
    template_list=$(docker run --rm --entrypoint sh "$CRON_IMAGE" -c 'cat /usr/share/maia/template-checksums; echo --; cd /usr/share/maia/templates
        for f in *.tpl; do if command -v sha256sum >/dev/null 2>&1; then sha256sum "$f"; else echo "$(sha256 -q "$f") $f"; fi; done' 2>&1)
    template_now=$(sed '1,/^--$/d; s/  */ /' <<<"$template_list")
    if [ "$(head -n 1 <<<"$template_list")" = -- ]; then
        skipped "this Maia source has no list of the templates it has shipped"
    elif [ -n "$template_now" ] && ! template_new=$(grep -v -x -F -f <(sed '/^--$/,$d' <<<"$template_list") <<<"$template_now"); then
        ok "Maia's list of the templates it has shipped has the current ones"
    else
        fail "Maia's list of the templates it has shipped (upgrade/shipped-checksums.txt) lacks current ones: ${template_new:-$template_list}"
    fi
    # maia-setup --import tells by its own copy of that list which templates
    # of an old host the site had changed.
    template_missing=$(sed '/^--$/,$d' <<<"$template_list" | grep -v -x -F -f <(grep -v '^#' "$root/setup/maia-templates.txt")) || true
    if [ -z "$template_missing" ]; then
        ok "setup/maia-templates.txt has every template that Maia has shipped"
    else
        skipped "setup/maia-templates.txt does not match this Maia source; it lacks: $(tr '\n' '|' <<<"$template_missing")"
    fi

    own_work=$(mktemp -d)
    mkdir "$own_work/mx" "$own_work/cron"
    chmod -R a+rX "$own_work"
    # with_mx MAIN MASTER, with_cron TEXT: what the container says with those
    # files, and its exit status in own_status.
    with_mx() {
        printf '%s\n' "$1" >"$own_work/mx/main.local.cf"
        printf '%s\n' "$2" >"$own_work/mx/master.local.cf"
        chmod a+r "$own_work/mx/main.local.cf" "$own_work/mx/master.local.cf"
        own_status=0
        own_out=$(docker run --rm -e MAIA_DB_TYPE="$db_type" -e MAIA_DB_HOST=db.example.net -e MAIA_DB_PASSWORD=x -e MAIA_DIR=/opt/maia \
            -e MAIA_MX_HOSTNAME=mx.example.com -e MAIA_SCAN_HOST=192.0.2.9 -v "$own_work/mx:/etc/maia/mx" "$MX_IMAGE" true 2>&1) || own_status=$?
    }
    with_cron() {
        printf '%s\n' "$1" >"$own_work/cron/maia.local.conf"
        # (Not the folder's other files: maia-cron's starter schedule is root's.)
        chmod a+r "$own_work/cron/maia.local.conf"
        own_status=0
        own_out=$(docker run --rm -e MAIA_DB_TYPE="$db_type" -e MAIA_DB_HOST=db.example.net -e MAIA_DB_PASSWORD=x -e MAIA_DIR=/opt/maia \
            -e MAIA_SMTP_HOST=smtp.example.net -v "$own_work/cron:/etc/maia/cron" "$CRON_IMAGE" \
            perl -e 'do "/etc/maia/maia.conf" or die "maia.conf: $@"; print "ham=$autolearn_ham_threshold\n"' 2>&1) || own_status=$?
    }
    # said TEXT WANTED-STATUS PATTERN...: the container ended so and said that.
    said() {
        local text=$1 want=$2 pattern
        shift 2
        if [ "$want" = stops ] && [ "$own_status" = 0 ] || [ "$want" = starts ] && [ "$own_status" != 0 ]; then
            fail "$text: exit status $own_status"; tail -n 8 <<<"$own_out"; return
        fi
        for pattern in "$@"; do
            if ! grep -q -e "$pattern" <<<"$own_out"; then fail "$text: nothing said like '$pattern'"; tail -n 8 <<<"$own_out"; return; fi
        done
        ok "$text"
    }
    with_mx $'maximal_queue_lifetime = 3d\nthis line is no setting' '# mine'
    said "a line in main.local.cf that is no setting stops maia-mx, which names the file and the line" stops \
        "^maia: /opt/maia/mx/main.local.cf, line 2: missing '='" '^maia: /opt/maia/mx/main.local.cf cannot be read'
    with_mx '# mine' $'# mine\n2525 inet n - n'
    said "and so does an entry in master.local.cf that is none" stops \
        '^maia: /opt/maia/mx/master.local.cf: line 2: bad field count' '^maia: /opt/maia/mx/master.local.cf cannot be read'
    # shellcheck disable=SC2016 # Postfix's variable
    with_mx $'smtpd_baner = hello\nmy_net = 10.0.0.0/8' $'2525 inet n - n - - smtpd\n  -o mynetworks=$my_net'
    said "a misspelled setting is named, and the mail server starts" starts \
        '^maia: /opt/maia/mx/main.local.cf: Postfix has no setting smtpd_baner,' '^maia: using your main.cf settings'
    if grep -q my_net <<<"$own_out"; then
        fail "a parameter that master.local.cf uses is reported: $(grep my_net <<<"$own_out")"
    else
        ok "a parameter of your own that master.local.cf uses is not"
    fi
    with_cron $'$report_options = 0;\n$autolearn_ham_threshold = -5'
    said "a maia.local.conf whose last line has no semicolon is read" starts '^ham=-5$'
    with_cron $'$autolearn_ham_threshold = -5\n$report_options = 0;'
    said "one that is not valid Perl stops maia-cron, which names the file and the line" stops \
        'at /opt/maia/cron/maia.local.conf line 2' '^maia: /opt/maia/cron/maia.local.conf is not valid Perl'
    rm -rf "$own_work" 2>/dev/null || true
fi

# --- maia-share: the settings hosts share, through the database -------------------
# The host that runs maia-cron publishes them (maia-setup --share switches
# that on), encrypted under a passphrase; a host that joins fetches them with
# maia-share in the filter's image (maia-setup --join). Here, with this
# database: what is published, that it opens only with the passphrase and
# unchanged, the same written to a file and read without the database
# (maia-setup --share --to, --join --from-file), that only one host
# publishes, the list of hosts (maia-setup --join and --sync put a host in
# it; a new passphrase keeps it), and maia-cron publishing at its start and
# from its nightly line.
note "maia-share: the settings hosts share, through the database"
share_work=$(mktemp -d)
chmod 0777 "$share_work"
share_pass="correct horse battery staple"
mkdir -p "$share_work/keys" "$share_work/nokeys" "$share_work/spamassassin/channel.d" "$share_work/templates" \
    "$share_work/shared/scan" "$share_work/shared/web" "$share_work/shared/mx" "$share_work/out" "$share_work/out2" "$share_work/out3" \
    "$share_work/out4" "$share_work/file" "$share_work/out5" "$share_work/out6"
printf 'score MAIA_SHARE_TEST 1.0\n' >"$share_work/spamassassin/local.cf"
printf 'channel kam\n' >"$share_work/spamassassin/channel.d/KAM_channel.conf"
printf 'not shared\n' >"$share_work/spamassassin/.hidden"
printf '$MAXFILES = 3000;\n' >"$share_work/shared/scan/maiad.local.conf"
printf '<?php\n$chart_font = "x";\n' >"$share_work/shared/web/config.local.php"
printf '# mx\n' >"$share_work/shared/mx/main.local.cf"
head -c 56 /dev/urandom >"$share_work/keys/blowfish.key"
printf '# test\nhost=cron1.example.net\npassphrase=%s\n' "$share_pass" >"$share_work/keys/maia-share.conf"
chmod 0644 "$share_work/keys/blowfish.key" "$share_work/keys/maia-share.conf"
chmod -R a+rX "$share_work"
share_mounts=(-v "$share_work/keys:/etc/maia/keys:ro" -v "$share_work/spamassassin:/etc/maia/spamassassin:ro"
              -v "$share_work/templates:/etc/maia/templates:ro" -v "$share_work/shared/scan:/etc/maia/shared/scan:ro"
              -v "$share_work/shared/web:/etc/maia/shared/web:ro" -v "$share_work/shared/mx:/etc/maia/shared/mx:ro")
share_env=(-e MAIA_MAIL_DOMAIN=example.net -e MAIA_KEY_FILE=/etc/maia/keys/blowfish.key -e TZ=Europe/Berlin
           -e MAIA_MX_HOSTNAME=mx1.example.net -e MAIA_SCAN_PROCESSES=4 -e MAIA_SCAN_HOST=filter1.example.net
           -e COMPOSE_PROFILES=web,cron -e MAIA_INTERNAL_ADDRESS=10.0.0.1)
# share ARGS... IMAGE COMMAND...: maia-share in a container of its own, as
# maia-setup runs it.
share() {
    docker run --rm -i --network "$net" --entrypoint maia-share \
        -e MAIA_DB_TYPE="$db_type" -e MAIA_DB_HOST="$db" -e MAIA_DB_PASSWORD="$pass" "$@" 2>&1
}
share_value() { sed -n "s/^share $2=//p" <<<"$1" | head -n 1; }
status=0; out=$(share "${share_env[@]}" "${share_mounts[@]}" "$CRON_IMAGE" publish --report </dev/null) || status=$?
if [ "$status" = 0 ] && [ "$(share_value "$out" status)" = published ] && [ "$(share_value "$out" settings)" = 3 ] \
        && [ "$(share_value "$out" files)" = 6 ]; then
    ok "published: three settings (not the database's, the server name, the filter it uses or the process count) and six files (not the hidden one)"
else
    fail "maia-share publish (status $status): $(tr '\n' '|' <<<"$out")"
fi
if [ "$db_type" = mysql ]; then
    share_row=$(sql <<<"SELECT host, LOCATE('MAIA_MAIL_DOMAIN', data), LOCATE('MAXFILES', data) FROM maia_docker_shared WHERE name = 'bundle';")
else
    share_row=$(sql <<<"SELECT host, position('MAIA_MAIL_DOMAIN'::bytea in data), position('MAXFILES'::bytea in data) FROM maia_docker_shared WHERE name = 'bundle';")
fi
if [ "$(tr -s ' \t' '  ' <<<"$share_row")" = "cron1.example.net 0 0" ]; then
    ok "in the table maia_docker_shared: which host published, and nothing of the settings in clear"
else
    fail "the row: '$share_row'"
fi
out=$(share "${share_env[@]}" "${share_mounts[@]}" "$CRON_IMAGE" publish --report </dev/null) || true
if [ "$(share_value "$out" status)" = unchanged ]; then ok "published again with nothing changed: left as it is"; else fail "publish again: $(tr '\n' '|' <<<"$out")"; fi
if grep -q $'^share host_entry=cron1.example.net\tshares\tweb,cron\t10.0.0.1\tmx1.example.net\t20' <<<"$out"; then
    ok "the host that publishes is in the list of hosts: its parts, address and mail server"
else
    fail "the publisher in the list of hosts: $(grep host_entry <<<"$out" | tr '\n' '|')"
fi
# A host that joins puts itself in the list, in the filter's image, with the
# passphrase on its input.
status=0; out=$(printf '%s\n' "$share_pass" | share "$SCAN_IMAGE" register --name mx2.example.net --parts mx,scan \
          --address 192.0.2.2 --mx mx2.example.net --passphrase-stdin --report) || status=$?
if [ "$status" = 0 ] && [ "$(share_value "$out" status)" = registered ] && [ "$(grep -c '^share host_entry=' <<<"$out")" = 2 ] \
        && grep -q $'^share host_entry=mx2.example.net\tjoined\tmx,scan\t192.0.2.2\tmx2.example.net\t' <<<"$out"; then
    ok "a host that joins is put in the list of hosts"
else
    fail "maia-share register (status $status): $(tr '\n' '|' <<<"$out")"
fi
status=0; out=$(printf 'not the passphrase\n' | share "$SCAN_IMAGE" register --name mx3.example.net --passphrase-stdin --report) || status=$?
if [ "$status" = 5 ] && [ "$(share_value "$out" status)" = wrong-passphrase ]; then
    ok "without the passphrase, no host goes into the list"
else
    fail "register with a wrong passphrase (status $status): $(tr '\n' '|' <<<"$out")"
fi

# Fetched as a host that joins does: in the filter's image, the passphrase on
# its input, written as this account.
status=0; out=$(printf '%s\n' "$share_pass" | share -v "$share_work/out:/share-out" "$SCAN_IMAGE" \
          fetch --out /share-out --owner "$(id -u):$(id -g)" --passphrase-stdin --report) || status=$?
want_env=$(printf '%s\t%s\n' MAIA_KEY_FILE /etc/maia/keys/blowfish.key MAIA_MAIL_DOMAIN example.net TZ Europe/Berlin)
if [ "$status" = 0 ] && [ "$(share_value "$out" status)" = opened ] && [ "$(cat "$share_work/out/env")" = "$want_env" ] \
        && cmp -s "$share_work/keys/blowfish.key" "$share_work/out/files/keys/blowfish.key" \
        && cmp -s "$share_work/shared/scan/maiad.local.conf" "$share_work/out/files/scan/maiad.local.conf" \
        && cmp -s "$share_work/spamassassin/channel.d/KAM_channel.conf" "$share_work/out/files/spamassassin/channel.d/KAM_channel.conf" \
        && [ "$(ls -ln "$share_work/out/files/keys/blowfish.key" | awk '{ print $3 }')" = "$(id -u)" ] \
        && grep -q $'^0644\tweb/config.local.php$' "$share_work/out/files.list" && grep -q '^host=cron1.example.net$' "$share_work/out/info" \
        && [ "$(cut -f1,2 "$share_work/out/hosts" | tr '\t\n' ' |')" = "cron1.example.net shares|mx2.example.net joined|" ]; then
    ok "fetched in the filter's image: the settings, each file as it was, and the list of hosts, for the account that asked"
else
    fail "maia-share fetch (status $status): $(tr '\n' '|' <<<"$out") env: $(tr '\t\n' ' |' <"$share_work/out/env" 2>&1)"
fi
status=0; out=$(printf 'not the passphrase\n' | share -v "$share_work/out2:/share-out" "$SCAN_IMAGE" \
          fetch --out /share-out --passphrase-stdin --report) || status=$?
if [ "$status" = 5 ] && [ "$(share_value "$out" status)" = wrong-passphrase ] && [ ! -e "$share_work/out2/env" ]; then
    ok "another passphrase does not open it, and nothing is written"
else
    fail "a wrong passphrase (status $status): $(tr '\n' '|' <<<"$out")"
fi

# The same, to a file (maia-setup --share --to), and read from it in the
# filter's image with no database at all (--join --from-file).
status=0; out=$(share "${share_env[@]}" "${share_mounts[@]}" -v "$share_work/file:/share-out" "$CRON_IMAGE" \
          export --out /share-out/site.maia --owner "$(id -u):$(id -g)" --report </dev/null) || status=$?
if [ "$status" = 0 ] && [ "$(share_value "$out" status)" = exported ] && [ "$(share_value "$out" files)" = 6 ] \
        && [ "$(head -c 8 "$share_work/file/site.maia")" = MAIASHR1 ] && [ "$(ls -l "$share_work/file/site.maia" | cut -c1-10)" = "-rw-------" ] \
        && [ "$(ls -ln "$share_work/file/site.maia" | awk '{ print $3 }')" = "$(id -u)" ] && ! grep -q 'MAIA_MAIL_DOMAIN' "$share_work/file/site.maia"; then
    ok "written to a file: sealed as in the database, for the account that asked only"
else
    fail "maia-share export (status $status): $(tr '\n' '|' <<<"$out")"
fi
from_file() {
    docker run --rm -i --network none --entrypoint maia-share -v "$share_work/file:/share-in:ro" "$@" 2>&1
}
status=0; out=$(printf '%s\n' "$share_pass" | from_file -v "$share_work/out5:/share-out" "$SCAN_IMAGE" \
          fetch --from-file /share-in/site.maia --out /share-out --owner "$(id -u):$(id -g)" --passphrase-stdin --report) || status=$?
if [ "$status" = 0 ] && [ "$(share_value "$out" status)" = opened ] && diff -r "$share_work/out/files" "$share_work/out5/files" >/dev/null \
        && cmp -s "$share_work/out/env" "$share_work/out5/env" && cmp -s "$share_work/out/files.list" "$share_work/out5/files.list" \
        && [ ! -s "$share_work/out5/hosts" ] && grep -q '^host=cron1.example.net$' "$share_work/out5/info"; then
    ok "read from the file without a database: the same settings and files as fetched from it, and no list of hosts"
else
    fail "fetch --from-file (status $status): $(tr '\n' '|' <<<"$out")"
fi
status=0; out=$(printf 'not the passphrase\n' | from_file -v "$share_work/out6:/share-out" "$SCAN_IMAGE" \
          fetch --from-file /share-in/site.maia --out /share-out --passphrase-stdin --report) || status=$?
cp "$share_work/file/site.maia" "$share_work/file/changed.maia"
# One byte changed: an x there, or a y where there was an x already.
if [ "$(dd if="$share_work/file/changed.maia" bs=1 skip=70 count=1 2>/dev/null)" = x ]; then byte=y; else byte=x; fi
printf '%s' "$byte" | dd of="$share_work/file/changed.maia" bs=1 seek=70 conv=notrunc 2>/dev/null
cmp -s "$share_work/file/site.maia" "$share_work/file/changed.maia" && fail "the file's byte 70 did not change"
status2=0; out2=$(printf '%s\n' "$share_pass" | from_file -v "$share_work/out6:/share-out" "$SCAN_IMAGE" \
          fetch --from-file /share-in/changed.maia --out /share-out --passphrase-stdin --report) || status2=$?
printf 'not one\n' >"$share_work/file/other.maia"
status3=0; out3=$(printf '%s\n' "$share_pass" | from_file -v "$share_work/out6:/share-out" "$SCAN_IMAGE" \
          fetch --from-file /share-in/other.maia --out /share-out --passphrase-stdin --report) || status3=$?
if [ "$status" = 5 ] && [ "$status2" = 5 ] && [ "$status3" = 7 ] && [ "$(share_value "$out3" status)" = not-a-bundle ] \
        && [ ! -e "$share_work/out6/env" ]; then
    ok "the file does not open with another passphrase, nor once changed; another file is not taken for one; nothing is written"
else
    fail "the file refused: $status/$status2/$status3: $(tr '\n' '|' <<<"$out") / $(tr '\n' '|' <<<"$out2") / $(tr '\n' '|' <<<"$out3")"
fi

# Only one host publishes: another one is refused, unless it takes over.
sed -i.bak 's/^host=cron1/host=cron2/' "$share_work/keys/maia-share.conf"
status=0; out=$(share "${share_env[@]}" -e MAIA_MAIL_DOMAIN=other.example "${share_mounts[@]}" "$CRON_IMAGE" publish --report </dev/null) || status=$?
share_row=$(sql <<<"SELECT host FROM maia_docker_shared WHERE name = 'bundle';")
if [ "$status" = 2 ] && [ "$(share_value "$out" status)" = other-host ] && [ "$share_row" = cron1.example.net ]; then
    ok "another host's publishing is refused, and what was published stays"
else
    fail "another host (status $status, row '$share_row'): $(tr '\n' '|' <<<"$out")"
fi
out=$(share "${share_env[@]}" "${share_mounts[@]}" "$CRON_IMAGE" publish --take-over --report </dev/null) || true
share_row=$(sql <<<"SELECT host FROM maia_docker_shared WHERE name = 'bundle';")
if [ "$(share_value "$out" status)" = published ] && [ "$share_row" = cron2.example.net ]; then
    ok "with --take-over (maia-setup --share), it takes over"
else
    fail "--take-over: row '$share_row', $(tr '\n' '|' <<<"$out")"
fi
out=$(share "${share_mounts[@]}" "$CRON_IMAGE" hosts </dev/null) || true
if grep -q '^cron2.example.net  *shares ' <<<"$out" && grep -q '^cron1.example.net  *shared before ' <<<"$out" \
        && grep -q '^mx2.example.net  *joined  *mx,scan  *192.0.2.2 ' <<<"$out"; then
    ok "the list of hosts: the one that took over shares, the other shared before, the one that joined stays"
else
    fail "maia-share hosts: $(tr '\n' '|' <<<"$out")"
fi
out=$(share "${share_mounts[@]}" "$CRON_IMAGE" forget cron1.example.net --report </dev/null) || true
if [ "$(share_value "$out" status)" = forgotten ] && ! grep -q 'host_entry=cron1' <<<"$out" && grep -q 'host_entry=mx2' <<<"$out"; then
    ok "a host is taken out of the list"
else
    fail "maia-share forget: $(tr '\n' '|' <<<"$out")"
fi
# A new passphrase (maia-setup --share): the old one, on its input, keeps the list.
cp "$share_work/keys/maia-share.conf" "$share_work/keys/maia-share.conf.cron2"
sed -i 's/^passphrase=.*/passphrase=another passphrase here/' "$share_work/keys/maia-share.conf"
out=$(printf '%s\n' "$share_pass" | share "${share_env[@]}" "${share_mounts[@]}" "$CRON_IMAGE" publish --take-over --old-passphrase-stdin --report) || true
status=0; out2=$(printf 'another passphrase here\n' | share -v "$share_work/out4:/share-out" "$SCAN_IMAGE" \
          fetch --out /share-out --owner "$(id -u):$(id -g)" --passphrase-stdin --report) || status=$?
if [ "$(share_value "$out" status)" = published ] && grep -q 'host_entry=mx2.example.net' <<<"$out" \
        && [ "$status" = 0 ] && grep -q '^mx2.example.net' "$share_work/out4/hosts"; then
    ok "a new passphrase: with the old one given, the list of hosts is kept, sealed under the new one"
else
    fail "a new passphrase (fetch status $status): $(tr '\n' '|' <<<"$out") / $(tr '\n' '|' <<<"$out2")"
fi
mv "$share_work/keys/maia-share.conf.cron2" "$share_work/keys/maia-share.conf"
mv "$share_work/keys/maia-share.conf.bak" "$share_work/keys/maia-share.conf"
# Back to the first host and passphrase, for what follows.
share "${share_env[@]}" "${share_mounts[@]}" "$CRON_IMAGE" publish --take-over --report </dev/null >/dev/null || true

# Changed in the database by someone without the passphrase: it does not open.
if [ "$db_type" = mysql ]; then
    sql <<<"UPDATE maia_docker_shared SET data = CONCAT(LEFT(data, 70), CHAR(ASCII(SUBSTRING(data, 71, 1)) ^ 1), SUBSTRING(data, 72)) WHERE name = 'bundle';"
else
    sql <<<"UPDATE maia_docker_shared SET data = overlay(data placing set_byte('\\x00'::bytea, 0, get_byte(data, 70) # 1) from 71 for 1) WHERE name = 'bundle';"
fi
status=0; out=$(printf '%s\n' "$share_pass" | share -v "$share_work/out3:/share-out" "$SCAN_IMAGE" \
          fetch --out /share-out --passphrase-stdin --report) || status=$?
if [ "$status" = 5 ] && [ "$(share_value "$out" status)" = wrong-passphrase ] && [ ! -e "$share_work/out3/env" ]; then
    ok "a row changed by one byte does not open"
else
    fail "a changed row (status $status): $(tr '\n' '|' <<<"$out")"
fi

# Sharing off (no maia-share.conf): nothing at all, not even a connection.
status=0; out=$(docker run --rm -i --network none --entrypoint maia-share -e MAIA_DB_HOST=nowhere.invalid -e MAIA_DB_PASSWORD=x \
          -v "$share_work/nokeys:/etc/maia/keys:ro" "$CRON_IMAGE" publish --if-enabled 2>&1 </dev/null) || status=$?
if [ "$status" = 0 ] && [ -z "$out" ]; then ok "with sharing off, publish --if-enabled does nothing"; else fail "sharing off (status $status): $out"; fi

# maia-cron publishes at its start, and from its nightly line, with only what
# that line has: the settings it kept at its start. (The changed row would
# be refused, as another passphrase's: it goes first.)
sql <<<"DELETE FROM maia_docker_shared;"
docker rm -f -v "$share_cron" >/dev/null 2>&1 || true
docker run -d --name "$share_cron" --network "$net" \
    -e MAIA_DB_TYPE="$db_type" -e MAIA_DB_HOST="$db" -e MAIA_DB_PASSWORD="$pass" \
    -e MAIA_BASE_URL="https://mail.example.com/mail/" -e MAIA_ADMIN_EMAIL="maia@example.com" \
    -e MAIA_REINJECT_HOST="smtp.test" -e MAIA_REINJECT_PORT=2525 \
    "${mail_env[@]}" "${share_env[@]}" "${share_mounts[@]}" "$CRON_IMAGE" >/dev/null
share_log=""
for _ in $(seq 1 45); do
    share_log=$(docker logs "$share_cron" 2>&1)
    grep -q 'schedule from' <<<"$share_log" && break
    sleep 2
done
if grep -q 'maia-share: published [0-9]* settings and 6 files' <<<"$share_log"; then
    ok "maia-cron publishes at its start"
else
    fail "maia-cron at its start: $(grep -e maia-share -e 'publish' <<<"$share_log" | tail -n 4 | tr '\n' '|')"
fi
share_line=$(docker exec "$share_cron" sed -n 's/^17 3 \* \* \* root //p' /etc/cron.d/maia-share 2>/dev/null) || true
share_kept=$(docker exec "$share_cron" ls -l /run/maia-share/env | cut -c1-10) || true
if [ -n "$share_line" ] && [ "$share_kept" = "-rw-------" ]; then
    docker exec "$share_cron" env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin sh -c "$share_line" || true
    # On FreeBSD its output reaches the container's log through a pipe and
    # a reader: a moment, at most.
    for _ in $(seq 1 10); do
        docker logs "$share_cron" 2>&1 | grep -q 'maia-share: the shared settings are unchanged since' && break
        sleep 1
    done
    if docker logs "$share_cron" 2>&1 | grep -q 'maia-share: the shared settings are unchanged since'; then
        ok "its nightly line publishes as cron starts it, without the container's settings: here, unchanged"
    else
        fail "the nightly line ($share_line): $(docker logs "$share_cron" 2>&1 | grep maia-share | tail -n 3 | tr '\n' '|')"
    fi
else
    fail "maia-cron's nightly line: '$share_line', /run/maia-share/env mode '$share_kept'"
fi
docker rm -f -v "$share_cron" >/dev/null 2>&1 || true

# --- maia-db-check: what a database in use holds, a backup, the names moved --------
# What maia-setup runs before it starts the containers on a database Maia
# uses already. SpamAssassin's data is filed under several names here
# (tests/sa-names-seed.sh), as an older installation can leave it: the report
# names them, a backup holds the whole database, and --migrate-names moves
# them to one, adding the counts where two hold the same token or sender. An
# account's own Bayes data stays where it is, and so does testscan, the name
# the filter of these tests uses.
note "maia-db-check: a database in use, looked at before the start"
if [ "$db_type" = mysql ]; then
    names_hex="LOWER(HEX(t.token))" names_day="DATE_FORMAT(last_hit, '%Y-%m-%d')"
else
    names_hex="encode(t.token, 'hex')" names_day="to_char(last_hit, 'YYYY-MM-DD')"
fi
if sh "$root/tests/sa-names-seed.sh" "$db_type" | sql >/dev/null; then
    names_report=$(cron maia-db-check --report </dev/null 2>/dev/null) || true
    if grep -q '^report status=ok$' <<<"$names_report" && grep -q '^report tables=all$' <<<"$names_report" \
            && grep -q '^report layout=current$' <<<"$names_report" \
            && grep -q '^report bayes_name=vscan 3$' <<<"$names_report" && grep -q '^report bayes_name=maia 2$' <<<"$names_report" \
            && grep -q '^report bayes_name=old2 1$' <<<"$names_report" && grep -q '^report txrep_name=vscan 2$' <<<"$names_report" \
            && grep -q "^report bayes_user=$bayes_user\$" <<<"$names_report" && grep -q '^report backup=yes$' <<<"$names_report" \
            && ! grep -q 'maia-user-' <<<"$names_report" \
            && grep -q "^report size_limit=$(echo "SELECT size_limit FROM maia_config WHERE id = 0;" | sql | tr -d '[:space:]')\$" <<<"$names_report" \
            && if [ "$db_type" = mysql ]; then grep -q '^report max_allowed_packet=67108864$' <<<"$names_report"
               else ! grep -q '^report max_allowed_packet=' <<<"$names_report"; fi; then
        ok "maia-db-check --report: Maia's tables and the current layout, each name SpamAssassin's data is under, with counts, and no account's own, maiad's size limit and the server's max_allowed_packet"
    else
        fail "maia-db-check --report:"
        sed 's/^/     /' <<<"$names_report"
    fi
    names_text=$(cron maia-db-check </dev/null 2>&1) || true
    if grep -q '^Bayes data, by name (tokens): .*vscan (3), maia (2)' <<<"$names_text" \
            && grep -q '^These containers use: testscan for Bayes' <<<"$names_text"; then
        ok "and without --report, the same in words"
    else
        fail "maia-db-check in words: $(head -n 8 <<<"$names_text")"
    fi
    names_rc=0
    names_out=$(cron_extra=(-e MAIA_DB_HOST=nowhere.invalid -e MAIA_DB_WAIT=1); cron maia-db-check --report </dev/null 2>&1) || names_rc=$?
    if [ "$names_rc" = 3 ] && grep -q '^report status=unreachable$' <<<"$names_out"; then
        ok "a database that does not answer: status 3, and the report says so"
    else
        fail "a database that does not answer: status $names_rc; $(tail -n 3 <<<"$names_out")"
    fi

    # What the accounts are named by, before and after four more: one by the
    # part before the @, one by the full address, one whose name is neither,
    # and one with a password of Maia's own.
    accounts_domain=$(echo "SELECT MIN(id) FROM maia_domains;" | sql | tr -d '[:space:]')
    sql <<SQL
INSERT INTO maia_users (id, user_name, primary_email_id, password) VALUES
    (9000, 'dbcheck-short', 9000, NULL), (9001, 'dbcheck-full@example.com', 9001, NULL), (9002, 'dbcheck-other', 9002, NULL), (9003, 'dbcheck-own', 9003, '0123456789abcdef0123456789abcdef');
INSERT INTO users (id, email, maia_user_id, policy_id, maia_domain_id) VALUES
    (9000, 'dbcheck-short@example.com', 9000, 1, $accounts_domain), (9001, 'dbcheck-full@example.com', 9001, 1, $accounts_domain),
    (9002, 'someone.else@example.com', 9002, 1, $accounts_domain), (9003, 'dbcheck-own@example.com', 9003, 1, $accounts_domain);
SQL
    # shellcheck disable=SC2034 # read by cron()
    accounts_report=$(cron_extra=(-e MAIA_AUTH_METHOD=imap -e MAIA_ADDRESS_REWRITING_TYPE=4)
                      cron sh -c 'maia-db-check --report; maia-db-check' </dev/null 2>/dev/null) || true
    accounts_of() { sed -n "s/^report accounts_$1=//p" <<<"$2"; }
    if [ "$(accounts_of short "$accounts_report")" = $(($(accounts_of short "$names_report") + 2)) ] \
            && [ "$(accounts_of full "$accounts_report")" = $(($(accounts_of full "$names_report") + 1)) ] \
            && [ "$(accounts_of short_own "$accounts_report")" = $(($(accounts_of short_own "$names_report") + 1)) ] \
            && [ -n "$(accounts_of example "$accounts_report")" ] \
            && grep -q '^Accounts named by the part before the @: [0-9]*; by the full address: [0-9]*; with a password' <<<"$accounts_report" \
            && grep -q -e 'MAIA_ADDRESS_REWRITING_TYPE=4 looks for the full address: [0-9]* of them cannot log in' \
                       -e '^  [0-9]* of them can be named by the full address: maia-setup offers it' <<<"$accounts_report"; then
        ok "maia-db-check counts the accounts by what they are named by, and says what goes with that"
    else
        fail "the accounts' names: before $(grep accounts_ <<<"$names_report" | tr '\n' ' '); with four more: $(grep -i -e accounts -e REWRITING <<<"$accounts_report" | tr '\n' ' ')"
    fi

    # Naming them by the full address, and back: maiadbtool.pl's work, asked
    # for as maia-setup does.
    accounts_now() { sql <<<"SELECT id, user_name FROM maia_users ORDER BY id;" | tr -s '\t |' ' '; }
    if ! docker run --rm --entrypoint grep "$CRON_IMAGE" -q 'check-account-names' /var/lib/maia/scripts/maiadbtool.pl; then
        skipped "this Maia source's maiadbtool.pl has no --migrate-account-names"
    else
        accounts_before=$(accounts_now)
        rename_rc=0
        # shellcheck disable=SC2034 # read by cron()
        rename_out=$(cron_extra=(-e MAIA_AUTH_METHOD=imap -e MAIA_ADDRESS_REWRITING_TYPE=0)
                     cron maia-db-check --rename-accounts </dev/null 2>&1) || rename_rc=$?
        if [ "$(accounts_of migrate "$(sed 's/^report names_/report accounts_/' <<<"$accounts_report")")" -ge 3 ] \
                && grep -q '^report names_differ=dbcheck-other: someone.else@example.com$' <<<"$accounts_report" \
                && [ "$rename_rc" != 0 ] && [ "$(accounts_now)" = "$accounts_before" ]; then
            ok "the report says which accounts can be named by their full address, and who logs in with another name then; with MAIA_ADDRESS_REWRITING_TYPE=0 nothing is renamed"
        else
            fail "accounts to rename: $(grep names_ <<<"$accounts_report" | tr '\n' ' '); with type 0: status $rename_rc, $(tail -n 2 <<<"$rename_out")"
        fi
        rename_rc=0
        # shellcheck disable=SC2034 # read by cron()
        rename_out=$(cron_extra=(-e MAIA_AUTH_METHOD=imap -e MAIA_ADDRESS_REWRITING_TYPE=4)
                     cron maia-db-check --rename-accounts </dev/null 2>&1) || rename_rc=$?
        accounts_after=$(accounts_now)
        if [ "$rename_rc" = 0 ] && grep -q '9000 dbcheck-short@example.com' <<<"$accounts_after" && grep -q '9002 someone.else@example.com' <<<"$accounts_after" \
                && grep -q '9003 dbcheck-own@example.com' <<<"$accounts_after" && grep -q '9001 dbcheck-full@example.com' <<<"$accounts_after"; then
            ok "maia-db-check --rename-accounts names them by their full address"
        else
            fail "--rename-accounts: status $rename_rc; $(grep dbcheck <<<"$accounts_after" | tr '\n' '|'); $(tail -n 4 <<<"$rename_out")"
        fi
        # shellcheck disable=SC2034 # read by cron()
        renamed_check=$(cron_extra=(-e MAIA_AUTH_METHOD=imap -e MAIA_ADDRESS_REWRITING_TYPE=0)
                        cron maia-db-check --check </dev/null 2>/dev/null) || true
        rename_rc=0
        # shellcheck disable=SC2034 # read by cron()
        rename_out=$(cron_extra=(-e MAIA_AUTH_METHOD=imap -e MAIA_ADDRESS_REWRITING_TYPE=0)
                     cron maia-db-check --restore-accounts </dev/null 2>&1) || rename_rc=$?
        if grep -q '^warn accounts were named by their full address, and MAIA_ADDRESS_REWRITING_TYPE is not 4' <<<"$renamed_check" \
                && [ "$rename_rc" = 0 ] && [ "$(accounts_now)" = "$accounts_before" ]; then
            ok "a host that still goes by the short names is told so (maia-setup --check), and --restore-accounts gives every account its old name back"
        else
            fail "--restore-accounts: status $rename_rc; $(diff <(echo "$accounts_before") <(accounts_now) | head -n 6 | tr '\n' '|'); the check: $(grep -i account <<<"$renamed_check" | tr '\n' '|')"
        fi
    fi
    sql <<<"DELETE FROM users WHERE id BETWEEN 9000 AND 9003; DELETE FROM maia_users WHERE id BETWEEN 9000 AND 9003;"

    # The domains of an old mail server, and where it sent their mail
    # (maia-setup --import): one that Maia has not, one whose Transport is a
    # host name by itself, as old databases have them, and one with a route of
    # its own, which stays.
    sql <<<"INSERT INTO maia_domains (domain, transport) VALUES ('@dom-bare.example', 'mail.dom-bare.example'), ('@dom-own.example', 'smtp:[10.0.0.21]');"
    domains_work=$(mktemp -d)
    printf '%s\t%s\n' dom-new.example 'smtp:[mail.dom-new.example]:2525' DOM-bare.example 'smtp:[10.0.0.9]' dom-own.example 'smtp:[10.0.0.20]' \
        dom-plain.example '' >"$domains_work/list"
    domains_before=$(cron maia-db-check --domains - <"$domains_work/list" 2>/dev/null) || true
    domains_none=$(sql <<<"SELECT COUNT(*) FROM maia_domains WHERE domain LIKE '@dom-%';" | tr -d ' ')
    domains_rc=0
    cron maia-db-check --domains - --write <"$domains_work/list" >/dev/null 2>"$domains_work/list.err" || domains_rc=$?
    domains_after=$(cron maia-db-check --domains - <"$domains_work/list" 2>/dev/null) || true
    domains_now=$(sql <<<"SELECT domain, transport FROM maia_domains WHERE domain LIKE '@dom-%' ORDER BY domain;" | tr -s '\t |' ' ' | tr '\n' '|')
    if [ "$domains_none" = 2 ] && [ "$(tr '\t\n' ' |' <<<"$domains_before")" = 'add dom-new.example smtp:[mail.dom-new.example]:2525|route dom-bare.example smtp:[10.0.0.9] mail.dom-bare.example|differs dom-own.example smtp:[10.0.0.20] smtp:[10.0.0.21]|add dom-plain.example |same 0|' ] \
            && [ "$domains_rc" = 0 ] && [ "$(tr '\t\n' ' |' <<<"$domains_after")" = 'differs dom-own.example smtp:[10.0.0.20] smtp:[10.0.0.21]|same 3|' ] \
            && [ "$domains_now" = '@dom-bare.example smtp:[10.0.0.9]|@dom-new.example smtp:[mail.dom-new.example]:2525|@dom-own.example smtp:[10.0.0.21]|@dom-plain.example :|' ]; then
        ok "maia-db-check --domains says which of an old mail server's domains and routes Maia lacks, and adds them; a route that works stays"
    else
        fail "--domains: before $(tr '\t\n' ' |' <<<"$domains_before"); --write: status $domains_rc, $(tail -n 3 "$domains_work/list.err"); after $(tr '\t\n' ' |' <<<"$domains_after"); in the database $domains_now"
    fi
    for domain in dom-new dom-bare dom-own dom-plain; do
        sql <<<"DELETE FROM maia_domains WHERE domain = '@$domain.example'; DELETE FROM maia_users WHERE user_name = '@$domain.example'; DELETE FROM users WHERE email = '@$domain.example'; DELETE FROM policy WHERE policy_name = '@$domain.example';"
    done

    # The backup, into a folder of the host's.
    names_backup=$(mktemp -d)
    chmod 0777 "$names_backup"
    names_rc=0
    names_out=$(cron_extra=(-v "$names_backup:/backup" -e MAIA_BACKUP_HOST_DIR=/opt/maia/backups)
                cron maia-db-check --backup /backup </dev/null 2>&1) || names_rc=$?
    names_file=$(ls "$names_backup"/maia-maia-*.sql.gz 2>/dev/null | head -n 1)
    # Looked into in a container, as the file is root's only, and there, so
    # that only a few lines come back.
    names_sql=$(docker run --rm --entrypoint sh -v "$names_backup:/backup:ro" "$CRON_IMAGE" -c '
        f=$(ls /backup/maia-maia-*.sql.gz) && gzip -t "$f" \
            && echo "bayes_token: $(gzip -dc "$f" | grep -c -i "CREATE TABLE.*bayes_token")" \
            && gzip -dc "$f" | tail -n 8' 2>/dev/null) || names_sql=""
    if [ "$names_rc" = 0 ] && [ -n "$names_file" ] && [ "$(ls -l "$names_file" | cut -c1-10)" = -rw------- ] \
            && grep -q '^bayes_token: 1$' <<<"$names_sql" \
            && grep -q -e '^-- Dump completed' -e '^-- PostgreSQL database dump complete' <<<"$names_sql" \
            && grep -q 'backup complete: /opt/maia/backups/maia-maia-' <<<"$names_out"; then
        ok "maia-db-check --backup: the whole database, complete, compressed, for its owner only, named as the host sees it"
    else
        fail "maia-db-check --backup: status $names_rc, file '${names_file:-none}' ($(ls -l "$names_file" 2>/dev/null | cut -c1-10)); in it: $(head -c 300 <<<"$names_sql")"
        tail -n 4 <<<"$names_out"
    fi
    docker run --rm -v "$names_backup:/own" "$PYTHON_IMAGE" sh -c 'rm -rf /own/*' >/dev/null 2>&1 || true
    rmdir "$names_backup" 2>/dev/null || true

    # The names moved to maia.
    names_rc=0
    names_out=$(cron maia-db-check --migrate-names vscan,old2 --to maia </dev/null 2>&1) || names_rc=$?
    names_vars=$(echo "SELECT username, token_count, spam_count, ham_count FROM bayes_vars
                       WHERE username IN ('maia', 'vscan', 'old2', 'maia-user-907') ORDER BY username;" | sql | tr -s ' \t' ' ' | tr '\n' '|')
    names_tokens=$(echo "SELECT v.username, $names_hex, t.spam_count, t.ham_count, t.atime FROM bayes_token t
                         JOIN bayes_vars v ON v.id = t.id WHERE v.username IN ('maia', 'maia-user-907')
                         ORDER BY v.username, 2;" | sql | tr -s ' \t' ' ' | tr '\n' '|')
    names_seen=$(echo "SELECT COUNT(*) FROM bayes_seen s JOIN bayes_vars v ON v.id = s.id WHERE v.username = 'maia';" | sql | tr -d '[:space:]')
    names_txrep=$(echo "SELECT username, email, msgcount, totscore FROM txrep
                        WHERE username IN ('maia', 'vscan', 'old2') ORDER BY username, email;" | sql | tr -s ' \t' ' ' | tr '\n' '|')
    names_kept=$(echo "SELECT email, $names_day FROM txrep WHERE username = 'maia' AND email <> 'a@example.net' ORDER BY email;" | sql | tr -s ' \t' ' ' | tr '\n' '|')
    if [ "$names_rc" = 0 ] && [ "$names_vars" = "maia 4 14 22|maia-user-907 1 5 5|" ] \
            && [ "$names_tokens" = "maia 0101010101 11 22 500|maia 0202020202 5 2 200|maia 0303030303 0 4 300|maia 0404040404 1 1 400|maia-user-907 0101010101 7 7 9|" ] \
            && [ "$names_seen" = 2 ]; then
        ok "maia-db-check --migrate-names: the Bayes data of vscan and old2 is under maia, with the counts of shared tokens added, the account's own untouched"
    else
        fail "the Bayes data after --migrate-names (status $names_rc): $names_vars $names_tokens seen $names_seen"
        tail -n 8 <<<"$names_out"
    fi
    if [ "$names_txrep" = "maia a@example.net 3 5|maia b@example.net 3 6|maia c@example.net 1 -1|" ] \
            && [ "$names_kept" = "b@example.net 2025-06-01|c@example.net 2024-01-01|" ]; then
        ok "and the sender reputation is under maia, a sender both had counted once, the others with the day they were last seen"
    else
        fail "the sender reputation after --migrate-names: $names_txrep; last seen: $names_kept"
    fi
    names_report=$(cron maia-db-check --report </dev/null 2>/dev/null) || true
    if ! grep -q '^report status=ok$' <<<"$names_report" \
            || grep -q -e '^report bayes_name=vscan' -e '^report bayes_name=old2' -e '^report txrep_name=vscan' <<<"$names_report"; then
        fail "the report still names vscan or old2"
    else
        ok "the report no longer names the old names"
    fi
    names_rc=0
    names_out=$(cron maia-db-check --migrate-names maia-user-907 </dev/null 2>&1) || names_rc=$?
    if [ "$names_rc" = 1 ] && grep -q "maia-user-907 is an account's own Bayes data" <<<"$names_out"; then
        ok "an account's own Bayes data is never moved"
    else
        fail "--migrate-names maia-user-907: status $names_rc; $(tail -n 2 <<<"$names_out")"
    fi
    # Back to how the rest of the tests expect things.
    echo "DELETE FROM bayes_token WHERE id IN (SELECT id FROM bayes_vars WHERE username IN ('maia', 'maia-user-907'));
          DELETE FROM bayes_seen WHERE id IN (SELECT id FROM bayes_vars WHERE username IN ('maia', 'maia-user-907'));
          DELETE FROM bayes_vars WHERE username IN ('maia', 'maia-user-907');
          DELETE FROM txrep WHERE username = 'maia';" | sql >/dev/null
else
    fail "SpamAssassin data under several names could not be put into the database"
fi

# --- a Maia 1.0.2a database brought to the current layout ------------------------
# mariadb and postgres. The database is taken back to the layout of Maia 1.0.2a
# (schema version 9): the columns, keys and functions later versions added are
# dropped, and the mail and the addresses are text again, holding messages
# stored the way old filters stored them. maiadbtool.pl --upgrade-layout must
# bring it back to the current layout, the messages' bytes as they were sent,
# and the filter must work on it afterwards. postgres-text tests the text
# columns alone, further up.
if [ "$kind" = mariadb ] || [ "$kind" = postgres ]; then
    note "a Maia 1.0.2a database brought to the current layout"
    if [ "$db_type" = mysql ]; then layout_code=layout_plan_mysql; else layout_code=layout_plan_pg; fi
    if ! docker run --rm --entrypoint grep "$CRON_IMAGE" -q -F "$layout_code" /var/lib/maia/scripts/maiadbtool.pl; then
        skipped "this Maia source's maiadbtool.pl can not upgrade a $kind database of an older layout, so that is not tested"
    else
        old_admin=$(echo "SELECT id FROM maia_users WHERE user_name = '$admin';" | sql | tr -d '[:space:]')
        old_token=$(printf 'old%061d' 1)
        # The bytes of the messages, and of the subject, as sent.
        old_subject_hex=4d61696120312e302e3261204772c3bcc39f65
        old_mail_hex=5375626a6563743a204d61696120312e302e3261204772c3bcc39f650d0a0d0a4d4149412d4f4c4420433a5c55736572735c746f6720636166e9206c6574e28099730d0a
        old_utf8_hex=5375626a6563743a204d61696120312e302e3261205554462d380d0a0d0a4d4149412d4f4c442d5554463820e4b8ade6968720636166c3a90d0a
        old_awl_hex=636166c3a9406f6c642e6578616d706c65
        old_clear="DELETE FROM maia_mail_recipients; DELETE FROM maia_sa_rules_triggered;
                   DELETE FROM maia_banned_attachments_found; DELETE FROM maia_viruses_detected;
                   DELETE FROM maia_mail; DELETE FROM awl;"
        if [ "$db_type" = mysql ]; then
            # A latin1 database, as MySQL made them then: the mail as maiad sent
            # it over a latin1 connection, byte for byte, its subject the raw
            # UTF-8 of the header. awl in utf8, its address stored one
            # character per byte, as over a latin1 connection.
            old_sql="$old_clear
                ALTER TABLE maia_users DROP INDEX primary_email_idx;
                ALTER TABLE maia_domains DROP COLUMN routing_domain, DROP COLUMN transport;
                ALTER TABLE maia_mail DROP INDEX maia_mail_idx_sender_email, DROP INDEX maia_mail_idx_subject,
                    DROP INDEX maia_mail_idx_score, DROP COLUMN autolearn_status,
                    MODIFY sender_email VARCHAR(255) CHARACTER SET latin1 NOT NULL,
                    MODIFY envelope_to TEXT CHARACTER SET latin1 NOT NULL,
                    MODIFY subject VARCHAR(255) CHARACTER SET latin1 NOT NULL,
                    MODIFY contents LONGTEXT CHARACTER SET latin1 NOT NULL;
                ALTER TABLE users MODIFY email VARCHAR(255) CHARACTER SET latin1 NOT NULL;
                ALTER TABLE mailaddr MODIFY email VARCHAR(255) CHARACTER SET latin1 NOT NULL;
                ALTER TABLE awl DROP PRIMARY KEY, DROP COLUMN signedby, DROP COLUMN lastupdate,
                    MODIFY email VARCHAR(200) CHARACTER SET utf8mb3 NOT NULL DEFAULT '',
                    MODIFY ip VARCHAR(10) CHARACTER SET latin1 NOT NULL DEFAULT '',
                    MODIFY totscore FLOAT DEFAULT 0, ADD PRIMARY KEY (username, email, ip);
                ALTER TABLE bayes_token MODIFY token CHAR(5) CHARACTER SET latin1 NOT NULL DEFAULT '';
                UPDATE schema_info SET version = 9;
                INSERT INTO maia_mail (received_date, size, sender_email, envelope_to, subject, contents, score)
                    VALUES (NOW(), 100, 'old@sender.example', '$admin', x'$old_subject_hex', x'$old_mail_hex', 0);
                INSERT INTO maia_mail_recipients (mail_id, recipient_id, type, token)
                    VALUES (LAST_INSERT_ID(), $old_admin, 'V', '$old_token');
                INSERT INTO awl (username, email, ip, count, totscore)
                    VALUES ('$admin', CONVERT(x'$old_awl_hex' USING latin1), '192.0.2', 1, NULL);"
        else
            # A UTF8 database: one message one character per byte, as stored
            # through a current DBD::Pg; one as UTF-8 characters, as an old
            # DBD::Pg sent it. The functions and the trigger later versions
            # added are dropped, and the themes' sequence left where 1.0.2a
            # left it.
            old_sql="$old_clear
                DROP INDEX primary_email_idx;
                ALTER TABLE maia_domains DROP COLUMN routing_domain, DROP COLUMN transport;
                DROP INDEX maia_mail_idx_sender_email, maia_mail_idx_subject, maia_mail_idx_score;
                ALTER TABLE maia_mail DROP COLUMN autolearn_status,
                    ALTER COLUMN sender_email TYPE varchar(255) USING convert_from(sender_email, 'LATIN1'),
                    ALTER COLUMN envelope_to TYPE text USING convert_from(envelope_to, 'LATIN1'),
                    ALTER COLUMN contents TYPE text USING convert_from(contents, 'LATIN1');
                ALTER TABLE users ALTER COLUMN email TYPE varchar(255) USING convert_from(email, 'LATIN1');
                ALTER TABLE mailaddr ALTER COLUMN email TYPE varchar(255) USING convert_from(email, 'LATIN1');
                DROP TRIGGER awl_stamp ON awl;
                DROP FUNCTION awl_stamp();
                ALTER TABLE awl DROP CONSTRAINT awl_pkey, DROP COLUMN signedby, DROP COLUMN lastupdate,
                    ALTER COLUMN email DROP DEFAULT,
                    ALTER COLUMN email TYPE varchar(200) USING convert_from(email, 'LATIN1'),
                    ALTER COLUMN email SET DEFAULT '', ALTER COLUMN ip TYPE varchar(10),
                    ALTER COLUMN count DROP NOT NULL, ALTER COLUMN totscore DROP NOT NULL;
                CREATE UNIQUE INDEX awl_pkey ON awl (username, email, ip);
                DROP FUNCTION put_tokens(integer, bytea[], integer, integer, integer);
                DROP FUNCTION greatest_int(integer, integer);
                DROP FUNCTION least_int(integer, integer);
                SELECT setval(pg_get_serial_sequence('maia_themes', 'id'), 1, false);
                UPDATE schema_info SET version = 9;
                INSERT INTO maia_mail (received_date, size, sender_email, envelope_to, subject, contents, score)
                    VALUES (now(), 100, 'old@sender.example', '$admin', 'Maia 1.0.2a bytes',
                            convert_from('\\x$old_mail_hex'::bytea, 'LATIN1'), 0);
                INSERT INTO maia_mail_recipients (mail_id, recipient_id, type, token)
                    VALUES (currval(pg_get_serial_sequence('maia_mail', 'id')), $old_admin, 'V', '$old_token');
                INSERT INTO maia_mail (received_date, size, sender_email, envelope_to, subject, contents, score)
                    VALUES (now(), 100, 'old@sender.example', '$admin', 'Maia 1.0.2a UTF-8',
                            convert_from('\\x$old_utf8_hex'::bytea, 'UTF8'), 0);
                INSERT INTO maia_mail_recipients (mail_id, recipient_id, type, token)
                    VALUES (currval(pg_get_serial_sequence('maia_mail', 'id')), $old_admin, 'V', '${old_token%1}2');"
        fi
        if echo "$old_sql" | sql >/dev/null; then
            ok "the database taken back to the 1.0.2a layout, with messages stored the old way"
        else
            fail "the database could not be taken back to the 1.0.2a layout"
        fi

        old_report=$(cron maia-db-check --report </dev/null 2>/dev/null) || true
        if grep -q '^report layout=upgrade$' <<<"$old_report" \
                && grep -q '^report layout_line=.*schema_info: version 9 to 15' <<<"$old_report"; then
            ok "maia-db-check --report says the layout can be upgraded, in maiadbtool.pl's words (maia-setup asks with them)"
        else
            fail "maia-db-check --report on the 1.0.2a layout: $(grep -e layout <<<"$old_report" | head -n 4)"
        fi
        old_rc=0
        old_out=$(cron maia-cron-run maiadbtool.pl --check-layout </dev/null 2>&1) || old_rc=$?
        if [ "$old_rc" = 2 ] && grep -q 'schema_info: version 9 to 15' <<<"$old_out" \
                && grep -q 'maia_mail: sender_email, envelope_to and contents to b' <<<"$old_out" \
                && ! grep -q 'In the way' <<<"$old_out"; then
            ok "maiadbtool.pl --check-layout lists the upgrade, and nothing in the way (exit 2)"
        else
            fail "maiadbtool.pl --check-layout on the 1.0.2a layout: exit $old_rc"
            sed 's/^.*\] //' <<<"$old_out" | tail -n 25
        fi
        # Through maia-db-check, as maia-setup does it.
        old_rc=0
        old_out=$(cron maia-db-check --upgrade-layout </dev/null 2>&1) || old_rc=$?
        if [ "$old_rc" = 0 ] && grep -q 'Upgraded:' <<<"$old_out" \
                && grep -q '^maia-db-check: maiadbtool.pl --upgrade-layout$' <<<"$old_out"; then
            ok "maia-db-check --upgrade-layout upgrades it (maiadbtool.pl --upgrade-layout)"
        else
            fail "maia-db-check --upgrade-layout on the 1.0.2a layout: exit $old_rc"
            sed 's/^.*\] //' <<<"$old_out" | tail -n 15
        fi
        old_rc=0
        old_out=$(cron maia-cron-run maiadbtool.pl --check-layout </dev/null 2>&1) || old_rc=$?
        old_report=$(cron maia-db-check --report </dev/null 2>/dev/null) || true
        if [ "$old_rc" = 0 ] && grep -q 'has the current layout' <<<"$old_out" \
                && grep -q '^report layout=current$' <<<"$old_report"; then
            ok "afterwards --check-layout reports the current layout (exit 0), and so does maia-db-check"
        else
            fail "afterwards --check-layout: exit $old_rc"
            sed 's/^.*\] //' <<<"$old_out" | tail -n 15
        fi

        # What the upgrade made, looked at apart from the tool itself.
        if [ "$db_type" = mysql ]; then
            old_types=$(echo "SELECT GROUP_CONCAT(CONCAT(table_name, '.', column_name, '=', column_type)
                                  ORDER BY table_name, column_name SEPARATOR ' ')
                              FROM information_schema.columns WHERE table_schema = 'maia'
                              AND (table_name, column_name) IN (('users','email'), ('maia_mail','contents'),
                                  ('maia_mail','subject'), ('awl','email'), ('bayes_token','token'));" | sql)
            old_bytes=$(echo "SELECT COUNT(*) FROM maia_mail WHERE HEX(contents) = UPPER('$old_mail_hex')
                                  AND HEX(subject) = UPPER('$old_subject_hex');
                              SELECT COUNT(*) FROM awl WHERE HEX(email) = UPPER('$old_awl_hex');" | sql | tr -s '[:space:]' ' ' | sed 's/ $//')
            old_bytes_want="1 1"
            old_keys=$(echo "SELECT GROUP_CONCAT(column_name ORDER BY seq_in_index) FROM information_schema.statistics
                             WHERE table_schema = 'maia' AND table_name = 'awl' AND index_name = 'PRIMARY';" | sql | tr -d '[:space:]')
        else
            old_types=$(echo "SELECT string_agg(table_name || '.' || column_name || '=' || data_type, ' '
                                  ORDER BY table_name, column_name)
                              FROM information_schema.columns WHERE table_schema = 'public'
                              AND (table_name, column_name) IN (('users','email'), ('maia_mail','contents'),
                                  ('maia_mail','subject'), ('awl','email'), ('bayes_token','token'));" | sql)
            old_bytes=$(echo "SELECT COUNT(*) FROM maia_mail WHERE contents IN ('\\x$old_mail_hex'::bytea, '\\x$old_utf8_hex'::bytea);
                              SELECT COUNT(*) FROM pg_proc WHERE proname IN ('put_tokens', 'greatest_int', 'least_int', 'awl_stamp');
                              SELECT COUNT(*) FROM pg_trigger WHERE tgname = 'awl_stamp';" | sql | tr -s '[:space:]' ' ' | sed 's/ $//')
            old_bytes_want="2 4 1"
            old_keys=$(echo "SELECT string_agg(a.attname, ',' ORDER BY k.ord) FROM pg_index i
                             JOIN LATERAL unnest(i.indkey) WITH ORDINALITY AS k(attnum, ord) ON true
                             JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = k.attnum
                             WHERE i.indrelid = 'awl'::regclass AND i.indisprimary;" | sql | tr -d '[:space:]')
        fi
        if grep -q -E 'maia_mail.contents=(longblob|bytea)' <<<"$old_types" \
                && grep -q -E 'users.email=(varbinary\(255\)|bytea)' <<<"$old_types" \
                && grep -q -E 'awl.email=(varbinary\(255\)|bytea)' <<<"$old_types" \
                && grep -q -E 'bayes_token.token=(binary\(5\)|bytea)' <<<"$old_types"; then
            ok "the mail and the addresses are binary columns again"
        else
            fail "the converted columns: $old_types"
        fi
        if [ "$old_bytes" = "$old_bytes_want" ]; then
            ok "the messages stored the old way hold the bytes that were sent$([ "$db_type" = pgsql ] && echo ', and the functions and the trigger are back')"
        else
            fail "after the upgrade: $old_bytes, not $old_bytes_want"
        fi
        if [ "$old_keys" = username,email,signedby,ip ]; then
            ok "awl has its primary key (username, email, signedby, ip)"
        else
            fail "awl's primary key: ${old_keys:-none}"
        fi
        old_domains=$(echo "SELECT COUNT(*) FROM maia_domains WHERE routing_domain <> CASE WHEN domain = '@.' THEN '*'
                            ELSE SUBSTRING(domain, 2) END OR transport <> ':';" | sql | tr -d '[:space:]')
        if [ "$old_domains" = 0 ]; then
            ok "each domain has its routing domain again"
        else
            fail "$old_domains domain(s) without the routing domain the upgrade should give them"
        fi
        if cron maia-db-init </dev/null >/dev/null 2>&1; then
            ok "maia-db-init takes the upgraded database"
        else
            fail "maia-db-init refuses the upgraded database"
        fi

        # The filter on the upgraded database.
        if [ "$scan_up" = 1 ]; then
            docker start "$scan" >/dev/null
            old_sent() { lmtp --kind 8bit-virus --subject "Maia after the 1.0.2a upgrade" >/dev/null 2>&1; }
            old_stored() { local n; n=$(quarantined 'Maia after the 1.0.2a upgrade' "'V'"); [ "${n:-0}" -ge 1 ]; }
            if wait_for_scan "$scan" && wait_until 120 old_sent && wait_until 60 old_stored; then
                ok "the filter quarantines mail in the upgraded database"
            else
                fail "the filter did not quarantine mail in the upgraded database"
                { docker logs --since 5m "$scan" 2>&1 | tail -n 12; } || true
            fi
            docker stop --time 30 "$scan" >/dev/null
        fi
    fi
fi

# --- a damaged database is left alone ----------------------------------------------
# Last, because it breaks the database: with one table gone, maia-db-init must
# refuse to do anything.
note "a database that holds only part of the schema"
echo "DROP TABLE bayes_seen;" | sql
if [ "$kind" = maia-database ]; then
    # The container must refuse to start, and say why.
    docker restart "$db" >/dev/null 2>&1 || true
    for attempt in $(seq 1 60); do
        if [ "$(docker inspect -f '{{.State.Running}}' "$db" 2>/dev/null)" != "true" ] || db_healthy; then break; fi
        sleep 2
    done
    if [ "$(docker inspect -f '{{.State.Running}}' "$db")" = "true" ]; then
        fail "maia-database started with a table missing"
    elif grep -q 'missing: bayes_seen' <<<"$(docker logs "$db" 2>&1)"; then
        ok "maia-database refuses to start and names the missing table"
    else
        fail "maia-database stopped, but not with the expected explanation:"
        docker logs "$db" 2>&1 | tail -n 8
    fi
elif partial=$(cron maia-db-init </dev/null 2>&1); then
    fail "maia-db-init should refuse a database with a table missing"
elif grep -q 'missing: bayes_seen' <<<"$partial"; then
    ok "maia-db-init refuses and names the missing table"
else
    fail "maia-db-init failed, but not with the expected explanation:"
    echo "$partial" | tail -n 8
fi

# --- result --------------------------------------------------------------------
note "result for $kind"
# Messages sent again because maiad was being restarted when they were first
# sent (tests/send-mail.py).
resent=$(docker exec "$sink" cat /tmp/send-mail-notes 2>/dev/null || true)
if [ -n "$resent" ]; then
    echo "sent once more, because nothing listened when they were first sent:"
    sed 's/^/  - /' <<<"$resent"
fi
if [ "${#skipped_tests[@]}" -gt 0 ]; then
    echo "left out, because this Maia source lacks what they test:"
    printf '  - %s\n' "${skipped_tests[@]}"
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
        {
            echo "**Tests left out with $kind** (the Maia source lacks what they test):"
            printf -- '- %s\n' "${skipped_tests[@]}"
            echo
        } >>"$GITHUB_STEP_SUMMARY"
    fi
    if [ "$MAIA_TESTS_STRICT" = 1 ]; then
        echo "MAIA_TESTS_STRICT=1: each of them counts as a failed check"
        failures=$((failures + ${#skipped_tests[@]}))
    fi
fi
if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed"
    echo "--- last lines of the maia-web log"
    docker logs "$web" 2>&1 | tail -n 30
    exit 1
fi
echo "all checks passed"
