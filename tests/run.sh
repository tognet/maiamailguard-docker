#!/usr/bin/env bash
# tests/run.sh maia-database|mariadb|postgres
#
#   maia-database  the project's own database container, which sets itself up
#   mariadb        a stock MariaDB server, set up with maia-db-init
#   postgres       a stock PostgreSQL server, set up with maia-db-init
#
# End-to-end check of the images against a real, freshly
# created database: first-time setup with maia-db-init, the web interface on
# two URL paths, a new administrator who then logs in, the maintenance scripts,
# one message taught to SpamAssassin and looked up in the database, and
# outgoing mail to a test mail server over STARTTLS and SSL with a login.
#
# Needs Docker, curl and openssl. The images to test are taken from WEB_IMAGE,
# CRON_IMAGE and SCAN_IMAGE (defaults: maia-web:ci, maia-cron:ci, maia-scan:ci).
set -euo pipefail

kind=${1:?usage: tests/run.sh maia-database|mariadb|postgres}
WEB_IMAGE=${WEB_IMAGE:-maia-web:ci}
CRON_IMAGE=${CRON_IMAGE:-maia-cron:ci}
SCAN_IMAGE=${SCAN_IMAGE:-maia-scan:ci}
DATABASE_IMAGE=${DATABASE_IMAGE:-maia-database:ci}
MARIADB_IMAGE=${MARIADB_IMAGE:-mariadb:11.8}
POSTGRES_IMAGE=${POSTGRES_IMAGE:-postgres:17}

root=$(cd "$(dirname "$0")/.." && pwd)
PYTHON_IMAGE=${PYTHON_IMAGE:-python:3-alpine}

net=maia-test-$kind
db=maia-test-$kind-db
web=maia-test-$kind-web
sink=maia-test-$kind-smtp
scan=maia-test-$kind-scan
db_volume=maia-test-$kind-data
pass=maia-test-password
bayes_user=testscan
failures=0

note() { printf '\n=== %s\n' "$*"; }
ok()   { printf 'ok   - %s\n' "$*"; }
fail() { printf 'FAIL - %s\n' "$*"; failures=$((failures + 1)); }

