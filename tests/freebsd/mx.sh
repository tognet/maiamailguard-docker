#!/bin/sh
# maia-mx on FreeBSD, as root, on a host that freebsd/host-setup.sh has
# prepared (.github/workflows/freebsd.yml runs it after scan.sh). The whole
# way in, as in tests/run.sh: mail from this host on port 25, through the
# FreeBSD maia-scan and back, to the final mail server, tests/smtp-sink.py on
# this host (smtp.test).
#
# maia-mx is given a resolver of your own, MAIA_DNS_RESOLVERS: it asks it
# through dnsmasq in the container (maia-mx-dns), which finds the other
# containers through Podman, so it reaches the database and the filter by name.
#
#   1  maia-mx builds (maia-database and maia-scan come from the cache)
#   2  a database type this Postfix cannot read is refused, with the reason;
#      so is a loopback address for a resolver
#   3  it starts with the resolver given, and finds the other containers by
#      name, also after a restart
#   4  mail: through the filter to the final server, over STARTTLS; an unknown
#      recipient, another domain, a subdomain, an oversized message refused;
#      a domain with its own Transport; a virus into the quarantine
#   5  health through maia_healthchecks; Postfix's log in the container log;
#      its data in /var/lib/postfix; a clean stop
#   6  through Docker Compose, with the database
#
# ok or FAIL for each check; the exit status is the number of FAILs.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
image=localhost/maia-mx
db_image=localhost/maia-database
scan_image=localhost/maia-scan
net=maia-mx-test
subnet=10.89.78.0/24
db_ip=10.89.78.10
scan_ip=10.89.78.11
mx_ip=10.89.78.12
work=$(mktemp -d /tmp/mx.XXXXXX)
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
    (cd "$work/compose" 2>/dev/null && timeout -k 10 60 podman compose down -v >/dev/null 2>&1)
    podman rm -f -v db scan mx >/dev/null 2>&1
    podman volume rm -f maia-mx-test-db >/dev/null 2>&1
    podman network rm -f "$net" >/dev/null 2>&1
    [ -z "$sink_pid" ] || kill "$sink_pid" 2>/dev/null
    rm -rf "$work"
}
trap cleanup EXIT
# Stopped by the workflow's time limit (SIGTERM): clean up all the same.
trap 'exit 143' INT TERM

egress=$(route -n get default 2>/dev/null | awk '/interface:/ { print $2 }')
host_ip=$(ifconfig "$egress" 2>/dev/null | awk '$1 == "inet" { print $2; exit }')
resolver=$(awk '$1 == "nameserver" { print $2; exit }' /etc/resolv.conf)

# health NAME [SECONDS]: wait until the container reports healthy.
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
# wait_until SECONDS COMMAND...: until the command succeeds.
wait_until() {
    _until=$(($(now) + $1)); shift
    until "$@"; do
        [ "$(now)" -lt "$_until" ] || return 1
        sleep 2
    done
}
sql() { timeout -k 5 60 podman exec -i db mariadb --batch --skip-column-names maia; }
sink_subject() { grep -q -F "\"subject\": \"$1\"" "$work/sink.log"; }
# arrived SUBJECT MODE: the sink received it on its plain (2525) or alt (2526) port.
arrived() { grep -F "\"subject\": \"$1\"" "$work/sink.log" | grep -q -F "\"mode\": \"$2\""; }
quarantined() {
    echo "SELECT COUNT(*) FROM maia_mail m JOIN maia_mail_recipients r ON r.mail_id = m.id
           WHERE m.subject = '$1' AND r.type IN ($2);" | sql | tr -d '[:space:]'
}
smtp() { timeout -k 5 300 python3 "$root/tests/send-mail.py" --protocol smtp --host "$mx_ip" --port 25 "$@"; }
# expect CODE TEXT SEND-MAIL-OPTIONS...: the server's answer starts with CODE.
expect() {
    _code=$1 _text=$2; shift 2
    _answer=$(smtp "$@" 2>&1) || true
    case "$_answer" in
        "answer: $_code"*) ok "$_text" ;;
        *) fail "$_text; got: $(echo "$_answer" | tail -n 1)" ;;
    esac
}
mx_answers() { nc -z -w 3 "$mx_ip" 25 >/dev/null 2>&1; }

