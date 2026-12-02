#!/usr/bin/env bash
# tests/compose.sh
#
# The Compose files, used the way their instructions say, with the images
# named by DATABASE_IMAGE, MX_IMAGE, WEB_IMAGE, CRON_IMAGE and SCAN_IMAGE
# (defaults: maia-database:ci and so on).
#
#   1. Every settings file in examples/ selects the services it says it does.
#   2. compose.yaml as a complete installation on one host. The mail filter is
#      left out: its first start downloads ClamAV's signatures, and
#      tests/run.sh already exercises it.
#   3. Two Compose projects standing in for two hosts: database, web interface
#      and maintenance scripts in one, a mail server in the other, reaching
#      the database through its published port.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
export MAIA_DATABASE_IMAGE=${DATABASE_IMAGE:-maia-database:ci}
export MAIA_MX_IMAGE=${MX_IMAGE:-maia-mx:ci}
export MAIA_WEB_IMAGE=${WEB_IMAGE:-maia-web:ci}
export MAIA_CRON_IMAGE=${CRON_IMAGE:-maia-cron:ci}
export MAIA_SCAN_IMAGE=${SCAN_IMAGE:-maia-scan:ci}
failures=0

note() { printf '\n=== %s\n' "$*"; }
ok()   { printf 'ok   - %s\n' "$*"; }
fail() { printf 'FAIL - %s\n' "$*"; failures=$((failures + 1)); }

work=$(mktemp -d)
hosts=()
# make_host NAME SETTINGS: a folder laid out like a checkout of this project on
# one host, with SETTINGS as its .env. Prints the folder.
make_host() {
    local dir=$work/$1
    mkdir -p "$dir"
    cp "$root/compose.yaml" "$root/compose.multihost.yaml" "$dir/"
    cp "$2" "$dir/.env"
    echo "$dir"
}
# compose FOLDER ARGS...: Docker Compose, run in that folder as a user would.
compose() {
    local dir=$1
    shift
    ( cd "$dir" && docker compose "$@" )
}
cleanup() {
    local dir
    for dir in "${hosts[@]}"; do
        compose "$dir" down --volumes --remove-orphans >/dev/null 2>&1 || true
    done
    docker network rm maia-test-proxy >/dev/null 2>&1 || true
    # Docker made the tls folders as root; a container removes them.
    docker run --rm --entrypoint sh -v "$work:/work" "$MAIA_WEB_IMAGE" -c 'rm -rf /work/*/tls' >/dev/null 2>&1 || true
    rm -rf "$work" 2>/dev/null || true
}
trap cleanup EXIT

# banner HOST PORT: the first line a mail server says.
banner() {
    python3 -c 'import socket, sys
with socket.create_connection((sys.argv[1], int(sys.argv[2])), 5) as s:
    print(s.recv(200).decode("ascii", "replace").strip())' "$1" "$2" 2>/dev/null
}
# reachable HOST PORT
reachable() { python3 -c 'import socket, sys; socket.create_connection((sys.argv[1], int(sys.argv[2])), 3).close()' "$1" "$2" 2>/dev/null; }
wait_until() {
    local seconds=$1 waited=0
    shift
    until "$@"; do
        waited=$((waited + 2))
        if [ "$waited" -ge "$seconds" ]; then return 1; fi
        sleep 2
    done
}

# --- 1. the settings files -------------------------------------------------------
note "the settings files"
# services FILE: the services that file selects, sorted, on one line.
check_services() {
    local file=$1 want=$2 dir got
    dir=$(make_host "check-$(basename "$file")" "$root/$file")
    if ! compose "$dir" config --quiet; then
        fail "$file is not accepted by Docker Compose"
        return
    fi
    got=$(compose "$dir" config --services 2>/dev/null | sort | tr '\n' ' ' | sed 's/ $//')
    if [ "$got" = "$want" ]; then ok "$file selects: $got"; else fail "$file selects '$got', expected '$want'"; fi
}
check_services .env.example "maia-cron maia-database maia-mx maia-scan maia-web"
check_services examples/own-database-and-postfix.env "maia-cron maia-scan maia-web"
check_services examples/split-database-web-cron.env "maia-cron maia-database maia-web"
check_services examples/split-mx-scan.env "maia-mx maia-scan"
dir=$(make_host check-override "$root/.env.example")
cp "$root/examples/compose.override.yaml" "$dir/compose.override.yaml"
if compose "$dir" config --quiet; then
    ok "examples/compose.override.yaml is accepted"
else
    fail "examples/compose.override.yaml is not accepted by Docker Compose"
fi

# --- 2. everything on one host ---------------------------------------------------------
note "compose.yaml on one host"
one=$(make_host one "$root/.env.example")
hosts+=("$one")
sed -i -e 's/^COMPOSE_PROFILES=.*/COMPOSE_PROFILES=database,mx,web,cron/' "$one/.env"
# Port 25 of the test machine is left alone.
echo "MAIA_MX_LISTEN=127.0.0.1:2025" >>"$one/.env"

