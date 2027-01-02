#!/usr/bin/env bash
# tests/setup.sh
#
# maia-setup, without Docker: what it writes for each layout, what it refuses,
# what it keeps when run again, and its plain-text questions answered through
# a pipe. Everything runs once for each shell found on this machine that
# /bin/sh could be: dash, bash and BusyBox's sh.
#
# maia-setup --check is tests/setup-check.sh's.
# Its menus are driven through a pseudo-terminal by tests/setup-menus.py, when
# whiptail and python3 are on this machine. tests/compose.sh starts containers
# from files this tool wrote.
set -uo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
failures=0
note() { printf '\n=== %s\n' "$*"; }
ok()   { printf 'ok   - %s\n' "$*"; }
fail() { printf 'FAIL - %s\n' "$*"; failures=$((failures + 1)); }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

shell=()
# setup ARGS...: maia-setup under the shell being tested.
setup() { "${shell[@]}" "$root/maia-setup" "$@"; }

# Stand-ins for Docker, Podman, pfctl, kldstat and freebsd/host-setup.sh,
# first in PATH (tests/stand-ins.sh says what each does).
stub=$work/stub
# shellcheck source=stand-ins.sh
. "$root/tests/stand-ins.sh"
export PATH="$stub:$PATH"
# The memory of the "host" the tool proposes from, whatever machine this is.
export MAIA_SETUP_HOST_MEMORY_MB=8192
# The host's preparation: the stand-in, never this machine's own
# linux/host-setup.sh, and an account that is not root unless a test says so
# (as root, maia-setup looks at the host and may ask about it).
export MAIA_SETUP_HOST_SETUP=$stub/host-setup MAIA_SETUP_UID=1000
# FreeBSD's release, for the runs as on FreeBSD (MAIA_SETUP_OS=FreeBSD): what
# uname -r says there.
export MAIA_SETUP_FREEBSD_RELEASE=15.2-RELEASE
# Where the tool looks for and keeps .env when it is told no folder: never
# this machine's real /opt/maia.
export MAIA_SETUP_DEFAULT_DIR=$work/default-folder
# new_host NAME: an empty folder with the Compose files, as a checkout has them.
new_host() {
    local dir=$work/$1
    rm -rf "$dir"
    mkdir -p "$dir"
    cp "$root/compose.yaml" "$root/compose.multihost.yaml" "$dir/"
    echo "$dir"
}
# bsd FOLDER ARGS...: maia-setup as on FreeBSD, for that folder, as root
# unless BSD_UID names another account; the stand-ins' calls go to FOLDER/log.
bsd() {
    local host=$1
    shift
    MAIA_SETUP_OS=FreeBSD MAIA_SETUP_UID=${BSD_UID:-0} MAIA_SETUP_HOST_SETUP="$stub/host-setup" \
        HOST_ENV="$host/opt/.env" DOCKER_LOG="$host/log" setup --dir "$host" MAIA_DIR="$host/opt" "$@"
}
# value FILE NAME: the value of that setting in a .env, quotes removed.
value() { sed -n "s/^$2=//p" "$1" | sed -e "s/^'\(.*\)'\$/\1/"; }
# expect TEXT FILE NAME WANT
expect() {
    local got
    got=$(value "$2" "$3")
    if [ "$got" = "$4" ]; then ok "$1"; else fail "$1: $3 is '$got', expected '$4'"; fi
}
# refused TEXT PATTERN ARGS...: maia-setup must fail and say PATTERN.
refused() {
    local text=$1 pattern=$2 out
    shift 2
    if out=$(setup "$@" 2>&1); then
        fail "$text: accepted"
    elif grep -q -e "$pattern" <<<"$out"; then
        ok "$text"
    else
        fail "$text: refused, but said: $(tail -n 2 <<<"$out")"
    fi
}