# --- 1 ------------------------------------------------------------------------------------
note "1. Building maia-mx (maia-database and maia-scan too, from the cache)"
pkg install -y python3 >/dev/null 2>&1 || true
t=$(now)
for target in maia-database maia-scan maia-mx; do
    if (cd "$root" && timeout -k 10 1500 podman build --format docker --build-arg "MAIA_FREEBSD_PKG_MIRROR=${MAIA_FREEBSD_PKG_MIRROR:-}" --build-arg "FREEBSD_RELEASE=${FREEBSD_RELEASE:-15.1}" -f Containerfile.freebsd \
            --target "$target" -t "localhost/$target" .) >"$work/build-$target.log" 2>&1; then
        ok "$target builds"
    else
        tail -n 40 "$work/build-$target.log" | show
        fail "$target does not build"
        note "summary"; printf '%s\n' "$results" | sed '/^$/d'; exit "$failures"
    fi
done
timed "building maia-mx, the others cached" "$t"
grep -E -e '^package: ' -e '^3\.[0-9]+\.[0-9]+' "$work/build-maia-mx.log" | sort -u | show
podman image ls --format '{{.Repository}}:{{.Tag}} {{.Size}}' "$image" | show
# What the build took out (freebsd/maia-trim), and where the size is: the
# build's own report (Containerfile.freebsd).
grep -E '^maia: (removing|keeping|common files|every program)' "$work/build-maia-mx.log" | sed 's/^maia: //' | show
grep '^size: ' "$work/build-maia-mx.log" | sed 's/^size: //' | show

# --- 2 ------------------------------------------------------------------------------------
note "2. What this Postfix can read"
lookups=$(podman run --rm --entrypoint sh "$image" -c 'd=$(mktemp -d); : >"$d/main.cf"; postconf -c "$d" -m' | tr '\n' ' ')
echo "     lookup tables: $lookups"
out=$(timeout -k 5 60 podman run --rm -e MAIA_DB_TYPE=pgsql -e MAIA_DB_HOST=db -e MAIA_DB_PASSWORD=x \
    -e MAIA_MX_HOSTNAME=mx.example.com -e MAIA_DELIVER_HOST=mail.example.com "$image" true 2>&1)
status=$?
if [ "$status" != 0 ] && echo "$out" | grep -q 'MAIA_DB_TYPE is pgsql, but this maia-mx was built for mysql: build it again'; then
    ok "this maia-mx, built for MySQL, given MAIA_DB_TYPE=pgsql, stops and says to build it again"
else
    echo "$out" | tail -n 3 | show
    fail "MAIA_DB_TYPE=pgsql: exit $status"
fi
out=$(timeout -k 5 60 podman run --rm -e MAIA_DNS_RESOLVERS="$resolver 127.0.0.1" "$image" true 2>&1)
status=$?
if [ "$status" != 0 ] && echo "$out" | grep -q "MAIA_DNS_RESOLVERS: '127.0.0.1' is a loopback address"; then
    ok "MAIA_DNS_RESOLVERS with a loopback address in it: it stops and says why"
else
    echo "$out" | tail -n 3 | show
    fail "MAIA_DNS_RESOLVERS=127.0.0.1: exit $status"
fi

# --- the database, the filter and a final mail server, at fixed addresses -------------------------
podman network create --subnet "$subnet" "$net" >/dev/null
podman volume create maia-mx-test-db >/dev/null
podman run -d --name db --network "$net" --ip "$db_ip" -v maia-mx-test-db:/var/lib/mysql \
    -e MAIA_DB_PASSWORD="$pass" -e MAIA_ADMIN_EMAIL=maia@example.com -e MAIA_MAIL_DOMAIN=example.com \
    "$db_image" >/dev/null