# A network shared with a reverse proxy, set up the way the README describes.
docker network rm maia-test-proxy >/dev/null 2>&1 || true
docker network create maia-test-proxy >/dev/null
cat >"$one/compose.override.yaml" <<'YAML'
services:
  maia-web:
    networks:
      - default
      - proxy

networks:
  proxy:
    external: true
    name: maia-test-proxy
YAML

# "up" waits for the database container to set itself up and report healthy.
if compose "$one" up --detach --no-build; then
    ok "docker compose up"
else
    fail "docker compose up"
    compose "$one" logs --no-color | tail -n 60
    exit 1
fi
compose "$one" logs --no-color maia-database | grep -e 'maia-database:' -e 'maia-db-init:' | sed 's/^/     /'
if grep -q 'schema loaded' <<<"$(compose "$one" logs --no-color maia-database)"; then
    ok "maia-database loaded the schema into its empty volume"
else
    fail "maia-database did not report loading the schema"
fi

base=http://127.0.0.1:8080
web_answers() { curl -fsS -o /dev/null "$base/maia/favicon.ico" 2>/dev/null; }
if wait_until 60 web_answers && grep -q 'id="loginform"' <<<"$(curl -fsS "$base/maia/login.php")"; then
    ok "the login page is served at $base/maia/"
else
    fail "no login page at $base/maia/login.php"
    compose "$one" logs --no-color maia-web | tail -n 30
fi

# A container on the proxy's network (a stand-in for the proxy) reaches the web
# interface by name, and is told to continue on https when it says the visitor
# came in on https.
from_proxy() {
    docker run --rm --network maia-test-proxy --entrypoint php "$MAIA_WEB_IMAGE" -r '
        $context = stream_context_create(["http" => ["header" => "X-Forwarded-Proto: https\r\n", "follow_location" => 0, "ignore_errors" => true]]);
        @file_get_contents("http://maia-web:80/maia", false, $context);
        foreach ($http_response_header ?? [] as $line) { echo $line, "\n"; }'
}
answer=$(from_proxy 2>&1) || true
if grep -q '^HTTP/[0-9.]* 30' <<<"$answer" && grep -qi '^Location: https://maia-web/maia/' <<<"$answer"; then
    ok "a reverse proxy on a shared network reaches http://maia-web:80, and redirects stay on https"
else
    fail "from the proxy network, http://maia-web:80/maia answered:"
    echo "$answer" | head -n 6
fi

if created=$(compose "$one" exec -T maia-web maia-create-admin admin@example.com 2>&1) \
        && grep -q '^  Password:  ' <<<"$created"; then
    ok "maia-create-admin"
else
    fail "maia-create-admin"
    echo "$created" | tail -n 10
fi

if compose "$one" exec -T maia-cron maia-cron-run stats-snapshot.pl; then
    ok "a maintenance script runs in maia-cron"
else
    fail "stats-snapshot.pl failed in maia-cron"
fi

mx_banner() { [ -n "$(banner 127.0.0.1 2025)" ]; }
if wait_until 60 mx_banner && [[ "$(banner 127.0.0.1 2025)" == "220 mx.example.com ESMTP"* ]]; then
    ok "the mail server answers on its published port: $(banner 127.0.0.1 2025)"
else
    fail "the mail server does not answer as mx.example.com: '$(banner 127.0.0.1 2025)'"
    compose "$one" logs --no-color maia-mx | tail -n 30
fi

# No certificate was given, so the mail server must not offer STARTTLS (and
# must not make up a certificate of its own).
starttls=$(python3 -c 'import smtplib, sys
with smtplib.SMTP(sys.argv[1], int(sys.argv[2]), timeout=10) as s:
    s.ehlo()
    print("offered" if s.has_extn("starttls") else "not offered")' 127.0.0.1 2025 2>&1) || true
if [ "$starttls" = "not offered" ]; then
    ok "without a certificate, STARTTLS is not offered"
else
    fail "without a certificate STARTTLS should not be offered; got: $starttls"
fi

# A domain added in Maia is a domain the mail server accepts mail for.
relay_lookup() { compose "$1" exec -T maia-mx postmap -q "$2" mysql:/etc/postfix/maia-relay-domains.cf 2>&1; }
before=$(relay_lookup "$one" example.com || true)
compose "$one" exec -T maia-cron maia-cron-run maiadbtool.pl --add-domain example.com || fail "maiadbtool.pl --add-domain"
after=$(relay_lookup "$one" example.com || true)
if [ -z "$before" ] && [ "$after" = 1 ]; then
    ok "the mail server accepts a domain once it is added in Maia"
else
    fail "domain lookup: before adding '$before', after adding '$after'"
fi

# Mail released from the quarantine goes back through the mail server's port
# 10025, which the web interface reaches over the private network and where it
# is trusted without any setting.
if check=$(compose "$one" exec -T maia-web maia-mail-check --send-rescue admin@example.com 2>&1); then
    ok "maia-web may hand released mail to maia-mx"
else
    fail "maia-mail-check --send-rescue in maia-web found problems:"
    echo "$check" | tail -n 15
fi

# Nothing but port 25 and the web interface is published.
published=$(docker ps --filter "label=com.docker.compose.project=maia" --format '{{.Ports}}' | tr ',' '\n' | grep -- '->' | sed 's/^ *//' | sort -u | tr '\n' ' ')
case "$published" in
    *3306* | *10024* | *10025*) fail "an internal port is published: $published" ;;
    *) ok "only these ports are published: $published" ;;