run_suite() {
    local host out pw before
    # What a complete installation needs to be told when nothing can be derived.
    local all=(MAIA_MX_HOSTNAME=mx.example.com MAIA_BASE_URL=https://mailcp.example.com/maia)

    note "[${shell[*]}] nothing is written until every answer is there"
    host=$(new_host missing)
    out=$(setup --yes --dir "$host" MAIA_DIR="$host/opt" 2>&1) && fail "setup without answers succeeded"
    if grep -q '^  MAIA_MX_HOSTNAME$' <<<"$out" && grep -q '^  MAIA_BASE_URL$' <<<"$out" \
            && ! grep -q 'MAIA_MAIL_DOMAIN' <<<"$out" && [ ! -e "$host/.env" ] && [ ! -e "$host/opt" ]; then
        ok "the missing answers are named, without those that follow from them, and nothing is written"
    else
        fail "missing answers: $out"
    fi

    note "[${shell[*]}] everything on one host"
    host=$(new_host all)
    if setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" "${all[@]}" >"$host/out" 2>&1; then
        ok "setup with two answers"
    else
        fail "setup with two answers"; cat "$host/out"
    fi
    expect "all five parts" "$host/.env" COMPOSE_PROFILES database,mx,scan,web,cron
    expect "the mail domain follows from the server's name" "$host/.env" MAIA_MAIL_DOMAIN example.com
    expect "the final mail server follows from the domain" "$host/.env" MAIA_DELIVER_HOST mail.example.com
    expect "logins through IMAP" "$host/.env" MAIA_AUTH_METHOD imap
    expect "the IMAP server follows from the final mail server" "$host/.env" MAIA_IMAP_HOST ssl://mail.example.com
    expect "the full address as login name" "$host/.env" MAIA_ADDRESS_REWRITING_TYPE 4
    expect "outgoing mail through the final mail server" "$host/.env" MAIA_SMTP_HOST mail.example.com
    expect "STARTTLS port" "$host/.env" MAIA_SMTP_PORT 587
    expect "the sender follows from the domain" "$host/.env" MAIA_ADMIN_EMAIL postmaster@example.com
    pw=$(value "$host/.env" MAIA_DB_PASSWORD)
    if [[ "$pw" =~ ^[A-Za-z0-9]{32}$ ]]; then ok "a database password of 32 letters and digits was made up"; else fail "database password: '$pw'"; fi
    if grep -q -e '^COMPOSE_FILE=' -e '^MAIA_DB_HOST=' -e '^MAIA_INTERNAL_ADDRESS=' "$host/.env"; then
        fail "settings for other hosts in a one-host .env"
    else
        ok "nothing about other hosts or a database elsewhere"
    fi
    if [ -L "$host/.env" ] && [ "$(readlink "$host/.env")" = "$host/opt/.env" ] && [ -f "$host/opt/.env" ] \
            && grep -q "$host/.env is now a link to it" "$host/out"; then
        ok ".env is kept with your own files, and the checkout has a link to it"
    else
        fail ".env of a new installation: $(ls -l "$host/.env" 2>&1)"
    fi
    if [ "$(stat -c %a "$host/opt/.env")" = 600 ]; then ok ".env is readable by its owner only"; else fail ".env has mode $(stat -c %a "$host/opt/.env")"; fi
    if [ "$(cd "$host/opt" && ls | tr '\n' ' ')" = "cron mx scan spamassassin templates tls web " ]; then
        ok "the folder for your own files is there, with a part for each container"
    else
        fail "folders: $(ls "$host/opt" 2>&1 | tr '\n' ' ')"
    fi
    if grep -q 'login.php?super=register' "$host/out" && grep -q 'DNS: mx.example.com needs an A record' "$host/out" \
            && grep -q "Then point your domain's MX record at it, if it isn't already." "$host/out" \
            && ! grep -q -e 'Is Maia already using this database' -e 'Log in as before' "$host/out"; then
        ok "the next steps are named, the name's A record before the MX record, and Maia's own database is not asked about"
    else
        fail "next steps:"; cat "$host/out"
    fi
    expect "a new installation gets the web interface's HTTPS port open" "$host/.env" MAIA_WEB_HTTPS_LISTEN 0.0.0.0:6141
    if grep -q 'https://mailcp.example.com:6141/maia/login.php?super=register' "$host/out" \
            && grep -q 'close port 6141' "$host/out"; then
        ok "the first login is on port 6141, and closing it is among the next steps"
    else
        fail "next steps for port 6141:"; grep -n -e 6141 -e register "$host/out"
    fi

    note "[${shell[*]}] run again"
    before=$(cat "$host/.env")
    out=$(setup --yes --no-up --dir "$host" 2>&1)
    if [ "$(cat "$host/.env")" = "$before" ] && grep -q 'left as it is' <<<"$out" && ! ls "$host"/.env.bak-* >/dev/null 2>&1; then
        ok "with no new answer the file is left as it is, and no backup is made"
    else
        fail "a second run without changes: $out"
    fi
    printf '\n# why each account has Bayes data of its own\nMAIA_PER_USER_BAYES=1\n#MAIA_WEB_LISTEN=127.0.0.1:8080\nMAIA_MX_LISTEN=0.0.0.0:2525\nMAIA_BAYES_USER=vscan\n' >>"$host/.env"
    setup --yes --no-up --dir "$host" MAIA_DELIVER_PORT=10025 MAIA_SMTP_SECURITY=ssl MAIA_PQ_LOG_LEVEL=info >/dev/null 2>&1 || fail "second run with new answers"
    expect "a new answer is taken" "$host/.env" MAIA_DELIVER_PORT 10025
    expect "the port follows the kind of encryption" "$host/.env" MAIA_SMTP_PORT 465
    expect "the database password is kept" "$host/.env" MAIA_DB_PASSWORD "$pw"
    expect "a setting of your own is kept" "$host/.env" MAIA_PER_USER_BAYES 1
    expect "the Bayes name of an earlier installation is kept" "$host/.env" MAIA_BAYES_USER vscan
    if grep -B3 '^MAIA_BAYES_USER=vscan$' "$host/.env" | grep -q "^# --- SpamAssassin's data in the database ---\$" \
            && ! grep -q '^MAIA_TXREP_USER=' "$host/.env"; then
        ok "under a heading of its own, without MAIA_TXREP_USER, which follows it"
    else
        fail "MAIA_BAYES_USER in .env: $(grep -B3 '^MAIA_BAYES_USER=' "$host/.env")"
    fi
    expect "another setting of your own is kept" "$host/.env" MAIA_MX_LISTEN 0.0.0.0:2525
    expect "a setting the tool does not ask about can be given" "$host/.env" MAIA_PQ_LOG_LEVEL info
    if grep -B1 '^MAIA_PER_USER_BAYES=' "$host/.env" | grep -q '^# why each account'; then ok "with the comment above it"; else fail "the comment above MAIA_PER_USER_BAYES is gone"; fi
    if [ "$(ls "$host"/opt/.env.bak-* 2>/dev/null | wc -l)" = 1 ] && [ "$(stat -c %a "$host"/opt/.env.bak-*)" = 600 ]; then
        ok "the previous .env is kept beside it as a backup, for its owner only"
    else
        fail "backups: $(ls -la "$host/opt")"
    fi
    if [ -L "$host/.env" ]; then ok "the link stays a link"; else fail "after a second run .env in the checkout is no link"; fi
    before=$(cat "$host/.env")
    setup --yes --no-up --dir "$host" >/dev/null 2>&1
    setup --yes --no-up --dir "$host" >/dev/null 2>&1
    if [ "$(cat "$host/.env")" = "$before" ]; then ok "further runs change nothing"; else fail "the file keeps changing from run to run"; fi

    note "[${shell[*]}] the web interface's HTTPS port"
    expect "the HTTPS port stays as it was answered" "$host/.env" MAIA_WEB_HTTPS_LISTEN 0.0.0.0:6141
    # Closing it is one answer; a port of your own choosing is kept.
    out=$(setup --yes --no-up --dir "$host" MAIA_WEB_HTTPS_LISTEN=127.0.0.1:6141 2>&1)
    expect "the HTTPS port is closed with one answer" "$host/.env" MAIA_WEB_HTTPS_LISTEN 127.0.0.1:6141
    if grep -q 'https://mailcp.example.com/maia/login.php?super=register' <<<"$out" && ! grep -q ':6141/' <<<"$out"; then
        ok "closed, the next steps point to the public address"
    else
        fail "next steps with the port closed:"; grep -n -e 6141 -e register <<<"$out"
    fi
    sed -i --follow-symlinks -e 's/^MAIA_WEB_HTTPS_LISTEN=.*/MAIA_WEB_HTTPS_LISTEN=192.0.2.7:7443/' "$host/.env"
    out=$(setup --yes --no-up --dir "$host" 2>&1)
    expect "an address and port of your own for it are kept" "$host/.env" MAIA_WEB_HTTPS_LISTEN 192.0.2.7:7443
    if grep -q 'https://mailcp.example.com:7443/maia/login.php?super=register' <<<"$out"; then
        ok "and the next steps use that port"
    else
        fail "next steps with a port of your own:"; grep -n -e 7443 -e register <<<"$out"
    fi
    # An .env from before the port existed: nothing is opened.
    sed -i --follow-symlinks -e '/^MAIA_WEB_HTTPS_LISTEN=/d' "$host/.env"
    setup --yes --no-up --dir "$host" >/dev/null 2>&1 || fail "run on an .env without the HTTPS port"
    expect "an installation whose .env says nothing about the port gets it closed" "$host/.env" MAIA_WEB_HTTPS_LISTEN 127.0.0.1:6141

    note "[${shell[*]}] an .env that is a plain file in the checkout"
    local source=$work/all/opt/.env
    host=$(new_host plain)
    sed -e "s|^MAIA_DIR=.*|MAIA_DIR=$host/opt|" "$source" >"$host/.env"
    cp "$host/.env" "$host/.env.bak-earlier"
    chmod 644 "$host/.env" "$host/.env.bak-earlier"
    pw=$(value "$host/.env" MAIA_DB_PASSWORD)
    out=$(setup --yes --print --dir "$host" 2>&1 >/dev/null)
    if grep -q "$host/.env can be read by other accounts" <<<"$out" && [ "$(stat -c %a "$host/.env")" = 644 ]; then
        ok "--print says that others can read it, and changes nothing"
    else
        fail "--print on a readable .env: mode $(stat -c %a "$host/.env"), said: $out"
    fi
    out=$(setup --yes --no-up --dir "$host" 2>&1) || fail "setup on a plain .env"
    before=$(cat "$host/.env")
    if [ -f "$host/.env" ] && [ ! -L "$host/.env" ] && [ "$(value "$host/.env" MAIA_DB_PASSWORD)" = "$pw" ] && [ ! -e "$host/opt/.env" ]; then
        ok "without questions it stays a file in the checkout"
    else
        fail "a plain .env after --yes: $(ls -la "$host" "$host/opt" 2>&1)"
    fi
    if [ "$(stat -c %a "$host/.env")" = 600 ] && grep -q "$host/.env could be read by other accounts.*owner only" <<<"$out"; then
        ok "one that other accounts could read is closed, and the tool says so"
    else
        fail "a readable .env: mode $(stat -c %a "$host/.env"), said: $(grep -i 'accounts' <<<"$out")"
    fi
    if [ "$(stat -c %a "$host/.env.bak-earlier")" = 600 ] && grep -q '^1 earlier backup' <<<"$out"; then
        ok "and so is an earlier backup of it"
    else
        fail "a readable backup: mode $(stat -c %a "$host/.env.bak-earlier"), said: $(grep -i 'backup' <<<"$out")"
    fi
    out=$(setup --yes --no-up --dir "$host" 2>&1)
    if grep -q -i 'other accounts' <<<"$out"; then fail "the next run still talks about other accounts"; else ok "the next run has nothing to say about it"; fi
    out=$(yes "" 2>/dev/null | head -n 80 | setup --no-up --dir "$host" 2>&1) || true
    if grep -q 'Where .env is kept' <<<"$out" && [ ! -L "$host/.env" ] && [ "$(cat "$host/.env")" = "$before" ]; then
        ok "with questions, the move to your folder is offered, and Enter leaves the file where it is"
    else
        fail "the offer to move .env: $(tail -n 5 <<<"$out")"
    fi

    note "[${shell[*]}] a new checkout on a host that was set up before"
    host=$(new_host again)
    mkdir -p "$host/opt"
    sed -e "s|^MAIA_DIR=.*|MAIA_DIR=$host/opt|" "$source" >"$host/opt/.env"
    pw=$(value "$host/opt/.env" MAIA_DB_PASSWORD)
    out=$(setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" 2>&1) || fail "setup in a new checkout"
    if grep -q "using your earlier answers in $host/opt/.env" <<<"$out" && [ -L "$host/.env" ] \
            && [ "$(readlink "$host/.env")" = "$host/opt/.env" ] && [ "$(value "$host/.env" MAIA_DB_PASSWORD)" = "$pw" ]; then
        ok "the .env in your folder is found, its answers and password are kept, and the checkout gets its link"
    else
        fail "a new checkout beside an earlier .env: $(ls -l "$host/.env" 2>&1); said: $(head -n 3 <<<"$out")"
    fi
    host=$(new_host again-default)
    mkdir -p "$work/default-folder"
    sed -e "s|^MAIA_DIR=.*|MAIA_DIR=$work/default-folder|" "$source" >"$work/default-folder/.env"
    setup --yes --no-up --dir "$host" >/dev/null 2>&1 || fail "setup in a new checkout, no folder named"
    if [ -L "$host/.env" ] && [ "$(readlink "$host/.env")" = "$work/default-folder/.env" ]; then
        ok "the same when no folder is named: the usual one is looked into"
    else
        fail "a new checkout, no folder named: $(ls -l "$host/.env" 2>&1)"
    fi
    rm -rf "$work/default-folder"

    note "[${shell[*]}] two .env files that differ"
    host=$(new_host two)
    mkdir -p "$host/opt"
    sed -e "s|^MAIA_DIR=.*|MAIA_DIR=$host/opt|" -e 's/^MAIA_DELIVER_PORT=.*/MAIA_DELIVER_PORT=10025/' "$source" >"$host/.env"
    sed -e "s|^MAIA_DIR=.*|MAIA_DIR=$host/opt|" -e 's/^MAIA_DELIVER_PORT=.*/MAIA_DELIVER_PORT=2525/' "$source" >"$host/opt/.env"
    cp "$host/opt/.env" "$host/second"
    out=$(setup --yes --no-up --dir "$host" 2>&1) || fail "setup with two .env files"
    if grep -q 'two different .env files' <<<"$out" && [ ! -L "$host/.env" ] \
            && [ "$(value "$host/.env" MAIA_DELIVER_PORT)" = 10025 ] && cmp -s "$host/opt/.env" "$host/second"; then
        ok "without questions the one Docker Compose reads is used, the other is left alone, and the tool says so"
    else
        fail "two .env files with --yes: $(head -n 5 <<<"$out")"
    fi
    out=$({ echo 2; yes "" 2>/dev/null | head -n 80; } | setup --no-up --dir "$host" 2>&1) || true
    if [ -L "$host/.env" ] && [ "$(readlink "$host/.env")" = "$host/opt/.env" ] \
            && [ "$(value "$host/opt/.env" MAIA_DELIVER_PORT)" = 2525 ]; then
        ok "with questions, the one chosen is kept in your folder, with a link in the checkout"
    else
        fail "two .env files, the second chosen: $(ls -l "$host/.env" 2>&1); $(tail -n 5 <<<"$out")"
    fi
    if grep -l -q '^MAIA_DELIVER_PORT=10025' "$host"/opt/.env.bak-* 2>/dev/null; then
        ok "and the other one is kept beside it as a backup"
    else
        fail "no backup of the .env that was not chosen: $(ls -a "$host/opt")"
    fi

    # Two backups within one second, in a folder whose path has a dot and a
    # digit in it: both must land beside the .env, under different names.
    host=$(new_host v1.2)
    mkdir -p "$host/opt"
    sed -e "s|^MAIA_DIR=.*|MAIA_DIR=$host/opt|" "$source" >"$host/opt/.env"
    setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" MAIA_DELIVER_PORT=10025 >/dev/null 2>&1
    setup --yes --no-up --dir "$host" MAIA_DELIVER_PORT=2525 >/dev/null 2>&1
    setup --yes --no-up --dir "$host" MAIA_DELIVER_PORT=25 >/dev/null 2>&1
    if [ "$(ls "$host"/opt/.env.bak-* 2>/dev/null | wc -l)" = 3 ] && [ "$(ls "$work" | grep -c '^v1')" = 1 ]; then
        ok "backups made within one second get names of their own, beside the .env"
    else
        fail "three quick backups: $(ls -a "$host/opt" | grep bak | tr '\n' ' '); beside the checkout: $(ls "$work" | grep '^v1' | tr '\n' ' ')"
    fi

    note "[${shell[*]}] starting from a copy of .env.example"
    host=$(new_host example)
    cp "$root/.env.example" "$host/.env"
    if setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" >/dev/null 2>&1; then
        ok "a copy of .env.example is accepted as it is"
    else
        fail "a copy of .env.example is not accepted"
    fi
    pw=$(value "$host/.env" MAIA_DB_PASSWORD)
    if [[ "$pw" =~ ^[A-Za-z0-9]{32}$ ]]; then ok "its placeholder password is replaced"; else fail "the placeholder password stayed: '$pw'"; fi

    note "[${shell[*]}] passwords"
    host=$(new_host secrets)
    setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" "${all[@]}" MAIA_SMTP_USER=maia 'MAIA_SMTP_PASSWORD=p@ss w#rd$1 "x"' >/dev/null 2>&1 || fail "setup with a password"
    if grep -q -F "MAIA_SMTP_PASSWORD='p@ss w#rd\$1 \"x\"'" "$host/.env"; then
        ok "a password with spaces, #, \$ and \" is written in single quotes"
    else
        fail "password line: $(grep '^MAIA_SMTP_PASSWORD' "$host/.env")"
    fi
    setup --yes --no-up --dir "$host" MAIA_DELIVER_PORT=10025 >/dev/null 2>&1
    expect "and read back unchanged on the next run" "$host/.env" MAIA_SMTP_PASSWORD 'p@ss w#rd$1 "x"'
    setup --yes --no-up --dir "$host" 'MAIA_SMTP_PASSWORD=it'\''s \ "$5"' >/dev/null 2>&1
    if grep -q -F 'MAIA_SMTP_PASSWORD="it'\''s \\ \"\$5\""' "$host/.env"; then
        ok "a password with a single quote is written in double quotes, with the rest escaped"
    else
        fail "password line: $(grep '^MAIA_SMTP_PASSWORD' "$host/.env")"
    fi
    cp "$host/.env" "$host/before"
    setup --yes --no-up --dir "$host" MAIA_DELIVER_PORT=10025 >"$host/out" 2>&1
    if cmp -s "$host/before" "$host/.env" && grep -q 'already says all of this' "$host/out"; then
        ok "and read back unchanged on the next run, too"
    else
        fail "read back: $(grep '^MAIA_SMTP_PASSWORD' "$host/.env"); $(tail -n 3 "$host/out")"
    fi
    printf 'MAIA_SMTP_PASSWORD_FILE=/run/secrets/smtp\n' >>"$host/opt/.env"
    sed -i.x '/^MAIA_SMTP_PASSWORD=/d' "$host/opt/.env"
    if setup --yes --no-up --dir "$host" >"$host/out" 2>&1 && ! grep -q '^MAIA_SMTP_PASSWORD=' "$host/.env" \
            && grep -q '^MAIA_SMTP_PASSWORD_FILE=/run/secrets/smtp$' "$host/.env"; then
        ok "a password kept in a file (MAIA_SMTP_PASSWORD_FILE) is not asked for"
    else
        fail "MAIA_SMTP_PASSWORD_FILE: $(tail -n 4 "$host/out")"
    fi
    refused "a login without a password" "MAIA_SMTP_PASSWORD" --yes --print --dir "$(new_host nopw)" "${all[@]}" MAIA_SMTP_USER=maia

    # What .env has and a run does not ask about stays, for whatever reads it.
    note "[${shell[*]}] what .env says already"
    host=$(new_host keeps)
    mkdir -p "$host/opt"
    printf 'services:\n  proxy:\n    image: x\n    profiles: [npm]\n    environment:\n      A: ${MAIA_WEB_HTTPS_LISTEN}\n' >"$host/compose.override.yaml"
    cat >"$host/opt/.env" <<'ENV'
# The mail host in rack 4

# Written by maia-setup. To change an answer, run maia-setup again or edit
# this file, then: docker compose up -d --build

# --- What runs on this host ---
COMPOSE_PROFILES=mx,scan,web,cron,npm
COMPOSE_FILE=compose.yaml:compose.multihost.yaml:mine.yaml:compose.override.yaml
MAIA_INTERNAL_ADDRESS=10.0.0.2
MAIA_TRUSTED_HOSTS='10.0.0.11 10.0.0.12'
MAIA_DB_TYPE=pgsql
MAIA_DB_HOST=sql1.example.com
export MAIA_DB_NAME=maiadb
MAIA_DB_USER=maia
MAIA_DB_PASSWORD=pa$$word # as on sql1
MAIA_MX_HOSTNAME=mx.example.com
MAIA_MAIL_DOMAIN=example.com
MAIA_DELIVER_HOST = mail.example.com
MAIA_SCAN_HOST='maia-scan mx1.example.com mx2.example.com'
# Seven, or the machine swaps
#MAIA_SCAN_PROCESSES=9
MAIA_SCAN_PROCESSES=7
MAIA_BASE_URL=https://mailcp.${MAIA_MAIL_DOMAIN}
MAIA_AUTH_METHOD=internal
MAIA_IMAP_HOST=ssl://imap.example.com
MAIA_ADDRESS_REWRITING_TYPE=2
MAIA_SMTP_HOST=smtp.example.com
MAIA_SMTP_PORT=2525
MAIA_REINJECT_HOST=mx9.example.com
MAIA_URL_PATH=/

# --- Other settings ---
# Yours: maia-setup keeps these lines as they are.
MAIA_INSTANCE_HOSTED_AUTH_METHOD=imap
export MY_A=1
MY_B: "one
two"
MY-C.d=3
MY_E
#MY_SWITCHED_OFF=1

# The last word
ENV
    if setup --yes --no-up --database-in-use --dir "$host" MAIA_DIR="$host/opt" >"$host/out" 2>&1; then
        missing=""
        while IFS= read -r want; do
            grep -q -x -F -e "$want" "$host/opt/.env" || missing="$missing
  $want"
        done <<'WANT'
# The mail host in rack 4
COMPOSE_PROFILES=mx,scan,web,cron,npm
COMPOSE_FILE=compose.yaml:compose.multihost.yaml:mine.yaml:compose.override.yaml
MAIA_INTERNAL_ADDRESS=10.0.0.2
MAIA_TRUSTED_HOSTS='10.0.0.11 10.0.0.12'
MAIA_DB_PASSWORD=pa$$word # as on sql1
MAIA_SCAN_HOST='maia-scan mx1.example.com mx2.example.com'
MAIA_SCAN_PROCESSES=7
MAIA_BASE_URL=https://mailcp.${MAIA_MAIL_DOMAIN}
MAIA_IMAP_HOST=ssl://imap.example.com
MAIA_ADDRESS_REWRITING_TYPE=2
MAIA_SMTP_SECURITY=starttls
MAIA_SMTP_PORT=2525
MAIA_REINJECT_HOST=mx9.example.com
MAIA_INSTANCE_HOSTED_AUTH_METHOD=imap
export MY_A=1
MY_B: "one
two"
MY-C.d=3
MY_E
#MY_SWITCHED_OFF=1
# The last word
TZ=UTC
WANT
        if [ -z "$missing" ] && ! grep -q 'Left out of' "$host/out"; then
            ok "settings, your own profiles, Compose files and notes all stay, however they are written"
        else
            fail "lost from .env:$missing
$(grep 'Left out of' "$host/out")"
        fi
        if [ "$(grep -A 2 '^# Seven, or the machine swaps$' "$host/opt/.env" | tr '\n' '|')" \
                = "# Seven, or the machine swaps|#MAIA_SCAN_PROCESSES=9|MAIA_SCAN_PROCESSES=7|" ]; then
            ok "a note of yours stays above its setting"
        else
            fail "the note above MAIA_SCAN_PROCESSES: $(grep -B 3 '^MAIA_SCAN_PROCESSES' "$host/opt/.env")"
        fi
    else
        fail "setup over a full .env"; tail -n 5 "$host/out"
    fi
    cp "$host/opt/.env" "$host/before"
    setup --yes --no-up --database-in-use --dir "$host" >"$host/out" 2>&1
    if cmp -s "$host/before" "$host/opt/.env"; then ok "and once more, nothing changes"; else fail "a second run: $(diff "$host/before" "$host/opt/.env")"; fi
    # Enter on every question leaves it as it is, too.
    yes "" 2>/dev/null | head -n 60 | setup --no-up --database-in-use --dir "$host" >"$host/out" 2>&1 || true
    if cmp -s "$host/before" "$host/opt/.env" && grep -q '^Ports for other hosts' "$host/out" && grep -q '^The mail filters' "$host/out"; then
        ok "with questions, Enter leaves everything as it is: the ports for other hosts and the filters are among them"
    else
        fail "Enter on every question: $(diff "$host/before" "$host/opt/.env"); $(tail -n 5 "$host/out")"
    fi
    # Told to, it does change.
    setup --yes --no-up --database-in-use --dir "$host" COMPOSE_FILE=compose.yaml MAIA_DB_PASSWORD=other MAIA_TRUSTED_HOSTS= >"$host/out" 2>&1
    if ! grep -q -e multihost -e '^MAIA_TRUSTED_HOSTS=.' -e '^MAIA_INTERNAL_ADDRESS' "$host/opt/.env" && grep -q '^MAIA_DB_PASSWORD=other$' "$host/opt/.env" \
            && grep -q 'Left out of .env, as nothing on this host reads them: MAIA_INTERNAL_ADDRESS$' "$host/out"; then
        ok "told on the command line, the ports are closed again, and what is left out is said"
    else
        fail "closing the ports: $(grep -e multihost -e TRUSTED -e INTERNAL_A -e DB_PASS "$host/opt/.env"); $(grep 'Left out' "$host/out")"
    fi
    setup --yes --no-up --database-in-use --dir "$host" MAIA_INTERNAL_ADDRESS=10.0.0.3 "MAIA_TRUSTED_HOSTS=10.0.0.11" >/dev/null 2>&1
    expect "an address for the other hosts, given on the command line, opens them" "$host/.env" COMPOSE_FILE \
        compose.yaml:compose.multihost.yaml:compose.override.yaml
    # A part that leaves takes its settings along, and that is said.
    setup --yes --no-up --database-in-use --dir "$host" COMPOSE_PROFILES=mx,web,cron >"$host/out" 2>&1
    expect "without the filter here, the mail server goes on with the others it has" "$host/.env" MAIA_SCAN_HOST "mx1.example.com mx2.example.com"
    if grep -q 'Left out of .env.*MAIA_SCAN_MEMORY' "$host/out"; then ok "a setting nothing here reads any more is named"; else fail "left out: $(grep 'Left out' "$host/out")"; fi
    # A Compose file of yours that names a setting is something that reads it.
    setup --yes --no-up --database-in-use --dir "$host" COMPOSE_PROFILES=mx,scan >"$host/out" 2>&1
    if grep -q '^MAIA_WEB_HTTPS_LISTEN=' "$host/opt/.env" && ! grep -q '^MAIA_SMTP_HOST=' "$host/opt/.env"; then
        ok "one that a Compose file of yours names stays"
    else
        fail "after leaving the web interface out: $(grep -e HTTPS_LISTEN -e SMTP_HOST "$host/opt/.env")"
    fi
    host=$(new_host keeps-typo)
    printf 'COMPOSE_PROFILES=web,corn\n' >"$host/.env"
    refused "a part that .env misspells is no reason to install all of them" "'corn' is not one of" --yes --no-up --dir "$host"
    host=$(new_host keeps-broken)
    printf '%s\n' COMPOSE_PROFILES=web 'MAIA_SMTP_PASSWORD="open secret' MAIA_DB_PASSWORD=other >"$host/.env"
    cp "$host/.env" "$host/before"
    out=$(setup --yes --no-up --dir "$host" 2>&1) && fail "a quote that is never closed: accepted"
    if grep -q 'the quote that begins the value of MAIA_SMTP_PASSWORD is never closed' <<<"$out" && ! grep -q secret <<<"$out" \
            && cmp -s "$host/before" "$host/.env"; then
        ok "a quote that is never closed stops it, with the line named and nothing changed"
    else
        fail "a quote that is never closed: $out"
    fi
    printf '%s\n' COMPOSE_PROFILES=web MAIA_DB_HOST=db.example.com MAIA_DB_PASSWORD=x MAIA_SMTP_HOST=smtp.example.com 'MAIA PASSWORD=secret' >"$host/.env"
    setup --yes --no-up --database-in-use --dir "$host" MAIA_DIR="$host/opt" >"$host/out" 2>&1 || tail -n 4 "$host/out"
    if grep -q 'Docker Compose cannot read them: the lines that begin "MAIA..."$' "$host/out" && ! grep -q secret "$host/out" "$host/.env"; then
        ok "a line that is no setting is left out, which is said without what it holds"
    else
        fail "a line that is no setting: $(grep 'Left out' "$host/out"); $(grep secret "$host/.env")"
    fi
    # What .env leaves out has been at the containers' own defaults.
    host=$(new_host keeps-defaults)
    printf '%s\n' COMPOSE_PROFILES=web,cron MAIA_DB_HOST=db.example.com MAIA_DB_PASSWORD=x MAIA_SMTP_HOST=smtp.example.com \
        MAIA_SMTP_PORT=2525 MAIA_BASE_URL=https://m.example.com/maia MAIA_ADMIN_EMAIL=a@example.com >"$host/.env"
    setup --yes --no-up --database-in-use --dir "$host" MAIA_DIR="$host/opt" >"$host/out" 2>&1 || tail -n 4 "$host/out"
    expect "no line about logins has meant Maia's own passwords, and goes on doing so" "$host/.env" MAIA_AUTH_METHOD internal
    expect "a port without a kind of encryption is kept" "$host/.env" MAIA_SMTP_PORT 2525
    expect "no time zone has meant UTC" "$host/.env" TZ UTC
    sed -i.x 's/^MAIA_AUTH_METHOD=.*/MAIA_AUTH_METHOD=imap/' "$host/.env"
    setup --yes --no-up --database-in-use --dir "$host" MAIA_IMAP_HOST=imap.example.com >/dev/null 2>&1
    expect "no line about the login name has meant the part before the @" "$host/.env" MAIA_ADDRESS_REWRITING_TYPE 0
    # Maia's own database under a name of its own.
    host=$(new_host keeps-database)
    printf '%s\n' COMPOSE_PROFILES=database,web,cron MAIA_DB_NAME=mail MAIA_DB_USER=mailuser MAIA_DB_PASSWORD=x MAIA_AUTH_METHOD=internal \
        MAIA_SMTP_HOST=smtp.example.com MAIA_BASE_URL=https://m.example.com/maia MAIA_ADMIN_EMAIL=a@example.com MAIA_INTERNAL_ADDRESS=10.0.0.1 >"$host/.env"
    setup --yes --no-up --database-in-use --dir "$host" MAIA_DIR="$host/opt" >"$host/out" 2>&1 || tail -n 4 "$host/out"
    expect "the name of the database in maia-database is kept" "$host/.env" MAIA_DB_NAME mail
    expect "and its account's" "$host/.env" MAIA_DB_USER mailuser
    # maia-setup knows its own comments from yours: all it writes now, and all
    # it ever wrote (tests/env-comments.txt; a new wording is added there, and
    # the one it replaces goes into own_comments in maia-setup).
    unknown=$(awk '/^write_env\(\) \{/ { on = 1 } /^new_env=/ { on = 0 }
        on && /^ *echo "#.*"$/ { sub(/^ *echo "/, ""); sub(/"$/, ""); gsub(/\\"/, "\""); print }' "$root/maia-setup" \
        | grep -v -x -F -f "$root/tests/env-comments.txt") || true
    if [ -z "$unknown" ]; then ok "every comment it writes is in tests/env-comments.txt"; else fail "add to tests/env-comments.txt: $unknown"; fi
    host=$(new_host keeps-comments)
    { sed -e 's/\$compose_cmd/docker compose/' -e 's|\$(get MAIA_DIR)|/opt/maia|' "$root/tests/env-comments.txt"
      echo "# mine"; echo COMPOSE_PROFILES=web; } >"$host/.env"
    setup --yes --no-up --database-in-use --dir "$host" MAIA_DIR="$host/opt" MAIA_DB_HOST=db.example.com MAIA_DB_PASSWORD=x \
        MAIA_SMTP_HOST=smtp.example.com MAIA_AUTH_METHOD=internal >"$host/out" 2>&1 || tail -n 4 "$host/out"
    if [ "$(grep -B 1 '^COMPOSE_PROFILES' "$host/.env" | tr '\n' '|')" = "# mine|COMPOSE_PROFILES=web|" ] \
            && [ "$(grep -c '^# --- Mail filter' "$host/.env")" = 0 ] && ! grep -q '^# --- Other' "$host/.env"; then
        ok "its own comments, in every wording it has had, do not pile up as yours"
    else
        fail "comments taken for yours: $(grep -B 80 '^COMPOSE_PROFILES' "$host/.env"; sed -n '/^# --- Other/,$p' "$host/.env")"
    fi

    note "[${shell[*]}] answers that cannot be used"
    host=$(new_host bad)
    refused "a mail server name without a dot" "MAIA_MX_HOSTNAME.*full name" --yes --print --dir "$host" MAIA_MX_HOSTNAME=mx MAIA_BASE_URL=https://x.example.com
    refused "a web address that is neither a host name nor a full address" "MAIA_BASE_URL.*neither a host name" --yes --print --dir "$host" MAIA_MX_HOSTNAME=mx.example.com MAIA_BASE_URL=mailcp.example.com/maia
    refused "a web interface name without a dot" "MAIA_BASE_URL.*neither a host name" --yes --print --dir "$host" MAIA_MX_HOSTNAME=mx.example.com MAIA_BASE_URL=mailcp
    refused "a port out of range" "MAIA_DELIVER_PORT.*port number" --yes --print --dir "$host" "${all[@]}" MAIA_DELIVER_PORT=70000
    refused "an unknown kind of encryption" "MAIA_SMTP_SECURITY must be one of" --yes --print --dir "$host" "${all[@]}" MAIA_SMTP_SECURITY=tls
    refused "an unknown part" "COMPOSE_PROFILES.*not one of" --yes --print --dir "$host" "${all[@]}" COMPOSE_PROFILES=web,mail
    refused "a sender that is no address" "MAIA_ADMIN_EMAIL.*e-mail address" --yes --print --dir "$host" "${all[@]}" MAIA_ADMIN_EMAIL=postmaster
    refused "an unknown time zone" "TZ.*time zone" --yes --print --dir "$host" "${all[@]}" TZ=Mars/Olympus
    refused "a size that is none" "MAIA_MESSAGE_SIZE_LIMIT.*size" --yes --print --dir "$host" "${all[@]}" MAIA_MESSAGE_SIZE_LIMIT=big
    refused "a folder that is not a full path" "MAIA_DIR.*full path" --yes --print --dir "$host" "${all[@]}" MAIA_DIR=maia
    refused "an unknown option" "unknown option" --frobnicate
    refused "a folder without compose.yaml" "no compose.yaml" --yes --dir "$work"
    if [ ! -e "$host/.env" ]; then ok "--print and refused runs write nothing"; else fail "a .env was written"; fi
    out=$(setup --yes --print --dir "$host" "${all[@]}" MAIA_BASE_URL=https://mailcp.example.com/maia/// 2>&1)
    if grep -q '^MAIA_BASE_URL=https://mailcp.example.com/maia$' <<<"$out"; then ok "slashes at the end of the web address are dropped"; else fail "MAIA_BASE_URL: $(grep BASE_URL <<<"$out")"; fi

    note "[${shell[*]}] the web interface, given as a host name"
    host=$(new_host web)
    # web_address ANSWERS...: the address written for those answers.
    web_address() { setup --yes --print --dir "$host" MAIA_MX_HOSTNAME=mx.example.com "$@" 2>&1 | sed -n 's/^MAIA_BASE_URL=//p'; }
    out=$(web_address MAIA_BASE_URL=mailcp.example.com)
    if [ "$out" = https://mailcp.example.com/maia ]; then ok "a host name becomes https://, the name and /maia"; else fail "from a host name: '$out'"; fi
    out=$(web_address MAIA_BASE_URL=mailcp.example.com MAIA_URL_PATH=/mail/)
    if [ "$out" = https://mailcp.example.com/mail ]; then ok "with the path from MAIA_URL_PATH, when there is one"; else fail "with MAIA_URL_PATH=/mail/: '$out'"; fi
    out=$(web_address MAIA_BASE_URL=mailcp.example.com MAIA_URL_PATH=/)
    if [ "$out" = https://mailcp.example.com ]; then ok "and none for the top level"; else fail "with MAIA_URL_PATH=/: '$out'"; fi
    out=$(web_address MAIA_BASE_URL=http://10.0.0.5:8080/maia)
    if [ "$out" = http://10.0.0.5:8080/maia ]; then ok "an address typed out in full is taken as it is"; else fail "a full address: '$out'"; fi
    setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" MAIA_MX_HOSTNAME=mx.example.com MAIA_BASE_URL=http://10.0.0.5:8080/maia >/dev/null 2>&1
    setup --yes --no-up --dir "$host" MAIA_DELIVER_PORT=10025 >/dev/null 2>&1
    expect "and stays as it is when the tool runs again" "$host/.env" MAIA_BASE_URL http://10.0.0.5:8080/maia

    note "[${shell[*]}] the filter's memory and process count"
    host=$(new_host memory)
    # proposed MEGABYTES ANSWERS...: "ceiling processes" as written for a host with that much memory.
    proposed() {
        local mb=$1
        shift
        MAIA_SETUP_HOST_MEMORY_MB=$mb setup --yes --print --dir "$host" "${all[@]}" "$@" 2>&1 \
            | sed -n -e 's/^MAIA_SCAN_MEMORY=//p' -e 's/^MAIA_SCAN_PROCESSES=//p' | tr '\n' ' ' | sed 's/ $//'
    }
    # check_proposal TEXT WANT MEGABYTES ANSWERS...
    check_proposal() {
        local text=$1 want=$2 got
        shift 2
        got=$(proposed "$@")
        if [ "$got" = "$want" ]; then ok "$text: $got"; else fail "$text: got '$got', expected '$want'"; fi
    }
    check_proposal "a host with 2 GB gets 70% as the ceiling and the least number of processes" "1400M 2" 2048
    check_proposal "a host with 4 GB" "2800M 4" 4096
    check_proposal "a host with 8 GB" "5700M 14" 8192
    check_proposal "a host with 64 GB gets no more than 15 processes" "45800M 15" 65536
    check_proposal "a ceiling of 4G fits 8, as in .env.example" "4G 8" 8192 MAIA_SCAN_MEMORY=4G
    check_proposal "with no ceiling the count goes by 70% of the host" "0 14" 8192 MAIA_SCAN_MEMORY=0
    check_proposal "a count of your own is kept" "4G 12" 8192 MAIA_SCAN_MEMORY=4G MAIA_SCAN_PROCESSES=12
    # The reasoning is part of what the questions say.
    out=$(printf '%s\n' "" "" "mx.example.org" "" "" "" "" "" "n" | MAIA_SETUP_HOST_MEMORY_MB=2048 setup --plain --no-up --dir "$(new_host memory-tight)" 2>&1)
    if grep -q 'This host has 2.0 GB of memory. Proposed is 70% of that: 1400M' <<<"$out" \
            && grep -q 'ClamAV alone needs about 1500M' <<<"$out"; then
        ok "the questions show the host's memory, the reasoning, and a warning when it is tight"
    else
        fail "the memory questions on a small host:"; tail -n 30 <<<"$out"
    fi
    # Run again on a host that was given more memory: the field has the new
    # proposal, unless the ceiling was typed in a form of its own, and a new
    # ceiling brings its own number of messages.
    host=$(new_host memory-again)
    # again MEGABYTES CEILING COUNT: "ceiling processes" in .env after those
    # two answers ("" for Enter); what was asked is in $work/memory-asked.
    again() {
        # Five questions come before these two; Enter for all the others.
        { printf '%s\n' "" "" "" "" "" "$2" "$3"; printf '\n%.0s' {1..20}; } \
            | MAIA_SETUP_HOST_MEMORY_MB=$1 setup --plain --no-up --dir "$host" "${all[@]}" >"$work/memory-asked" 2>&1
        # The text is wrapped to the screen's width.
        tr -s ' \n' ' ' <"$work/memory-asked" >"$work/memory-asked.line"
        echo "$(value "$host/.env" MAIA_SCAN_MEMORY) $(value "$host/.env" MAIA_SCAN_PROCESSES)"
    }
    # check_again TEXT WANT PATTERN GOT: what .env has, and what the questions said.
    check_again() {
        if [ "$4" = "$2" ] && grep -q -e "$3" "$work/memory-asked.line"; then
            ok "$1: $4"
        else
            fail "$1: got '$4', expected '$2'"; grep -A 22 '^Memory ceiling' "$work/memory-asked"
        fi
    }
    setup_3gb() { MAIA_SETUP_HOST_MEMORY_MB=2900 setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" "${all[@]}" "$@" >/dev/null 2>&1; }
    setup_3gb
    got=$(again 2900 "" "")
    check_again "run again on the same host, nothing changes" "2000M 2" 'Proposed is 70% of that: 2000M\. Written' "$got"
    got=$(again 7940 "" "")
    check_again "with more memory, Enter takes the new proposal and the number that goes with it" "5500M 13" \
        'Proposed is 70% of that: 5500M\. It is 2000M so far\. Written.*\[5500M\]:.*Proposed for a ceiling of 5500M: 13\..*It is 2 so far\..*\[13\]:' "$got"
    got=$(again 2900 "" "")
    check_again "and with less memory again, the smaller one" "2000M 2" 'It is 5500M so far\..*\[2000M\]:' "$got"
    got=$(again 2900 4G "")
    check_again "a ceiling typed by hand is taken" "4G 8" 'Proposed for a ceiling of 4G: 8\.' "$got"
    got=$(again 7940 "" "")
    check_again "and stays in the field, whatever the memory" "4G 8" \
        'It is 4G so far, and stays that unless you change it here\..*\[4G\]:' "$got"
    got=$(again 7940 5500M "")
    check_again "a new ceiling offers the number that goes with it" "5500M 13" 'It is 8 so far\..*\[13\]:' "$got"
    got=$(again 7940 "" 9)
    check_again "a number of your own is taken" "5500M 9" 'Proposed for a ceiling of 5500M: 13\.' "$got"
    got=$(again 7940 "" "")
    check_again "and stays in the field while the ceiling is the same" "5500M 9" \
        'It is 9 so far, and stays that unless you change it here\..*\[9\]:' "$got"
    check_proposal "with --yes, a number of your own stays when the ceiling changes" "4G 9" 7940 MAIA_SCAN_MEMORY=4G
    rm -rf "$host/.env" "$host/opt"
    setup_3gb
    check_proposal "and one that came from the old ceiling follows the new one" "5500M 13" 7940 MAIA_SCAN_MEMORY=5500M
    check_proposal "with --yes alone, both stay" "2000M 2" 7940
    host=$(new_host memory)
    refused "a ceiling that is no amount of memory" "MAIA_SCAN_MEMORY.*amount of memory" --yes --print --dir "$host" "${all[@]}" MAIA_SCAN_MEMORY=lots
    refused "a process count of zero" "MAIA_SCAN_PROCESSES.*number of processes" --yes --print --dir "$host" "${all[@]}" MAIA_SCAN_PROCESSES=0
    out=$(setup --yes --print --dir "$host" COMPOSE_PROFILES=mx MAIA_DB_HOST=10.0.0.1 MAIA_DB_PASSWORD=secret \
        MAIA_MX_HOSTNAME=mx2.example.com MAIA_SCAN_HOST=10.0.0.2 MAIA_INTERNAL_ADDRESS=10.0.0.3 2>&1)
    if grep -q '^MAIA_SCAN_PROCESSES=8$' <<<"$out" && ! grep -q '^MAIA_SCAN_MEMORY=' <<<"$out"; then
        ok "a mail server without a filter is told the filter's count (8 unless given) and gets no ceiling"
    else
        fail "a mail server without a filter: $(grep MAIA_SCAN <<<"$out" | tr '\n' ' ')"
    fi
    out=$(setup --yes --print --dir "$host" COMPOSE_PROFILES=web MAIA_DB_HOST=10.0.0.1 MAIA_DB_PASSWORD=secret \
        MAIA_IMAP_HOST=ssl://mail.example.com MAIA_SMTP_HOST=mail.example.com 2>&1)
    if grep -q 'MAIA_SCAN_' <<<"$out"; then fail "a web interface alone gets filter settings"; else ok "a web interface alone gets no filter settings"; fi

    note "[${shell[*]}] a database server of your own, and no mail server on this host"
    host=$(new_host own)
    refused "the layout names what it needs" "MAIA_DB_HOST" --yes --dir "$host" COMPOSE_PROFILES=scan,web,cron
    setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" COMPOSE_PROFILES=cron,scan,web \
        MAIA_DB_TYPE=pgsql MAIA_DB_HOST=db.example.com MAIA_DB_PASSWORD=secret MAIA_DB_PORT=5433 \
        MAIA_MAIL_DOMAIN=example.com MAIA_BASE_URL=https://mailcp.example.com/maia \
        MAIA_AUTH_METHOD=internal MAIA_SMTP_HOST=mail.example.com \
        MAIA_INTERNAL_ADDRESS=127.0.0.1 >"$host/out" 2>&1 || { fail "setup without database and mail server"; cat "$host/out"; }
    expect "the parts, in the usual order" "$host/.env" COMPOSE_PROFILES scan,web,cron
    expect "the filter's port is published" "$host/.env" COMPOSE_FILE compose.yaml:compose.multihost.yaml
    expect "on the address given" "$host/.env" MAIA_INTERNAL_ADDRESS 127.0.0.1
    expect "the database type" "$host/.env" MAIA_DB_TYPE pgsql
    expect "the database port, when one is given" "$host/.env" MAIA_DB_PORT 5433
    expect "the database account defaults to maia" "$host/.env" MAIA_DB_USER maia
    if grep -q -e '^MAIA_MX_HOSTNAME=' -e '^MAIA_IMAP_HOST=' -e '^MAIA_DELIVER_HOST=' "$host/.env"; then
        fail "settings of parts that do not run here"
    else
        ok "no settings for the mail server, and none for IMAP with Maia's own passwords"
    fi
    # --yes takes a database elsewhere to be one Maia uses already: it has
    # its administrators and domains, and needs no maia-db-init.
    if ! grep -q -e 'maia-db-init' -e 'maia-create-admin' -e 'Check your domains' "$host/out" \
            && grep -q '^  [0-9]\. Log in as before, at$' "$host/out" && grep -q '^     https://mailcp.example.com:6141/maia/$' "$host/out" \
            && grep -q 'Your administrators, domains and their filtering are as that' "$host/out" \
            && grep -q "give this host's address as" "$host/out" && ! grep -q -i 'postfix' "$host/out"; then
        ok "a database in use (--yes): log in as before; no maia-db-init, administrator or domains to set up; the mail servers on other hosts"
    else
        fail "next steps, a database in use:"; cat "$host/out"
    fi
    host=$(new_host own-new)
    setup --yes --no-up --database-new --dir "$host" MAIA_DIR="$host/opt" COMPOSE_PROFILES=cron,scan,web \
        MAIA_DB_TYPE=pgsql MAIA_DB_HOST=db.example.com MAIA_DB_PASSWORD=secret \
        MAIA_MAIL_DOMAIN=example.com MAIA_BASE_URL=https://mailcp.example.com/maia \
        MAIA_AUTH_METHOD=internal MAIA_SMTP_HOST=mail.example.com \
        MAIA_INTERNAL_ADDRESS=127.0.0.1 >"$host/out" 2>&1 || { fail "setup with --database-new"; cat "$host/out"; }
    if grep -q 'maia-db-init' "$host/out" && grep -q 'maia-create-admin' "$host/out" && grep -q 'Check your domains' "$host/out" \
            && ! grep -q 'Log in as before' "$host/out"; then
        ok "a new database (--database-new): the next steps name maia-db-init, maia-create-admin and the domains"
    else
        fail "next steps, a new database:"; cat "$host/out"
    fi
    # Asked, as plain text: Enter takes "in use", 2 takes "new".
    for answer in "" 2; do
        host=$(new_host "own-ask$answer")
        { printf '%s\n' "$answer"; yes "" 2>/dev/null | head -n 40; } | setup --no-up --dir "$host" MAIA_DIR="$host/opt" COMPOSE_PROFILES=cron,scan,web \
            MAIA_DB_TYPE=pgsql MAIA_DB_HOST=db.example.com MAIA_DB_NAME=maia MAIA_DB_USER=maia MAIA_DB_PASSWORD=secret \
            MAIA_MAIL_DOMAIN=example.com MAIA_BASE_URL=https://mailcp.example.com/maia MAIA_WEB_HTTPS_LISTEN=127.0.0.1:6141 \
            MAIA_AUTH_METHOD=internal MAIA_SMTP_HOST=mail.example.com MAIA_SMTP_SECURITY=starttls MAIA_SMTP_PORT=587 \
            MAIA_SMTP_USER= MAIA_SMTP_PASSWORD= MAIA_ADMIN_EMAIL=postmaster@example.com TZ=UTC \
            MAIA_INTERNAL_ADDRESS=127.0.0.1 MAIA_TRUSTED_HOSTS=10.0.0.0/8 >"$host/out" 2>&1
        if [ -z "$answer" ]; then
            _use="already in use by Maia" _step='Log in as before'
        else
            _use="new" _step='maia-db-init'
        fi
        if grep -q '^Is Maia already using this database?$' "$host/out" && grep -q 'Number \[1\]' "$host/out" \
                && grep -q "Database: pgsql, maia@db.example.com/maia, $_use\$" "$host/out" && grep -q "$_step" "$host/out" \
                && [ -f "$host/opt/.env" ] && ! grep -q -i 'in.use\|DATABASE_NEW' "$host/opt/.env"; then
            ok "asked, answered with '${answer:-Enter}': the summary says '$_use', the next steps follow, and .env does not keep it"
        else
            fail "the question about the database, answered with '${answer:-Enter}':"; tail -n 40 "$host/out"
        fi
    done
    if [ "$(cd "$host/opt" && ls | tr '\n' ' ')" = "cron scan spamassassin templates web " ]; then ok "only the folders of the parts that run here"; else fail "folders: $(ls "$host/opt" | tr '\n' ' ')"; fi

    # A new Maia (the first question on a new host), then the parts
    # question's middle answer: everything but the database. The mail server
    # is part of it.
    host=$(new_host own-database)
    out=$({ echo 1; echo 2; yes "" 2>/dev/null | head -n 80; } | setup --no-up --dir "$host" MAIA_DIR="$host/opt" \
        MAIA_DB_HOST=db.example.com MAIA_DB_PASSWORD=secret MAIA_MX_HOSTNAME=mx.example.com \
        MAIA_DELIVER_HOST=mail.example.com MAIA_BASE_URL=https://mailcp.example.com/maia 2>&1) || true
    if grep -q 'Everything but the database; I have a database server' <<<"$out" && ! grep -q -i 'postfix' <<<"$out"; then
        ok "the first question offers everything but the database, and no longer a Postfix of your own"
    else
        fail "the first question: $(grep -n -i -e 'everything' -e 'postfix' <<<"$out" | head -n 6)"
    fi
    if [ -e "$host/.env" ]; then
        expect "that answer keeps the mail server on this host" "$host/.env" COMPOSE_PROFILES mx,scan,web,cron
        expect "and asks for the database server" "$host/.env" MAIA_DB_HOST db.example.com
    else
        fail "everything but the database, answered through a pipe, wrote no .env: $(tail -n 6 <<<"$out")"
    fi

    note "[${shell[*]}] one host of several"
    host=$(new_host split-a)
    touch "$host/compose.override.yaml"
    setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" COMPOSE_PROFILES=database,web,cron \
        MAIA_BASE_URL=https://mailcp.example.com/maia MAIA_SMTP_HOST=mail.example.com MAIA_IMAP_HOST=ssl://mail.example.com \
        MAIA_ADMIN_EMAIL=postmaster@example.com MAIA_INTERNAL_ADDRESS=10.0.0.1 "MAIA_TRUSTED_HOSTS=10.0.0.2 10.0.0.3" \
        MAIA_REINJECT_HOST=10.0.0.2 >/dev/null 2>&1 || fail "setup for the database host"
    expect "database host: its ports are published, and a compose.override.yaml stays in use" "$host/.env" COMPOSE_FILE compose.yaml:compose.multihost.yaml:compose.override.yaml
    if grep -q '^MAIA_TRUSTED_HOSTS=' "$host/.env"; then
        fail "database host: who may connect is written, though nothing here reads it"
    else
        ok "database host: who may connect is not written, even when given; nothing here reads it"
    fi
    printf 'MAIA_TRUSTED_HOSTS=10.0.0.2\n' >>"$host/.env"
    expect "database host: where released mail goes" "$host/.env" MAIA_REINJECT_HOST 10.0.0.2
    if grep -q 'MAIA_MAIL_DOMAIN' "$host/.env"; then
        fail "database host: a mail domain nobody gave was written"
    else
        ok "database host: no mail domain is needed, and none is written"
    fi
    setup --yes --no-up --dir "$host" MAIA_MAIL_DOMAIN=example.com >/dev/null 2>&1 || fail "database host: setup again with a mail domain"
    if grep -q '^MAIA_TRUSTED_HOSTS=' "$host/.env"; then
        fail "database host: an old who-may-connect line stays in .env"
    else
        ok "database host: an old who-may-connect line is dropped on the next run"
    fi
    expect "database host: a mail domain that is given is kept for the database's first start" "$host/.env" MAIA_MAIL_DOMAIN example.com
    setup --yes --no-up --dir "$host" >/dev/null 2>&1 || fail "database host: setup once more"
    expect "database host: and it stays there on the next run" "$host/.env" MAIA_MAIL_DOMAIN example.com
    host=$(new_host split-b)
    setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" COMPOSE_PROFILES=mx,scan \
        MAIA_DB_HOST=10.0.0.1 MAIA_DB_PASSWORD=secret MAIA_MX_HOSTNAME=mx1.example.com \
        MAIA_INTERNAL_ADDRESS=10.0.0.2 "MAIA_TRUSTED_HOSTS=10.0.0.1 10.0.0.3" >/dev/null 2>&1 || fail "setup for a mail host"
    expect "mail host: the database elsewhere" "$host/.env" MAIA_DB_HOST 10.0.0.1
    expect "mail host: MariaDB unless told otherwise" "$host/.env" MAIA_DB_TYPE mysql
    if grep -q -e '^MAIA_BASE_URL=' -e '^MAIA_SMTP_HOST=' -e '^MAIA_AUTH_METHOD=' -e '^MAIA_ADMIN_EMAIL=' "$host/.env"; then
        fail "mail host: settings of the web interface"
    else
        ok "mail host: nothing about the web interface or outgoing mail"
    fi
    host=$(new_host split-c)
    setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" COMPOSE_PROFILES=mx MAIA_DB_HOST=10.0.0.1 MAIA_DB_PASSWORD=secret \
        MAIA_MX_HOSTNAME=mx2.example.com MAIA_SCAN_HOST=10.0.0.2 MAIA_INTERNAL_ADDRESS=10.0.0.3 MAIA_TRUSTED_HOSTS=10.0.0.2 >/dev/null 2>&1 \
        || fail "setup for a mail server without a filter"
    expect "a mail server alone is told where its filter is" "$host/.env" MAIA_SCAN_HOST 10.0.0.2

    # What the address question says about the ports it opens, what the next
    # question says the address list covers, and the firewall in the next
    # steps: each names only the ports this host's parts open.
    host=$(new_host ports-mail)
    out=$(yes "" 2>/dev/null | head -n 40 | setup --no-up --dir "$host" MAIA_DIR="$host/opt" COMPOSE_PROFILES=mx,scan \
        MAIA_DB_HOST=10.0.0.1 MAIA_DB_PASSWORD=secret MAIA_MX_HOSTNAME=mx1.example.com 2>&1) || true
    question=$(sed -n "/^This host's address for the other hosts/,/^  : /p" <<<"$out" | sed -n '1,/^  : /p' | tr -s ' \n' '  ')
    if grep -q "It may be this host's public address" <<<"$question" \
            && grep -q "These ports open on it: the mail filter (10024) and the mail server's unfiltered port (10025)" <<<"$question" \
            && grep -q "through to 10024 and 10025 in a firewall" <<<"$question" && grep -q "go around ufw" <<<"$question" \
            && ! grep -q 3306 <<<"$question"; then
        ok "mail host: the address may be public, and the question names 10024 and 10025, a firewall and ufw"
    else
        fail "mail host, the address question: $question"
    fi
    out=$(yes "" 2>/dev/null | head -n 40 | setup --no-up --dir "$host" MAIA_DIR="$host/opt" COMPOSE_PROFILES=mx,scan \
        MAIA_DB_HOST=10.0.0.1 MAIA_DB_PASSWORD=secret MAIA_MX_HOSTNAME=mx1.example.com MAIA_INTERNAL_ADDRESS=10.0.0.2 2>&1) || true
    question=$(sed -n '/^Who may connect/,/^  : /p' <<<"$out" | tr -s ' \n' '  ')
    if grep -q "The database is not covered by this list" <<<"$question" \
            && grep -q "root account cannot be reached over the network" <<<"$question"; then
        ok "the address list says it does not cover the database, and why that is all right"
    else
        fail "the who-may-connect question: $question"
    fi
    next=$(sed -n '/^What comes next/,$p' <<<"$out" | tr -s ' \n' '  ')
    if grep -q "let only your server subnets reach 10.0.0.2 on ports 10024 and 10025" <<<"$next" \
            && grep -q '"Ports: public and internal"' <<<"$next"; then
        ok "mail host: the next steps ask for a firewall on 10024 and 10025 and point to the page with the rules"
    else
        fail "mail host, next steps: $next"
    fi
    host=$(new_host ports-database)
    out=$(yes "" 2>/dev/null | head -n 40 | setup --no-up --dir "$host" MAIA_DIR="$host/opt" COMPOSE_PROFILES=database,web,cron \
        MAIA_BASE_URL=https://mailcp.example.com/maia MAIA_SMTP_HOST=mail.example.com MAIA_IMAP_HOST=ssl://mail.example.com \
        MAIA_ADMIN_EMAIL=postmaster@example.com MAIA_REINJECT_HOST=10.0.0.2 2>&1) || true
    question=$(sed -n "/^This host's address for the other hosts/,/^  : /p" <<<"$out" | sed -n '1,/^  : /p' | tr -s ' \n' '  ')
    if grep -q "This port opens on it: the database (3306). It is not encrypted" <<<"$question" \
            && grep -q "Let only your server subnets through to 3306 in a firewall" <<<"$question" \
            && ! grep -q -e 1002 -e "next question" <<<"$question"; then
        ok "database host: the question names port 3306 alone, and no question about who may connect to come"
    else
        fail "database host, the address question: $question"
    fi
    out=$(setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" COMPOSE_PROFILES=database,web,cron \
        MAIA_BASE_URL=https://mailcp.example.com/maia MAIA_SMTP_HOST=mail.example.com MAIA_IMAP_HOST=ssl://mail.example.com \
        MAIA_ADMIN_EMAIL=postmaster@example.com MAIA_REINJECT_HOST=10.0.0.2 MAIA_INTERNAL_ADDRESS=10.0.0.1 2>&1) \
        || fail "database host: setup with the address"
    next=$(sed -n '/^What comes next/,$p' <<<"$out" | tr -s ' \n' '  ')
    if grep -q "let only your server subnets reach 10.0.0.1 on port 3306\." <<<"$next"; then
        ok "database host: the next steps ask for a firewall on port 3306"
    else
        fail "database host, next steps: $next"
    fi
    out=$(yes "" 2>/dev/null | head -n 40 | setup --no-up --dir "$host" MAIA_INTERNAL_ADDRESS=10.0.0.1 2>&1) || true
    if grep -q '^Who may connect' <<<"$out"; then
        fail "database host: who may connect is asked, though nothing here reads it"
    else
        ok "database host: who may connect is not asked"
    fi

    # --- DNS resolvers for the blocklists ---------------------------------------
    note "[${shell[*]}] DNS resolvers for the filter and the mail server"
    printf 'nameserver 8.8.8.8\nnameserver 192.0.2.1\n' >"$work/resolv-public"
    printf 'nameserver 127.0.0.53\noptions edns0\n' >"$work/resolv-stub"
    printf 'nameserver 192.0.2.7\n' >"$work/resolv-behind-stub"
    printf 'nameserver 127.0.0.1\n' >"$work/resolv-loop"
    # resolver_question RESOLV.CONF [RESOLVED.CONF]: the question's text, flattened.
    resolver_question() {
        local host
        host=$(new_host dns-question)
        yes "" 2>/dev/null | head -n 40 | MAIA_SETUP_RESOLV_CONF=$1 MAIA_SETUP_RESOLVED_CONF=${2:-/nonexistent} \
            setup --no-up --dir "$host" MAIA_DIR="$host/opt" COMPOSE_PROFILES=mx,scan MAIA_DB_HOST=10.0.0.1 \
            MAIA_DB_PASSWORD=secret MAIA_MX_HOSTNAME=mx1.example.com MAIA_DELIVER_HOST=mail.example.com \
            MAIA_INTERNAL_ADDRESS=10.0.0.2 MAIA_TRUSTED_HOSTS=10.0.0.1 2>&1 \
            | sed -n '/^DNS resolvers for the blocklists/,/^  \[/p' | tr -s ' \n' '  '
    }
    question=$(resolver_question "$work/resolv-public")
    if grep -q "refuse questions that come through the big public resolvers" <<<"$question" \
            && grep -q "This host uses: 8.8.8.8 192.0.2.1. Of these, 8.8.8.8 is a public resolver" <<<"$question"; then
        ok "the question says why, and names the public resolver this host uses"
    else
        fail "resolver question, public: $question"
    fi
    question=$(resolver_question "$work/resolv-stub" "$work/resolv-behind-stub")
    if grep -q "This host uses: 192.0.2.7. Left empty" <<<"$question"; then
        ok "behind systemd-resolved, it names the resolvers resolved forwards to"
    else
        fail "resolver question, systemd-resolved: $question"
    fi
    question=$(resolver_question "$work/resolv-loop")
    if grep -q "a resolver on this host itself (127.0.0.1). Left empty, the containers reach it through Docker" <<<"$question"; then
        ok "a resolver on the host's loopback: left empty it is reached, and how to name it"
    else
        fail "resolver question, loopback: $question"
    fi
    host=$(new_host dns-named)
    if setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" COMPOSE_PROFILES=mx,scan MAIA_DB_HOST=10.0.0.1 \
            MAIA_DB_PASSWORD=secret MAIA_MX_HOSTNAME=mx1.example.com MAIA_DELIVER_HOST=mail.example.com \
            MAIA_INTERNAL_ADDRESS=10.0.0.2 MAIA_TRUSTED_HOSTS=10.0.0.1 "MAIA_DNS_RESOLVERS=192.0.2.53 2001:db8::53" >/dev/null 2>&1; then
        expect "named resolvers are written to .env" "$host/.env" MAIA_DNS_RESOLVERS "192.0.2.53 2001:db8::53"
        expect "and compose.dns.yaml joins COMPOSE_FILE, after compose.multihost.yaml" "$host/.env" COMPOSE_FILE \
            "compose.yaml:compose.multihost.yaml:$host/opt/compose.dns.yaml"
        if [ "$(grep -c -e '^      - "192.0.2.53"$' -e '^      - "2001:db8::53"$' "$host/opt/compose.dns.yaml" 2>/dev/null)" = 4 ] \
                && grep -q '^  maia-scan:$' "$host/opt/compose.dns.yaml" && grep -q '^  maia-mx:$' "$host/opt/compose.dns.yaml"; then
            ok "compose.dns.yaml gives both resolvers to maia-scan and maia-mx"
        else
            fail "compose.dns.yaml: $(cat "$host/opt/compose.dns.yaml" 2>&1)"
        fi
    else
        fail "setup with named resolvers"
    fi
    setup --yes --no-up --dir "$host" MAIA_DNS_RESOLVERS=192.0.2.54 >/dev/null 2>&1 || fail "setup with another resolver"
    if grep -q '"192.0.2.54"' "$host/opt/compose.dns.yaml" && ! grep -q 192.0.2.53 "$host/opt/compose.dns.yaml"; then
        ok "another answer rewrites compose.dns.yaml"
    else
        fail "after another answer: $(cat "$host/opt/compose.dns.yaml" 2>&1)"
    fi
    setup --yes --no-up --dir "$host" MAIA_DNS_RESOLVERS= >/dev/null 2>&1 || fail "setup with the resolvers emptied"
    if [ ! -e "$host/opt/compose.dns.yaml" ] \
            && [ "$(value "$host/.env" COMPOSE_FILE)" = compose.yaml:compose.multihost.yaml ]; then
        ok "emptied, compose.dns.yaml is removed and COMPOSE_FILE no longer names it"
    else
        fail "after emptying: COMPOSE_FILE is '$(value "$host/.env" COMPOSE_FILE)'; $(ls "$host/opt")"
    fi
    refused "a loopback resolver is refused, with the reason" "Inside the containers it is the container itself" \
        --yes --no-up --dir "$host" MAIA_DNS_RESOLVERS=127.0.0.1
    refused "an answer that is not an address is refused" "is not an IP address" \
        --yes --no-up --dir "$host" MAIA_DNS_RESOLVERS=resolver.example.com
    host=$(new_host dns-database)
    out=$(yes "" 2>/dev/null | head -n 40 | setup --no-up --dir "$host" MAIA_DIR="$host/opt" COMPOSE_PROFILES=database,web,cron \
        MAIA_BASE_URL=https://mailcp.example.com/maia MAIA_SMTP_HOST=mail.example.com MAIA_IMAP_HOST=ssl://mail.example.com \
        MAIA_ADMIN_EMAIL=postmaster@example.com MAIA_REINJECT_HOST=10.0.0.2 MAIA_INTERNAL_ADDRESS=10.0.0.1 2>&1) || true
    if grep -q '^DNS resolvers for the blocklists' <<<"$out"; then
        fail "a host without the filter or the mail server is asked for resolvers"
    else
        ok "a host without the filter or the mail server is not asked for resolvers"
    fi
    host=$(new_host web-only)
    setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" COMPOSE_PROFILES=web MAIA_DB_HOST=10.0.0.1 MAIA_DB_PASSWORD=secret \
        MAIA_IMAP_HOST=ssl://mail.example.com MAIA_SMTP_HOST=mail.example.com >/dev/null 2>&1 \
        || fail "setup for a second web interface"
    if grep -q -e '^COMPOSE_FILE=' -e '^MAIA_INTERNAL_ADDRESS=' "$host/.env"; then
        fail "a web interface alone publishes ports for other hosts"
    else
        ok "a web interface alone publishes nothing for other hosts"
    fi

    note "[${shell[*]}] starting the containers"
    host=$(new_host start)
    if DOCKER_LOG="$host/docker.log" setup --yes --up --dir "$host" MAIA_DIR="$host/opt" "${all[@]}" >"$host/out" 2>&1 \
            && grep -q -F "docker compose up -d --build (in $host)" "$host/docker.log"; then
        ok "--up runs docker compose up -d --build in the folder that has compose.yaml"
    else
        fail "--up did not start the containers"; cat "$host/out"
    fi
    if grep -q 'Build the images and start' "$host/out"; then fail "the next steps still say to start the containers"; else ok "and the next steps no longer mention starting"; fi
    : >"$host/docker.log"
    setup --yes --dir "$host" >/dev/null 2>&1
    if grep -q 'compose up' "$host/docker.log"; then fail "--yes alone started the containers"; else ok "--yes alone starts nothing"; fi
    if DOCKER_UP=1 setup --yes --up --dir "$host" MAIA_DELIVER_PORT=10025 >"$host/out" 2>&1; then
        fail "a failed start was reported as success"
    elif grep -q 'did not finish' "$host/out" && [ "$(value "$host/.env" MAIA_DELIVER_PORT)" = 10025 ]; then
        ok "when the start fails, that is said, and .env is written all the same"
    else
        fail "a failed start: $(tail -n 3 "$host/out")"
    fi
    if DOCKER_COMPOSE=missing setup --yes --up --dir "$host" >"$host/out" 2>&1; then
        fail "--up without Docker Compose was reported as success"
    elif grep -q 'Docker Compose was not found' "$host/out"; then
        ok "without Docker Compose on the host, --up says so"
    else
        fail "--up without Docker Compose: $(tail -n 3 "$host/out")"
    fi
    # Asked as plain text: every answer kept with Enter, then the offer to build and start.
    : >"$host/docker.log"
    printf '%s\n' "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "n" | DOCKER_LOG="$host/docker.log" setup --dir "$host" >"$host/out" 2>&1
    if grep -q 'Build the images and start Maia now?' "$host/out" && ! grep -q 'compose up' "$host/docker.log"; then
        ok "the last question offers to start the containers, and \"no\" starts nothing"
    else
        fail "the offer to start: $(tail -n 5 "$host/out")"
    fi
    printf '%s\n' "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" | DOCKER_LOG="$host/docker.log" setup --dir "$host" >"$host/out" 2>&1
    if grep -q -F "docker compose up -d --build (in $host)" "$host/docker.log"; then
        ok "Enter at that question starts them"
    else
        fail "Enter at the offer to start did not start the containers: $(tail -n 5 "$host/out")"
    fi
    # What to do from then on, for someone new to containers.
    if [ "$(sed -n '/^From now on:$/,/^$/p' "$host/out" | grep -c -x -F -e "      cd $host" -e '      ./maia-setup --check --mail=you@example.com' \
                -e '      git pull' -e '      docker compose up -d --build')" = 6 ] \
            && grep -q 'Give the containers a minute or two to start' "$host/out"; then
        ok "the end says how to check it, after a minute and after every change, and how to upgrade"
    else
        fail "the closing text: $(sed -n '/^From now on:$/,$p' "$host/out")"
    fi
    setup --yes --no-up --database-in-use --print --dir "$host" >/dev/null 2>&1
    host=$(new_host closing-web)
    setup --yes --no-up --database-in-use --dir "$host" MAIA_DIR="$host/opt" COMPOSE_PROFILES=web MAIA_DB_HOST=10.0.0.1 MAIA_DB_PASSWORD=x \
        MAIA_AUTH_METHOD=internal MAIA_SMTP_HOST=mail.example.com >"$host/out" 2>&1
    if grep -q -x -F '      ./maia-setup --check' "$host/out" && ! grep -q -e '--mail=' "$host/out"; then
        ok "without the mail server here, the check is named without --mail"
    else
        fail "the closing text of a web interface alone: $(sed -n '/^From now on:$/,$p' "$host/out")"
    fi

    # After a start, it offers to wait for the containers and to check them.
    host=$work/start
    : >"$host/docker.log"
    { printf '%s\n' "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" other "nobody" "you@example.com"; } \
        | CONTAINERS_UP=1 DOCKER_LOG="$host/docker.log" setup --dir "$host" >"$host/out" 2>&1
    status=$?
    if [ "$status" = 0 ] && grep -q '^Check this Maia now?' "$host/out" && grep -q "'nobody' is not an e-mail address" "$host/out" \
            && grep -q '^  maia-web is ready$' "$host/out" && grep -q '^  maia-scan is ready$' "$host/out" \
            && [ "$(grep -c 'State.Health.Status.* id-maia-scan ' "$host/docker.log")" -ge 2 ] \
            && [ "$(grep -n '^  maia-scan is ready$' "$host/out" | cut -d: -f1)" -lt "$(grep -n '^==> Three messages to you@example.com' "$host/out" | cut -d: -f1)" ] \
            && [ "$(grep -n '^==> Three messages to' "$host/out" | cut -d: -f1)" -lt "$(grep -n '^What comes next:' "$host/out" | cut -d: -f1)" ] \
            && grep -q 'To check that all is well, as just now' "$host/out"; then
        ok "after the start it waits until every container is ready, checks them with the test messages, and then says what comes next"
    else
        fail "the check after the start (status $status): $(sed -n '/^Check this Maia now/,$p' "$host/out" | head -n 60)"
    fi
    { printf '%s\n' "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" no; } \
        | CONTAINERS_UP=1 DOCKER_LOG="$host/docker.log" setup --dir "$host" >"$host/out" 2>&1
    if grep -q '^Check this Maia now?' "$host/out" && ! grep -q '^==> ' "$host/out" && grep -q '^What comes next:' "$host/out"; then
        ok "\"no\" goes straight on to what comes next"
    else
        fail "no check wanted: $(sed -n '/^Check this Maia now/,$p' "$host/out" | head -n 20)"
    fi
    CONTAINERS_UP=1 setup --yes --up --dir "$host" >"$host/out" 2>&1
    if grep -q -e '^Check this Maia now?' -e '^==> ' "$host/out"; then fail "--yes --up checks unasked"; else ok "--yes --up neither asks nor waits"; fi

    note "[${shell[*]}] --help"
    help=$(setup --help 2>&1)
    status=$?
    if [ "$status" = 0 ] && [ "$(wc -l <<<"$help")" -le 45 ] && grep -q -F 'import the configuration of an earlier Maia' <<<"$help" \
            && grep -q -F 'join this host to an existing Maia container' <<<"$help" && grep -q -F -e '--help TOPIC' <<<"$help"; then
        ok "--help is short, and names --help TOPIC"
    else
        fail "--help (status $status, $(wc -l <<<"$help") lines): $help"
    fi
    missing=""
    for topic in $(sed -n '/--help TOPIC$/,$p' <<<"$help" | sed 1d | awk '{ print $1 }'); do
        setup --help "$topic" >"$work/topic" 2>&1 && [ -s "$work/topic" ] || missing="$missing $topic"
        setup --help="$topic" 2>&1 | cmp -s - "$work/topic" || missing="$missing --help=$topic"
    done
    [ "$(setup --help --join)" = "$(setup --help join)" ] || missing="$missing --help --join"
    for topic in $(sed -n 's/^= //p' "$root/setup/help.txt"); do
        [ "$topic" = main ] || grep -q "^  $topic " <<<"$help" || missing="$missing $topic(not listed)"
    done
    if [ -z "$missing" ]; then ok "every topic it lists is there, and it lists every one"; else fail "topics:$missing"; fi
    # Every option that maia-setup takes is explained somewhere.
    setup --help all >"$work/help-all" 2>&1
    missing=""
    for option in $(sed -n '/^while \[ "\$#" -gt 0 \]/,/^done/p' "$root/maia-setup" | grep -o -e '^        --[a-z -|]*)' | grep -o -e '--[a-z-]*' | sort -u); do
        case "$option" in --non-interactive | --help | --from) continue ;; esac
        grep -q -e "$option\([^a-z-]\|\$\)" "$work/help-all" || missing="$missing $option"
    done
    if [ -z "$missing" ] && ! awk 'length > 79 { exit 1 }' "$work/help-all" ; then missing=" (lines over 79 columns)"; fi
    if [ -z "$missing" ]; then ok "--help all explains every option, in lines of 79 columns at most"; else fail "--help all:$missing"; fi
    refused "a topic that it does not have" "no topic 'nope'. It has: settings import join" --help nope
    refused "--from, as --import was called" "--from is called --import now: ./maia-setup --import DIR" --from "$work"

    note "[${shell[*]}] a database in use, looked at before the start (maia-db-check)"
    # The stand-in for Docker prints DB_REPORT for "maia-db-check --report".
    local own=(COMPOSE_PROFILES=cron,scan,web MAIA_DB_TYPE=pgsql MAIA_DB_HOST=db.example.com MAIA_DB_NAME=maia
               MAIA_DB_USER=maia MAIA_DB_PASSWORD=secret MAIA_MAIL_DOMAIN=example.com
               MAIA_BASE_URL=https://mailcp.example.com/maia MAIA_WEB_HTTPS_LISTEN=127.0.0.1:6141 MAIA_AUTH_METHOD=internal
               MAIA_SMTP_HOST=mail.example.com MAIA_SMTP_SECURITY=starttls MAIA_SMTP_PORT=587 MAIA_SMTP_USER= MAIA_SMTP_PASSWORD=
               MAIA_ADMIN_EMAIL=postmaster@example.com TZ=UTC MAIA_INTERNAL_ADDRESS=127.0.0.1 MAIA_TRUSTED_HOSTS=10.0.0.0/8)
    local old_db=$work/report-old.txt
    printf '%s\n' "report status=ok" "report version=PostgreSQL 16.4" "report size_mb=2300" "report tables=all" \
        "report layout=upgrade" "report layout_line=To bring it to the current layout:" \
        "report layout_line=  - users.email: text to bytea" \
        "report bayes_name=vscan 2425342" "report bayes_name=maia 12" "report bayes_accounts=3" \
        "report txrep_name=vscan 93893" "report bayes_user=maia" "report txrep_user=maia" \
        "report bayes_sql=1" "report txrep_sql=1" "report backup=yes" >"$old_db"
    # dbrun ARGS...: maia-setup for $host with that database; the stand-ins'
    # calls, without "compose version", in $host/calls. dbsetup NAME ARGS...:
    # the same for a new host NAME.
    dbrun() {
        DOCKER_LOG="$host/log" setup --dir "$host" MAIA_DIR="$host/opt" "${own[@]}" "$@" >"$host/out" 2>&1
        local status=$?
        grep -v 'compose version' "$host/log" 2>/dev/null | sed -e "s| (in $host)\$||" -e "s|$host|HOST|g" >"$host/calls"
        return "$status"
    }
    dbsetup() {
        host=$(new_host "$1")
        shift
        dbrun "$@"
    }
    calls() { tr '\n' '|' <"$host/calls" | sed 's/|$//'; }

    if dbsetup db-plain --yes --up --database-in-use \
            && [ "$(calls)" = "docker compose build|docker compose run --rm --no-deps -T maia-cron maia-db-check --report|docker compose up -d" ] \
            && ! grep -q '^MAIA_BAYES_USER=' "$host/opt/.env" && grep -q 'layout: the current one' "$host/out"; then
        ok "--up: the images are built, maia-db-check looks at the database from maia-cron, and with nothing to say the containers start"
    else
        fail "a database in use with nothing to say: $(calls); $(tail -n 5 "$host/out")"
    fi
    if grep -q 'If this replaces an earlier Maia that used this database' "$host/out" && grep -q 'stop its maiad and its cron jobs' "$host/out" \
            && grep -q '^Examining the database with maia-db-check, from the maia-cron container (read-only)$' "$host/out"; then
        ok "the next steps say what is left to do when an earlier installation is replaced"
    else
        fail "no steps for replacing an earlier installation: $(grep Examining "$host/out"); $(sed -n '/What comes next/,$p' "$host/out" | head -n 20)"
    fi

    if DB_REPORT=$old_db dbsetup db-keep --yes --up --database-in-use \
            && [ "$(calls)" = "docker compose build|docker compose run --rm --no-deps -T maia-cron maia-db-check --report|docker compose up -d" ] \
            && [ "$(value "$host/opt/.env" MAIA_BAYES_USER)" = vscan ] && ! grep -q '^MAIA_TXREP_USER=' "$host/opt/.env" \
            && grep -q 'layout: an older one; left as it is (--db-layout upgrade upgrades it)' "$host/out" \
            && grep -q 'keeping those names: vscan; what is under the others stays unused. --db-names migrate' "$host/out"; then
        ok "--yes with data under other names and an older layout: the names it has go to .env, the database is not changed"
    else
        fail "--yes, older names and layout: $(calls); $(grep -A1 'SpamAssassin' "$host/opt/.env"); $(tail -n 12 "$host/out")"
    fi

    if DB_REPORT=$old_db dbsetup db-change --yes --up --database-in-use --db-layout upgrade --db-names migrate \
            && [ "$(calls)" = "docker compose build|docker compose run --rm --no-deps -T maia-cron maia-db-check --report|docker compose stop|docker compose run --rm --no-deps -T -v HOST/opt/backups:/backup -e MAIA_BACKUP_HOST_DIR=HOST/opt/backups maia-cron maia-db-check --backup /backup|docker compose run --rm --no-deps -T maia-cron maia-db-check --upgrade-layout|docker compose run --rm --no-deps -T maia-cron maia-db-check --migrate-names vscan --to maia|docker compose up -d" ] \
            && ! grep -q '^MAIA_BAYES_USER=' "$host/opt/.env" && [ "$(stat -c %a "$host/opt/backups")" = 700 ]; then
        ok "--db-layout upgrade --db-names migrate: this host's containers stop, a backup is made into a folder for root only, then the upgrade and the move, then the start"
    else
        fail "upgrade and move: $(calls); $(tail -n 12 "$host/out")"
    fi
    if grep -q 'reputation under vscan: stop it, or set it to maia' "$host/out" && grep -q -F "$host/opt/backups" "$host/out"; then
        ok "the next steps name the old name an old filter still uses, and the backup"
    else
        fail "next steps after a move: $(sed -n '/What comes next/,$p' "$host/out")"
    fi

    if DB_REPORT=$old_db DB_BACKUP_STATUS=1 dbsetup db-nobackup --yes --up --database-in-use --db-layout upgrade --db-names migrate \
            && ! grep -q -e 'upgrade-layout' -e 'migrate-names' "$host/calls" && grep -q 'compose up -d$' "$host/calls" \
            && [ "$(value "$host/opt/.env" MAIA_BAYES_USER)" = vscan ] && grep -q 'the backup did not finish' "$host/out"; then
        ok "when the backup fails, the database is left as it is, the names it has are used, and the containers start"
    else
        fail "a backup that fails: $(calls); $(tail -n 8 "$host/out")"
    fi
    sed -e 's/^report backup=yes$/report backup=no/' -e '$a report backup_why=pg_dump refuses a newer server' "$old_db" >"$work/report-nodump.txt"
    if DB_REPORT=$work/report-nodump.txt dbsetup db-own --yes --up --database-in-use --db-names migrate --db-own-backup \
            && ! grep -q -e '--backup' "$host/calls" && grep -q 'migrate-names vscan --to maia' "$host/calls" \
            && grep -q 'pg_dump refuses a newer server. Going on: you have one of your own' "$host/out"; then
        ok "where no backup can be made from here, --db-own-backup goes on"
    else
        fail "--db-own-backup: $(calls); $(tail -n 8 "$host/out")"
    fi
    # A server too old for this Maia: nothing starts, and the way out is named
    sed -e 's/^report version=.*/report version=MySQL 5.1.73/' -e '/^report version=/a report needs=MySQL 5.5.3' "$old_db" >"$work/report-needs.txt"
    if ! DB_REPORT=$work/report-needs.txt dbsetup db-needs --yes --up --database-in-use && tr '\n' ' ' <"$host/out" | tr -s ' ' | grep -q 'The database is on MySQL 5.1.73, and this Maia needs MySQL 5.5.3 or later' \
            && grep -q './maia-setup --import-db$' "$host/out" && grep -q '^The database server is too old for this Maia.$' "$host/out" && ! grep -q 'compose up' "$host/calls"; then
        ok "a database server that is too old for this Maia is said, with --import-db as the way out, and nothing starts"
    else
        fail "a server that is too old: $(calls); $(tail -n 20 "$host/out")"
    fi
    # What the database still has of the old host
    sed -e '$a report smtp_server=localhost\nreport smtp_port=10025\nreport template_gone=E-mail reminder template file: /var/amavisd/maia/templates/reminder.tpl' "$old_db" >"$work/report-places.txt"
    if DB_REPORT=$work/report-places.txt dbsetup db-places --yes --up --database-in-use \
            && sed -n '/^What comes next/,$p' "$host/out" | tr '\n' ' ' | tr -s ' ' >"$work/flat" \
            && grep -q 'Mail rescued from the quarantine goes through localhost, which in a container is that container itself. Once the old host is out of use, set "Downstream SMTP server" to one of your Maia mail servers, port 10025' "$work/flat" \
            && grep -q 'E-mail reminder template file: /var/amavisd/maia/templates/reminder.tpl' "$work/flat"; then
        ok "a mail server and templates of the old host in a database that stays in use are named in the next steps"
    else
        fail "the old host's settings in the database: $(sed -n '/^What comes next/,$p' "$host/out")"
    fi
    mkdir -p "$host/opt/import/mx1.example.net"
    printf 'host\tmx1.example.net\n' >"$host/opt/import/mx1.example.net/manifest"
    sed -i 's/^report smtp_server=.*/report smtp_server=mx1.example.net/; /template_gone/d' "$work/report-places.txt"
    if DB_REPORT=$work/report-places.txt dbrun --yes --up --database-in-use && grep -q 'rescued mail goes through mx1.example.net, the old host; the next steps' "$host/out" \
            && sed -i 's/^report smtp_server=.*/report smtp_server=mail.example.com/' "$work/report-places.txt" \
            && DB_REPORT=$work/report-places.txt dbrun --yes --up --database-in-use && ! grep -q 'rescued mail goes\|settings of the old host' "$host/out"; then
        ok "so is one that names the old host itself; any other mail server is left without a word"
    else
        fail "the old host as the mail server: $(grep -i 'rescued' "$host/out")"
    fi
    if DB_REPORT=$old_db DB_UPGRADE_STATUS=1 dbsetup db-upfail --yes --up --database-in-use --db-layout upgrade --db-names migrate; then
        fail "a failed upgrade was reported as success"
    elif ! grep -q -e 'migrate-names' -e 'compose up' "$host/calls" && grep -q 'The upgrade did not finish' "$host/out"; then
        ok "when the upgrade fails, nothing else is done and nothing is started"
    else
        fail "a failed upgrade: $(calls); $(tail -n 6 "$host/out")"
    fi

    printf '%s\n' "report status=ok" "report version=MariaDB 11.8.3" "report size_mb=40" "report tables=all" \
        "report layout=current" "report bayes_name=vscan 900" "report txrep_name=maia 50" \
        "report bayes_user=maia" "report txrep_user=maia" "report bayes_sql=1" "report txrep_sql=1" "report backup=yes" >"$work/report-split.txt"
    if DB_REPORT=$work/report-split.txt dbsetup db-split --yes --up --database-in-use \
            && [ "$(value "$host/opt/.env" MAIA_BAYES_USER)" = vscan ] && [ "$(value "$host/opt/.env" MAIA_TXREP_USER)" = maia ]; then
        ok "Bayes and the sender reputation under different names: both names go to .env (MAIA_BAYES_USER, MAIA_TXREP_USER)"
    else
        fail "different names: $(grep 'USER=' "$host/opt/.env"); $(tail -n 8 "$host/out")"
    fi

    # What the accounts are named by, against the login name of IMAP logins,
    # with a Maia source from before a login by the full address found them.
    printf '%s\n' "report status=ok" "report version=PostgreSQL 16.4" "report size_mb=40" "report tables=all" "report layout=current" \
        "report accounts_short=57" "report accounts_full=3" "report accounts_short_own=4" "report accounts_full_own=0" \
        "report accounts_example=joe joe@example.com" "report bayes_user=maia" "report txrep_user=maia" "report bayes_sql=1" \
        "report txrep_sql=1" "report backup=yes" >"$work/report-short.txt"
    local imap=(MAIA_AUTH_METHOD=imap MAIA_IMAP_HOST=ssl://mail.example.com)
    if DB_REPORT=$work/report-short.txt dbsetup db-logins --yes --up --database-in-use "${imap[@]}" \
            && [ "$(value "$host/opt/.env" MAIA_ADDRESS_REWRITING_TYPE)" = 0 ] \
            && grep -q 'logins: 61 accounts are named by the part before the @, so that is the login name' "$host/out"; then
        ok "accounts named by the part before the @: where nobody chose the login name, it follows them"
    else
        fail "--yes, accounts with short names: $(grep REWRITING "$host/opt/.env"); $(grep logins: "$host/out")"
    fi
    if DB_REPORT=$work/report-short.txt dbsetup db-logins-said --yes --up --database-in-use "${imap[@]}" MAIA_ADDRESS_REWRITING_TYPE=4 \
            && [ "$(value "$host/opt/.env" MAIA_ADDRESS_REWRITING_TYPE)" = 4 ] \
            && grep -q 'logins: 61 accounts are named by the part before the @, and cannot log in with MAIA_ADDRESS_REWRITING_TYPE=4; 0 fits them' "$host/out"; then
        ok "one given on the command line stays, and what does not fit is said"
    else
        fail "--yes with the full address given: $(grep REWRITING "$host/opt/.env"); $(grep logins: "$host/out")"
    fi
    # As plain text, on a host that was set up with the full address before:
    # Enter for everything, the login name and this question among them.
    host=$(new_host db-logins-ask)
    if dbrun --yes --no-up --database-in-use "${imap[@]}" MAIA_ADDRESS_REWRITING_TYPE=4 \
            && { yes "" 2>/dev/null | head -n 30; true; } | DB_REPORT=$work/report-short.txt DOCKER_LOG="$host/log" setup --dir "$host" MAIA_DIR="$host/opt" \
                "${own[@]}" "${imap[@]}" --plain --database-in-use --up >"$host/out" 2>&1 \
            && grep -q '^The names of the accounts$' "$host/out" && grep -q '61 accounts in this database are named' "$host/out" \
            && tr -s ' \n' ' ' <"$host/out" | grep -q 'joe, for one, is joe@example.com' \
            && [ "$(value "$host/opt/.env" MAIA_ADDRESS_REWRITING_TYPE)" = 0 ]; then
        ok "asked, Enter takes the name that the accounts have, and .env gets it"
    else
        fail "the question about the accounts' names: $(grep REWRITING "$host/opt/.env"); $(sed -n '/Looking at the database/,$p' "$host/out" | head -n 40)"
    fi
    # The internal accounts are another instance's, and all the others have
    # their full address: nothing to ask.
    sed -e 's/^report accounts_short=57$/report accounts_short=0/' "$work/report-short.txt" >"$work/report-own.txt"
    if DB_REPORT=$work/report-own.txt dbsetup db-logins-two --yes --up --database-in-use "${imap[@]}" \
            && grep -q 'logins: 4 accounts' "$host/out" \
            && host=$(new_host db-logins-two) && mkdir -p "$host/opt" && printf '%s\n' 'MAIA_EXTRA_PATHS=/hostedmail' 'MAIA_INSTANCE_HOSTEDMAIL_AUTH_METHOD=internal' >"$host/opt/.env" \
            && DB_REPORT=$work/report-own.txt dbrun --yes --up --database-in-use "${imap[@]}" \
            && ! grep -q 'logins:' "$host/out" && [ "$(value "$host/opt/.env" MAIA_ADDRESS_REWRITING_TYPE)" = 4 ]; then
        ok "accounts with a password of Maia's own do not count where another instance is theirs (MAIA_INSTANCE_..._AUTH_METHOD=internal)"
    else
        fail "accounts of another instance: $(grep -e REWRITING -e INSTANCE "$host/opt/.env" | tr '\n' ' '); $(grep logins: "$host/out")"
    fi

    # Naming the accounts by their full address, where the image's Maia can.
    { cat "$work/report-short.txt"
      printf '%s\n' "report domains=5" "report names_short=61" "report names_migrate=59" "report names_kept=0" "report names_differ=bob: robert.jones@example.com" \
          "report names_cannot=ann: its address, ann@example.com, is the name of another account" "report names_cannot=old: it has no address of its own"
    } >"$work/report-names.txt"
    local rename_call="docker compose run --rm --no-deps -T -e MAIA_ADDRESS_REWRITING_TYPE=4 maia-cron maia-db-check --rename-accounts"
    if DB_REPORT=$work/report-names.txt dbsetup db-accounts-yes --yes --up --database-in-use "${imap[@]}" \
            && [ "$(value "$host/opt/.env" MAIA_ADDRESS_REWRITING_TYPE)" = 4 ] && ! grep -q -e '--rename-accounts' "$host/calls" \
            && grep -q 'accounts: 61 are named by the part before the @, and logins by the full address find them; --db-accounts rename names them by it' "$host/out" \
            && ! grep -q 'logins:' "$host/out"; then
        ok "accounts that can be renamed: --yes leaves them and the login name, and names the option"
    else
        fail "--yes with accounts that can be renamed: $(calls); $(grep -e logins: -e accounts: "$host/out")"
    fi
    if DB_REPORT=$work/report-names.txt dbsetup db-accounts-rename --yes --up --database-in-use "${imap[@]}" MAIA_ADDRESS_REWRITING_TYPE=0 --db-accounts rename \
            && [ "$(value "$host/opt/.env" MAIA_ADDRESS_REWRITING_TYPE)" = 4 ] && ! grep -q '^MAIA_INTERNAL_LOGIN=' "$host/opt/.env" \
            && [ "$(calls)" = "docker compose build|docker compose run --rm --no-deps -T maia-cron maia-db-check --report|docker compose stop maia-web|$rename_call|docker compose up -d" ] \
            && grep -q 'naming 59 of them by their full address; 2 cannot be' "$host/out" && grep -q 'bob: robert.jones@example.com' "$host/out" \
            && grep -q '59 accounts are named by their full address now' "$host/out"; then
        ok "--db-accounts rename: the web interface stops, the accounts are renamed, the login name becomes the full address, and the containers start"
    else
        fail "--db-accounts rename: $(calls); $(grep REWRITING "$host/opt/.env"); $(sed -n '/Looking at the database/,$p' "$host/out" | head -n 30)"
    fi
    if DB_REPORT=$work/report-names.txt DB_RENAME_STATUS=1 dbsetup db-accounts-fail --yes --up --database-in-use "${imap[@]}" MAIA_ADDRESS_REWRITING_TYPE=0 --db-accounts rename; then
        fail "a renaming that failed was reported as success"
    elif [ "$(value "$host/opt/.env" MAIA_ADDRESS_REWRITING_TYPE)" = 0 ] && ! grep -q 'compose up' "$host/calls" && grep -q 'The accounts were not renamed' "$host/out"; then
        ok "when the renaming fails, the login name stays as it was, and nothing is started"
    else
        fail "a renaming that fails: $(calls); $(tail -n 6 "$host/out")"
    fi
    # Another path of the web interface with passwords of Maia's own: its login
    # page asks for the address from then on.
    host=$(new_host db-accounts-two) && mkdir -p "$host/opt" \
        && printf '%s\n' 'MAIA_EXTRA_PATHS=/hostedmail' 'MAIA_INSTANCE_HOSTEDMAIL_AUTH_METHOD=internal' >"$host/opt/.env"
    if DB_REPORT=$work/report-names.txt dbrun --yes --up --database-in-use "${imap[@]}" MAIA_ADDRESS_REWRITING_TYPE=0 --db-accounts rename \
            && [ "$(value "$host/opt/.env" MAIA_INTERNAL_LOGIN)" = email ] && [ "$(value "$host/opt/.env" MAIA_ADDRESS_REWRITING_TYPE)" = 4 ] \
            && grep -q -x 'MAIA_INSTANCE_HOSTEDMAIL_AUTH_METHOD=internal' "$host/opt/.env"; then
        ok "with a path whose passwords Maia keeps, its login page asks for the e-mail address from then on (MAIA_INTERNAL_LOGIN=email)"
    else
        fail "renaming with an internal path: $(grep -e LOGIN -e REWRITING -e INSTANCE "$host/opt/.env" | tr '\n' ' ')"
    fi
    # As plain text. Where logins go by the full address already, nothing
    # changes for the people: Enter renames.
    if dbsetup db-accounts-full --yes --no-up --database-in-use "${imap[@]}" MAIA_ADDRESS_REWRITING_TYPE=4 \
            && : >"$host/log" && { yes "" 2>/dev/null | head -n 30; true; } | DB_REPORT=$work/report-names.txt DOCKER_LOG="$host/log" setup --dir "$host" MAIA_DIR="$host/opt" \
                "${own[@]}" "${imap[@]}" --plain --database-in-use --up >"$host/out" 2>&1 \
            && tr -s ' \n' ' ' <"$host/out" | grep -q 'Logins by the full address find them all the same' && grep -q -e '--rename-accounts' "$host/log" \
            && [ "$(value "$host/opt/.env" MAIA_ADDRESS_REWRITING_TYPE)" = 4 ]; then
        ok "asked where logins go by the full address, Enter names the accounts by it"
    else
        fail "the question with logins by the full address: $(sed -n '/Looking at the database/,$p' "$host/out" | head -n 40)"
    fi
    # For an installation that goes by the short names: Enter keeps them; the
    # list, and then the renaming.
    if dbsetup db-accounts-ask --yes --no-up --database-in-use "${imap[@]}" MAIA_ADDRESS_REWRITING_TYPE=0 \
            && : >"$host/log" && { yes "" 2>/dev/null | head -n 30; true; } | DB_REPORT=$work/report-names.txt DOCKER_LOG="$host/log" setup --dir "$host" MAIA_DIR="$host/opt" \
                "${own[@]}" "${imap[@]}" --plain --database-in-use --up >"$host/out" 2>&1 \
            && grep -q '^The names of the accounts$' "$host/out" && [ "$(value "$host/opt/.env" MAIA_ADDRESS_REWRITING_TYPE)" = 0 ] \
            && tr -s ' \n' ' ' <"$host/out" | grep -q 'one password is good for the same name in each of the 5 domains' \
            && ! grep -q -e '--rename-accounts' "$host/log"; then
        ok "asked where logins go by the short names, it says what comes of that, and Enter keeps them"
    else
        fail "the question with short names that fit: $(sed -n '/Looking at the database/,$p' "$host/out" | head -n 40)"
    fi
    : >"$host/log"
    # (as many times Enter as there are questions before this one)
    local enters
    enters=$(sed -n '1,/^The names of the accounts$/p' "$host/out" | grep -c -E '^  ((Number )?\[[^]]*\]( \(- for none\))?)? ?:')
    if { yes "" 2>/dev/null | head -n "$enters"; printf '%s\n' list rename; true; } | DB_REPORT=$work/report-names.txt DOCKER_LOG="$host/log" setup --dir "$host" MAIA_DIR="$host/opt" \
                "${own[@]}" "${imap[@]}" --plain --database-in-use --up >"$host/out" 2>&1 \
            && grep -q 'bob: robert.jones@example.com' "$host/out" && grep -q 'old: it has no address of its own' "$host/out" \
            && grep -q -e '--rename-accounts' "$host/log" && [ "$(value "$host/opt/.env" MAIA_ADDRESS_REWRITING_TYPE)" = 4 ]; then
        ok "the accounts concerned can be looked at first, and then renamed"
    else
        fail "the list and the renaming ($enters times Enter first): $(sed -n '/Looking at the database/,$p' "$host/out" | head -n 60)"
    fi
    # What would undo it.
    host=$(new_host db-accounts-own) && mkdir -p "$host/opt/web"
    # shellcheck disable=SC2016 # PHP's variable
    echo '$address_rewriting_type = 0;' >"$host/opt/web/config.local.php"
    if DB_REPORT=$work/report-names.txt dbrun --yes --up --database-in-use "${imap[@]}" --db-accounts rename \
            && ! grep -q -e '--rename-accounts' "$host/calls" && grep -q 'web/config.local.php sets $address_rewriting_type itself: that has to go first' "$host/out"; then
        ok "nothing is renamed while a file of yours sets the login name"
    else
        fail "renaming with the login name in config.local.php: $(calls); $(grep accounts: "$host/out")"
    fi

    printf '%s\n' "report status=unreachable" "report where=maia@db.example.com:5432/maia" "report error=could not connect: timeout" >"$work/report-down.txt"
    if DB_REPORT=$work/report-down.txt DB_REPORT_STATUS=3 dbsetup db-down --yes --up --database-in-use; then
        fail "a database that does not answer was reported as success"
    elif ! grep -q 'compose up' "$host/calls" && grep -q 'did not answer' "$host/out" && grep -q 'could not connect: timeout' "$host/out"; then
        ok "a database that does not answer: said, with the reason, and nothing is started"
    else
        fail "a database that does not answer: $(calls); $(tail -n 8 "$host/out")"
    fi
    printf '%s\n' "report status=ok" "report version=PostgreSQL 16.4" "report size_mb=7" "report tables=none" "report backup=yes" >"$work/report-empty.txt"
    if DB_REPORT=$work/report-empty.txt dbsetup db-empty --yes --up --database-in-use; then
        fail "an empty database said to be in use was reported as success"
    elif ! grep -q 'compose up' "$host/calls" && grep -q -e '--database-new' "$host/out"; then
        ok "an empty database said to be in use: nothing starts, and --database-new is named"
    else
        fail "an empty database: $(calls); $(tail -n 6 "$host/out")"
    fi
    # As plain text: Enter for the six questions before, "2" (leave it) for the layout,
    # Enter (move it, as there are two names) for SpamAssassin's data.
    host=$(new_host db-ask)
    if { yes "" 2>/dev/null | head -n 6; printf '2\n\n'; } | DB_REPORT=$old_db dbrun --plain --database-in-use \
            && grep -q '^An older layout$' "$host/out" && grep -q "^SpamAssassin's data\$" "$host/out" \
            && grep -q 'Bayes: vscan (2,425,342 tokens), maia (12 tokens)' "$host/out" \
            && ! grep -q 'upgrade-layout' "$host/calls" && grep -q 'migrate-names vscan --to maia' "$host/calls" \
            && grep -q -e '--backup /backup' "$host/calls"; then
        ok "asked as plain text: the layout left as it is, the data moved to maia after a backup"
    else
        fail "the questions about the database, as plain text: $(calls); $(sed -n '/Looking at the database/,$p' "$host/out" | head -n 40)"
    fi

    if dbsetup db-noup --yes --no-up --database-in-use && [ ! -s "$host/calls" ] \
            && grep -q 'docker compose run --rm --no-deps maia-cron maia-db-check' "$host/out"; then
        ok "--no-up: the next steps give the command that looks at the database first"
    else
        fail "--no-up with a database in use: $(calls); $(tail -n 20 "$host/out")"
    fi
    if dbsetup db-nocheck --yes --up --database-in-use --no-db-check && [ "$(calls)" = "docker compose up -d --build" ]; then
        ok "--no-db-check: built and started as for any other host"
    else
        fail "--no-db-check: $(calls)"
    fi
    if DB_REPORT=$old_db dbsetup db-scanonly --yes --up --database-in-use COMPOSE_PROFILES=scan MAIA_SCAN_HOST= \
            && grep -q 'maia-scan maia-db-check --report' "$host/calls"; then
        ok "without maia-cron on the host, maia-db-check runs in maia-scan"
    else
        fail "a filter alone: $(calls); $(tail -n 6 "$host/out")"
    fi
    if dbsetup db-webonly --yes --up --database-in-use COMPOSE_PROFILES=web && [ "$(calls)" = "docker compose up -d --build" ]; then
        ok "a host with neither the filter nor the scripts is started without looking"
    else
        fail "the web interface alone: $(calls); $(tail -n 6 "$host/out")"
    fi
    # The largest message: the mail server here against maiad's in the database.
    printf '%s\n' "report status=ok" "report version=MariaDB 11.8.3" "report size_mb=40" "report tables=all" \
        "report layout=current" "report size_limit=1048576" "report max_allowed_packet=16777216" \
        "report bayes_user=maia" "report txrep_user=maia" "report bayes_sql=1" "report txrep_sql=1" "report backup=yes" >"$work/report-size.txt"
    if DB_REPORT=$work/report-size.txt dbsetup db-size --yes --up --database-in-use COMPOSE_PROFILES=mx,cron,scan,web MAIA_MX_HOSTNAME=mx.example.com \
            && [ "$(value "$host/opt/.env" MAIA_MESSAGE_SIZE_LIMIT)" = 1M ] \
            && grep -q 'maiad takes 1 MB (System Configuration), and so does the mail server now (MAIA_MESSAGE_SIZE_LIMIT=1M)' "$host/out"; then
        ok "with the size limit left at its default, the mail server takes what maiad in the database does"
    else
        fail "the size limit from the database: $(grep 'SIZE_LIMIT' "$host/opt/.env"); $(grep -i 'largest' "$host/out")"
    fi
    if DB_REPORT=$work/report-size.txt dbsetup db-size-own --yes --up --database-in-use COMPOSE_PROFILES=mx,cron,scan,web \
            MAIA_MX_HOSTNAME=mx.example.com MAIA_MESSAGE_SIZE_LIMIT=50M \
            && [ "$(value "$host/opt/.env" MAIA_MESSAGE_SIZE_LIMIT)" = 50M ] \
            && grep -q 'largest message: the mail server 50 MB, maiad 1 MB; MAIA_MESSAGE_SIZE_LIMIT=1M makes them agree' "$host/out"; then
        ok "one given on the command line is kept, and the difference named"
    else
        fail "a size limit given: $(grep 'SIZE_LIMIT' "$host/opt/.env"); $(grep -i 'largest' "$host/out")"
    fi
    sed -e 's/^report size_limit=.*/report size_limit=26214400/' "$work/report-size.txt" >"$work/report-packet.txt"
    if DB_REPORT=$work/report-packet.txt dbsetup db-packet --yes --up --database-in-use \
            && grep -q "max_allowed_packet: 16 MB, below maiad's 25 MB" "$host/out" \
            && grep -q "max_allowed_packet is 16 MB, below maiad's" "$host/out" \
            && grep -q 'max_allowed_packet = 64M under \[mysqld\] on that server' "$host/out"; then
        ok "a database server whose max_allowed_packet is below maiad's limit: the next steps say what to set"
    else
        fail "max_allowed_packet below maiad's limit: $(sed -n '/What comes next/,$p' "$host/out" | head -n 20)"
    fi
    if grep -q 'largest message' "$work/db-plain/out"; then
        fail "a report without the size limit still spoke of it"
    else
        ok "without the size limit in the report, nothing is said of it"
    fi
    refused "--db-names takes keep or migrate" "takes keep or migrate" --yes --db-names other --dir "$host"
    refused "--db-layout needs its value apart" "write --db-layout and its value apart" --yes --db-layout=upgrade --dir "$host"
    unset -f dbrun dbsetup calls

    note "[${shell[*]}] FreeBSD: preparing the host for Podman"
    # Every answer on the command line: only the last questions are asked.
    local bsd_all=(COMPOSE_PROFILES=database,mx,scan,web,cron MAIA_MX_HOSTNAME=mx.example.com
        MAIA_BASE_URL=https://mailcp.example.com/maia MAIA_MAIL_DOMAIN=example.com
        MAIA_DELIVER_HOST=mail.example.com MAIA_DELIVER_PORT=25 MAIA_DNS_RESOLVERS=
        MAIA_SCAN_MEMORY=3G MAIA_SCAN_PROCESSES=4 MAIA_WEB_HTTPS_LISTEN=127.0.0.1:6141
        MAIA_AUTH_METHOD=imap MAIA_IMAP_HOST=ssl://mail.example.com MAIA_ADDRESS_REWRITING_TYPE=4
        MAIA_SMTP_HOST=mail.example.com MAIA_SMTP_SECURITY=starttls MAIA_SMTP_PORT=587
        MAIA_SMTP_USER= MAIA_SMTP_PASSWORD= MAIA_ADMIN_EMAIL=postmaster@example.com TZ=UTC)
    local look="host-setup --show (without .env)" flat
    host=$(new_host bsd-yes)
    if bsd "$host" --yes --no-up "${bsd_all[@]}" >"$host/out" 2>&1 && [ "$(cat "$host/log")" = "$look" ] \
            && [ -f "$host/opt/.env" ] && grep -q '^  1\. Prepare this host for Podman, as root:$' "$host/out" \
            && grep -q -F "sh $stub/host-setup --show    (its commands; changes nothing)" "$host/out"; then
        ok "--yes alone only looks (host-setup.sh --show), and the next steps begin with preparing the host"
    else
        fail "--yes on a host not prepared: $(cat "$host/log" 2>/dev/null); $(tail -n 12 "$host/out")"
    fi
    host=$(new_host bsd-do)
    if bsd "$host" --yes --host-setup --up "${bsd_all[@]}" >"$host/out" 2>&1 \
            && [ "$(grep -v 'compose version' "$host/log")" = "$look
host-setup (with .env)
podman compose up -d --build (in $host)" ] \
            && grep -q '^This host is prepared for Podman\.$' "$host/out" && ! grep -q 'Prepare this host' "$host/out"; then
        ok "--host-setup prepares the host after .env is written, and before Maia starts"
    else
        fail "--host-setup --up: $(cat "$host/log" 2>/dev/null); $(tail -n 12 "$host/out")"
    fi
    host=$(new_host bsd-stopped)
    if HOST_SETUP_STATUS=3 bsd "$host" --yes --host-setup --up "${bsd_all[@]}" >"$host/out" 2>&1; then
        fail "a host-setup.sh that stopped at pf was reported as success"
    elif grep -q 'stopped at pf, before changing anything' "$host/out" && [ -f "$host/opt/.env" ] \
            && grep -q -F "sh $stub/host-setup" "$host/out" && ! grep -q 'compose up' "$host/log"; then
        ok "when host-setup.sh stops at pf, that is said, .env is written all the same, and nothing starts"
    else
        fail "host-setup.sh stopped: $(cat "$host/log" 2>/dev/null); $(tail -n 8 "$host/out")"
    fi
    host=$(new_host bsd-ready)
    if HOST_STATE=prepared bsd "$host" --yes --host-setup --no-up "${bsd_all[@]}" >"$host/out" 2>&1 \
            && [ "$(cat "$host/log")" = "$look" ] && grep -q 'prepared for Podman already' "$host/out" \
            && ! grep -q 'Prepare this host' "$host/out"; then
        ok "on a prepared host, --host-setup finds nothing to do, and the next steps leave it out"
    else
        fail "--host-setup on a prepared host: $(cat "$host/log" 2>/dev/null); $(tail -n 8 "$host/out")"
    fi
    host=$(new_host bsd-no)
    if bsd "$host" --yes --no-host-setup --no-up "${bsd_all[@]}" >"$host/out" 2>&1 && [ ! -s "$host/log" ] \
            && ! grep -q 'Prepare this host' "$host/out"; then
        ok "--no-host-setup does not even look at the host"
    else
        fail "--no-host-setup: $(cat "$host/log" 2>/dev/null); $(tail -n 8 "$host/out")"
    fi
    host=$(new_host bsd-user)
    if DOCKER_COMPOSE=missing BSD_UID=1000 bsd "$host" --yes --no-up "${bsd_all[@]}" >"$host/out" 2>&1 \
            && [ -z "$(grep -v 'compose version' "$host/log")" ] \
            && grep -q 'Prepare this host for Podman, as root:' "$host/out" \
            && grep -q -F "sh $stub/host-setup --show" "$host/out"; then
        ok "not root, without Compose: host-setup.sh is not run, and the next steps say to run it as root"
    else
        fail "not root: $(cat "$host/log" 2>/dev/null); $(tail -n 8 "$host/out")"
    fi
    host=$(new_host bsd-user-ready)
    if BSD_UID=1000 bsd "$host" --yes --no-up "${bsd_all[@]}" >"$host/out" 2>&1 \
            && [ -z "$(grep -v 'compose version' "$host/log")" ] && ! grep -q 'Prepare this host' "$host/out"; then
        ok "not root, with Compose here already: nothing is said of preparing the host"
    else
        fail "not root, with Compose: $(cat "$host/log" 2>/dev/null); $(tail -n 8 "$host/out")"
    fi
    host=$(new_host bsd-user-asks)
    if BSD_UID=1000 bsd "$host" --yes --host-setup --no-up "${bsd_all[@]}" >"$host/out" 2>&1; then
        fail "--host-setup without root was accepted"
    elif grep -q -- '--host-setup needs root' "$host/out" && [ ! -e "$host/opt" ] && [ ! -s "$host/log" ]; then
        ok "--host-setup without root is refused before anything is written"
    else
        fail "--host-setup without root: $(tail -n 3 "$host/out")"
    fi
    # As plain text. Answers: write the answers (Enter), then the host's
    # question, then the offer to start, when it comes.
    host=$(new_host bsd-plain-do)
    if printf '%s\n' "" "" "n" | bsd "$host" "${bsd_all[@]}" >"$host/out" 2>&1 \
            && [ "$(grep -v 'compose version' "$host/log")" = "$look
host-setup (with .env)" ] && grep -q 'Number \[1\]' "$host/out" \
            && grep -q '^  pf: there is no /etc/pf.conf' "$host/out" && grep -q 'Build the images and start Maia now?' "$host/out"; then
        ok "asked, with pf off: preparing it is offered first, with what host-setup.sh finds of pf, and then starting"
    else
        fail "the host's question, pf off: $(cat "$host/log" 2>/dev/null); $(tail -n 20 "$host/out")"
    fi
    host=$(new_host bsd-plain-pf)
    if printf '%s\n' "" "" | PF_RUNNING=1 bsd "$host" "${bsd_all[@]}" >"$host/out" 2>&1 \
            && [ "$(cat "$host/log")" = "$look" ] && grep -q 'Number \[2\]' "$host/out" \
            && grep -q '^pkg install -y podman-suite$' "$host/out" && grep -q -F "the commands above, or: sh $stub/host-setup" "$host/out" \
            && ! grep -q 'Build the images and start Maia now?' "$host/out"; then
        ok "with pf running, showing the commands is offered first; they are printed, the host is left alone, and starting is not offered"
    else
        fail "the host's question, pf running: $(cat "$host/log" 2>/dev/null); $(tail -n 20 "$host/out")"
    fi
    host=$(new_host bsd-plain-ipfw)
    if printf '%s\n' "" "" | IPFW_LOADED=1 bsd "$host" "${bsd_all[@]}" >"$host/out" 2>&1 \
            && [ "$(cat "$host/log")" = "$look" ] && grep -q 'Number \[2\]' "$host/out" && grep -q '^  ipfw is loaded' "$host/out"; then
        ok "with ipfw loaded too, and the question says so"
    else
        fail "the host's question, ipfw loaded: $(cat "$host/log" 2>/dev/null); $(tail -n 20 "$host/out")"
    fi
    host=$(new_host bsd-plain-stop)
    printf '%s\n' "" "" | HOST_STATE=stop bsd "$host" "${bsd_all[@]}" >"$host/out" 2>&1
    flat=$(tr -s ' \n' '  ' <"$host/out")
    if [ "$(cat "$host/log")" = "$look" ] && grep -q 'would stop at pf before changing anything: pf: pf runs, with rules that lack' <<<"$flat" \
            && ! grep -q 'Prepare it now' "$host/out" && grep -q '^pfctl -nf /etc/pf.conf' "$host/out"; then
        ok "where host-setup.sh would stop at pf, preparing it is not offered; the commands, pf's included, are"
    else
        fail "the host's question, stopping at pf: $(cat "$host/log" 2>/dev/null); $(tail -n 20 "$host/out")"
    fi
    host=$(new_host bsd-plain-error)
    printf '%s\n' "" "" | HOST_STATE=error bsd "$host" "${bsd_all[@]}" >"$host/out" 2>&1
    flat=$(tr -s ' \n' '  ' <"$host/out")
    if grep -q 'could not tell what it would do here: no default route' <<<"$flat" && ! grep -q 'Prepare it now' "$host/out" \
            && [ -f "$host/opt/.env" ]; then
        ok "where host-setup.sh cannot tell, its message is in the question, and preparing it is not offered"
    else
        fail "the host's question, an error: $(tail -n 20 "$host/out")"
    fi
    host=$(new_host bsd-plain-skip)
    if printf '%s\n' "" "3" | bsd "$host" "${bsd_all[@]}" >"$host/out" 2>&1 && [ "$(cat "$host/log")" = "$look" ] \
            && ! grep -q 'pkg install' "$host/out" && grep -q -F "sh $stub/host-setup --show    (its commands" "$host/out"; then
        ok "skipped: nothing printed but the next steps, which name host-setup.sh"
    else
        fail "the host's question, skipped: $(cat "$host/log" 2>/dev/null); $(tail -n 12 "$host/out")"
    fi
    host=$(new_host bsd-plain-left)
    if printf '%s\n' "" | bsd "$host" "${bsd_all[@]}" >"$host/out" 2>&1; then
        fail "setup went on although the host's question had no answer"
    elif [ ! -e "$host/opt" ] && grep -q 'Nothing was written' "$host/out" && [ "$(cat "$host/log")" = "$look" ]; then
        ok "left at the host's question: nothing is written, and the host is only looked at"
    else
        fail "left at the host's question: $(tail -n 5 "$host/out")"
    fi

    note "[${shell[*]}] FreeBSD: the release the images are of"
    host=$(new_host rel-host)
    if MAIA_SETUP_FREEBSD_RELEASE=15.2-RELEASE-p1 bsd "$host" --yes --no-up "${bsd_all[@]}" >"$host/out" 2>&1 \
            && [ "$(value "$host/opt/.env" MAIA_FREEBSD_RELEASE)" = 15.2 ] && ! grep -q "FreeBSD's release:" "$host/out"; then
        ok "a 15.2 host (15.2-RELEASE-p1): MAIA_FREEBSD_RELEASE=15.2"
    else
        fail "the release of a 15.2 host: $(grep '^MAIA_FREEBSD_RELEASE' "$host/opt/.env" 2>&1); $(tail -n 8 "$host/out")"
    fi
    if MAIA_SETUP_FREEBSD_RELEASE=15.1-RELEASE bsd "$host" --yes --no-up >"$host/out" 2>&1 \
            && [ "$(value "$host/opt/.env" MAIA_FREEBSD_RELEASE)" = 15.1 ] \
            && grep -q 'The images were of FreeBSD 15.2: the next build (podman compose up -d --build) makes them anew, of FreeBSD 15.1.' "$host/out" \
            && MAIA_SETUP_FREEBSD_RELEASE=15.2-RELEASE bsd "$host" --yes --no-up >"$host/out" 2>&1 \
            && [ "$(value "$host/opt/.env" MAIA_FREEBSD_RELEASE)" = 15.2 ] && grep -q 'The images were of FreeBSD 15.1' "$host/out"; then
        ok "run again on the host at another release, it follows the host, and says the next build makes the images anew"
    else
        fail "the release, run again: $(grep '^MAIA_FREEBSD_RELEASE' "$host/opt/.env" 2>&1); $(tail -n 8 "$host/out")"
    fi
    host=$(new_host rel-given)
    if bsd "$host" --yes --no-up "${bsd_all[@]}" MAIA_FREEBSD_RELEASE=15.1 >"$host/out" 2>&1 \
            && [ "$(value "$host/opt/.env" MAIA_FREEBSD_RELEASE)" = 15.1 ]; then
        ok "MAIA_FREEBSD_RELEASE=15.1 on the command line, on a 15.2 host: taken"
    else
        fail "MAIA_FREEBSD_RELEASE=15.1 given: $(tail -n 5 "$host/out")"
    fi
    for given in 15.3 14.3 15.0 fifteen; do
        host=$(new_host "rel-refused-$given")
        if bsd "$host" --yes --no-up "${bsd_all[@]}" MAIA_FREEBSD_RELEASE=$given >"$host/out" 2>&1; then
            fail "MAIA_FREEBSD_RELEASE=$given on a 15.2 host was accepted"
        elif grep -q "maia-setup: MAIA_FREEBSD_RELEASE=$given" "$host/out" && [ ! -e "$host/opt" ]; then
            ok "MAIA_FREEBSD_RELEASE=$given on a 15.2 host is refused, before anything is written"
        else
            fail "MAIA_FREEBSD_RELEASE=$given: $(tail -n 3 "$host/out")"
        fi
    done
    for running in 15.3-STABLE 16.0-CURRENT 15.2-RC2 14.3-RELEASE-p5; do
        host=$(new_host "rel-${running}")
        MAIA_SETUP_FREEBSD_RELEASE=$running bsd "$host" --yes --no-up "${bsd_all[@]}" >"$host/out" 2>&1
        next=$(sed -n '/^What comes next/,$p' "$host/out" | tr -s ' \n' '  ')
        case "$running" in
            14.*) want="upgrade this host to FreeBSD 15.1 or newer first" ;;
            *) want="which is not a release FreeBSD publishes images of: the images are of FreeBSD 15.1" ;;
        esac
        if [ -f "$host/opt/.env" ] && ! grep -q '^MAIA_FREEBSD_RELEASE=' "$host/opt/.env" \
                && grep -q "1\. FreeBSD's release: This host runs FreeBSD $running" <<<"$next" && grep -q "$want" <<<"$next"; then
            ok "a host running $running: no MAIA_FREEBSD_RELEASE, and the next steps begin with why"
        else
            fail "a host running $running: $(grep '^MAIA_FREEBSD_RELEASE' "$host/opt/.env" 2>&1); $next"
        fi
    done

    note "[${shell[*]}] Linux: preparing the host for Docker"
    # lnx FOLDER ARGS...: maia-setup on Linux, for that folder, as root
    # unless LNX_UID names another account.
    lnx() {
        local host=$1
        shift
        MAIA_SETUP_UID=${LNX_UID:-0} HOST_ENV="$host/opt/.env" DOCKER_LOG="$host/log" \
            setup --dir "$host" MAIA_DIR="$host/opt" "$@"
    }
    host=$(new_host lnx-yes)
    if lnx "$host" --yes --no-up "${bsd_all[@]}" >"$host/out" 2>&1 && [ "$(cat "$host/log")" = "$look" ] \
            && ! grep -q 'MAIA_FREEBSD_RELEASE' "$host/opt/.env" \
            && grep -q '^  1\. Prepare this host for Docker, as root:$' "$host/out" \
            && grep -q -F "sh $stub/host-setup --show    (its commands; changes nothing)" "$host/out"; then
        ok "--yes alone only looks (linux/host-setup.sh --show), and the next steps begin with preparing the host for Docker"
    else
        fail "--yes on a Linux host without Docker: $(cat "$host/log" 2>/dev/null); $(tail -n 12 "$host/out")"
    fi
    host=$(new_host lnx-do)
    if lnx "$host" --yes --host-setup --up "${bsd_all[@]}" >"$host/out" 2>&1 \
            && [ "$(grep -v 'compose version' "$host/log")" = "$look
host-setup (with .env)
docker compose up -d --build (in $host)" ] \
            && grep -q '^Preparing this host for Docker: sh ' "$host/out" && grep -q '^This host is prepared for Docker\.$' "$host/out"; then
        ok "--host-setup installs Docker after .env is written, and before Maia starts"
    else
        fail "--host-setup --up on Linux: $(cat "$host/log" 2>/dev/null); $(tail -n 12 "$host/out")"
    fi
    host=$(new_host lnx-ready)
    if HOST_STATE=prepared lnx "$host" --yes --no-up "${bsd_all[@]}" >"$host/out" 2>&1 \
            && [ "$(cat "$host/log")" = "$look" ] && ! grep -q 'Prepare this host' "$host/out"; then
        ok "with Docker and Compose here, nothing is said of it"
    else
        fail "a Linux host with Docker: $(cat "$host/log" 2>/dev/null); $(tail -n 8 "$host/out")"
    fi
    host=$(new_host lnx-user)
    if DOCKER_COMPOSE=missing LNX_UID=1000 lnx "$host" --yes --no-up "${bsd_all[@]}" >"$host/out" 2>&1 \
            && [ -z "$(grep -v 'compose version' "$host/log")" ] \
            && grep -q 'Prepare this host for Docker, as root:' "$host/out"; then
        ok "not root, without Compose: the next steps say to run linux/host-setup.sh as root"
    else
        fail "not root on Linux: $(cat "$host/log" 2>/dev/null); $(tail -n 8 "$host/out")"
    fi
    host=$(new_host lnx-plain-do)
    if printf '%s\n' "" "" "n" | lnx "$host" "${bsd_all[@]}" >"$host/out" 2>&1 \
            && [ "$(grep -v 'compose version' "$host/log")" = "$look
host-setup (with .env)" ] && grep -q '^Prepare this host for Docker$' "$host/out" && grep -q 'Number \[1\]' "$host/out" \
            && grep -q '^  Docker: not installed here; from Docker.s apt repository' "$host/out" \
            && grep -q 'Build the images and start Maia now?' "$host/out"; then
        ok "asked: preparing it is offered first, with what linux/host-setup.sh finds, and then starting"
    else
        fail "the Linux host's question: $(cat "$host/log" 2>/dev/null); $(tail -n 20 "$host/out")"
    fi
    host=$(new_host lnx-plain-stop)
    printf '%s\n' "" "" | HOST_STATE=stop lnx "$host" "${bsd_all[@]}" >"$host/out" 2>&1
    flat=$(tr -s ' \n' '  ' <"$host/out")
    if [ "$(cat "$host/log")" = "$look" ] && grep -q 'would stop before changing anything: Docker: not installed here' <<<"$flat" \
            && grep -q 'A package is never removed from here' <<<"$flat" \
            && ! grep -q 'Prepare it now' "$host/out" && grep -q '^apt-get remove podman-docker$' "$host/out"; then
        ok "where linux/host-setup.sh would stop, preparing it is not offered; the commands to do by hand are shown"
    else
        fail "the Linux host's question, stopping: $(cat "$host/log" 2>/dev/null); $(tail -n 20 "$host/out")"
    fi

    note "[${shell[*]}] the web interface's path follows its address"
    # path FOLDER ARGS...: maia-setup for the web interface and the
    # maintenance jobs, with Maia's own database.
    path() {
        local host=$1
        shift
        setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" COMPOSE_PROFILES=database,web,cron \
            MAIA_SMTP_HOST=mail.example.com MAIA_IMAP_HOST=ssl://mail.example.com \
            MAIA_ADMIN_EMAIL=postmaster@example.com MAIA_INTERNAL_ADDRESS=127.0.0.1 "$@"
    }
    host=$(new_host path-mail)
    if path "$host" MAIA_BASE_URL=https://secure.example.com/mail >"$host/out" 2>&1 \
            && [ "$(grep -c '^MAIA_URL_PATH=' "$host/opt/.env")" = 1 ] && [ "$(value "$host/opt/.env" MAIA_URL_PATH)" = /mail ] \
            && grep -q '^     https://secure.example.com:6141/mail/login.php?super=register$' "$host/out"; then
        ok "an address ending in /mail serves the web interface at /mail: MAIA_URL_PATH is written, and the first login is there"
    else
        fail "MAIA_BASE_URL ending in /mail: $(grep '^MAIA_URL_PATH' "$host/opt/.env" 2>&1); $(tail -n 20 "$host/out")"
    fi
    if path "$host" >"$host/out" 2>&1 && [ "$(grep -c '^MAIA_URL_PATH=' "$host/opt/.env")" = 1 ] \
            && [ "$(value "$host/opt/.env" MAIA_URL_PATH)" = /mail ]; then
        ok "run again, the line is kept once"
    else
        fail "MAIA_URL_PATH, run again: $(grep '^MAIA_URL_PATH' "$host/opt/.env" 2>&1)"
    fi
    host=$(new_host path-top)
    if path "$host" MAIA_BASE_URL=https://secure.example.com >"$host/out" 2>&1 && [ "$(value "$host/opt/.env" MAIA_URL_PATH)" = / ] \
            && grep -q '^     https://secure.example.com:6141/login.php?super=register$' "$host/out"; then
        ok "an address without a path serves it at the top level, and the first login names the host"
    else
        fail "MAIA_BASE_URL without a path: $(grep '^MAIA_URL_PATH' "$host/opt/.env" 2>&1); $(grep -A1 'Become the administrator' "$host/out")"
    fi
    for given in MAIA_BASE_URL=secure.example.com MAIA_BASE_URL=https://secure.example.com/maia; do
        host=$(new_host "path-default-${given##*/}")
        if path "$host" "$given" >"$host/out" 2>&1 && ! grep -q '^MAIA_URL_PATH=' "$host/opt/.env" \
                && ! grep -q "Check the web interface's path" "$host/out"; then
            ok "$given: the usual /maia, and no line for it"
        else
            fail "$given: $(grep '^MAIA_URL_PATH' "$host/opt/.env" 2>&1)"
        fi
    done
    host=$(new_host path-yours)
    path "$host" MAIA_BASE_URL=https://secure.example.com/mail MAIA_URL_PATH=/maia >"$host/out" 2>&1
    next=$(sed -n '/^What comes next/,$p' "$host/out" | tr -s ' \n' '  ')
    if [ "$(value "$host/opt/.env" MAIA_URL_PATH)" = /maia ] \
            && grep -q "Check the web interface's path: MAIA_BASE_URL ends in /mail, but the web interface is served at /maia" <<<"$next"; then
        ok "a MAIA_URL_PATH of your own is kept; when it differs from the address, the next steps say so"
    else
        fail "MAIA_URL_PATH of your own: $(grep '^MAIA_URL_PATH' "$host/opt/.env" 2>&1); $next"
    fi
    host=$(new_host path-deep)
    path "$host" MAIA_BASE_URL=https://secure.example.com/apps/maia >"$host/out" 2>&1
    next=$(sed -n '/^What comes next/,$p' "$host/out" | tr -s ' \n' '  ')
    if ! grep -q '^MAIA_URL_PATH=' "$host/opt/.env" && grep -q "MAIA_BASE_URL ends in /apps/maia, which the web interface cannot be served at" <<<"$next"; then
        ok "a path of two levels is not written, and the next steps say why"
    else
        fail "MAIA_BASE_URL ending in /apps/maia: $next"
    fi
    host=$(new_host path-noweb)
    if setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" COMPOSE_PROFILES=database,cron \
            MAIA_SMTP_HOST=mail.example.com MAIA_IMAP_HOST=ssl://mail.example.com MAIA_ADMIN_EMAIL=postmaster@example.com \
            MAIA_INTERNAL_ADDRESS=127.0.0.1 MAIA_BASE_URL=https://secure.example.com/mail >"$host/out" 2>&1 && ! grep -q '^MAIA_URL_PATH=' "$host/opt/.env"; then
        ok "without the web interface on this host, no MAIA_URL_PATH"
    else
        fail "MAIA_URL_PATH without the web interface: $(grep '^MAIA_URL_PATH' "$host/opt/.env" 2>&1); $(tail -n 5 "$host/out")"
    fi

    note "[${shell[*]}] --import: an earlier installation's files"
    # tests/import-fixture.sh: Maia 1.0.4 from FreeBSD's package, with
    # PostgreSQL elsewhere, IMAP logins, mail stored encrypted, and settings
    # of the site's own among Maia's defaults and the old host's paths.
    old=$work/old-1.0.4
    [ -d "$old" ] || sh "$root/tests/import-fixture.sh" "$old" freebsd-1.0.4
    old_sum=$(cd "$old" && cat maiad.conf maia.conf config.php blowfish.key | cksum)
    from() { local host=$1; shift; setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" --import "$old" "$@"; }
    host=$(new_host from)
    if from "$host" COMPOSE_PROFILES=mx,scan,web,cron MAIA_DELIVER_HOST=mail.example.net \
            MAIA_SMTP_HOST=mail.example.net >"$host/out" 2>&1; then
        ok "maia-setup --import an installation of Maia 1.0.4"
    else
        fail "maia-setup --import"; tail -n 20 "$host/out"
    fi
    env=$host/opt/.env
    expect "the database's kind, from maia.conf" "$env" MAIA_DB_TYPE pgsql
    expect "its server" "$env" MAIA_DB_HOST sql1.example.net
    expect "its account" "$env" MAIA_DB_USER maia
    expect "its password" "$env" MAIA_DB_PASSWORD 'S3cret!pw'
    if grep -q '^MAIA_DB_PORT=' "$env"; then fail "PostgreSQL's own port written: $(grep '^MAIA_DB_PORT=' "$env")"; else ok "PostgreSQL's own port is not written"; fi
    expect "the mail server's name, from maiad.conf" "$env" MAIA_MX_HOSTNAME mx2.example.net
    expect "the mail domain" "$env" MAIA_MAIL_DOMAIN example.net
    expect "the filter's process count" "$env" MAIA_SCAN_PROCESSES 6
    expect "the web interface's address, without its last slash" "$env" MAIA_BASE_URL https://maia.example.net/maia
    expect "logins" "$env" MAIA_AUTH_METHOD imap
    expect "the IMAP server, on its TLS port, from config.php" "$env" MAIA_IMAP_HOST ssl://mail.example.net
    expect "the login name" "$env" MAIA_ADDRESS_REWRITING_TYPE 4
    expect "the time zone, from config.php" "$env" TZ America/New_York
    expect "the domains maiad counted as local, as a line of yours" "$env" MAIA_LOCAL_DOMAINS ".example.net .example.org"
    expect "the language" "$env" MAIA_DEFAULT_LANGUAGE de
    expect "the session timeout" "$env" MAIA_SESSION_TIMEOUT 30
    expect "the key of the mail stored encrypted" "$env" MAIA_KEY_FILE /etc/maia/keys/blowfish.key
    if cmp -s "$old/blowfish.key" "$host/opt/keys/blowfish.key" && [ "$(stat -c %a "$host/opt/keys/blowfish.key")" = 600 ]; then
        ok "the key is copied beside the others' keys, for its owner only"
    else
        fail "the key: $(ls -l "$host/opt/keys" 2>&1 | tr '\n' ' ')"
    fi
    scan_local=$host/opt/scan/maiad.local.conf
    if [ "$(head -n 1 "$scan_local")" = "$(head -n 1 "$root/opt-maia/scan/maiad.local.conf")" ] \
            && grep -q '^\$MAXFILES = 3000;' "$scan_local" && grep -q "^\$sa_spam_subject_tag = '\[SPAM\] ';" "$scan_local" \
            && grep -q "this site's own list" "$scan_local" && [ "$(stat -c %a "$scan_local")" = 600 ]; then
        ok "maiad.local.conf: the starter file, then the filter's settings the site changed"
    else
        fail "maiad.local.conf:"; cat "$scan_local"
    fi
    if grep -q -e daemon_user -e MYHOME -e max_servers -e lookup_sql_dsn -e this_site_only -e sa_auto_whitelist \
            -e read_hash -e av_scanners -e '^\$MAXLEVELS' -e inet_acl -e LOGFILE "$scan_local"; then
        fail "maiad.local.conf has what it should not: $(grep -e daemon_user -e MYHOME -e max_servers -e lookup_sql_dsn -e this_site_only -e sa_auto_whitelist -e read_hash -e av_scanners -e '^\$MAXLEVELS' -e inet_acl -e LOGFILE "$scan_local" | tr '\n' '|')"
    else
        ok "but not the old host's paths, account, logging and virus scanner, nor .env's settings, Maia's defaults, or what the new maiad does not know"
    fi
    cron_local=$host/opt/cron/maia.local.conf
    if grep -q '^\$workers = 4;' "$cron_local" && grep -q '^\$autolearn_spam_threshold = 10;' "$cron_local" \
            && grep -q '^\$report_options = 0;' "$cron_local" \
            && ! grep -v '^#' "$cron_local" | grep -q -e '\$dsn' -e '\$password' -e base_url -e script_dir -e '\$mail_types'; then
        ok "maia.local.conf: the scripts' settings the site changed, and nothing else"
    else
        fail "maia.local.conf:"; cat "$cron_local"
    fi
    web_local=$host/opt/web/config.local.php
    if [ "$(head -n 1 "$web_local")" = "<?php" ] && grep -q '^\$chart_font = "/usr/local/share/fonts/site.ttf";' "$web_local" \
            && ! grep -q -e maia_sql_dsn -e loglevel -e enable_stats_tracking -e ini_set -e banner_title -e auth_imap "$web_local"; then
        ok "config.local.php: the web interface's settings the site changed, and nothing else"
    else
        fail "config.local.php:"; cat "$web_local"
    fi
    list=$host/opt/import-report.txt
    if [ -f "$list" ] && [ "$(stat -c %a "$list")" = 600 ] && grep -q 'line 7 .*\$daemon_user .*the account maiad ran as' "$list" \
            && grep -q 'line 63 .*\$this_site_only .*the new maiad has no such setting' "$list" \
            && grep -q 'maiad ran as vscan' "$list" && grep -q 'Maia 1.0.4' "$list" \
            && grep -q 'with the database string of Maia before 1.05 (PEAR DB)' "$list"; then
        ok "the list of what was taken and left out, line by line, is kept with your own files"
    else
        fail "the list:"; cat "$list" 2>&1 | head -n 40
    fi
    if grep -q -e 'S3cret' -e 'S3cret%21pw' "$list" "$host/out"; then
        fail "the database password is in the list or on the screen"
    else
        ok "the database password is in neither the list nor what is shown"
    fi
    if grep -q '^Taken as answers' "$host/out" && grep -q 'This list, with every setting left out' "$host/out" \
            && grep -q 'mail it stored encrypted: its key is in' "$host/out"; then
        ok "the list is shown at the end, and the next steps say the key is in place"
    else
        fail "what --import shows:"; tail -n 40 "$host/out"
    fi
    if [ "$(cd "$old" && cat maiad.conf maia.conf config.php blowfish.key | cksum)" = "$old_sum" ]; then
        ok "the old files are not changed"
    else
        fail "the old files were changed"
    fi

    # The command line comes first, the old files next, then the current .env;
    # a file of yours with settings in it stays as it is.
    host=$(new_host from-again)
    setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" COMPOSE_PROFILES=mx,scan,web,cron MAIA_DB_HOST=db.example.net \
        MAIA_DB_PASSWORD=x MAIA_MX_HOSTNAME=mx.example.net MAIA_SCAN_PROCESSES=3 MAIA_BASE_URL=https://maia.example.net/maia \
        MAIA_SMTP_HOST=mail.example.net >/dev/null 2>&1
    mkdir -p "$host/opt/scan"
    printf '$sa_timeout = 30;\n' >"$host/opt/scan/maiad.local.conf"
    if from "$host" MAIA_DB_HOST=db2.example.net >"$host/out" 2>&1; then
        expect "the command line's database server, not the old files'" "$host/opt/.env" MAIA_DB_HOST db2.example.net
        expect "the old files' process count, not the current .env's" "$host/opt/.env" MAIA_SCAN_PROCESSES 6
        if [ "$(cat "$host/opt/scan/maiad.local.conf")" = '$sa_timeout = 30;' ] \
                && grep -q '^\$MAXFILES = 3000;' "$host/opt/scan/maiad.local.conf.imported" \
                && grep -q 'maiad.local.conf.imported (beside your own file' "$host/out" \
                && grep -q 'MAIA_DB_HOST=sql1.example.net (maia.conf \$dsn): the command line gives MAIA_DB_HOST' "$host/out"; then
            ok "a maiad.local.conf with settings in it stays as it is; the old settings go beside it, and the list says so"
        else
            fail "your own file with settings:"; ls -l "$host/opt/scan"; tail -n 30 "$host/out"
        fi
        cp "$host/opt/.env" "$host/before"
        from "$host" MAIA_DB_HOST=db2.example.net >"$host/out" 2>&1
        if cmp -s "$host/before" "$host/opt/.env" && [ "$(grep -c '^# From the earlier installation (maia-setup --import)' "$host/opt/.env")" = 1 ]; then
            ok "importing the same once more changes nothing in .env"
        else
            fail "imported twice: $(diff "$host/before" "$host/opt/.env")"
        fi
    else
        fail "--import on a host set up before"; tail -n 20 "$host/out"
    fi

    # Maia's own database: the old one's settings are not taken.
    host=$(new_host from-own-db)
    if from "$host" COMPOSE_PROFILES=database,mx,scan,web,cron MAIA_DELIVER_HOST=mail.example.net \
            MAIA_SMTP_HOST=mail.example.net >"$host/out" 2>&1 \
            && ! grep -q -e '^MAIA_DB_HOST=' -e '^MAIA_DB_TYPE=pgsql' -e "S3cret" "$host/opt/.env" \
            && [[ "$(value "$host/opt/.env" MAIA_DB_PASSWORD)" =~ ^[A-Za-z0-9]{32}$ ]] \
            && grep -q "this host runs Maia's own database" "$host/out"; then
        ok "with Maia's own database on this host, the old database's settings are not taken, and the list says why"
    else
        fail "--import with Maia's own database:"; grep '^MAIA_DB' "$host/opt/.env"; tail -n 30 "$host/out"
    fi

    # Maia 1.05 on Linux, taken over by a host with the web interface and the
    # scripts: the database was on the old host itself, the filter's
    # settings are for another host.
    old5=$work/old-1.05
    [ -d "$old5" ] || sh "$root/tests/import-fixture.sh" "$old5" linux-1.05
    host=$(new_host from-1.05)
    if setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" --import "$old5" COMPOSE_PROFILES=web,cron \
            MAIA_DB_HOST=db.example.com MAIA_BASE_URL=https://maia.example.com/maia MAIA_SMTP_HOST=mail.example.com \
            MAIA_ADMIN_EMAIL=postmaster@example.com MAIA_INTERNAL_ADDRESS=10.0.0.2 >"$host/out" 2>&1; then
        expect "the database's kind, from the PDO string's file" "$host/opt/.env" MAIA_DB_TYPE mysql
        expect "Maia's own logins" "$host/opt/.env" MAIA_AUTH_METHOD internal
        expect "a Bayes database for each account" "$host/opt/.env" MAIA_PER_USER_BAYES 1
        if grep -q 'MAIA_DB_HOST=localhost (maia.conf \$dsn): the old host itself' "$host/out" \
                && grep -q "TZ=America/Los_Angeles (config.php date_default_timezone_set()): the example in Maia's config.php.dist" "$host/out" \
                && grep -q '^\$bayes_min_spam_num = 100;' "$host/opt/web/config.local.php" \
                && [ ! -e "$host/opt/scan" ] && grep -q 'For a host that runs the mail filter (maiad.local.conf): run maia-setup --import there too' "$host/out" \
                && grep -q 'from maiad.conf: \$sa_mail_body_size_limit (line 12), \$sa_tag_level_deflt (line 14)' "$host/out"; then
            ok "an old database on localhost and the template's time zone are not taken; the filter's settings are listed for its own host"
        else
            fail "--import Maia 1.05:"; tail -n 40 "$host/out"
        fi
    else
        fail "--import Maia 1.05"; tail -n 20 "$host/out"
    fi

    # Files that disagree: config.php decides how people log in, maia.conf the
    # database; the list says which file's value was taken.
    mix=$work/old-mix
    if [ ! -d "$mix" ]; then
        sh "$root/tests/import-fixture.sh" "$mix" freebsd-1.0.4
        sed -i -e 's/\$auth_method = "imap";/$auth_method = "internal";/' -e 's/tcp(sql1\.example\.net:5432)/tcp(db2.example.net:5432)/' "$mix/config.php"
    fi
    host=$(new_host from-mix)
    if setup --yes --print --dir "$host" MAIA_DIR="$host/opt" --import "$mix" COMPOSE_PROFILES=mx,scan,web,cron \
            MAIA_DELIVER_HOST=mail.example.net MAIA_SMTP_HOST=mail.example.net >"$host/out" 2>"$host/err" \
            && grep -q '^MAIA_AUTH_METHOD=internal$' "$host/out" && grep -q '^MAIA_DB_HOST=sql1.example.net$' "$host/out" \
            && grep -q 'MAIA_AUTH_METHOD: maia.conf \$auth_method says imap; config.php \$auth_method was taken' "$host/err" \
            && grep -q "the database's host: config.php \$maia_sql_dsn says db2.example.net; maia.conf \$dsn was taken" "$host/err"; then
        ok "where the files disagree, config.php decides the logins and maia.conf the database, and the list says so"
    else
        fail "files that disagree:"; grep -e '^MAIA_AUTH' -e '^MAIA_DB_HOST' "$host/out"; sed -n '/disagree/,/^$/p' "$host/err"
    fi

    # --print: what would be written, and nothing is
    host=$(new_host from-print)
    if from "$host" COMPOSE_PROFILES=mx,scan,web,cron MAIA_DELIVER_HOST=mail.example.net MAIA_SMTP_HOST=mail.example.net \
            --print >"$host/out" 2>"$host/err" && grep -q '^MAIA_DB_HOST=sql1.example.net$' "$host/out" \
            && grep -q "^# --- For $host/opt/scan/maiad.local.conf ---\$" "$host/out" && grep -q '^\$MAXFILES = 3000;' "$host/out" \
            && grep -q '^Taken as answers' "$host/err" && [ ! -e "$host/opt" ] && [ ! -e "$host/.env" ]; then
        ok "--print shows the .env, your own files' new settings and the list, and writes nothing"
    else
        fail "--import with --print:"; cat "$host/out" "$host/err" | tail -n 30
    fi

    refused "--import a folder that does not exist" "there is no file or folder" --yes --dir "$(new_host from-none)" --import "$work/no-such-folder"
    mkdir -p "$work/from-empty"
    refused "--import a folder without Maia's files" "has none of maiad.conf, amavisd.conf, maia.conf or config.php" \
        --yes --dir "$(new_host from-empty)" --import "$work/from-empty"

    note "[${shell[*]}] --share and --join: hosts that share their settings"
    # What the stand-in for maia-share hands a host that joins (SHARE_FIXTURE):
    # settings asked about and not, the key's setting, and files for each part.
    shared=$work/shared
    if [ ! -d "$shared" ]; then
        mkdir -p "$shared/files/spamassassin/channel.d" "$shared/files/scan" "$shared/files/web" "$shared/files/templates" \
            "$shared/files/keys" "$shared/files/mx"
        printf 'format=1\npublished=2026-12-17T21:00:00Z\nhost=cron1.example.net\n' >"$shared/info"
        printf '%s\t%s\n' MAIA_MAIL_DOMAIN example.net MAIA_DELIVER_HOST mail.example.net MAIA_DELIVER_PORT 10025 \
            MAIA_BAYES_USER vscan MAIA_KEY_FILE /etc/maia/keys/blowfish.key MAIA_TXREP_EXPIRE_DAYS 90 \
            MAIA_SA_CHANNELS kam TZ Europe/Berlin MAIA_SMTP_HOST mail.example.net \
            MAIA_BASE_URL https://maia.example.net/maia MAIA_IMAP_HOST ssl://mail.example.net \
            MAIA_SMTP_USER maia MAIA_SMTP_PASSWORD 'pass word' >"$shared/env"
        printf 'score MAIA_SHARED 1.0\n' >"$shared/files/spamassassin/local.cf"
        printf 'channel\n' >"$shared/files/spamassassin/channel.d/KAM.conf"
        printf '$MAXFILES = 3000;\n' >"$shared/files/scan/maiad.local.conf"
        printf '<?php\n$chart_font = "x";\n' >"$shared/files/web/config.local.php"
        printf 'tpl\n' >"$shared/files/templates/digest.tpl"
        printf 'not a real key' >"$shared/files/keys/blowfish.key"
        printf '# mine\n' >"$shared/files/mx/main.local.cf"
        printf '%s\t%s\n' 0644 spamassassin/local.cf 0644 spamassassin/channel.d/KAM.conf 0644 scan/maiad.local.conf \
            0644 web/config.local.php 0644 templates/digest.tpl 0600 keys/blowfish.key 0644 mx/main.local.cf >"$shared/files.list"
        printf 'correct horse battery\n' >"$work/passphrase"
        printf 'not the passphrase\n' >"$work/wrong-passphrase"
    fi
    export SHARE_FIXTURE=$shared MAIA_SETUP_HOSTNAME=mx2.example.net
    join() { local host=$1; shift; setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" --join "$@"; }
    host=$(new_host join)
    if DOCKER_LOG="$host/log" join "$host" --passphrase-file "$work/passphrase" MAIA_DB_HOST=db.example.net \
            MAIA_DB_PASSWORD=dbpw MAIA_MX_HOSTNAME=mx2.example.net MAIA_INTERNAL_ADDRESS=192.0.2.2 >"$host/out" 2>&1; then
        ok "maia-setup --join --yes, with the passphrase from a file"
    else
        fail "--join"; tail -n 20 "$host/out"
    fi
    env=$host/opt/.env
    expect "one more mail server and filter, unless said otherwise" "$env" COMPOSE_PROFILES mx,scan
    expect "a shared answer: the mail domain" "$env" MAIA_MAIL_DOMAIN example.net
    expect "the port filtered mail goes to" "$env" MAIA_DELIVER_PORT 10025
    expect "the name of SpamAssassin's data" "$env" MAIA_BAYES_USER vscan
    expect "the time zone" "$env" TZ Europe/Berlin
    expect "a shared setting that is not asked about, as a line of yours" "$env" MAIA_SA_CHANNELS kam
    expect "the key's setting" "$env" MAIA_KEY_FILE /etc/maia/keys/blowfish.key
    expect "this host's own: its database server, as given" "$env" MAIA_DB_HOST db.example.net
    if grep -q -e '^MAIA_BASE_URL=' -e '^MAIA_SMTP_HOST=' "$env"; then
        fail "the web interface's settings are written on a host without it: $(grep -e '^MAIA_BASE_URL=' -e '^MAIA_SMTP_HOST=' "$env" | tr '\n' ' ')"
    else
        ok "answers for parts that do not run here are not written"
    fi
    if [ "$(cd "$host/opt" && find spamassassin scan keys -type f | sort | tr '\n' ' ')" = "keys/blowfish.key keys/maia-share.conf scan/maiad.local.conf spamassassin/channel.d/KAM.conf spamassassin/local.cf " ] \
            && [ ! -e "$host/opt/web" ] && [ ! -e "$host/opt/templates/digest.tpl" ] \
            && cmp -s "$shared/files/scan/maiad.local.conf" "$host/opt/scan/maiad.local.conf" \
            && [ "$(stat -c %a "$host/opt/keys/blowfish.key")" = 600 ]; then
        ok "the shared files of the filter and the mail server are placed, with their modes; the web interface's are not"
    else
        fail "the files placed: $(cd "$host/opt" && find . -type f | sort | tr '\n' ' ')"
    fi
    if [ -f "$host/opt/mx/main.local.cf" ]; then ok "and the mail server's"; else fail "mx/main.local.cf was not placed"; fi
    conf=$host/opt/keys/maia-share.conf
    if [ "$(stat -c %a "$conf")" = 600 ] && grep -q '^passphrase=correct horse battery$' "$conf" && grep -q '^host=mx2.example.net$' "$conf"; then
        ok "the passphrase is kept, for its owner only, with this host's name"
    else
        fail "maia-share.conf: $(stat -c %a "$conf" 2>&1) $(cat "$conf" 2>&1 | tr '\n' '|')"
    fi
    if grep -q 'docker run --rm -i --entrypoint maia-share .* maia-scan fetch --out /share-out .*--passphrase-stdin' "$host/log" \
            && grep -q 'docker compose build maia-scan' "$host/log" && ! grep -q 'correct horse' "$host/out" \
            && ! grep -v '^register passphrase: ' "$host/log" | grep -q 'correct horse'; then
        ok "fetched with maia-share in the filter's image, the passphrase on its input, never on a command line or the screen"
    else
        fail "how it was fetched: $(cat "$host/log")"
    fi
    if grep -q 'For this host to work with the others (192.0.2.2)' "$host/out" && grep -q 'an MX record for mx2.example.net' "$host/out" \
            && ! grep -q 'If this replaces an earlier Maia' "$host/out" \
            && grep -q 'of the other hosts (cron1.example.net), those whose filter' <<<"$(tr -s ' \n' '  ' <"$host/out")"; then
        ok "the next steps say what the other hosts need of this one, by name"
    else
        fail "next steps of a host that joined:"; sed -n '/What comes next/,$p' "$host/out"
    fi
    expect "who may hand mail to this host: the other hosts' addresses, from the list of hosts" "$env" MAIA_TRUSTED_HOSTS 10.0.0.1
    if grep -q 'docker run --rm -i --entrypoint maia-share .* maia-scan register --name mx2.example.net --parts mx,scan --address 192.0.2.2 --mx mx2.example.net --passphrase-stdin' "$host/log" \
            && grep -q -x 'register passphrase: correct horse battery' "$host/log" && grep -q 'this host is in the list of hosts, as mx2.example.net' "$host/out"; then
        ok "it puts this host in the list of hosts: its name, parts, address and mail server"
    else
        fail "registering the host: $(grep register "$host/log")"
    fi
    # A web interface: its files and the key; the filter's are not placed.
    host=$(new_host join-web)
    if join "$host" --passphrase-file "$work/passphrase" COMPOSE_PROFILES=web MAIA_DB_HOST=db.example.net \
            MAIA_DB_PASSWORD=dbpw >"$host/out" 2>&1 \
            && [ "$(cd "$host/opt" && find . -type f ! -name .env | sort | tr '\n' ' ')" = "./keys/blowfish.key ./keys/maia-share.conf ./templates/digest.tpl ./web/config.local.php " ]; then
        expect "the web interface's shared answers are taken" "$host/opt/.env" MAIA_IMAP_HOST ssl://mail.example.net
        expect "with a password with a space" "$host/opt/.env" MAIA_SMTP_PASSWORD "pass word"
    else
        fail "--join as a web interface:"; (cd "$host/opt" 2>/dev/null && find . -type f | sort); tail -n 15 "$host/out"
    fi
    # A file of yours that is there already stays; the shared one is beside it.
    mkdir -p "$host/opt/web"
    printf '<?php\n// mine\n' >"$host/opt/web/config.local.php"
    if join "$host" --passphrase-file "$work/passphrase" COMPOSE_PROFILES=web >"$host/out" 2>&1 \
            && grep -q '// mine' "$host/opt/web/config.local.php" && cmp -s "$shared/files/web/config.local.php" "$host/opt/web/config.local.php.shared" \
            && grep -q 'config.local.php.shared' "$host/out"; then
        ok "a file of yours that differs stays; the shared one goes beside it, and the list says so"
    else
        fail "a file of yours that differs:"; ls "$host/opt/web"; tail -n 12 "$host/out"
    fi
    refused "--join with the maintenance scripts" "leaves the maintenance scripts to the one host" \
        --yes --dir "$(new_host join-cron)" --join --passphrase-file "$work/passphrase" COMPOSE_PROFILES=mx,scan,cron MAIA_DB_HOST=db.example.net MAIA_DB_PASSWORD=x
    refused "--join with Maia's own database" "uses the database the other hosts use" \
        --yes --dir "$(new_host join-db)" --join --passphrase-file "$work/passphrase" COMPOSE_PROFILES=database,mx
    refused "--join --yes without the passphrase" "needs the passphrase: --passphrase-file" \
        --yes --dir "$(new_host join-nopass)" --join MAIA_DB_HOST=db.example.net MAIA_DB_PASSWORD=x MAIA_MX_HOSTNAME=mx2.example.net
    refused "--join with a passphrase that does not open it" "the passphrase does not open" \
        --yes --dir "$(new_host join-wrong)" --join --passphrase-file "$work/wrong-passphrase" MAIA_DB_HOST=db.example.net MAIA_DB_PASSWORD=x
    host=$(new_host join-none)
    if out=$(SHARE_STATE=none setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" --join --passphrase-file "$work/passphrase" \
            MAIA_DB_HOST=db.example.net MAIA_DB_PASSWORD=x 2>&1); then
        fail "--join went on with nothing shared"
    elif grep -q 'maia-setup --share' <<<"$out" && [ ! -e "$host/opt" ] && [ ! -e "$host/.env" ]; then
        ok "nothing shared yet: it stops, names maia-setup --share, and writes nothing"
    else
        fail "--join with nothing shared: $(tail -n 4 <<<"$out")"
    fi
    refused "--join and --import together" "two different ways" --yes --dir "$(new_host join-from)" --join --import "$work"
    # As plain text: the first question's third answer, and the passphrase
    # asked again after a wrong one.
    host=$(new_host join-plain)
    if printf '%s\n' 3 "" "" db.example.net "" "" dbpw "not the passphrase" "correct horse battery" mx2.example.net \
            "" "" "" "" "" "" 192.0.2.2 "" "" "" "" \
            | DOCKER_LOG="$host/log" setup --no-up --dir "$host" MAIA_DIR="$host/opt" >"$host/out" 2>&1 \
            && grep -q 'How this host begins' "$host/out" && grep -q 'The passphrase does not open it' "$host/out" \
            && grep -q '\[example.net\]' "$host/out" && [ -f "$host/opt/keys/maia-share.conf" ]; then
        ok "as plain text: joining is the first question's third answer, and a wrong passphrase is asked again"
    else
        fail "joining as plain text:"; tail -n 25 "$host/out"
    fi
    # From a file of maia-setup --share --to: what is shared is read from it,
    # not the database (which shares nothing here).
    printf 'MAIASHR1 stand-in\n' >"$work/site.maia"
    printf 'not a file of ours\n' >"$work/other.maia"
    host=$(new_host join-file)
    if (cd "$work" && DOCKER_LOG="$host/log" SHARE_STATE=none SHARE_REGISTER=6 setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" \
            --join --from-file site.maia --passphrase-file "$work/passphrase" MAIA_DB_HOST=db.example.net MAIA_DB_PASSWORD=dbpw \
            MAIA_MX_HOSTNAME=mx2.example.net MAIA_INTERNAL_ADDRESS=192.0.2.2) >"$host/out" 2>&1; then
        ok "maia-setup --join --from-file FILE --yes, with nothing shared in the database"
    else
        fail "--join --from-file"; tail -n 20 "$host/out"
    fi
    expect "from the file: a shared answer" "$host/opt/.env" MAIA_MAIL_DOMAIN example.net
    if grep -q -- "-v .*:/share-in:ro maia-scan fetch --from-file /share-in/bundle --out /share-out" "$host/log" \
            && cmp -s "$shared/files/spamassassin/local.cf" "$host/opt/spamassassin/local.cf" \
            && grep -q '^passphrase=correct horse battery$' "$host/opt/keys/maia-share.conf" \
            && grep -q "Reading $work/site.maia" "$host/out" && grep -q 'in a file written' "$host/out" \
            && ! grep -q 'list of hosts' "$host/out" \
            && grep -q 'maia-setup --sync --from-file FILE' <<<"$(tr -s ' \n' '  ' <"$host/out")"; then
        ok "the file is read in the filter's image, the files placed and the passphrase kept; no list of hosts, and the next steps say how to take a newer file"
    else
        fail "joining from a file: $(grep fetch "$host/log")"; tail -n 30 "$host/out"
    fi
    refused "--join --from-file with a file that is not one" "is not a file of maia-setup --share --to" --yes --no-up \
        --dir "$(new_host join-file-other)" --join --from-file "$work/other.maia" --passphrase-file "$work/passphrase" \
        MAIA_DB_HOST=db.example.net MAIA_DB_PASSWORD=x MAIA_MX_HOSTNAME=mx2.example.net
    refused "--join --from-file with a file that is not there" "there is no file" --yes \
        --dir "$(new_host join-file-none)" --join --from-file "$work/no-such.maia"
    refused "--from-file without --join or --sync" "goes with --join or --sync" --yes --dir "$(new_host join-file-alone)" \
        --from-file "$work/site.maia"
    refused "--join --from-file with a passphrase that does not open it" "the passphrase does not open $work/site.maia" --yes \
        --dir "$(new_host join-file-wrong)" --join --from-file "$work/site.maia" --passphrase-file "$work/wrong-passphrase" \
        MAIA_DB_HOST=db.example.net MAIA_DB_PASSWORD=x MAIA_MX_HOSTNAME=mx2.example.net
    # As plain text: nothing shared in the database, so the file is read.
    host=$(new_host join-file-plain)
    if printf '%s\n' 3 "" "" db.example.net "" "" dbpw "correct horse battery" 2 "$work/no-such.maia" "$work/site.maia" mx2.example.net \
            "" "" "" "" "" "" 192.0.2.2 "" "" "" "" \
            | SHARE_STATE=none setup --no-up --dir "$host" MAIA_DIR="$host/opt" >"$host/out" 2>&1 \
            && grep -q 'Nothing is shared yet' "$host/out" && grep -q 'There is no file' "$host/out" \
            && grep -q "Reading $work/site.maia" "$host/out" && [ -f "$host/opt/keys/maia-share.conf" ] \
            && grep -q '^MAIA_MAIL_DOMAIN=example.net$' "$host/opt/.env"; then
        ok "as plain text: with nothing shared in the database, the file of maia-setup --share --to is asked for and read"
    else
        fail "joining from a file as plain text:"; tail -n 30 "$host/out"
    fi
    # The first question's second answer, an earlier Maia, asks for its files.
    host=$(new_host import-plain)
    old=$work/old-1.0.4
    [ -d "$old" ] || sh "$root/tests/import-fixture.sh" "$old" freebsd-1.0.4
    if printf '%s\n' 2 "$work/no-such-folder" "$old" "" | setup --no-up --dir "$host" MAIA_DIR="$host/opt" >"$host/out" 2>&1; [ -n "$(cat "$host/out")" ] \
            && grep -q "The earlier installation's files" "$host/out" && grep -q 'There is no file or folder' "$host/out" \
            && grep -q "Read from $old" "$host/out" && grep -q 'Everything but the database' "$host/out" \
            && ! grep -q 'Everything, on this one host' "$host/out"; then
        ok "as plain text: importing an earlier Maia asks for its files, reads them, and offers all but the database"
    else
        fail "importing as plain text:"; head -n 40 "$host/out"
    fi
    # --sync, on the host that joined: what changed since, shown, then taken.
    host=$work/join
    later=$work/shared-later
    rm -rf "$later"
    cp -R "$shared" "$later"
    printf 'score MAIA_SHARED 2.0\n' >"$later/files/spamassassin/local.cf"
    printf 'new\n' >"$later/files/spamassassin/new.cf"
    printf '0644\tspamassassin/new.cf\n' >>"$later/files.list"
    awk -F '\t' -v OFS='\t' '$1 == "MAIA_SA_CHANNELS" { $2 = "kam sought" } $1 == "MAIA_SMTP_PASSWORD" { $2 = "new secret" } { print }' \
        "$shared/env" >"$later/env"
    printf 'MAIA_NEW_SETTING\tyes\n' >>"$later/env"
    printf '# mine\n' >"$host/opt/spamassassin/mine.cf"
    cp "$host/opt/.env" "$host/env-before"
    if out=$(SHARE_FIXTURE=$later setup --dir "$host" --sync --print 2>&1) \
            && grep -q 'MAIA_SA_CHANNELS: kam -> kam sought' <<<"$out" && grep -q 'MAIA_NEW_SETTING (new): yes' <<<"$out" \
            && grep -q '^ *-score MAIA_SHARED 1.0$' <<<"$out" && grep -q '^ *+score MAIA_SHARED 2.0$' <<<"$out" \
            && grep -q 'spamassassin/new.cf: new' <<<"$out" && grep -q -A1 'Only here, not shared' <<<"$out" \
            && grep -q 'spamassassin/mine.cf' <<<"$out" && grep -q 'cron1.example.net: shares' <<<"$out" \
            && ! grep -q -e MAIA_SMTP_PASSWORD -e MAIA_BASE_URL <<<"$out" \
            && cmp -s "$host/env-before" "$host/opt/.env" && [ ! -e "$host/opt/spamassassin/new.cf" ] && [ ! -e "$host/opt/backups" ]; then
        ok "--sync --print shows the settings and files that differ, and the list of hosts, and changes nothing"
    else
        fail "--sync --print:"; printf '%s\n' "$out" | tail -n 30
    fi
    if DOCKER_LOG="$host/log-sync" CRON_RUNNING=1 SHARE_FIXTURE=$later setup --dir "$host" --sync --yes >"$host/out" 2>&1; then
        ok "maia-setup --sync --yes"
    else
        fail "--sync --yes"; tail -n 15 "$host/out"
    fi
    expect "--sync took a changed setting" "$host/opt/.env" MAIA_SA_CHANNELS "kam sought"
    expect "and a new one" "$host/opt/.env" MAIA_NEW_SETTING yes
    backup=$(find "$host/opt/backups" -mindepth 1 -maxdepth 1 -name 'sync-*' 2>/dev/null | head -n 1)
    if cmp -s "$later/files/spamassassin/local.cf" "$host/opt/spamassassin/local.cf" && [ -f "$host/opt/spamassassin/new.cf" ] \
            && [ -f "$host/opt/spamassassin/mine.cf" ] && [ -n "$backup" ] && cmp -s "$host/env-before" "$backup/.env" \
            && cmp -s "$shared/files/spamassassin/local.cf" "$backup/spamassassin/local.cf" \
            && [ "$(stat -c %a "$backup")" = 700 ] && ! grep -q -e '^MAIA_SMTP_PASSWORD=' "$host/opt/.env"; then
        ok "the files are taken, a file only this host has stays, and what was replaced is in backups/sync-DATE (for root only)"
    else
        fail "after --sync: $(ls -R "$host/opt/backups" 2>&1 | tr '\n' ' ')"
    fi
    if grep -q -x 'docker compose up -d (in .*)' "$host/log-sync" && grep -q -x 'docker compose restart maia-scan (in .*)' "$host/log-sync" \
            && grep -q 'maia-scan register --name mx2.example.net' "$host/log-sync"; then
        ok "the containers concerned start again, and the host is heard from in the list of hosts"
    else
        fail "--sync's steps: $(cat "$host/log-sync")"
    fi
    if out=$(DOCKER_LOG="$host/log-again" SHARE_FIXTURE=$later setup --dir "$host" --sync --yes 2>&1) \
            && grep -q 'This host has what is shared' <<<"$out" && ! grep -q -e 'compose up' -e restart "$host/log-again"; then
        ok "run again, there is nothing to take, and nothing starts again"
    else
        fail "--sync with nothing new:"; printf '%s\n' "$out" | tail -n 10
    fi
    # As plain text, one by one: the settings yes, the first file kept, the
    # second taken; starting again left for later.
    printf 'score MAIA_SHARED 3.0\n' >"$later/files/spamassassin/local.cf"
    printf 'newer\n' >"$later/files/spamassassin/new.cf"
    awk -F '\t' -v OFS='\t' '$1 == "MAIA_SA_CHANNELS" { $2 = "kam" } { print }' "$later/env" >"$later/env.new" && mv "$later/env.new" "$later/env"
    if printf '%s\n' 2 y 2 1 n | DOCKER_LOG="$host/log-each" CRON_RUNNING=1 SHARE_FIXTURE=$later setup --dir "$host" --sync >"$host/out" 2>&1 \
            && grep -q '^MAIA_SA_CHANNELS=kam$' "$host/opt/.env" && grep -q 'MAIA_SHARED 2.0' "$host/opt/spamassassin/local.cf" \
            && grep -q newer "$host/opt/spamassassin/new.cf" && ! grep -q -e 'compose up' -e restart "$host/log-each" \
            && grep -q 'For what was taken to count: cd .* docker compose up -d; then docker compose restart maia-scan' "$host/out"; then
        ok "as plain text, one by one: the settings and one file taken, the other kept; what to start again is said"
    else
        fail "--sync one by one:"; tail -n 40 "$host/out"
    fi
    # A new passphrase on the host that shares: --yes stops; asked, it is kept.
    if out=$(SHARE_PASSPHRASE="a new passphrase" SHARE_FIXTURE=$later setup --dir "$host" --sync --yes 2>&1); then
        fail "--sync --yes went on with a passphrase that does not open it"
    elif grep -q 'does not open what is shared.*--passphrase-file' <<<"$out"; then
        ok "--sync --yes with a passphrase that no longer opens it: it stops, and says how to give the new one"
    else
        fail "--sync with an old passphrase: $(tail -n 3 <<<"$out")"
    fi
    if printf '%s\n' "a new passphrase" 3 | SHARE_PASSPHRASE="a new passphrase" SHARE_FIXTURE=$later setup --dir "$host" --sync >"$host/out" 2>&1 \
            && grep -q 'A new passphrase?' "$host/out" && grep -q '^passphrase=a new passphrase$' "$host/opt/keys/maia-share.conf" \
            && grep -q '^host=mx2.example.net$' "$host/opt/keys/maia-share.conf" && grep -q 'Nothing was taken' "$host/out"; then
        ok "as plain text, the new passphrase is asked and kept, even when nothing is taken"
    else
        fail "--sync with a new passphrase:"; tail -n 20 "$host/out"
    fi
    # --sync --from-file, on the host that joined from a file: a newer file.
    host=$work/join-file
    if out=$(cd "$work" && SHARE_STATE=none SHARE_REGISTER=6 SHARE_FILE_FIXTURE=$later setup --dir "$host" --sync --from-file site.maia --yes 2>&1) \
            && grep -q 'Shared by cron1.example.net, in .*site.maia, written ' <<<"$out" \
            && grep -q 'MAIA_SHARED 3.0' "$host/opt/spamassassin/local.cf" && grep -q '^MAIA_NEW_SETTING=yes$' "$host/opt/.env" \
            && ! grep -q 'list of hosts' <<<"$out"; then
        ok "--sync --from-file takes a newer file, with nothing shared in the database"
    else
        fail "--sync --from-file:"; printf '%s\n' "$out" | tail -n 20
    fi
    host=$work/join
    mv "$host/opt/keys/maia-share.conf" "$host/conf-aside"
    refused "--sync on a host that did not join" "is for a host that joined" --dir "$host" --sync --yes
    mv "$host/conf-aside" "$host/opt/keys/maia-share.conf"
    refused "--sync with --join" "does only that" --dir "$host" --sync --join --yes
    unset SHARE_FIXTURE MAIA_SETUP_HOSTNAME

    # --share, on the host that runs maia-cron
    export MAIA_SETUP_HOSTNAME=cron1.example.net
    host=$(new_host share)
    setup --yes --no-up --dir "$host" MAIA_DIR="$host/opt" MAIA_MX_HOSTNAME=mx1.example.net MAIA_DELIVER_HOST=mail.example.net \
        MAIA_SMTP_HOST=mail.example.net MAIA_BASE_URL=https://maia.example.net/maia >/dev/null 2>&1 || fail "setting up the host that shares"
    # --share --to FILE, before sharing is on: the file, and nothing else.
    cp "$host/opt/.env" "$host/env-before"
    if (cd "$host" && DOCKER_LOG="$host/log-export" setup --dir "$host" --share --to site.maia --yes) >"$host/out" 2>&1 \
            && [ "$(cat "$host/site.maia")" = "MAIASHR1 stand-in" ] && [ "$(stat -c %a "$host/site.maia")" = 600 ] \
            && cmp -s "$host/env-before" "$host/opt/.env" && [ ! -e "$host/opt/keys/maia-share.conf" ] \
            && ! grep -q publish "$host/log-export"; then
        ok "--share --to FILE --yes: the file is written, for root only, and nothing else changes"
    else
        fail "--share --to: $(cat "$host/log-export" 2>/dev/null)"; tail -n 15 "$host/out"
    fi
    exported=$(sed -n 's/^export passphrase: //p' "$host/log-export")
    flat=$(tr -s ' \n' '  ' <"$host/out")
    if [[ "$exported" =~ ^([a-hjkmnp-z2-9]{4}-){5}[a-hjkmnp-z2-9]{4}$ ]] && grep -q -F "$exported" "$host/out" \
            && grep -q 'not kept on this host' <<<"$flat" && grep -q -- './maia-setup --join --from-file site.maia' "$host/out" \
            && grep -q -- '-v [^ ]*:/etc/maia/shared/[a-z]*:ro -v .*:/share-out maia-cron export --out /share-out/bundle --name cron1.example.net' "$host/log-export" \
            && ! grep -q -- "--passphrase-stdin.*$exported" "$host/log-export"; then
        ok "a passphrase is made up and shown, not kept; it goes to maia-share on its input, and maia-cron reads the other parts' folders"
    else
        fail "--share --to's passphrase: '$exported' $(grep export "$host/log-export")"; tail -n 15 "$host/out"
    fi
    if printf '%s\n' 2 "a passphrase of mine" "" | DOCKER_LOG="$host/log-export2" setup --dir "$host" --share --to "$host/site.maia" >"$host/out" 2>&1 \
            && grep -q 'Replace the file' "$host/out" && grep -q -x 'export passphrase: a passphrase of mine' "$host/log-export2" \
            && ! grep -q 'a passphrase of mine' "$host/out" && [ ! -e "$host/opt/keys/maia-share.conf" ]; then
        ok "as plain text: a passphrase of one's own, not shown, and the file there already replaced"
    else
        fail "--share --to as plain text:"; tail -n 15 "$host/out"
    fi
    if out=$(SHARE_EXPORT=1 setup --dir "$host" --share --to "$host/failed.maia" --yes 2>&1); then
        fail "--share --to went on when maia-share could not write"
    elif grep -q 'nothing was written' <<<"$out" && [ ! -e "$host/failed.maia" ]; then
        ok "when maia-share cannot write it, it says so, and no file is left"
    else
        fail "--share --to failing: $(tail -n 3 <<<"$out")"
    fi
    refused "--to without --share" "goes with --share" --dir "$host" --to "$host/x.maia" --yes
    refused "--share --to a folder" "is a folder" --dir "$host" --share --to "$work" --yes
    refused "--share --to where maia-cron does not run" "runs on the host that runs maia-cron" --dir "$work/join" --share --to "$work/x.maia" --yes
    if DOCKER_LOG="$host/log" CRON_RUNNING=1 setup --dir "$host" --share --yes >"$host/out" 2>&1; then
        ok "maia-setup --share --yes"
    else
        fail "--share"; tail -n 15 "$host/out"
    fi
    conf=$host/opt/keys/maia-share.conf
    pass=$(sed -n 's/^passphrase=//p' "$conf")
    if [ "$(stat -c %a "$conf")" = 600 ] && [[ "$pass" =~ ^([a-hjkmnp-z2-9]{4}-){5}[a-hjkmnp-z2-9]{4}$ ]] \
            && grep -q '^host=cron1.example.net$' "$conf" && grep -q -F "$pass" "$host/out"; then
        ok "a passphrase is made up, kept for its owner only, and shown once"
    else
        fail "the passphrase made up: '$pass' $(stat -c %a "$conf" 2>&1)"
    fi
    expect "COMPOSE_FILE names compose.share.yaml" "$host/opt/.env" COMPOSE_FILE compose.yaml:compose.share.yaml
    if [ "$(stat -c %a "$host/opt/.env")" = 600 ] && [ -d "$host/opt/scan" ] && [ -d "$host/opt/web" ] && [ -d "$host/opt/mx" ] \
            && grep -q 'docker compose run --rm --no-deps -T --entrypoint maia-share maia-cron publish --take-over --report' "$host/log" \
            && grep -q 'docker compose up -d maia-cron' "$host/log" && grep -q 'Shared: 12 settings and 3 files' "$host/out" \
            && grep -q "other hosts cannot reach it yet" <<<"$(tr -s ' \n' '  ' <"$host/out")" \
            && ! grep -q '^MAIA_INTERNAL_ADDRESS=' "$host/opt/.env"; then
        ok "it publishes in maia-cron, starts maia-cron again with the other folders, and says the database is not reachable yet"
    else
        fail "--share's steps: $(cat "$host/log")"; tail -n 20 "$host/out"
    fi
    if grep -q 'The hosts of this Maia:' "$host/out" && grep -q -- '- cron1.example.net: shares; database,web,cron; at 10.0.0.1' "$host/out"; then
        ok "it shows the hosts of this Maia"
    else
        fail "the list of hosts:"; tail -n 8 "$host/out"
    fi
    # Run again: the passphrase is kept; maia-setup keeps compose.share.yaml,
    # and publishes the database's port for the hosts that join.
    setup --dir "$host" --share --yes >"$host/out2" 2>&1
    if [ "$(sed -n 's/^passphrase=//p' "$conf")" = "$pass" ] && ! grep -q -F "$pass" "$host/out2"; then
        ok "run again, the passphrase is kept, and not shown"
    else
        fail "--share again: $(cat "$conf")"
    fi
    if DOCKER_LOG="$host/log-export3" setup --dir "$host" --share --to "$host/site.maia" --yes >"$host/out" 2>&1 \
            && grep -q -x -F "export passphrase: $pass" "$host/log-export3" && ! grep -q '/etc/maia/shared/' "$host/log-export3" \
            && grep -q 'the passphrase in .*maia-share.conf' <<<"$(tr -s ' \n' '  ' <"$host/out")" && ! grep -q -F "$pass" "$host/out"; then
        ok "with sharing on, --share --to uses the passphrase kept, without showing it; compose.share.yaml has the folders"
    else
        fail "--share --to with sharing on: $(grep export "$host/log-export3")"; tail -n 10 "$host/out"
    fi
    if setup --yes --no-up --dir "$host" MAIA_INTERNAL_ADDRESS=10.0.0.1 >"$host/out" 2>&1; then
        expect "maia-setup again: the database's port published, and compose.share.yaml kept" "$host/opt/.env" COMPOSE_FILE \
            compose.yaml:compose.multihost.yaml:compose.share.yaml
    else
        fail "maia-setup on the host that shares"; tail -n 10 "$host/out"
    fi
    if DOCKER_LOG="$host/log2" setup --dir "$host" --share --passphrase-file "$work/passphrase" >"$host/out" 2>&1 \
            && grep -q '^passphrase=correct horse battery$' "$conf" && ! grep -q 'correct horse' "$host/out"; then
        ok "--share with --passphrase-file: that passphrase, not shown"
    else
        fail "--share with a passphrase file"; tail -n 5 "$host/out"
    fi
    if grep -q -- 'maia-cron publish --take-over --old-passphrase-stdin --report' "$host/log2" && grep -q -x -F "old passphrase: $pass" "$host/log2"; then
        ok "a new passphrase: the old one goes to maia-share on its input, to keep the list of hosts"
    else
        fail "the old passphrase: $(cat "$host/log2")"
    fi
    if SHARE_PUBLISH=no-table setup --dir "$host" --share --yes >"$host/out" 2>&1 \
            && grep -q '  CREATE TABLE maia_docker_shared' "$host/out" && grep -q '  GRANT SELECT, INSERT, UPDATE, DELETE' "$host/out"; then
        ok "an account that may not make the table: the SQL to run is shown"
    else
        fail "--share without the table:"; tail -n 10 "$host/out"
    fi
    refused "--share where maia-cron does not run" "runs on the host that runs maia-cron" --dir "$work/join" --share --yes
    refused "--share on a host not set up" "no .env yet" --dir "$(new_host share-new)" --share --yes
    refused "--share with --print" "has no --print" --dir "$host" --share --print
    refused "--sync on the host that shares" "runs maia-cron and shares" --dir "$host" --sync --yes
    share_host() {
        setup --yes --no-up --dir "$1" MAIA_DIR="$1/opt" MAIA_MX_HOSTNAME=mx1.example.net MAIA_DELIVER_HOST=mail.example.net \
            MAIA_SMTP_HOST=mail.example.net MAIA_BASE_URL=https://maia.example.net/maia >/dev/null 2>&1 \
            || fail "setting up the host that shares its database"
    }
    # With the address given, --share publishes the database's port itself.
    host=$(new_host share-db)
    share_host "$host"
    if DOCKER_LOG="$host/log" CRON_RUNNING=1 setup --dir "$host" --share --yes MAIA_INTERNAL_ADDRESS=10.0.0.1 >"$host/out" 2>&1; then
        expect "--share with an address: the database's port published" "$host/opt/.env" COMPOSE_FILE \
            compose.yaml:compose.multihost.yaml:compose.share.yaml
        expect "and the address kept" "$host/opt/.env" MAIA_INTERNAL_ADDRESS 10.0.0.1
    else
        fail "--share with the address"; tail -n 15 "$host/out"
    fi
    flat=$(tr -s ' \n' '  ' <"$host/out")
    if grep -q -x 'docker compose up -d (in .*)' "$host/log" && ! grep -q 'up -d maia-cron' "$host/log" \
            && grep -q 'the database: MariaDB or MySQL (Maia.s own database container), at 10.0.0.1, port 3306' <<<"$flat" \
            && grep -q 'let only your server subnets reach 10.0.0.1 on 3306, 10024 and 10025' <<<"$flat" \
            && ! grep -q 'cannot reach it yet' <<<"$flat"; then
        ok "it starts the containers again with the ports published, and says where the database is and what to let through"
    else
        fail "--share publishing the database: $(cat "$host/log")"; tail -n 25 "$host/out"
    fi
    cp "$host/opt/.env" "$host/env-before"
    if setup --yes --no-up --dir "$host" >"$host/out" 2>&1 \
            && diff <(grep -v '^#' "$host/env-before" | grep . | sort) <(grep -v '^#' "$host/opt/.env" | grep . | sort) >/dev/null; then
        ok "maia-setup run again afterwards keeps what --share wrote"
    else
        fail "maia-setup after --share changed: $(diff <(grep -v '^#' "$host/env-before" | grep . | sort) <(grep -v '^#' "$host/opt/.env" | grep . | sort) | tr '\n' ' ')"
    fi
    # As plain text: the passphrase made up, then the address; then whether
    # to start the containers again (not now: what to run is said).
    host=$(new_host share-db-plain)
    share_host "$host"
    if printf '%s\n' "" "not an address" "10.0.0.5" 2 | DOCKER_LOG="$host/log" CRON_RUNNING=1 setup --dir "$host" --share >"$host/out" 2>&1 \
            && grep -q 'is not an IP address' "$host/out" && grep -q '^MAIA_INTERNAL_ADDRESS=10.0.0.5$' "$host/opt/.env" \
            && ! grep -q 'compose up -d' "$host/log" \
            && grep -q 'Other hosts reach the database once the containers start again: docker compose up -d' <<<"$(tr -s ' \n' '  ' <"$host/out")"; then
        ok "as plain text: the address asked (again after one that cannot be used), and starting again left for later"
    else
        fail "--share as plain text: $(cat "$host/log" 2>/dev/null)"; tail -n 30 "$host/out"
    fi
    host=$(new_host share-db-none)
    share_host "$host"
    if printf '%s\n' "" "-" | setup --dir "$host" --share >"$host/out" 2>&1 \
            && ! grep -q '^MAIA_INTERNAL_ADDRESS=' "$host/opt/.env" && grep -q '^COMPOSE_FILE=compose.yaml:compose.share.yaml$' "$host/opt/.env" \
            && grep -q 'other hosts cannot reach it yet' <<<"$(tr -s ' \n' '  ' <"$host/out")"; then
        ok "as plain text: no address given, nothing is published, and how to do it later is said"
    else
        fail "--share without an address:"; tail -n 20 "$host/out"
    fi
    unset MAIA_SETUP_HOSTNAME

    note "[${shell[*]}] the questions as plain text, answered through a pipe"
    host=$(new_host plain)
    # Enter takes what is offered. Answers, in order: how this host begins (a
    # new Maia); layout; server name
    # (one that cannot be used, then a good one); domain; final server; its
    # port; DNS resolvers; the filter's memory ceiling; its process count; web address;
    # port 6141 (closed, by number); logins; IMAP server; login name (by number); outgoing server;
    # encryption; port; login; password; sender; time zone; write.
    if printf '%s\n' "" "" "mx" "mx.example.org" "" "" "10025" "" "3G" "" "mailcp.example.org" "2" "" "" "2" \
            "smtp.example.org" "" "" "maia" "pass word" "" "UTC" "" \
            | setup --no-up --dir "$host" MAIA_DIR="$host/opt" >"$host/out" 2>&1; then
        ok "the questions can be answered one after the other"
    else
        fail "plain questions"; tail -n 20 "$host/out"
    fi
    if grep -q 'That answer cannot be used' "$host/out" && grep -q "'mx' must be a full name" "$host/out"; then
        ok "an answer that cannot be used is explained and asked again"
    else
        fail "the wrong answer was not explained"
    fi
    expect "the second answer is the one kept" "$host/.env" MAIA_MX_HOSTNAME mx.example.org
    expect "a typed answer" "$host/.env" MAIA_DELIVER_PORT 10025
    expect "the ceiling as typed" "$host/.env" MAIA_SCAN_MEMORY 3G
    expect "and the process count proposed for it" "$host/.env" MAIA_SCAN_PROCESSES 5
    expect "the web interface's host name, made into its address" "$host/.env" MAIA_BASE_URL https://mailcp.example.org/maia
    if grep -q 'timedatectl list-timezones' "$host/out"; then ok "the time zone question says where the names are listed"; else fail "no pointer to the time zone names"; fi
    expect "a choice by its number" "$host/.env" MAIA_ADDRESS_REWRITING_TYPE 0
    expect "port 6141 closed, chosen by its number" "$host/.env" MAIA_WEB_HTTPS_LISTEN 127.0.0.1:6141
    expect "Enter takes what is offered" "$host/.env" MAIA_IMAP_HOST ssl://mail.example.org
    expect "a password with a space" "$host/.env" MAIA_SMTP_PASSWORD "pass word"
    # Again: everything stays except the login for outgoing mail, which "-" removes.
    if printf '%s\n' "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "" "-" "" "" "" \
            | setup --no-up --dir "$host" >"$host/out" 2>&1; then
        ok "run again, the current answers are offered and Enter keeps them"
    else
        fail "second run of the plain questions"; tail -n 20 "$host/out"
    fi
    expect "a server name kept" "$host/.env" MAIA_MX_HOSTNAME mx.example.org
    expect "the web interface's address kept" "$host/.env" MAIA_BASE_URL https://mailcp.example.org/maia
    if grep -q -F '[mailcp.example.org]' "$host/out"; then ok "and offered again as the host name"; else fail "the web interface was not offered as its host name"; fi
    expect "\"-\" removes an answer that may be left out" "$host/.env" MAIA_SMTP_USER ""
    expect "and the password that went with it" "$host/.env" MAIA_SMTP_PASSWORD ""
    before=$(cat "$host/.env")
    if printf '%s\n' "" "mx9.example.org" | setup --no-up --dir "$host" >"$host/out" 2>&1; then
        fail "setup went on although the answers ran out"
    elif [ "$(cat "$host/.env")" = "$before" ] && grep -q 'Nothing was written' "$host/out"; then
        ok "when the answers stop early, nothing is written"
    else
        fail "after the answers ran out: $(tail -n 3 "$host/out")"
    fi
    # A new Maia; the parts chosen by name, and "no" at the last question.
    host=$(new_host plain-pick)
    if printf '%s\n' "1" "3" "database nonsense" "web database cron" "not a domain" "example.org" "https://mailcp.example.org/maia" "" "2" "mail.example.org" "3" "" "" \
            "postmaster@example.org" "10.0.0.1" "10.0.0.2" "10.0.0.2" "UTC" "n" \
            | setup --no-up --dir "$host" MAIA_DIR="$host/opt" >"$host/out" 2>&1; then
        fail "\"no\" at the last question still wrote the file"
    elif [ ! -e "$host/.env" ] && grep -q "'nonsense' is not one of" "$host/out" \
            && grep -q 'On this host: database, web interface, maintenance scripts' "$host/out" \
            && grep -q "'not a domain'" "$host/out" \
            && grep -q 'Outgoing mail: mail.example.org port 25 (none)' "$host/out"; then
        ok "the parts can be named, the answers are shown before writing, and \"no\" writes nothing"
    else
        fail "choosing the parts as plain text"; tail -n 25 "$host/out"
    fi
}

for candidate in "dash" "bash" "busybox sh"; do
    read -r -a shell <<<"$candidate"
    if ! command -v "${shell[0]}" >/dev/null 2>&1; then
        echo "(no ${shell[0]} on this machine; skipped)"
        continue
    fi
    if "${shell[@]}" -n "$root/maia-setup"; then ok "[$candidate] reads the script"; else fail "[$candidate] does not read the script"; fi
    run_suite
    # maia-setup --check, which has stand-ins of its own.
    if PATH=${PATH#"$stub:"} "$root/tests/setup-check.sh" "$candidate"; then :; else failures=$((failures + 1)); fi
done

# The reader of an earlier installation's files is awk: it has to read the
# same under every awk maia-setup may meet. The one-true-awk is FreeBSD's.
note "setup/import.awk, under every awk on this machine"
awks=()
for candidate in gawk mawk "busybox awk" original-awk nawk; do
    read -r -a a <<<"$candidate"
    command -v "${a[0]}" >/dev/null 2>&1 || continue
    [ "${a[0]}" = busybox ] && ! busybox awk 'BEGIN { exit 0 }' 2>/dev/null && continue
    awks+=("$candidate")
done
for kind in freebsd-1.0.4 linux-1.05 syntax; do
    sh "$root/tests/import-fixture.sh" "$work/awk-$kind" "$kind"
    first=""
    for candidate in "${awks[@]}"; do
        read -r -a a <<<"$candidate"
        out=$work/awk-out-$kind-${a[0]}-${a[1]:-}
        mkdir -p "$out"
        # shellcheck disable=SC2046 # the files there: fixed names, without spaces
        (cd "$work/awk-$kind" && LC_ALL=C "${a[@]}" -f "$root/setup/import.awk" -v out="$out" \
            -v defaults="$root/setup/maia-defaults.txt" $(ls maia.conf maiad.conf config.php 2>/dev/null)) >"$out.err" 2>&1
        if [ -s "$out.err" ]; then
            fail "$candidate, $kind: $(head -n 3 "$out.err" | tr '\n' '|')"
        elif [ -z "$first" ]; then
            first=$out
        elif diff -r "$first" "$out" >/dev/null; then
            ok "$candidate reads the $kind files as ${awks[0]} does"
        else
            fail "$candidate reads the $kind files differently from ${awks[0]}: $(diff -r "$first" "$out" | head -n 6 | tr '\n' '|')"
        fi
    done
done
read -r -a a <<<"${awks[0]}"
syn=$work/awk-out-syntax-${a[0]}-${a[1]:-}
if [ "$(cut -f4 "$syn/carried" | tr '\n' ' ')" = '$chart_font $auth_ldap_query $auth_ldap_version $auth_ldap_server $sa_spam_subject_tag @viruses_that_fake_sender_maps $notify_virus_admin_templ $MAXFILES $MAXLEVELS $sa_kill_level_deflt ' ] \
        && grep -q "^\$sa_spam_subject_tag = 'a;b # not a comment';\$" "$syn/scan" \
        && grep -q '^\$not_a_variable = 2;$' "$syn/scan" && grep -q '^  \[ qr/\.\*;x/ => 1 \],$' "$syn/scan" \
        && ! grep -q -e sa_timeout -e "'no'" "$syn/scan" "$syn/web" \
        && grep -q "^\$auth_ldap_server = 'ldap.example';\$" "$syn/web" && grep -q '^(mail=%%USER%%);$' "$syn/web" \
        && [ "$(cut -f3,4 "$syn/left" | tr '\t\n' ' |')" = '(if) code|$x_count unknown|(if) code|' ] \
        && grep -q $'^MAIA_LOCAL_DOMAINS\t.a.example .b.example\t' "$syn/extras"; then
    ok "statements are read whole: strings and comments with ; and #, POD, here-documents, lists over lines, \$#, if and else, __END__, ?>"
else
    fail "the syntax case: carried $(cut -f4 "$syn/carried" | tr '\n' ' '); left $(cut -f3,4 "$syn/left" | tr '\t\n' ' |')"
fi

note "the menus, driven through a pseudo-terminal"
if command -v whiptail >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
    out=$(DOCKER_LOG="$work/menus-docker.log" HOST_SETUP_STANDIN="$stub/host-setup" \
        python3 "$root/tests/setup-menus.py" "$root/maia-setup" "$work" 2>&1) || true
    printf '%s\n' "$out"
    failures=$((failures + $(grep -c '^FAIL' <<<"$out" || true)))
    grep -q '^ok' <<<"$out" || fail "the menu test printed no result"
else
    echo "(no whiptail or no python3 on this machine; skipped)"
fi

note "result for maia-setup"
if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed"
    exit 1
fi
echo "all checks passed"
