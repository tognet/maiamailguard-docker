#!/bin/sh
# Maia's FreeBSD images with a PostgreSQL database of your own, as root, on
# a host that freebsd/host-setup.sh has prepared (.github/workflows/freebsd.yml
# runs it after mx.sh). PostgreSQL runs on this host, outside Podman, as an
# existing server would; the containers reach it at this host's address.
# Outgoing and filtered mail goes to tests/smtp-sink.py on this host
# (smtp.test).
#
#   1  maia-mx builds for PostgreSQL (postfix-pgsql); the other images come
#      from the cache
#   2  maia-db-init loads Maia's schema into the empty database, with the
#      starting values; a second run changes nothing
#   3  the web interface: the login form, the first administrator, a login
#   4  the maintenance scripts, sa-learn's Bayes data in PostgreSQL included
#   5  mail the whole way in: through maia-mx (PostgreSQL lookups) and
#      maia-scan; clean mail delivered, spam and a virus in the quarantine
#   6  a maia-mx built for the other database says to build it again
#   7  Docker Compose builds maia-mx for the MAIA_DB_TYPE of the .env
#
# ok or FAIL for each check; the exit status is the number of FAILs.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
net=maia-pg-test
subnet=10.89.79.0/24
scan_ip=10.89.79.11
mx_ip=10.89.79.12
work=$(mktemp -d /tmp/pgsql.XXXXXX)
results=""
failures=0
times=""
pass=maia-test-password
admin=admin@example.com
PODMAN_COMPOSE_WARNING_LOGS=false
export PODMAN_COMPOSE_WARNING_LOGS