certs=$work/certs
mkdir -p "$certs"
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$certs/server.key" -out "$certs/server.crt" \
    -subj "/CN=mx.example.com" -days 2 2>/dev/null
chmod 0755 "$certs"; chmod 0644 "$certs"/*
python3 "$root/tests/smtp-sink.py" --cert "$certs/server.crt" --key "$certs/server.key" \
    >"$work/sink.log" 2>"$work/sink.err" &
sink_pid=$!
status=$(health db 300)
[ "$status" = healthy ] || { podman logs db 2>&1 | tail -n 20 | show; fail "the database is '$status'"; }

signatures=$work/clamav
mkdir -p "$signatures"
printf '44d88612fea8a8f36de82e1278abb02f:68:Maia-Test-Eicar\n' >"$signatures/maia-test.hdb"
chmod 0755 "$signatures"; chmod 0644 "$signatures"/*
# The filter hands mail back to where it came from (maia-mx, port 10025).
podman run -d --name scan --network "$net" --ip "$scan_ip" \
    -e MAIA_DB_TYPE=mysql -e MAIA_DB_HOST=db -e MAIA_DB_PASSWORD="$pass" \
    -e MAIA_BAYES_USER=testscan -e MAIA_MAIL_DOMAIN=example.com \
    -e MAIA_CLAMAV_UPDATE=0 -e MAIA_SA_UPDATE=0 -e MAIA_SA_LOCAL_TESTS_ONLY=1 \
    -e MAIA_SCAN_ALLOW="$mx_ip" -v "$signatures:/var/lib/clamav" \
    "$scan_image" >/dev/null

# --- 3 ------------------------------------------------------------------------------------
note "3. maia-mx, with a resolver of your own"
mkdir -p "$work/mx"
printf '%s\n' '# test settings' 'smtpd_sender_restrictions = reject_non_fqdn_sender' >"$work/mx/main.local.cf"
chmod 0755 "$work/mx"; chmod 0644 "$work/mx/main.local.cf"
t=$(now)
podman run -d --name mx --network "$net" --ip "$mx_ip" --add-host "smtp.test:$host_ip" \
    -e MAIA_DNS_RESOLVERS="$resolver" \
    -e MAIA_DB_TYPE=mysql -e MAIA_DB_HOST=db -e MAIA_DB_PASSWORD="$pass" \
    -e MAIA_MX_HOSTNAME=mx.example.com -e MAIA_MAIL_DOMAIN=example.com \
    -e MAIA_SCAN_HOST=scan -e MAIA_MX_TRUSTED="$scan_ip" \
    -e MAIA_DELIVER_HOST=smtp.test -e MAIA_DELIVER_PORT=2525 \
    -e MAIA_MESSAGE_SIZE_LIMIT=1M -e MAIA_DIR=/opt/maia \
    -v "$work/mx:/etc/maia/mx" \
    -v "$certs/server.crt:/etc/maia/tls/fullchain.pem:ro" \
    -v "$certs/server.key:/etc/maia/tls/privkey.pem:ro" \
    "$image" >/dev/null
if wait_until 90 mx_answers; then
    timed "maia-mx, until port 25 answered" "$t"
    ok "maia-mx answers on port 25, at its fixed address $mx_ip"
else
    podman logs mx 2>&1 | tail -n 30 | show
    fail "maia-mx does not answer on port 25"
fi
podman logs mx 2>&1 | grep '^maia' | show
podman logs mx 2>&1 | grep -q 'using your main.cf settings, /opt/maia/mx/main.local.cf' \
    && ok "your main.local.cf is applied, and the log names it by its path on the host" \
    || fail "your main.local.cf is not applied"
# outside NAME: the container finds the IPv4 address of a name outside.
# "route get" looks the name up over UDP, as Postfix does, and only says which
# way its address would go. Not "getent hosts": on FreeBSD that always asks
# over TCP, which the resolver of some of GitHub's machines refuses.
outside() { podman exec mx route -n get "$1" >/dev/null 2>&1; }
# why_not NAME: what is known of a name the container did not find: the same
# resolver's answers to the host, whether it takes TCP, the container's route
# to it, and dnsmasq's own count of what it asked and what failed (it logs
# that on SIGUSR1; lookups over TCP are not in it).
why_not() {
    echo "     the container did not find $1. From the host, through $resolver:"
    for _type in A AAAA; do
        host -W 5 -t "$_type" "$1" "$resolver" 2>&1 | sed "s/^/$_type: /" | show
    done
    nc -z -v -w 3 "$resolver" 53 2>&1 | sed 's/^/TCP: /' | show
    echo "     In the container:"
    podman exec mx route -n get "$1" 2>&1 | show
    podman exec mx route -n get "$resolver" 2>&1 | show
    podman exec mx sh -c 'kill -USR1 "$(cat /var/run/maia/dnsmasq.pid)"' 2>&1 | show
    sleep 1
    podman logs mx 2>&1 | grep -i dnsmasq | tail -n 20 | show
}
# names CHECK-NAME: the container's resolvers are dnsmasq on 127.0.0.1 alone,
# which forwards to $resolver, and both a container's name and a name
# outside resolve.
names() {
    _ns=$(podman exec mx awk '$1 == "nameserver" { print $2 }' /etc/resolv.conf | tr '\n' ' ')
    if [ "$_ns" = "127.0.0.1 " ] && podman exec mx grep -q -x "server=$resolver" /etc/maia/dnsmasq.conf; then
        ok "$1: it asks dnsmasq on 127.0.0.1, which forwards to $resolver"
    else
        podman exec mx cat /etc/resolv.conf /etc/maia/dnsmasq.conf 2>&1 | show
        fail "$1: the resolvers are $_ns"
    fi
    if podman exec mx getent hosts db >/dev/null 2>&1 && podman exec mx getent hosts scan >/dev/null 2>&1; then
        ok "$1: it finds the database and the filter by name (through Podman)"
    else
        fail "$1: it does not find the database and the filter by name"
    fi
    # A few tries: the resolver is the CI machine's, outside these tests.
    _i=0
    until outside pkg.freebsd.org; do
        _i=$((_i + 1))
        [ "$_i" -lt 4 ] || break
        sleep 5
    done
    if [ "$_i" -lt 4 ]; then
        ok "$1: a name outside resolves (through $resolver)"
    else
        why_not pkg.freebsd.org
        fail "$1: pkg.freebsd.org does not resolve"
    fi
}
podman logs mx 2>&1 | grep -q "^maia: DNS: your resolvers (MAIA_DNS_RESOLVERS): $resolver;" \
    && ok "the log says which resolvers it asks" || fail "no 'maia: DNS:' line in the log"
names "at the first start"
if podman exec mx maia-mx-healthcheck; then ok "maia-mx-healthcheck passes"; else fail "maia-mx-healthcheck fails"; fi
# A restart keeps the container's files, /etc/resolv.conf included. It is to
# be quick: dnsmasq stops with the container. (--foreground: FreeBSD's timeout
# would otherwise wait for the container's conmon, which outlives podman.)
t=$(now)
timeout --foreground -k 10 120 podman restart -t 30 mx >/dev/null 2>&1
restart_status=$?
timed "podman restart" "$t"
if [ "$restart_status" = 0 ] && [ $(($(now) - t)) -lt 25 ]; then
    ok "it restarts at once, dnsmasq stopping with it"
else
    fail "podman restart: exit $restart_status after $(($(now) - t)) s"
fi
if wait_until 90 mx_answers; then
    names "after a restart"
    if podman exec mx maia-mx-healthcheck; then ok "after a restart, maia-mx-healthcheck passes"; else fail "after a restart, maia-mx-healthcheck fails"; fi
else
    podman logs mx 2>&1 | tail -n 20 | show
    fail "after a restart, maia-mx does not answer on port 25"
fi

# --- 4 ------------------------------------------------------------------------------------
note "4. Mail"
scan_up() { podman exec scan maia-scan-healthcheck >/dev/null 2>&1; }
wait_until 300 scan_up || { podman logs scan 2>&1 | tail -n 20 | show; fail "the filter did not start answering"; }
if out=$(podman exec scan maia-as-maia /var/lib/maia/scripts/maiadbtool.pl --add-address "$admin" 2>&1) \
        && podman exec scan maia-as-maia /var/lib/maia/scripts/maiadbtool.pl --add-domain @routed.example >/dev/null 2>&1; then
    echo "UPDATE maia_domains SET transport = 'smtp:[smtp.test]:2526' WHERE domain = '@routed.example';" | sql
    ok "$admin and the domain routed.example (with its own Transport) are in Maia"
else
    echo "$out" | tail -n 3 | show
    fail "maiadbtool.pl --add-address / --add-domain"
fi

expect 250 "a clean message for a known recipient is accepted, over STARTTLS" \
    --to "$admin" --subject "Maia MX clean test" --starttls --retries 10
if wait_until 120 arrived "Maia MX clean test" plain; then
    ok "it went through the filter and reached the final mail server"
else
    podman logs mx 2>&1 | tail -n 15 | show
    fail "the clean message did not reach the final mail server"
fi
expect 550 "a recipient the final mail server does not know is refused at once" \
    --to nouser@example.com --subject "Maia MX unknown test" --retries 10
expect 554 "a domain that is not in Maia is refused" \
    --to someone@elsewhere.example --subject "Maia MX relay test"
expect 554 "a subdomain of a Maia domain is refused" \
    --to admin@sub.example.com --subject "Maia MX subdomain test"
expect 552 "a message over the size limit is refused" \
    --to "$admin" --subject "Maia MX size test" --pad-kb 1500
expect 250 "a message for the domain with its own Transport is accepted" \
    --to someone@routed.example --subject "Maia MX routed test" --retries 10
if wait_until 120 arrived "Maia MX routed test" alt; then
    ok "it was delivered to that domain's own destination"
else
    fail "the message for routed.example did not reach its own destination"
fi
expect 250 "a message with the EICAR test file is accepted for filtering" \
    --to "$admin" --subject "Maia MX EICAR test" --kind virus --retries 10
in_virus_quarantine() { [ "$(quarantined 'Maia MX EICAR test' "'V'")" = 1 ]; }
if wait_until 120 in_virus_quarantine; then
    ok "the filter quarantined it"
else
    fail "the EICAR message is not in the virus quarantine"
fi
if sink_subject "Maia MX EICAR test"; then fail "the EICAR message was delivered"; else ok "and it was not delivered"; fi

# --- 5 ------------------------------------------------------------------------------------
note "5. Health, the log, the data, stopping"
status=$(health mx 120)
[ "$status" = healthy ] && ok "healthy, with nobody calling the check (maia_healthchecks)" \
    || fail "the container's health is '$status'"
mx_log=$(podman logs mx 2>&1)
if echo "$mx_log" | grep -q 'postfix/smtpd\[[0-9]*\]: connect from'; then
    ok "Postfix's log is in the container log"
else
    echo "$mx_log" | tail -n 5 | show
    fail "no Postfix log lines in the container log"
fi
if echo "$mx_log" | grep -E 'fatal:|panic:' | show | grep .; then
    fail "fatal errors in the maia-mx log (above)"
else
    ok "no fatal errors in the maia-mx log"
fi
if podman exec mx test -f /var/lib/postfix/verify_cache.lmdb -o -f /var/lib/postfix/verify_cache.db; then
    ok "the recipient cache is in /var/lib/postfix, its volume (Debian's place; FreeBSD's own is /var/db/postfix)"
else
    podman exec mx ls -l /var/lib/postfix | show
    fail "no recipient cache in /var/lib/postfix"
fi
t=$(now)
timeout -k 10 90 podman stop -t 60 mx >/dev/null 2>&1
timed "podman stop" "$t"
# Postfix's master ends by raising the signal it was stopped with again: 143.
# (Its last log line, "terminating on signal 15", may not make it out: the
# log service and the pipe's reader stop with it.)
code=$(podman inspect -f '{{.State.ExitCode}}' mx)
if [ "$code" = 143 ] && [ $(($(now) - t)) -lt 15 ]; then
    ok "it stops at once, as Postfix does on SIGTERM (exit 143)"
else
    podman logs mx 2>&1 | tail -n 6 | show
    fail "podman stop: exit code $code"
fi
podman rm -f -v mx scan >/dev/null 2>&1

# --- 6 ------------------------------------------------------------------------------------
note "6. Through Docker Compose, with the database"
podman rm -f -v db >/dev/null 2>&1
mkdir -p "$work/compose/opt/mx" "$work/compose/opt/tls" "$work/compose/opt/keys"
cp "$root/compose.yaml" "$root/compose.freebsd.yaml" "$work/compose/"
cat >"$work/compose/.env" <<EOF
COMPOSE_PROFILES=database,mx
COMPOSE_FILE=compose.yaml:compose.freebsd.yaml
MAIA_DIR=$work/compose/opt
MAIA_DB_PASSWORD=$pass
MAIA_SMTP_HOST=smtp.test
MAIA_MX_HOSTNAME=mx.example.com
MAIA_MAIL_DOMAIN=example.com
MAIA_DELIVER_HOST=mail.example.com
MAIA_MX_LISTEN=127.0.0.1:2025
MAIA_DATABASE_IMAGE=$db_image
MAIA_MX_IMAGE=$image
EOF
t=$(now)
if (cd "$work/compose" && timeout -k 10 300 podman compose up -d) >"$work/up.log" 2>&1; then
    ok "podman compose up -d starts maia-database, then maia-mx once it is healthy"
else
    tail -n 20 "$work/up.log" | show
    fail "podman compose up -d"
fi
cid=$(podman ps -q --filter label=com.docker.compose.service=maia-mx | head -n 1)
# The greeting, read before saying anything (Postfix refuses a client that
# talks first).
banner() {
    python3 -c 'import socket; s = socket.create_connection(("127.0.0.1", 2025), 5); s.settimeout(10); print(s.recv(200).decode(errors="replace"))' 2>/dev/null \
        | grep -q '^220 mx.example.com ESMTP'
}
if [ -n "$cid" ] && wait_until 90 banner; then
    timed "Compose, until port 25 answered on MAIA_MX_LISTEN" "$t"
    ok "under Compose, maia-mx answers on MAIA_MX_LISTEN (127.0.0.1:2025) with its banner"
else
    podman logs "$cid" 2>&1 | tail -n 20 | show
    fail "under Compose, maia-mx does not answer on 127.0.0.1:2025"
fi
[ "$(podman inspect -f '{{.HostConfig.RestartPolicy.Name}}' "$cid" 2>/dev/null)" = always ] \
    && ok "restart: always, from compose.freebsd.yaml" || fail "the restart policy is not always"
(cd "$work/compose" && timeout -k 10 120 podman compose down -v) >/dev/null 2>&1

note "time"
printf '%s\n' "$times" | sed '/^$/d'
note "summary"
printf '%s\n' "$results" | sed '/^$/d'
echo
if [ "$failures" = 0 ]; then echo "Every check passed."; else echo "$failures check(s) failed."; fi
exit "$failures"