esac

# Taking everything down and up again (the volumes stay) must find the schema
# in place, leave it alone, and still know the administrator.
compose "$one" down >/dev/null 2>&1
if compose "$one" up --detach --no-build >/dev/null 2>&1 \
        && grep -q 'nothing to do' <<<"$(compose "$one" logs --no-color maia-database)" \
        && [ "$(compose "$one" exec -T maia-database mariadb --batch --skip-column-names maia \
                -e "SELECT COUNT(*) FROM maia_users WHERE user_level = 'S'")" = 1 ]; then
    ok "down and up again keeps the database"
else
    fail "after down and up the database is not as it was"
    compose "$one" logs --no-color maia-database | tail -n 15
fi
compose "$one" ps --all
compose "$one" down --volumes --remove-orphans >/dev/null 2>&1

# --- 3. two projects standing in for two hosts ------------------------------------------
# Both run on this machine, each with a private network of its own, and reach
# each other only through ports published on this machine's address. (What
# this cannot show is how the two would see each other's addresses across a
# real network; tests/run.sh checks the trust lists by address instead.)
note "two hosts: database, web and cron on one; a mail server on the other"
address=$(ip -4 route get 192.0.2.1 | sed -n 's/.* src \([0-9.]*\).*/\1/p')
echo "this machine's address: $address"

a=$(make_host host-a "$root/examples/split-database-web-cron.env")
hosts+=("$a")
sed -i -e "s/^MAIA_INTERNAL_ADDRESS=.*/MAIA_INTERNAL_ADDRESS=$address/" \
       -e "s/^MAIA_TRUSTED_HOSTS=.*/MAIA_TRUSTED_HOSTS=$address/" "$a/.env"
# Two real hosts would both be called "maia"; on one machine they need names.
echo "COMPOSE_PROJECT_NAME=maia-a" >>"$a/.env"

b=$(make_host host-b "$root/examples/split-mx-scan.env")
hosts+=("$b")
sed -i -e "s/^MAIA_INTERNAL_ADDRESS=.*/MAIA_INTERNAL_ADDRESS=$address/" \
       -e "s/^MAIA_TRUSTED_HOSTS=.*/MAIA_TRUSTED_HOSTS=$address/" \
       -e "s/^MAIA_DB_HOST=.*/MAIA_DB_HOST=$address/" \
       -e 's/^COMPOSE_PROFILES=.*/COMPOSE_PROFILES=mx/' "$b/.env"
{
    echo "COMPOSE_PROJECT_NAME=maia-b"
    echo "MAIA_NETWORK_SUBNET=10.25.26.0/24"
    echo "MAIA_MX_LISTEN=127.0.0.1:2025"
} >>"$b/.env"

if compose "$a" up --detach --no-build && compose "$b" up --detach --no-build; then
    ok "both projects start; the mail server does not wait for a database of its own"
else
    fail "the two projects did not start"
    compose "$a" logs --no-color | tail -n 30
    compose "$b" logs --no-color | tail -n 30
fi
echo "host a runs: $(compose "$a" ps --services | sort | tr '\n' ' ')"
echo "host b runs: $(compose "$b" ps --services | sort | tr '\n' ' ')"
if [ "$(compose "$b" ps --services | sort | tr '\n' ' ')" = "maia-mx " ]; then
    ok "host b runs the mail server and nothing else"
else
    fail "host b should run only maia-mx"
fi

if reachable "$address" 3306; then ok "the database is published on $address:3306"; else fail "the database is not reachable on $address:3306"; fi
if reachable 127.0.0.1 3306; then fail "the database is also published on 127.0.0.1"; else ok "and on no other address"; fi

compose "$a" exec -T maia-cron maia-cron-run maiadbtool.pl --add-domain example.com || fail "maiadbtool.pl --add-domain"
found=$(relay_lookup "$b" example.com || true)
if [ "$found" = 1 ]; then
    ok "the mail server on host b finds the domain in the database on host a"
else
    fail "the mail server on host b could not look up the domain: '$found'"
    compose "$b" logs --no-color maia-mx | tail -n 20
fi

reinject_banner() { [[ "$(banner "$address" 10025)" == 220* ]]; }
if wait_until 30 reinject_banner; then
    ok "port 10025 is published on $address and lets this trusted host in"
else
    fail "port 10025 on $address answered: '$(banner "$address" 10025)'"
fi

note "result for the Compose files"
if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed"
    exit 1
fi
echo "all checks passed"