note() { printf '\n=== %s\n' "$*"; }
ok()   { printf 'ok   - %s\n' "$*"; results="$results
ok   - $*"; }
fail() { printf 'FAIL - %s\n' "$*"; results="$results
FAIL - $*"; failures=$((failures + 1)); }
show() { sed 's/^/     /'; }
now()  { date +%s; }
timed() { times="$times
     $1: $(($(now) - $2)) s"; }

sink_pid=""
cleanup() {
    podman rm -f -v web scan mx >/dev/null 2>&1
    podman network rm -f "$net" >/dev/null 2>&1
    [ -z "$sink_pid" ] || kill "$sink_pid" 2>/dev/null
    service postgresql onestop >/dev/null 2>&1
    rm -rf "$work"
}
trap cleanup EXIT
# Stopped by the workflow's time limit (SIGTERM): clean up all the same.
trap 'exit 143' INT TERM

egress=$(route -n get default 2>/dev/null | awk '/interface:/ { print $2 }')
host_ip=$(ifconfig "$egress" 2>/dev/null | awk '$1 == "inet" { print $2; exit }')

wait_until() {
    _until=$(($(now) + $1)); shift
    until "$@"; do
        [ "$(now)" -lt "$_until" ] || return 1
        sleep 2
    done
}
health() {
    _until=$(($(now) + ${2:-180}))
    while :; do
        _status=$(podman inspect -f '{{.State.Health.Status}}' "$1" 2>/dev/null)
        [ "$_status" = healthy ] && break
        [ "$(podman inspect -f '{{.State.Status}}' "$1" 2>/dev/null)" = running ] || break
        [ "$(now)" -lt "$_until" ] || break
        sleep 3
    done
    echo "$_status"
}
# sql: SQL on standard input, as maia, in the database on this host.
sql() { PGPASSWORD=$pass psql -X -q -t -A -v ON_ERROR_STOP=1 -h 127.0.0.1 -U maia -d maia; }
sink_subject() { grep -q -F "\"subject\": \"$1\"" "$work/sink.log"; }
quarantined() {
    echo "SELECT COUNT(*) FROM maia_mail m JOIN maia_mail_recipients r ON r.mail_id = m.id
           WHERE m.subject = '$1' AND r.type IN ($2);" | sql | tr -d '[:space:]'
}
# The settings every container here gets: the database on this host, and
# the mail server on this host for what Maia sends.
db_env() {
    printf '%s\n' --network "$net" --add-host "smtp.test:$host_ip" \
        -e MAIA_DB_TYPE=pgsql -e MAIA_DB_HOST="$host_ip" -e MAIA_DB_PASSWORD="$pass" \
        -e MAIA_SMTP_HOST=smtp.test -e MAIA_SMTP_PORT=2525 -e MAIA_SMTP_SECURITY=none \
        -e MAIA_BASE_URL=https://mail.example.com/mail/ -e MAIA_ADMIN_EMAIL=maia@example.com \
        -e MAIA_MAIL_DOMAIN=example.com -e MAIA_BAYES_USER=testscan
}
# cron COMMAND...: a maia-cron container that runs COMMAND.
cron() {
    # shellcheck disable=SC2046 # one option per line
    timeout -k 5 300 podman run -i --rm $(db_env) localhost/maia-cron "$@"
}

# --- 1 ------------------------------------------------------------------------------------
note "1. Images, maia-mx for PostgreSQL"
pkg install -y python3 curl postgresql18-server >/dev/null 2>&1 || true
t=$(now)
for target in maia-database maia-cron maia-web maia-scan maia-mx; do
    tag=localhost/$target; args=""
    [ "$target" = maia-mx ] && { tag=localhost/maia-mx-pgsql; args="--build-arg MAIA_DB_TYPE=pgsql"; }
    # shellcheck disable=SC2086 # no argument, or one
    if (cd "$root" && timeout -k 10 1200 podman build --format docker --build-arg "MAIA_FREEBSD_PKG_MIRROR=${MAIA_FREEBSD_PKG_MIRROR:-}" --build-arg "FREEBSD_RELEASE=${FREEBSD_RELEASE:-15.1}" -f Containerfile.freebsd \
            --target "$target" $args -t "$tag" .) >"$work/build-$target.log" 2>&1; then
        :
    else
        tail -n 30 "$work/build-$target.log" | show
        fail "$target does not build"
        note "summary"; printf '%s\n' "$results" | sed '/^$/d'; exit "$failures"
    fi
done
# And the default one, for MySQL, for section 6.
(cd "$root" && timeout -k 10 1200 podman build --format docker --build-arg "MAIA_FREEBSD_PKG_MIRROR=${MAIA_FREEBSD_PKG_MIRROR:-}" --build-arg "FREEBSD_RELEASE=${FREEBSD_RELEASE:-15.1}" -f Containerfile.freebsd \
    --target maia-mx -t localhost/maia-mx .) >"$work/build-maia-mx-mysql.log" 2>&1 \
    || fail "maia-mx for MySQL does not build"
timed "building, maia-mx for PostgreSQL, the rest cached" "$t"
grep '^package: ' "$work/build-maia-mx.log" | sort -u | show
if grep -q '^package: postfix-pgsql-' "$work/build-maia-mx.log" && grep -q '^package: postgresql[0-9]*-client-' "$work/build-maia-mx.log"; then
    ok "maia-mx builds with MAIA_DB_TYPE=pgsql: postfix-pgsql, with PostgreSQL's client library"
else
    fail "maia-mx for PostgreSQL does not have postfix-pgsql"
fi
lookups=$(podman run --rm --entrypoint sh localhost/maia-mx-pgsql -c 'd=$(mktemp -d); : >"$d/main.cf"; postconf -c "$d" -m' | grep -x -e mysql -e pgsql | tr '\n' ' ')
[ "$lookups" = "pgsql " ] && ok "its Postfix reads PostgreSQL" || fail "its Postfix reads: '$lookups'"

# --- the PostgreSQL server, and a mail server to send to -----------------------------------------
service postgresql oneinitdb >"$work/initdb.log" 2>&1 || { tail -n 10 "$work/initdb.log" | show; }
data=$(ls -d /var/db/postgres/data* 2>/dev/null | head -n 1)
echo "listen_addresses = '*'" >>"$data/postgresql.conf"
echo "host maia maia 0.0.0.0/0 scram-sha-256" >>"$data/pg_hba.conf"
service postgresql onestart >/dev/null 2>&1
su -m postgres -c "psql -X -q -c \"CREATE ROLE maia LOGIN PASSWORD '$pass'\" postgres" >/dev/null
su -m postgres -c "createdb -O maia maia"
version=$(echo 'SHOW server_version;' | sql)
[ -n "$version" ] && ok "PostgreSQL $version runs on this host, outside Podman, with an empty database" \
    || fail "PostgreSQL did not start"
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$work/sink.key" -out "$work/sink.crt" \
    -subj "/CN=smtp.test" -days 2 2>/dev/null
python3 "$root/tests/smtp-sink.py" --cert "$work/sink.crt" --key "$work/sink.key" \
    >"$work/sink.log" 2>"$work/sink.err" &
sink_pid=$!
podman network create --subnet "$subnet" "$net" >/dev/null

# --- 2 ------------------------------------------------------------------------------------
note "2. Maia's schema, loaded into it"
if out=$(cron maia-db-init 2>&1); then
    echo "$out" | grep 'maia-db-init' | show
    ok "maia-db-init loads the schema, from a maia-cron container"
else
    echo "$out" | tail -n 10 | show
    fail "maia-db-init"
fi
tables=$(echo "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'public';" | sql)
[ "${tables:-0}" -ge 29 ] && ok "the database holds Maia's $tables tables (upstream's 28, and txrep)" || fail "only ${tables:-0} tables"
[ "$(echo "SELECT COUNT(*) FROM maia_domains WHERE domain = '@example.com';" | sql)" = 1 ] \
    && ok "and its starting values: the domain of MAIA_MAIL_DOMAIN" || fail "no @example.com in maia_domains"
if again=$(cron maia-db-init 2>&1) && echo "$again" | grep -q 'nothing to do'; then
    ok "a second maia-db-init changes nothing"
else
    echo "$again" | tail -n 5 | show
    fail "a second maia-db-init"
fi

# --- 3 ------------------------------------------------------------------------------------
note "3. The web interface"
# shellcheck disable=SC2046 # one option per line
podman run -d --name web $(db_env) -p 127.0.0.1:18082:80 -e MAIA_URL_PATH=/mail localhost/maia-web >/dev/null
base=http://127.0.0.1:18082
login_form() { curl -fsS "$base/mail/login.php" 2>/dev/null | grep -q 'id="loginform"'; }
if wait_until 60 login_form; then
    ok "the login form, with the database in PostgreSQL"
else
    podman logs web 2>&1 | tail -n 15 | show
    fail "no login form"
fi
if created=$(podman exec web maia-create-admin "$admin" 2>&1); then
    ok "maia-create-admin"
else
    echo "$created" | tail -n 5 | show
    fail "maia-create-admin"
fi
admin_pw=$(echo "$created" | sed -n 's/^  Password:  //p')
jar=$work/cookies
got=$(curl -s -o /dev/null -w '%{http_code}' -c "$jar" -b "$jar" \
    -d "username=$admin" --data-urlencode "pwd=$admin_pw" -d 'super=' -d 'offset=0' \
    -d 'language=en' -d 'charset=UTF-8' -d 'submit=Login' "$base/mail/xlogin.php")
case "$got" in 30?) ok "the administrator can log in" ;; *) fail "the administrator's login returned HTTP $got" ;; esac
got=$(curl -s -o /dev/null -w '%{http_code}' -b "$jar" "$base/mail/admindex.php")
[ "$got" = 200 ] && ok "the administration pages open" || fail "admindex.php returned HTTP $got"
podman logs web 2>&1 | grep -E 'PHP (Fatal|Parse) error|Uncaught' | head -n 3 | show
podman rm -f -v web >/dev/null 2>&1

# --- 4 ------------------------------------------------------------------------------------
note "4. The maintenance scripts"
for job in "stats-snapshot.pl" "expire-quarantine-cache.pl" "send-quarantine-digests.pl" \
           "maiadbtool.pl --add-domain @routed.example"; do
    # shellcheck disable=SC2086 # the job's arguments are meant to be split
    if cron maia-cron-run $job </dev/null >"$work/job.log" 2>&1; then
        ok "$job"
    else
        tail -n 8 "$work/job.log" | show
        fail "$job"
    fi
done
echo "UPDATE maia_domains SET transport = 'smtp:[smtp.test]:2526' WHERE domain = '@routed.example';" | sql

# --- 5 ------------------------------------------------------------------------------------
note "5. Mail the whole way in"
signatures=$work/clamav
mkdir -p "$signatures"
printf '44d88612fea8a8f36de82e1278abb02f:68:Maia-Test-Eicar\n' >"$signatures/maia-test.hdb"
chmod 0755 "$signatures"; chmod 0644 "$signatures"/*
# shellcheck disable=SC2046 # one option per line
podman run -d --name scan $(db_env) --ip "$scan_ip" \
    -e MAIA_CLAMAV_UPDATE=0 -e MAIA_SA_UPDATE=0 -e MAIA_SA_LOCAL_TESTS_ONLY=1 \
    -e MAIA_SCAN_ALLOW="$mx_ip" -v "$signatures:/var/lib/clamav" localhost/maia-scan >/dev/null
# The test's senders are at example.net, whose null MX the default sender
# check refuses: the same setting of your own as in tests/run.sh.
mkdir -p "$work/mx"
printf '%s\n' 'smtpd_sender_restrictions = reject_non_fqdn_sender' >"$work/mx/main.local.cf"
chmod 0755 "$work/mx"; chmod 0644 "$work/mx/main.local.cf"
# shellcheck disable=SC2046 # one option per line
podman run -d --name mx $(db_env) --ip "$mx_ip" -v "$work/mx:/etc/maia/mx" \
    -e MAIA_MX_HOSTNAME=mx.example.com -e MAIA_SCAN_HOST="$scan_ip" -e MAIA_MX_TRUSTED="$scan_ip" \
    -e MAIA_DELIVER_HOST=smtp.test -e MAIA_DELIVER_PORT=2525 localhost/maia-mx-pgsql >/dev/null
scan_up() { podman exec scan maia-scan-healthcheck >/dev/null 2>&1; }
mx_up() { nc -z -w 3 "$mx_ip" 25 >/dev/null 2>&1; }
if wait_until 300 scan_up && wait_until 60 mx_up; then
    ok "maia-scan and maia-mx are up, both on PostgreSQL"
else
    podman logs scan 2>&1 | tail -n 10 | show; podman logs mx 2>&1 | tail -n 10 | show
    fail "maia-scan or maia-mx did not come up"
fi
podman logs mx 2>&1 | grep '^maia' | show
[ "$(podman exec mx postmap -q example.com pgsql:/usr/local/etc/postfix/maia-relay-domains.cf 2>&1)" = 1 ] \
    && ok "maia-mx finds the domain in PostgreSQL (postmap -q, pgsql: lookup)" || fail "maia-mx's PostgreSQL lookup"
smtp() { timeout -k 5 300 python3 "$root/tests/send-mail.py" --protocol smtp --host "$mx_ip" --port 25 "$@"; }
for kind in clean spam virus; do
    case "$kind" in clean) subject="Maia PG clean test" ;; spam) subject="Maia PG GTUBE test" ;; *) subject="Maia PG EICAR test" ;; esac
    answer=$(smtp --to "$admin" --kind "$kind" --subject "$subject" --retries 10 2>&1)
    case "$answer" in
        "answer: 250"*) ok "the $kind message is accepted on port 25" ;;
        *) fail "the $kind message: $(echo "$answer" | tail -n 1)" ;;
    esac
done
answer=$(smtp --to someone@routed.example --subject "Maia PG routed test" --retries 10 2>&1)
case "$answer" in "answer: 250"*) ok "mail for the domain with its own Transport is accepted" ;; *) fail "routed: $answer" ;; esac
delivered() { sink_subject 'Maia PG clean test'; }
routed() { grep -F '"subject": "Maia PG routed test"' "$work/sink.log" | grep -q -F '"mode": "alt"'; }
caught() { [ "$(quarantined 'Maia PG GTUBE test' "'S','P'")" = 1 ] && [ "$(quarantined 'Maia PG EICAR test' "'V'")" = 1 ]; }
wait_until 120 delivered && ok "the clean message went through the filter and reached the final mail server" \
    || fail "the clean message was not delivered"
wait_until 120 routed && ok "the routed one reached its own destination (the Transport, read from PostgreSQL)" \
    || fail "the routed message did not reach its own destination"
if wait_until 120 caught; then
    ok "the spam and the virus are in the quarantine, in PostgreSQL"
else
    fail "quarantine: spam $(quarantined 'Maia PG GTUBE test' "'S','P'"), virus $(quarantined 'Maia PG EICAR test' "'V'") (1 and 1 expected)"
fi
if sink_subject 'Maia PG GTUBE test' || sink_subject 'Maia PG EICAR test'; then
    fail "the spam or the virus was delivered"
else
    ok "neither was delivered"
fi
podman logs mx 2>&1 | grep -E 'fatal:|panic:|pgsql' | head -n 5 | show
podman rm -f -v mx scan >/dev/null 2>&1

# --- 6 ------------------------------------------------------------------------------------
note "6. A maia-mx built for the other database"
out=$(timeout -k 5 60 podman run --rm -e MAIA_DB_TYPE=pgsql -e MAIA_DB_HOST=db -e MAIA_DB_PASSWORD=x \
    -e MAIA_MX_HOSTNAME=mx.example.com -e MAIA_DELIVER_HOST=mail.example.com localhost/maia-mx true 2>&1)
if echo "$out" | grep -q 'MAIA_DB_TYPE is pgsql, but this maia-mx was built for mysql: build it again'; then
    ok "one built for MySQL, given MAIA_DB_TYPE=pgsql, stops and says to build it again"
else
    echo "$out" | tail -n 3 | show
    fail "a MySQL maia-mx with MAIA_DB_TYPE=pgsql"
fi
out=$(timeout -k 5 60 podman run --rm -e MAIA_DB_TYPE=mysql -e MAIA_DB_HOST=db -e MAIA_DB_PASSWORD=x \
    -e MAIA_MX_HOSTNAME=mx.example.com -e MAIA_DELIVER_HOST=mail.example.com localhost/maia-mx-pgsql true 2>&1)
echo "$out" | grep -q 'MAIA_DB_TYPE is mysql, but this maia-mx was built for pgsql: build it again' \
    && ok "and the other way round" || { echo "$out" | tail -n 3 | show; fail "a PostgreSQL maia-mx with MAIA_DB_TYPE=mysql"; }

# --- 7 ------------------------------------------------------------------------------------
note "7. Docker Compose builds maia-mx for the .env's database"
mkdir -p "$work/compose"
cp "$root/compose.yaml" "$root/compose.freebsd.yaml" "$work/compose/"
printf '%s\n' COMPOSE_PROFILES=mx COMPOSE_FILE=compose.yaml:compose.freebsd.yaml \
    MAIA_DB_TYPE=pgsql MAIA_DB_PASSWORD=x >"$work/compose/.env"
built_for=$(cd "$work/compose" && timeout -k 10 60 podman compose config 2>/dev/null \
    | awk '/^  maia-mx:/ { s = 1 } s && /MAIA_DB_TYPE:/ { print $2; exit }')
[ "$built_for" = pgsql ] && ok "with MAIA_DB_TYPE=pgsql in .env, maia-mx's build is given MAIA_DB_TYPE=pgsql" \
    || fail "maia-mx's build argument under Compose: '$built_for'"

note "time"
printf '%s\n' "$times" | sed '/^$/d'
note "summary"
printf '%s\n' "$results" | sed '/^$/d'
echo
if [ "$failures" = 0 ]; then echo "Every check passed."; else echo "$failures check(s) failed."; fi
exit "$failures"