secret=""
certs=""
signatures=""
cleanup() {
    docker rm -f "$web" "$db" "$sink" "$scan" >/dev/null 2>&1 || true
    docker network rm "$net" >/dev/null 2>&1 || true
    docker volume rm "$db_volume" >/dev/null 2>&1 || true
    if [ -n "$secret" ]; then rm -f "$secret"; fi
    if [ -n "$certs" ]; then rm -rf "$certs"; fi
    # clamd's own user ends up owning this directory; a container removes it.
    if [ -n "$signatures" ]; then
        docker run --rm -v "$signatures:/signatures" "$PYTHON_IMAGE" sh -c 'rm -rf /signatures/*' >/dev/null 2>&1 || true
        rmdir "$signatures" 2>/dev/null || true
    fi
}
trap cleanup EXIT
cleanup
docker network create "$net" >/dev/null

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
    -v "$root/tests/smtp-sink.py:/smtp-sink.py:ro" -v "$root/tests/lmtp-send.py:/lmtp-send.py:ro" \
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
        # starting values go to the database container itself.
        start_database() {
            docker run -d --name "$db" --network "$net" -v "$db_volume:/var/lib/mysql" \
                -e MAIA_DB_PASSWORD="$1" \
                -e MAIA_ADMIN_EMAIL="maia@example.org" -e MAIA_BASE_URL="https://mail.example.org/mail/" \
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
        echo "usage: tests/run.sh maia-database|mariadb|postgres" >&2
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
        -e MAIA_BASE_URL="https://mail.example.org/mail/" -e MAIA_BAYES_USER="$bayes_user" \
        -e MAIA_ADMIN_EMAIL="maia@example.org" \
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
    if cron maia-db-init </dev/null; then ok "maia-db-init"; else fail "maia-db-init"; fi
fi

tables=$(echo "$table_count" | sql | tr -d '[:space:]')
if [ "${tables:-0}" -ge 28 ]; then ok "schema loaded ($tables tables)"; else fail "schema: only ${tables:-0} tables"; fi

row=$(echo "SELECT admin_email, reminder_login_url, smtp_server, smtp_port FROM maia_config WHERE id = 0;" \
    | sql | tr -s '[:space:]' ' ' | sed 's/ $//')
want="maia@example.org https://mail.example.org/mail/login.php smtp.test 2525"
if [ "$row" = "$want" ]; then ok "starting values were written"; else fail "starting values: got '$row'"; fi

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
docker run -d --name "$web" --network "$net" -p 127.0.0.1::80 \
    -e MAIA_DB_TYPE="$db_type" -e MAIA_DB_HOST="$db" \
    -v "$secret:/run/secrets/maia-db-password:ro" \
    -e MAIA_DB_PASSWORD_FILE=/run/secrets/maia-db-password \
    -e MAIA_URL_PATH=/mail -e MAIA_EXTRA_PATHS=/hosted-mail \
    -e MAIA_DEFAULT_LANGUAGE=en -e MAIA_INSTANCE_HOSTED_MAIL_DEFAULT_LANGUAGE=de \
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

# A real digest: give the administrator one quarantined message and a digest
# interval, then run upstream's script.
sql <<SQL
UPDATE maia_users SET quarantine_digest_interval = 1 WHERE user_name = '$admin';
INSERT INTO maia_mail (received_date, size, sender_email, envelope_to, subject, contents, score)
    VALUES (CURRENT_TIMESTAMP, 100, 'spammer@example.net', '$admin', 'A test message for the digest', 'x', 9.5);
INSERT INTO maia_mail_recipients (mail_id, recipient_id, type, token)
    SELECT MAX(m.id), (SELECT id FROM maia_users WHERE user_name = '$admin'), 'S', 'digest-test-token'
    FROM maia_mail m;
SQL
if cron maia-cron-run send-quarantine-digests.pl </dev/null; then ok "send-quarantine-digests.pl with a digest due"; else fail "send-quarantine-digests.pl with a digest due"; fi
if sink_saw "$admin" starttls '"maia"'; then
    ok "the digest arrived encrypted and with the login"
else
    fail "no digest arrived for $admin"
    docker logs "$sink" 2>&1 | tail -n 8
fi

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
chmod 0755 "$signatures"
chmod 0644 "$signatures"/*
subnet=$(docker network inspect "$net" -f '{{(index .IPAM.Config 0).Subnet}}')
docker run -d --name "$scan" --network "$net" \
    -e MAIA_DB_TYPE="$db_type" -e MAIA_DB_HOST="$db" -e MAIA_DB_PASSWORD="$pass" \
    -e MAIA_BAYES_USER="$bayes_user" \
    -e MAIA_REINJECT_HOST=smtp.test -e MAIA_REINJECT_PORT=2525 \
    -e MAIA_SCAN_ALLOW="$subnet" -e MAIA_MAIL_DOMAIN=example.org \
    -e MAIA_CLAMAV_UPDATE=0 -e MAIA_SA_UPDATE=0 -e MAIA_SA_LOCAL_TESTS_ONLY=1 \
    -e MAIA_SCAN_LOG_LEVEL=2 \
    -v "$signatures:/var/lib/clamav" \
    "$SCAN_IMAGE" >/dev/null

scan_up=0
for attempt in $(seq 1 90); do
    if docker exec "$scan" maia-scan-healthcheck 2>/dev/null; then
        scan_up=1
        break
    fi
    if [ "$(docker inspect -f '{{.State.Running}}' "$scan" 2>/dev/null)" != "true" ]; then
        break
    fi
    sleep 2
done
if [ "$scan_up" = 1 ]; then
    ok "clamd and maiad are up"

    # The administrator's account gets a real protection level: by default a new
    # Maia account lets everything through.
    sql <<SQL
UPDATE policy SET virus_lover = 'N', spam_lover = 'N', banned_files_lover = 'N', bad_header_lover = 'N',
       bypass_virus_checks = 'N', bypass_spam_checks = 'N', bypass_banned_checks = 'N', bypass_header_checks = 'N',
       spam_tag_level = -999, spam_tag2_level = 5, spam_kill_level = 5
 WHERE id = (SELECT policy_id FROM users WHERE email = '$admin');
SQL

    lmtp() { docker exec "$sink" python /lmtp-send.py --host "$scan" --to "$admin" "$@"; }
    lmtp --kind clean --subject "Maia clean test" || fail "the clean message could not be handed over"
    lmtp --kind spam  --subject "Maia GTUBE test" || fail "the spam message could not be handed over"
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

    # When new SpamAssassin rules arrive, maiad alone is started again. Ask for
    # that the way the updater does and see the filter answer again.
    docker exec "$scan" sh -c 'touch /run/maia/reload-maiad && kill -TERM "$(cat /run/maia/maiad.supervised.pid)"'
    restarted=0
    for attempt in $(seq 1 30); do
        sleep 2
        if grep -q 'starting maiad again' <<<"$(docker logs "$scan" 2>&1)" \
                && docker exec "$scan" maia-scan-healthcheck 2>/dev/null; then
            restarted=1
            break
        fi
    done
    if [ "$restarted" = 1 ] && [ "$(docker inspect -f '{{.State.Running}}' "$scan")" = "true" ]; then
        ok "maiad starts again in place for new rules; clamd keeps running"
    else
        fail "maiad did not come back after a rules reload"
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
if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed"
    echo "--- last lines of the maia-web log"
    docker logs "$web" 2>&1 | tail -n 30
    exit 1
fi
echo "all checks passed"
