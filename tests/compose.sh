#!/usr/bin/env bash
# tests/compose.sh
#
# The Compose files, used the way their instructions say, with the images
# named by DATABASE_IMAGE, MX_IMAGE, WEB_IMAGE, CRON_IMAGE and SCAN_IMAGE
# (defaults: maia-database:ci and so on).
#
#   1. .env.example, and the .env files maia-setup writes for each layout,
#      select the services they should.
#   2. compose.yaml as a complete installation on one host, started with
#      .env.example as it is. The folder for your own files (/opt/maia; a
#      temporary folder here) is filled on first start, a file in it is never
#      replaced, and edited files take effect after a restart. The mail filter
#      is left out: its first start downloads ClamAV's signatures, and
#      tests/run.sh already exercises it.
#   3. Two Compose projects standing in for two hosts: database, web interface
#      and maintenance scripts in one, a mail server in the other, reaching
#      the database through its published port. Both are set up by maia-setup.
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
# Where maia-setup looks for and keeps .env when it is told no folder: never
# this machine's real /opt/maia.
export MAIA_SETUP_DEFAULT_DIR=$work/default-folder
# make_host NAME [SETTINGS]: a folder laid out like a checkout of this project
# on one host, with SETTINGS as its .env, or with none yet. Each "host" gets a
# folder of its own in place of /opt/maia. Prints the folder.
make_host() {
    local dir=$work/$1
    mkdir -p "$dir"
    cp "$root/compose.yaml" "$root/compose.multihost.yaml" "$root/compose.freebsd.yaml" "$dir/"
    if [ -n "${2:-}" ]; then
        cp "$2" "$dir/.env"
        printf '\nMAIA_DIR=%s\n' "$dir/opt-maia" >>"$dir/.env"
    fi
    echo "$dir"
}
# setup_host FOLDER ANSWERS...: maia-setup writes that host's .env, unasked.
setup_host() {
    local dir=$1
    shift
    "$root/maia-setup" --yes --no-up --dir "$dir" MAIA_DIR="$dir/opt-maia" "$@"
}
# compose FOLDER ARGS...: Docker Compose, run in that folder as a user would.
compose() {
    local dir=$1
    shift
    ( cd "$dir" && docker compose "$@" )
}
# The firewall rules the test adds to DOCKER-USER, and the two network
# namespaces it probes from.
as_root() { if [ "$(id -u)" = 0 ]; then "$@"; else sudo -n "$@"; fi; }
firewall_address=""
firewall_off() {
    [ -n "$firewall_address" ] || return 0
    local rules rule
    rules=$(as_root iptables -S DOCKER-USER 2>/dev/null \
        | grep -E -- "--ctorigdst ${firewall_address//./\\.}(/32)? " | sed 's/^-A /-D /') || true
    while read -r rule; do
        # shellcheck disable=SC2086
        [ -z "$rule" ] || as_root iptables $rule || true
    done <<<"$rules"
}
cleanup() {
    local dir
    firewall_off
    as_root ip netns del maia-fw-allowed >/dev/null 2>&1 || true
    as_root ip netns del maia-fw-other >/dev/null 2>&1 || true
    for dir in "${hosts[@]}"; do
        compose "$dir" down --volumes --remove-orphans >/dev/null 2>&1 || true
    done
    docker network rm maia-test-proxy >/dev/null 2>&1 || true
    # Docker and the containers made these folders as root; a container
    # removes them.
    docker run --rm --entrypoint sh -v "$work:/work" "$MAIA_WEB_IMAGE" -c 'rm -rf /work/*/opt-maia' >/dev/null 2>&1 || true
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
# check_services FOLDER TEXT WANT: the services that folder's .env selects.
check_services() {
    local dir=$1 text=$2 want=$3 got
    if ! compose "$dir" config --quiet; then
        fail "$text: the .env is not accepted by Docker Compose"
        return
    fi
    got=$(compose "$dir" config --services 2>/dev/null | sort | tr '\n' ' ' | sed 's/ $//')
    if [ "$got" = "$want" ]; then ok "$text selects: $got"; else fail "$text selects '$got', expected '$want'"; fi
}
check_services "$(make_host check-example "$root/.env.example")" ".env.example" \
    "maia-cron maia-database maia-mx maia-scan maia-web"

# The web interface's HTTPS port: open for a new installation, whether set up
# from .env.example or by maia-setup; from this host only for an .env that
# says nothing about it, as every .env from before this port existed.
https_binding() { compose "$1" --profile '*' config --format json | python3 -c '
import json, sys
ports = json.load(sys.stdin)["services"]["maia-web"]["ports"]
print(" ".join("%s:%s" % (p.get("host_ip", "any"), p["published"]) for p in ports if p["target"] == 443))'; }
dir=$(make_host check-https-example "$root/.env.example")
got=$(https_binding "$dir")
if [ "$got" = "0.0.0.0:6141" ]; then ok ".env.example opens the web interface's HTTPS port 6141"; else fail ".env.example: HTTPS port is '$got'"; fi
dir=$(make_host check-https-old "$root/.env.example")
sed -i --follow-symlinks -e '/^MAIA_WEB_HTTPS_LISTEN=/d' "$dir/.env"
got=$(https_binding "$dir")
if [ "$got" = "127.0.0.1:6141" ]; then
    ok "an .env without MAIA_WEB_HTTPS_LISTEN keeps that port to this host: an update opens nothing"
else
    fail "an .env without MAIA_WEB_HTTPS_LISTEN: HTTPS port is '$got'"
fi
setup_host "$dir" >/dev/null 2>&1 || fail "maia-setup on an .env from before the HTTPS port"
got=$(https_binding "$dir")
if [ "$got" = "127.0.0.1:6141" ] && grep -q -x 'MAIA_WEB_HTTPS_LISTEN=127.0.0.1:6141' "$dir/.env"; then
    ok "maia-setup, run on such an installation, leaves it closed and writes that down"
else
    fail "maia-setup on an older .env: HTTPS port is '$got'"
fi
# Every container's log is limited.
got=$(compose "$dir" --profile '*' config --format json | python3 -c '
import json, sys
services = json.load(sys.stdin)["services"]
print(len(services), " ".join(sorted({json.dumps(s.get("logging"), sort_keys=True) for s in services.values()})))')
if [ "$got" = '5 {"driver": "json-file", "options": {"max-file": "3", "max-size": "100m"}}' ]; then
    ok "all five containers keep at most three log files of 100 MB"
else
    fail "log limits: $got"
fi

# A fresh checkout has no .env. Docker Compose then refuses every command,
# and the refusal has to say what to do.
dir=$(make_host check-fresh)
if answer=$(compose "$dir" build 2>&1); then
    fail "docker compose build went ahead without a .env"
elif grep -q 'run ./maia-setup' <<<"$answer"; then
    ok "without a .env, Docker Compose says to run ./maia-setup"
else
    fail "without a .env, Docker Compose said: $(tail -n 2 <<<"$answer")"
fi

# The layouts maia-setup offers, each from the answers it cannot do without.
dir=$(make_host check-all)
MAIA_SETUP_HOST_MEMORY_MB=8192 setup_host "$dir" MAIA_MX_HOSTNAME=mx.example.com MAIA_BASE_URL=https://mailcp.example.com/maia >/dev/null 2>&1 \
    || fail "maia-setup for everything on one host"
check_services "$dir" "maia-setup, everything on one host," "maia-cron maia-database maia-mx maia-scan maia-web"
got=$(https_binding "$dir")
if [ "$got" = "0.0.0.0:6141" ]; then ok "maia-setup opens the HTTPS port 6141 for a new installation"; else fail "maia-setup, new installation: HTTPS port is '$got'"; fi
# For a host with 8 GB the tool proposes a ceiling of 5700M for the filter.
if grep -q 'mem_limit: "5976883200"' <<<"$(compose "$dir" config 2>/dev/null)"; then
    ok "and the filter's container gets the memory ceiling maia-setup wrote"
else
    fail "the filter's memory ceiling from maia-setup did not reach the Compose configuration"
fi

dir=$(make_host check-own)
setup_host "$dir" COMPOSE_PROFILES=scan,web,cron MAIA_DB_TYPE=pgsql MAIA_DB_HOST=db.example.com MAIA_DB_PASSWORD=secret \
    MAIA_MAIL_DOMAIN=example.com MAIA_BASE_URL=https://mailcp.example.com/maia MAIA_IMAP_HOST=ssl://mail.example.com \
    MAIA_SMTP_HOST=mail.example.com MAIA_INTERNAL_ADDRESS=127.0.0.1 >/dev/null 2>&1 \
    || fail "maia-setup for a host without database and mail server"
check_services "$dir" "maia-setup, told to leave out the database and the mail server," "maia-cron maia-scan maia-web"
if grep -q 'published: "10024"' <<<"$(compose "$dir" config 2>/dev/null)"; then
    ok "and publishes the filter's port for mail servers elsewhere"
else
    fail "the filter's port 10024 is not published for mail servers elsewhere"
fi

dir=$(make_host check-mail)
setup_host "$dir" COMPOSE_PROFILES=mx,scan MAIA_DB_HOST=10.0.0.1 MAIA_DB_PASSWORD=secret MAIA_MX_HOSTNAME=mx1.example.com \
    MAIA_INTERNAL_ADDRESS=10.0.0.2 "MAIA_TRUSTED_HOSTS=10.0.0.1 10.0.0.3" >/dev/null 2>&1 \
    || fail "maia-setup for a mail host"
check_services "$dir" "maia-setup, a mail server and filter of several," "maia-mx maia-scan"

# maia-setup reads .env as Docker Compose does, and what it writes means the
# same: every setting has the value it had, however its line was written.
dir=$(make_host check-same)
mkdir -p "$dir/opt-maia"
cat >"$dir/opt-maia/.env" <<'ENV'
# Written by maia-setup.
COMPOSE_PROFILES=web,cron
MAIA_DB_TYPE=pgsql
export MAIA_DB_HOST=sql1.example.com
MAIA_DB_NAME: maiadb
MAIA_DB_USER = "maia"
MAIA_DB_PASSWORD=pa$$word#1 # as on sql1
MAIA_MAIL_DOMAIN=example.com
MAIA_BASE_URL="https://mailcp.${MAIA_MAIL_DOMAIN}"
MAIA_URL_PATH=/
MAIA_AUTH_METHOD=imap
MAIA_IMAP_HOST=ssl://imap.${NOT_SET:-example.org}
MAIA_ADDRESS_REWRITING_TYPE=4
MAIA_SMTP_HOST=smtp.example.com
MAIA_SMTP_SECURITY=ssl
MAIA_SMTP_PORT=4650
MY_NAME=joe
MAIA_SMTP_USER="${MY_NAME}\$x"
MAIA_SMTP_PASSWORD="it's \"5\" \\ and $$6"
MAIA_ADMIN_EMAIL='postmaster@example.com'
MAIA_WEB_HTTPS_LISTEN=127.0.0.1:7443
TZ=Europe/Berlin
MY_LINES="one
two"
MY-OWN.x=3
ENV
ln -s "$dir/opt-maia/.env" "$dir/.env"
values() { compose "$dir" config --environment 2>&1 | grep -e '^MAIA_' -e '^MY' -e '^two' -e '^TZ=' | grep -v '^MAIA_DIR=' | LC_ALL=C sort; }
before=$(values)
# Once as it is, and once with every line written anew: an answer that comes
# from the command line does not keep its old line.
setup_host "$dir" --database-in-use >/dev/null 2>&1 || fail "maia-setup over an .env written by hand"
after=$(values)
if grep -q '^MAIA_DB_PASSWORD=pa$word#1$' <<<"$before" && [ "$before" = "$after" ]; then
    ok "Docker Compose reads the same from .env after maia-setup as before it"
else
    fail "what Docker Compose reads from .env has changed: $(diff <(echo "$before") <(echo "$after"))"
fi
setup_host "$dir" --database-in-use 'MAIA_DB_PASSWORD=pa$word#1' MAIA_BASE_URL=https://mailcp.example.com MAIA_IMAP_HOST=ssl://imap.example.org \
    'MAIA_SMTP_USER=joe$x' "MAIA_SMTP_PASSWORD=it's \"5\" \\ and \$6" >/dev/null 2>&1 || fail "maia-setup with the same values given anew"
after=$(values)
if [ "$before" = "$after" ]; then
    ok "and the same again from the lines maia-setup writes itself, \$, quotes and backslash included"
else
    fail "maia-setup's own lines read differently: $(diff <(echo "$before") <(echo "$after"))"
fi

# Resolvers of your own: maia-setup's compose.dns.yaml, named in COMPOSE_FILE
# by its full path, gives both containers the same "dns:" list.
dir=$(make_host check-dns)
setup_host "$dir" COMPOSE_PROFILES=database,mx,scan,web,cron MAIA_MX_HOSTNAME=mx1.example.com \
    MAIA_DELIVER_HOST=mail.example.com MAIA_BASE_URL=https://mailcp.example.com/maia \
    "MAIA_DNS_RESOLVERS=192.0.2.53 192.0.2.54" >/dev/null 2>&1 || fail "maia-setup with resolvers named"
check_services "$dir" "maia-setup with resolvers named," "maia-cron maia-database maia-mx maia-scan maia-web"
got=$(compose "$dir" config --format json 2>/dev/null | python3 -c '
import json, sys
services = json.load(sys.stdin)["services"]
print(" ".join(name + "=" + ",".join(services[name].get("dns") or []) for name in sorted(services)))')
if [ "$got" = "maia-cron= maia-database= maia-mx=192.0.2.53,192.0.2.54 maia-scan=192.0.2.53,192.0.2.54 maia-web=" ]; then
    ok "Docker Compose gives the named resolvers to maia-scan and maia-mx, and to no other container"
else
    fail "dns: in Docker Compose's configuration: $got"
fi

# The same on FreeBSD (MAIA_SETUP_OS stands in for it): COMPOSE_FILE names
# compose.freebsd.yaml and no compose.dns.yaml. There the filter and the mail
# server read MAIA_DNS_RESOLVERS from .env themselves (maia-mx through dnsmasq
# of its own, which keeps the other containers' names); a compose.dns.yaml an
# earlier maia-setup wrote is taken away.
dir=$(make_host check-dns-freebsd)
mkdir -p "$dir/opt-maia"
printf '%s\n' '# Written by maia-setup from MAIA_DNS_RESOLVERS in .env; it is replaced at' 'services: {}' \
    >"$dir/opt-maia/compose.dns.yaml"
if out=$(MAIA_SETUP_OS=FreeBSD setup_host "$dir" COMPOSE_PROFILES=database,mx,scan,web,cron MAIA_MX_HOSTNAME=mx1.example.com \
        MAIA_DELIVER_HOST=mail.example.com MAIA_BASE_URL=https://mailcp.example.com/maia \
        "MAIA_DNS_RESOLVERS=192.0.2.53 192.0.2.54" 2>&1); then
    if echo "$out" | grep -q "cd $dir && podman compose up -d --build"; then
        ok "on FreeBSD, maia-setup tells you to start Maia with podman compose"
    else
        fail "on FreeBSD, maia-setup does not say podman compose"
    fi
    if [ ! -e "$dir/opt-maia/compose.dns.yaml" ] && echo "$out" | grep -q 'read the resolvers from .env'; then
        ok "on FreeBSD, an earlier compose.dns.yaml is taken away, and maia-setup says why"
    else
        fail "on FreeBSD, compose.dns.yaml is still there, or maia-setup does not say why it went"
    fi
else
    echo "$out" | tail -n 5 | sed 's/^/     /'
    fail "maia-setup for FreeBSD with resolvers named"
fi
if grep -q -x "COMPOSE_FILE=compose.yaml:compose.freebsd.yaml" "$dir/.env"; then
    ok "on FreeBSD, COMPOSE_FILE names compose.freebsd.yaml, and no compose.dns.yaml"
else
    fail "on FreeBSD, COMPOSE_FILE is: $(grep '^COMPOSE_FILE=' "$dir/.env")"
fi
got=$(compose "$dir" config --format json 2>/dev/null | python3 -c '
import json, sys
services = json.load(sys.stdin)["services"]
out = []
for name in sorted(services):
    s = services[name]
    env = s.get("environment") or {}
    address = ((s.get("networks") or {}).get("default") or {}).get("ipv4_address") or ""
    out.append("%s=%s;%s;%s" % (name, ",".join(s.get("dns") or []), address,
                                s.get("build", {}).get("dockerfile", "")))
    if name in ("maia-mx", "maia-scan"):
        out.append("%s-env=%s;%s" % (name, env.get("MAIA_DNS_RESOLVERS"), env.get("MAIA_DB_HOST")))
print(" ".join(out))')
want="maia-cron=;;Containerfile.freebsd maia-database=;;Containerfile.freebsd maia-mx=;;Containerfile.freebsd maia-mx-env=192.0.2.53 192.0.2.54;maia-database maia-scan=;;Containerfile.freebsd maia-scan-env=192.0.2.53 192.0.2.54;maia-database maia-web=;;Containerfile.freebsd"
if [ "$got" = "$want" ]; then
    ok "on FreeBSD no container is given dns: or a fixed address; the filter and the mail server have MAIA_DNS_RESOLVERS; every image is built from Containerfile.freebsd"
else
    fail "on FreeBSD, Docker Compose's configuration: $got"
fi

# The package mirror for the FreeBSD images: MAIA_FREEBSD_PKG_MIRROR in .env
# reaches the build of every image, beside maia-mx's MAIA_DB_TYPE; without
# it, each is built with it empty (pkg.FreeBSD.org).
mirror_args() { compose "$1" config --format json 2>/dev/null | python3 -c '
import json, sys
services = json.load(sys.stdin)["services"]
print(" ".join("%s=%s" % (n, (services[n].get("build", {}).get("args") or {}).get("MAIA_FREEBSD_PKG_MIRROR"))
               for n in sorted(services)))'; }
got_empty=$(mirror_args "$dir")
echo "MAIA_FREEBSD_PKG_MIRROR=pkg0.your.freebsd.org" >>"$dir/.env"
got_set=$(mirror_args "$dir")
mx_db=$(compose "$dir" config --format json 2>/dev/null | python3 -c '
import json, sys; print(json.load(sys.stdin)["services"]["maia-mx"]["build"]["args"].get("MAIA_DB_TYPE"))')
names="maia-cron maia-database maia-mx maia-scan maia-web"
want_empty=$(for n in $names; do printf '%s= ' "$n"; done | sed 's/ $//')
want_set=$(for n in $names; do printf '%s=pkg0.your.freebsd.org ' "$n"; done | sed 's/ $//')
if [ "$got_empty" = "$want_empty" ] && [ "$got_set" = "$want_set" ] && [ "$mx_db" = mysql ]; then
    ok "on FreeBSD, MAIA_FREEBSD_PKG_MIRROR in .env reaches the build of every image, and maia-mx keeps MAIA_DB_TYPE"
else
    fail "on FreeBSD, the package mirror in the builds: without it '$got_empty', with it '$got_set', maia-mx's MAIA_DB_TYPE '$mx_db'"
fi

dir=$(make_host check-override "$root/.env.example")
cp "$root/examples/compose.override.yaml" "$dir/compose.override.yaml"
if compose "$dir" config --quiet; then
    ok "examples/compose.override.yaml is accepted"
else
    fail "examples/compose.override.yaml is not accepted by Docker Compose"
fi

# Where Maia's source comes from. .env.example shows the Dockerfile's own
# values, commented out, and Docker Compose hands MAIA_REPO and MAIA_REF to
# the build only when .env has them.
for name in MAIA_REPO MAIA_REF; do
    in_dockerfile=$(sed -n "s/^ARG $name=//p" "$root/Dockerfile" | head -n 1)
    in_example=$(sed -n "s/^#$name=//p" "$root/.env.example" | head -n 1)
    if [ -n "$in_dockerfile" ] && [ "$in_dockerfile" = "$in_example" ]; then
        ok ".env.example shows the Dockerfile's $name"
    else
        fail ".env.example shows $name as '$in_example', the Dockerfile has '$in_dockerfile'"
    fi
done
build_args() { compose "$1" --profile '*' config --format json | python3 -c '
import json, sys
services = json.load(sys.stdin)["services"]
seen = sorted({json.dumps(s.get("build", {}).get("args") or {}, sort_keys=True) for s in services.values()})
print(len(services), " ".join(seen))'; }
dir=$(make_host check-source-default "$root/.env.example")
got=$(build_args "$dir")
if [ "$got" = "5 {}" ]; then
    ok "without MAIA_REPO and MAIA_REF in .env, no image is given a source of its own"
else
    fail "without MAIA_REPO and MAIA_REF in .env the builds are given: $got"
fi
dir=$(make_host check-source-fork "$root/.env.example")
printf 'MAIA_REPO=https://example.invalid/fork\nMAIA_REF=0123abc\n' >>"$dir/.env"
got=$(build_args "$dir")
if [ "$got" = '5 {"MAIA_REF": "0123abc", "MAIA_REPO": "https://example.invalid/fork"}' ]; then
    ok "MAIA_REPO and MAIA_REF in .env reach the build of every image"
else
    fail "MAIA_REPO and MAIA_REF in .env give the builds: $got"
fi
dir=$(make_host check-source-kept)
setup_host "$dir" MAIA_MX_HOSTNAME=mx.example.com MAIA_BASE_URL=https://mailcp.example.com/maia >/dev/null 2>&1 \
    || fail "maia-setup for a host built from a fork"
printf 'MAIA_REPO=https://example.invalid/fork\nMAIA_REF=0123abc\n' >>"$dir/.env"
# Run again with a changed answer, so that .env is written anew.
setup_host "$dir" MAIA_MX_HOSTNAME=mx2.example.com >/dev/null 2>&1 || fail "maia-setup run again on that host"
if grep -q -x 'MAIA_MX_HOSTNAME=mx2.example.com' "$dir/.env" && grep -q -x 'MAIA_REPO=https://example.invalid/fork' "$dir/.env" && grep -q -x 'MAIA_REF=0123abc' "$dir/.env"; then
    ok "maia-setup, run again, keeps MAIA_REPO and MAIA_REF"
else
    fail "maia-setup, run again, drops MAIA_REPO or MAIA_REF from .env"
fi

# --- 2. everything on one host ---------------------------------------------------------
note "compose.yaml on one host"
one=$(make_host one "$root/.env.example")
hosts+=("$one")
sed -i --follow-symlinks -e 's/^COMPOSE_PROFILES=.*/COMPOSE_PROFILES=database,mx,web,cron/' \
    -e "s/^MAIA_DB_PASSWORD=.*/MAIA_DB_PASSWORD=test-$RANDOM$RANDOM$RANDOM/" "$one/.env"
# Port 25 of the test machine is left alone.
echo "MAIA_MX_LISTEN=127.0.0.1:2025" >>"$one/.env"

# A network shared with a reverse proxy, set up the way docs/production.md describes.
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

# The same page over HTTPS on port 6141, which .env.example opens, with a
# certificate kept in the web folder.
tls_page() { curl -ksS "https://$1:6141/maia/login.php" 2>/dev/null; }
if grep -q 'id="loginform"' <<<"$(tls_page 127.0.0.1)"; then
    ok "the login page is also served at https://127.0.0.1:6141/maia/, by maia-web itself"
else
    fail "no login page at https://127.0.0.1:6141/maia/login.php"
    compose "$one" logs --no-color maia-web | grep -i -e https -e certificate | tail -n 8
fi
outside=$(ip -4 route get 192.0.2.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n 1)
if [ -n "$outside" ] && grep -q 'id="loginform"' <<<"$(tls_page "$outside")"; then
    ok "and on this host's own address ($outside), as for a visitor from elsewhere"
else
    fail "port 6141 does not answer on this host's address '$outside'"
fi
if [ -s "$one/opt-maia/web/self-signed.pem" ] && grep -q "new file $one/opt-maia/web/self-signed.pem" <<<"$(compose "$one" logs --no-color maia-web)"; then
    ok "its self-signed certificate is in the web folder, and the log names it by its path on the host"
else
    fail "no self-signed certificate in $one/opt-maia/web"
    ls -la "$one/opt-maia/web" 2>&1 | head
fi
got=$(docker inspect -f '{{.HostConfig.LogConfig.Type}} {{index .HostConfig.LogConfig.Config "max-size"}} {{index .HostConfig.LogConfig.Config "max-file"}}' "$(compose "$one" ps -q maia-web)" 2>&1)
if [ "$got" = "json-file 100m 3" ]; then
    ok "the running container's log is limited to three files of 100 MB"
else
    fail "the running maia-web container's log settings: $got"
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

# --- the folder for your own files -----------------------------------------------
# The first start found the folder empty and must have filled it: the stock
# templates, the stock schedule, and a starter file for everything else.
maia_dir=$one/opt-maia
want="cron/crontab cron/maia.local.conf mx/main.local.cf mx/master.local.cf spamassassin/local.cf templates/digest.tpl templates/newuser.tpl templates/reminder.tpl web/config.local.php web/php.ini web/self-signed.key web/self-signed.pem"
# (digest-text.tpl, the digest's plain-text part, is there or not depending on
# the Maia source the images were built from; run.sh tests the digest itself.)
got=$(cd "$maia_dir" 2>/dev/null && find . -type f | sed 's|^\./||' | grep -v -x 'templates/digest-text.tpl' | sort | tr '\n' ' ' | sed 's/ $//') || true
if [ "$got" = "$want" ] && [ -d "$maia_dir/tls" ] && [ -z "$(ls -A "$maia_dir/tls")" ]; then
    ok "the first start filled the folder for your own files, and left tls empty"
else
    fail "the folder for your own files holds '$got', expected '$want' and an empty tls"
fi
all_logs=$(compose "$one" logs --no-color 2>&1)
if grep -q "maia: new file $maia_dir/web/php.ini" <<<"$all_logs"; then
    ok "the log names each new file by its path on the host"
else
    fail "the log does not mention $maia_dir/web/php.ini as a new file"
fi
if grep 'maia: using your' <<<"$all_logs"; then
    fail "untouched starter files are reported as your settings (above)"
else
    ok "untouched starter files change nothing and are not reported as settings"
fi
# headers URL: the response headers, read whole before anything looks at them.
headers() { curl -fsS -o /dev/null -D - "$1" 2>/dev/null || true; }
if grep -qi '^X-Powered-By:' <<<"$(headers "$base/maia/login.php")"; then
    fail "PHP announces itself before any php.ini of yours says so"
fi

# .env.example logs people in through IMAP, so there is no Maia password to
# create: the tool has to say how the first administrator comes about.
answer=$(compose "$one" exec -T maia-web maia-create-admin admin@example.com 2>&1) || true
if grep -q 'login.php?super=register' <<<"$answer"; then
    ok "with IMAP logins, maia-create-admin points to login.php?super=register"
else
    fail "with IMAP logins, maia-create-admin said:"
    echo "$answer" | tail -n 5
fi

# The rest of this test needs an administrator and has no IMAP server to ask,
# so it continues with Maia's own passwords.
sed -i --follow-symlinks -e 's/^MAIA_AUTH_METHOD=.*/MAIA_AUTH_METHOD=internal/' "$one/.env"
if compose "$one" up --detach --no-build >/dev/null 2>&1 && wait_until 60 web_answers; then
    ok "a changed .env is taken up by docker compose up"
else
    fail "docker compose up after changing .env"
    compose "$one" logs --no-color --tail 30
fi

if created=$(compose "$one" exec -T maia-web maia-create-admin admin@example.com 2>&1) \
        && grep -q '^  Password:  ' <<<"$created"; then
    ok "maia-create-admin"
else
    fail "maia-create-admin"
    echo "$created" | tail -n 10
fi

# --- maia-setup --check ------------------------------------------------------------
# On this host as it is: no filter, and a mail server to deliver to that does
# not exist, so those two are problems. The checkout's folders are linked in,
# as a host has them beside compose.yaml.
for f in common cron database mx perl web Dockerfile Containerfile.freebsd; do ln -s "$root/$f" "$one/$f"; done
chmod 0600 "$one/.env"
# look [OPTION...]: runs it; its report without its line breaks is in $looked, its status in $look_status.
look() {
    look_status=0
    looked=$("$root/maia-setup" --check "$@" --dir "$one" 2>&1 </dev/null) || look_status=$?
    looked_at=$looked
    looked=$(sed 's/^ *//' <<<"$looked" | tr -s ' \n' ' ')
}
# saw TEXT PATTERN...: the report has each of them (one that begins with !: not).
saw() {
    local text=$1 pattern
    shift
    for pattern in "$@"; do
        case "$pattern" in
            !*) if grep -q -e "${pattern#!}" <<<"$looked"; then fail "$text: the report has '${pattern#!}'"; sed 's/^/     /' <<<"$looked_at"; return; fi ;;
            *) if ! grep -q -e "$pattern" <<<"$looked"; then fail "$text: the report lacks '$pattern'"; sed 's/^/     /' <<<"$looked_at"; return; fi ;;
        esac
    done
    ok "$text"
}
# (The mail server and the web interface were started again just now.)
both_healthy() {
    local service
    for service in maia-mx maia-web; do
        [ "$(docker inspect -f '{{.State.Health.Status}}' "$(compose "$one" ps -q "$service")" 2>/dev/null)" = healthy ] || return 1
    done
}
wait_until 120 both_healthy || fail "maia-mx and maia-web are not healthy"
# What is in the quarantine past its time, and the three messages of --mail, are
# for Maia's own maia-check.pl to say. The source this checkout names has it; one
# that was given to the run may not, and --check then leaves both out.
from_maia=('the quarantine has nothing that is past its')
if [ "${MAIA_TESTS_STRICT:-1}" != 1 ] && ! compose "$one" exec -T maia-cron test -s /usr/local/lib/maia/maia-check.pl; then
    from_maia=()
    # (In these words for the summary of einheit.yml.)
    echo "left out, because this Maia source lacks what they test:"
    echo "  - maia-setup --check: mail past its time in the quarantine, and the messages of --mail (there is no maia-check.pl)"
fi
look
if [ "$look_status" = 2 ]; then ok "maia-setup --check ends with 2 where something does not work"; else fail "maia-setup --check ended with $look_status"; fi
saw "it finds the containers, the database, the login page and the schedule as they should be" \
    'maia-database runs and is healthy' 'maia-web runs and is healthy' 'ok maia-cron runs' 'it answers: MariaDB' 'its layout is this version' \
    'the login page answers at /maia' "the schedule has all of Maia's jobs, and is in use as it is now" "the mail templates are Maia's current ones" \
    "${from_maia[@]}" 'mail that comes in goes to the filter, \[maia-scan\]:10024' 'ok Postfix answers at 127.0.0.1:25' 'no mail waits in the queue'
saw "it says that the filter and the mail server to deliver to do not answer" \
    'problem the filter does not answer at maia-scan:10024' 'problem the mail server that filtered mail goes to does not answer'
# A run that was given another Maia source (MAIA_SOURCE, in build.yml: every
# pull request of Maia's own repository) has images that are not of the source
# this checkout names, and the report rightly says so.
not_so=('!going by the old values' '!built before the last change' '!older than this check' '!could not be checked' '!has changed since' '!have changed since'
    '!spamassassin/local.cf' '!on the line above')
[ -n "${MAIA_SOURCE:-}" ] || not_so+=('!another Maia source')
saw "and nothing that is not so: these images are of this checkout, and were started with this .env" "${not_so[@]}"

# --mail, for an address that is not this Maia's: refused, as from outside.
look --mail=joe@elsewhere.example
if [ "${#from_maia[@]}" -gt 0 ]; then
    saw "--check --mail sends its messages to the mail server, and says why it does not take them" \
        'three messages are sent to joe@elsewhere.example' 'problem the clean message was not taken at port 25: .*Relay access denied' \
        'this host has to take mail for that address'
else
    saw "--check --mail says that it cannot send its messages with this Maia source" 'not sent: the image is older than this check .*, or its Maia source is'
fi

# Now the files are edited, one is deleted, and the containers restarted. The
# folder is root's, so a container does the editing.
docker run --rm -i --entrypoint sh -v "$maia_dir:/opt/maia" "$MAIA_WEB_IMAGE" <<'EDIT' || fail "editing the files"
set -e
cd /opt/maia
echo 'maia-test-marker in the digest' >>templates/digest.tpl
rm templates/reminder.tpl
echo 'expose_php = On' >>web/php.ini
echo '$default_session_timeout = 77;' >>web/config.local.php
echo '$report_options = 0;  # maia-test-marker' >>cron/maia.local.conf
echo '# maia-test-marker' >>cron/crontab
echo 'required_score 4.2' >>spamassassin/local.cf
echo 'smtpd_banner = $myhostname ESMTP maia-test-marker' >>mx/main.local.cf
echo '2526 inet n - n - - smtpd' >>mx/master.local.cf
EDIT
look
saw "before the restart, --check says which of your files the containers have not read yet" \
    'your files have changed since maia-mx started' 'cron/maia.local.conf has changed since maia-cron started' 'cron/crontab has changed since maia-cron started' \
    'web/config.local.php has changed since maia-web started' 'web/php.ini has changed since maia-web started' 'mail templates have changed since maia-web started, which goes by the old ones: digest.tpl'
if compose "$one" restart maia-web maia-cron maia-mx >/dev/null 2>&1 && wait_until 60 web_answers; then
    ok "the containers restart with the edited files"
else
    fail "restart after editing the files"
    compose "$one" logs --no-color --tail 30 maia-web maia-cron maia-mx
fi

# in_container SERVICE COMMAND...
in_container() { local service=$1; shift; compose "$one" exec -T "$service" "$@" 2>&1; }
# (maia-cron starts beside maia-web, and may be later with its templates)
wait_until 60 in_container maia-cron grep -q 'maia-test-marker' /var/lib/maia/templates/digest.tpl || true
all_logs=$(compose "$one" logs --no-color 2>&1)

if in_container maia-cron grep -q 'maia-test-marker' /var/lib/maia/templates/digest.tpl \
        && in_container maia-web grep -q 'maia-test-marker' /var/lib/maia/templates/digest.tpl \
        && grep -q "maia: using your $maia_dir/templates/digest.tpl" <<<"$all_logs"; then
    ok "an edited template is the one Maia uses, in both containers, and the log says so"
else
    fail "the edited digest.tpl is not in use in maia-web and maia-cron"
    in_container maia-cron ls -l /var/lib/maia/templates
    in_container maia-web ls -l /var/lib/maia/templates
    grep 'templates' <<<"$all_logs"
fi
if grep -q 'maia-test-marker' "$maia_dir/templates/digest.tpl" && [ -s "$maia_dir/templates/reminder.tpl" ]; then
    ok "the edited template was left as it is, and the deleted one was put back"
else
    fail "templates after the restart: digest.tpl lost its edit or reminder.tpl was not put back"
fi
if grep -qi '^X-Powered-By: PHP' <<<"$(headers "$base/maia/login.php")"; then
    ok "a setting in web/php.ini reaches PHP"
else
    fail "expose_php = On in web/php.ini had no effect"
fi
timeout_now=$(compose "$one" exec -T -u www-data maia-web php -r 'chdir("/var/www/maia"); require "config.php"; echo "\ntimeout=", $default_session_timeout, "\n";' 2>&1) || true
if grep -qx 'timeout=77' <<<"$timeout_now"; then
    ok "a setting in web/config.local.php reaches Maia, read as the web server's user"
else
    fail "\$default_session_timeout should be 77 from web/config.local.php, is: $timeout_now"
fi
if in_container maia-cron grep -q 'maia-test-marker' /etc/maia/maia.conf \
        && grep -q "using your settings for Maia's scripts, $maia_dir/cron/maia.local.conf" <<<"$all_logs"; then
    ok "cron/maia.local.conf is added to maia.conf"
else
    fail "cron/maia.local.conf did not reach maia.conf"
fi
# maia-cron installs the schedule as the last thing at its start, after it has
# had SpamAssassin look over the edited local.cf.
new_schedule() { grep -q 'maia-test-marker' <<<"$(in_container maia-cron crontab -l || true)"; }
if wait_until 90 new_schedule; then
    ok "cron/crontab is the schedule in use"
else
    fail "the edited cron/crontab is not the schedule in use"
fi
if in_container maia-cron grep -q '^required_score 4.2' /etc/spamassassin/local.cf \
        && in_container maia-cron test -s /etc/cron.d/maia-txrep; then
    ok "spamassassin/local.cf is SpamAssassin's local.cf, and the weekly reputation clean-up is scheduled"
else
    fail "spamassassin/local.cf did not reach /etc/spamassassin/local.cf in maia-cron"
fi
mx_marker() { [[ "$(banner 127.0.0.1 2025)" == *maia-test-marker* ]]; }
if wait_until 60 mx_marker; then
    ok "a setting in mx/main.local.cf reaches Postfix: $(banner 127.0.0.1 2025)"
else
    fail "smtpd_banner from mx/main.local.cf is not in use: '$(banner 127.0.0.1 2025)'"
    compose "$one" logs --no-color --tail 30 maia-mx
fi
if grep -q smtpd <<<"$(in_container maia-mx postconf -M 2526/inet || true)"; then
    ok "an entry in mx/master.local.cf reaches Postfix"
else
    fail "the entry from mx/master.local.cf is not in master.cf"
fi

# --check on files with mistakes in them, which the containers have not read:
# what each would do, told before it does. (As they are now, they are in use.)
look
saw "after it, they are in use as they are, and a template of yours is named" '!changed since' 'web/config.local.php is in use as it is now' \
    'cron/maia.local.conf is in use as it is now' 'mx/main.local.cf is in use as it is now' 'mail templates of yours, which an update leaves as they are: digest.tpl'
docker run --rm -i --entrypoint sh -v "$maia_dir:/opt/maia" "$MAIA_WEB_IMAGE" <<'EDIT' || fail "putting mistakes into the files"
set -e
cd /opt/maia
mkdir /opt/maia/kept
cp -p mx/main.local.cf mx/master.local.cf cron/maia.local.conf cron/crontab web/config.local.php web/php.ini kept/
printf '%s\n' 'content_filter =' 'mynetworks = 0.0.0.0/0' 'smtpd_client_restrictions = permit_mynetworks' 'message_size_limit = 1000' 'smtpd_baner = x' >>mx/main.local.cf
printf '%s\n' '2527 inet n - n - - smtpd' '  -o content_filter=' >>mx/master.local.cf
printf '%s\n' '$autolearn_ham_threshold = -1;' '$autolearn_spam_treshold = 3;' '$base_url = "x";' >>cron/maia.local.conf
sed -e '/expire-quarantine-cache/d' -e 's/^\(.*send-quarantine-digests.pl\)/#held: \1/' cron/crontab >cron/new; echo '1 1 * * * maia-cron-run no-such-script.pl' >>cron/new; cat cron/new >cron/crontab; rm cron/new
printf '%s\n' '$auth_method = "internal";' '$auth_ldap_srver = "x";' >>web/config.local.php
echo 'x' >cron/maia.local.conf.imported
EDIT
look
saw "settings of yours that let mail past the filter, or anyone send through this host" \
    'content_filter is empty: mail goes on without being filtered' 'mynetworks has 0.0.0.0/0 in it' 'mail that comes in at port 2527 goes past the filter' \
    'Postfix has no setting smtpd_baner' 'sets message_size_limit, so MAIA_MESSAGE_SIZE_LIMIT in .env does not count'
saw "a threshold for learning that Bayes reaches alone, a misspelled one, and one that .env has" \
    '$autolearn_ham_threshold is -1, and BAYES_00 alone scores -1.9' 'sets $autolearn_spam_treshold, which none of Maia.s scripts reads' 'sets $base_url, so MAIA_BASE_URL in .env does not count'
saw "a schedule without one of the jobs, and with a script that is not there" \
    'lacks jobs that the stock schedule has: expire-quarantine-cache.pl' 'runs what is not there: no-such-script.pl'
saw "digests that wait since --import-db" 'digests and reminders of the quarantine are not sent: they wait until this host takes over from the old Maia (send-quarantine-digests.pl)'
saw "settings of the web interface that nothing reads, or that .env has" \
    'sets $auth_ldap_srver, which nothing in Maia reads' 'sets $auth_method, so MAIA_AUTH_METHOD in .env does not count' 'wait beside your own files, to be merged'
docker run --rm -i --entrypoint sh -v "$maia_dir:/opt/maia" "$MAIA_WEB_IMAGE" <<'EDIT' || fail "making the files unreadable"
set -e
cd /opt/maia
cp -p kept/main.local.cf kept/master.local.cf mx/
echo 'this line is no setting' >>mx/main.local.cf
echo '$x = ;' >>cron/maia.local.conf
echo '$x = ;' >>web/config.local.php
echo 'user_agent = "no closing quote' >>web/php.ini
EDIT
look
saw "files that would stop a container at its next start, with the line" \
    "maia-mx would stop at its next start with your files as they are now: .*/mx/main.local.cf, line [0-9]*: missing '='" \
    'cron/maia.local.conf cannot be read, and would stop maia-cron at its next start: syntax error at .*/cron/maia.local.conf line' \
    'web/config.local.php cannot be read, and would stop maia-web at its next start: .*/web/config.local.php on line' \
    'web/php.ini cannot be read, and would stop maia-web at its next start: .*/web/php.ini on line'
sed -i --follow-symlinks 's/^MAIA_MX_HOSTNAME=.*/MAIA_MX_HOSTNAME=mx2.example.com/' "$one/.env"
look
saw "a change to .env that the containers do not have yet" 'going by the old values: .*maia-mx.*Changed since: MAIA_MX_HOSTNAME'
sed -i --follow-symlinks 's/^MAIA_MX_HOSTNAME=.*/MAIA_MX_HOSTNAME=mx.example.com/' "$one/.env"
docker run --rm -i --entrypoint sh -v "$maia_dir:/opt/maia" "$MAIA_WEB_IMAGE" <<'EDIT' || fail "putting the files back"
set -e
cd /opt/maia
cp -p kept/main.local.cf kept/master.local.cf mx/
cp -p kept/maia.local.conf kept/crontab cron/
cp -p kept/config.local.php kept/php.ini web/
rm -r kept cron/maia.local.conf.imported
EDIT

if compose "$one" exec -T maia-cron maia-cron-run stats-snapshot.pl; then
    ok "a maintenance script runs in maia-cron"
else
    fail "stats-snapshot.pl failed in maia-cron"
fi

mx_banner() { [ -n "$(banner 127.0.0.1 2025)" ]; }
if wait_until 60 mx_banner && [[ "$(banner 127.0.0.1 2025)" == "220 mx.example.com ESMTP"* ]]; then
    ok "the mail server answers on its published port as mx.example.com"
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
# The mail domain from the setup is there from the first start; any other
# from the moment it is added.
first=$(relay_lookup "$one" example.com || true)
if [ "$first" = 1 ]; then
    ok "the mail server accepts the mail domain from the setup, which the first start added"
else
    fail "the mail domain from the setup is not in Maia after the first start: '$first'"
    compose "$one" logs maia-database 2>&1 | grep 'maia-db-init' | tail -n 8
fi
before=$(relay_lookup "$one" second.example || true)
compose "$one" exec -T maia-cron maia-cron-run maiadbtool.pl --add-domain example.com,second.example \
    || fail "maiadbtool.pl --add-domain"
after=$(relay_lookup "$one" second.example || true)
if [ -z "$before" ] && [ "$after" = 1 ]; then
    ok "and another domain once it is added in Maia"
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

# Each host's .env comes from maia-setup. Two real hosts would both be called
# "maia"; on one machine they need names (COMPOSE_PROJECT_NAME), which also
# shows that a setting the tool does not ask about is passed on.
smtp_password='p@ss w#rd$1 "x"'
a=$(make_host host-a)
hosts+=("$a")
setup_host "$a" COMPOSE_PROFILES=database,web,cron MAIA_BASE_URL=https://mailcp.example.com/maia \
    MAIA_AUTH_METHOD=internal MAIA_SMTP_HOST=mail.example.com MAIA_SMTP_USER=maia "MAIA_SMTP_PASSWORD=$smtp_password" \
    MAIA_ADMIN_EMAIL=postmaster@example.com MAIA_INTERNAL_ADDRESS="$address" MAIA_TRUSTED_HOSTS="$address" \
    MAIA_REINJECT_HOST="$address" COMPOSE_PROJECT_NAME=maia-a >/dev/null 2>&1 || fail "maia-setup for host a"

# Host b is told the database password maia-setup made up on host a. It runs
# a mail server only; the filter it names does not exist, and nothing in this
# test sends mail through it.
b=$(make_host host-b)
hosts+=("$b")
setup_host "$b" COMPOSE_PROFILES=mx MAIA_DB_HOST="$address" \
    MAIA_DB_PASSWORD="$(sed -n 's/^MAIA_DB_PASSWORD=//p' "$a/.env")" \
    MAIA_MX_HOSTNAME=mx1.example.com MAIA_SCAN_HOST="$address" \
    MAIA_INTERNAL_ADDRESS="$address" MAIA_TRUSTED_HOSTS="$address" \
    COMPOSE_PROJECT_NAME=maia-b MAIA_NETWORK_SUBNET=10.25.26.0/24 MAIA_MX_LISTEN=127.0.0.1:2025 >/dev/null 2>&1 \
    || fail "maia-setup for host b"

if compose "$a" up --detach --no-build && compose "$b" up --detach --no-build; then
    ok "both projects start; the mail server does not wait for a database of its own"
else
    fail "the two projects did not start"
    compose "$a" logs --no-color | tail -n 30
    compose "$b" logs --no-color | tail -n 30
fi
# maia-setup wrote host a's .env into its folder for your own files; what
# Docker Compose read, to start these containers, is the link in the checkout.
if [ -L "$a/.env" ] && [ "$(readlink "$a/.env")" = "$a/opt-maia/.env" ] && [ "$(stat -c %a "$a/opt-maia/.env")" = 600 ] \
        && [ -n "$(compose "$a" ps --quiet maia-database)" ]; then
    ok "a new host's .env is in its folder for your own files, and Docker Compose reads it through the link"
else
    fail "host a's .env: $(ls -l "$a/.env" "$a/opt-maia/.env" 2>&1 | tr '\n' ' ')"
fi
echo "host a runs: $(compose "$a" ps --services | sort | tr '\n' ' ')"
echo "host b runs: $(compose "$b" ps --services | sort | tr '\n' ' ')"
if [ "$(compose "$b" ps --services | sort | tr '\n' ' ')" = "maia-mx " ]; then
    ok "host b runs the mail server and nothing else"
else
    fail "host b should run only maia-mx"
fi

# A password with a space, #, $ and " went through maia-setup's .env and
# Docker Compose; the container must hold it exactly as it was given.
got=$(compose "$a" exec -T maia-web printenv MAIA_SMTP_PASSWORD 2>&1) || true
if [ "$got" = "$smtp_password" ]; then
    ok "a password with special characters reaches the container unchanged"
else
    fail "MAIA_SMTP_PASSWORD in the container is '$got', expected '$smtp_password'"
fi

if reachable "$address" 3306; then ok "the database is published on $address:3306"; else fail "the database is not reachable on $address:3306"; fi
if reachable 127.0.0.1 3306; then fail "the database is also published on 127.0.0.1"; else ok "and on no other address"; fi

compose "$a" exec -T maia-cron maia-cron-run maiadbtool.pl --add-domain example.com || fail "maiadbtool.pl --add-domain"
# Host b's mail server writes its configuration when it starts, which may
# not have finished yet.
mx_configured() { compose "$b" exec -T maia-mx test -f /etc/postfix/main.cf 2>/dev/null; }
wait_until 60 mx_configured || true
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

# --- the firewall rules from docs/production.md ------------------------------
# The block in "Ports: public and internal" is run here as it is printed, with
# this runner's address and one allowed subnet. Two network namespaces stand
# in for other servers: each is joined to this machine by a veth pair, so its
# connections arrive the way another host's do. (A container on another
# Docker network would not do: Docker sends what comes from its own bridges
# through its proxy, not past DOCKER-USER.) The allowed one must still get
# through, the other must not, and the host's own containers, which reach
# each other by name, must not notice.
note "docs/production.md's firewall rules for the published ports"
if ! as_root iptables -S DOCKER-USER >/dev/null 2>&1 || ! as_root ip netns list >/dev/null 2>&1; then
    echo "skip - no root iptables with a DOCKER-USER chain, or no ip netns, here; the documentation's rules are not tested"
else
    block=$(awk '/<!-- firewall-example/ { found = 1; next } found && /^```sh/ { inside = 1; next }
                 inside && /^```/ { exit } inside { print }' "$root/docs/production.md")
    if ! grep -q 'iptables -I DOCKER-USER' <<<"$block"; then
        fail "the firewall block was not found in docs/production.md"
    else
        # stand_in NAME N: namespace maia-fw-NAME at 192.168.N.2, routed
        # through 192.168.N.1 on this machine.
        stand_in() {
            local ns=maia-fw-$1 here=fwh-$1 there=fwn-$1
            as_root ip netns del "$ns" >/dev/null 2>&1 || true
            as_root ip netns add "$ns"
            as_root ip link add "$here" type veth peer name "$there"
            as_root ip link set "$there" netns "$ns"
            as_root ip addr add "192.168.$2.1/24" dev "$here"
            as_root ip link set "$here" up
            as_root ip netns exec "$ns" ip addr add "192.168.$2.2/24" dev "$there"
            as_root ip netns exec "$ns" ip link set "$there" up
            as_root ip netns exec "$ns" ip link set lo up
            as_root ip netns exec "$ns" ip route add default via "192.168.$2.1"
        }
        stand_in allowed 251
        stand_in other 252
        # probe NAME PORT: can that stand-in connect to this host's published port?
        probe() {
            as_root ip netns exec "maia-fw-$1" timeout 4 bash -c "</dev/tcp/$address/$2" >/dev/null 2>&1
        }
        if probe other 3306 && probe allowed 3306; then
            ok "without the rules, both stand-ins reach the database on $address:3306"
        else
            fail "the stand-ins cannot reach $address:3306 even without the rules"
        fi
        firewall_address=$address
        script=$(sed -e "s|^address=.*|address=$address|" -e 's|^subnets=.*|subnets="192.168.251.0/24"|' <<<"$block")
        as_root bash -e <<<"$script" || fail "docs/production.md's firewall block failed"
        echo "     DOCKER-USER now holds:"
        as_root iptables -S DOCKER-USER | sed 's/^/       /'
        for port in 3306 10025; do
            if probe allowed "$port"; then
                ok "with the rules, the allowed subnet still reaches $address:$port"
            else
                fail "with the rules, the allowed subnet no longer reaches $address:$port"
            fi
            if probe other "$port"; then
                fail "with the rules, another subnet still reaches $address:$port"
            else
                ok "and another subnet does not"
            fi
        done
        if compose "$a" exec -T maia-cron maia-cron-run maiadbtool.pl --add-domain firewall.example >/dev/null 2>&1; then
            ok "the host's own containers still reach the database by name"
        else
            fail "with the rules, maia-cron can no longer reach the database"
        fi
        firewall_off
        firewall_address=""
        if probe other 3306; then
            ok "taken out again, the other subnet reaches the database once more"
        else
            fail "after taking the rules out, the other subnet still cannot reach $address:3306"
        fi
        as_root ip netns del maia-fw-allowed
        as_root ip netns del maia-fw-other
    fi
fi

note "result for the Compose files"
if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed"
    exit 1
fi
echo "all checks passed"
