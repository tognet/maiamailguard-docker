#!/bin/sh
# maia-cron on FreeBSD, as root, on a host that freebsd/host-setup.sh has
# prepared (.github/workflows/freebsd.yml runs it after database.sh). The
# database it works on is the FreeBSD maia-database; outgoing mail goes to
# tests/smtp-sink.py, run on this host and known to the containers as
# smtp.test, as in the Linux tests (tests/run.sh).
#
#   1  maia-cron builds from Containerfile.freebsd (perl-base, then maia-cron)
#   2  without MAIA_SMTP_HOST it does not start, and says why
#   3  the maintenance scripts run, by hand, against the database
#   4  outgoing mail: STARTTLS with a login, and SSL with a login
#   5  a digest that is due is sent; maiadbtool.pl and maia-txrep-expire.pl
#   6  the cron daemon: jobs from the crontab and from /etc/cron.d run, as
#      maia, and their output reaches the container log; the base system's
#      own jobs are gone; TZ; the key copy
#   7  SpamAssassin: its rules are there, --lint passes, the generated
#      settings and a file of yours are in its FreeBSD folder
#   8  through Docker Compose, with the database: started once that is healthy
#
# ok or FAIL for each check; the exit status is the number of FAILs.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
image=localhost/maia-cron
db_image=localhost/maia-database
net=maia-cron-test
work=$(mktemp -d /tmp/cron.XXXXXX)
results=""
failures=0
times=""
pass=maia-test-password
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
    podman rm -f -v db cron >/dev/null 2>&1
    podman volume rm -f maia-cron-test-db >/dev/null 2>&1
    podman network rm -f "$net" >/dev/null 2>&1
    [ -z "$sink_pid" ] || kill "$sink_pid" 2>/dev/null
    rm -rf "$work"
}
trap cleanup EXIT
# Stopped by the workflow's time limit (SIGTERM): clean up all the same.
trap 'exit 143' INT TERM

egress=$(route -n get default 2>/dev/null | awk '/interface:/ { print $2 }')
host_ip=$(ifconfig "$egress" 2>/dev/null | awk '$1 == "inet" { print $2; exit }')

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
# The settings every maia-cron container here gets, as in tests/run.sh.
cron_env() {
    printf '%s\n' --network "$net" --add-host "smtp.test:$host_ip" \
        -e MAIA_DB_TYPE=mysql -e MAIA_DB_HOST=db -e MAIA_DB_PASSWORD="$pass" \
        -e MAIA_BASE_URL=https://mail.example.com/mail/ -e MAIA_BAYES_USER=testscan \
        -e MAIA_ADMIN_EMAIL=maia@example.com \
        -e MAIA_REINJECT_HOST=smtp.test -e MAIA_REINJECT_PORT=2525 \
        -e MAIA_SMTP_HOST=smtp.test -e MAIA_SMTP_PORT=2587 \
        -e MAIA_SMTP_USER=maia -e MAIA_SMTP_PASSWORD=sink-password \
        -e MAIA_SMTP_CA_FILE=/etc/maia/smtp-ca.crt -v "$work/certs/ca.crt:/etc/maia/smtp-ca.crt:ro"
}
# cron [OPTIONS --] COMMAND...: a maia-cron container that runs COMMAND.
cron() {
    _opts=""
    if [ "$#" -gt 0 ] && [ "$1" != "${1#-}" ]; then
        while [ "$1" != -- ]; do _opts="$_opts $1"; shift; done
        shift
    fi
    # shellcheck disable=SC2046,SC2086 # one option per line, then the extra ones
    timeout -k 5 300 podman run -i --rm $(cron_env) $_opts "$image" "$@"
}
# sink_saw TO MODE LOGIN: tests/smtp-sink.py logged a message to TO, received
# in MODE (plain, starttls, ssl) with LOGIN (a JSON value).
sink_saw() {
    grep -F "\"to\": [\"$1\"]" "$work/sink.log" | grep -F "\"mode\": \"$2\"" | grep -q -F "\"login\": $3"
}
# sql: SQL on standard input, as root in the database container.
sql() { timeout -k 5 60 podman exec -i db mariadb --batch --skip-column-names maia; }

# --- 1 ------------------------------------------------------------------------------------
note "1. Building maia-cron (and maia-database, for the database)"
t=$(now)
for target in maia-database maia-cron; do
    if (cd "$root" && timeout -k 10 2400 podman build --format docker --build-arg "MAIA_FREEBSD_PKG_MIRROR=${MAIA_FREEBSD_PKG_MIRROR:-}" --build-arg "FREEBSD_RELEASE=${FREEBSD_RELEASE:-15.1}" -f Containerfile.freebsd \
            --target "$target" -t "localhost/$target" .) >"$work/build-$target.log" 2>&1; then
        ok "$target builds"
    else
        tail -n 40 "$work/build-$target.log" | show
        fail "$target does not build"
        note "summary"; printf '%s\n' "$results" | sed '/^$/d'; exit "$failures"
    fi
done
timed "building maia-cron, with maia-database cached" "$t"
grep -E -e '^SpamAssassin version' -e 'updates_spamassassin_org' -e '^[a-z]*/postgresql[0-9]+-client' \
    "$work/build-maia-cron.log" | sort -u | show
podman image ls --format '{{.Repository}}:{{.Tag}} {{.Size}}' "$image" | show
# What the build took out (freebsd/maia-trim), and where the size is: the
# build's own report (Containerfile.freebsd).
grep -E '^maia: (removing|keeping|common files|every program)' "$work/build-maia-cron.log" | sed 's/^maia: //' | show
grep '^size: ' "$work/build-maia-cron.log" | sed 's/^size: //' | show

# --- the database, and a mail server to send to ---------------------------------------------
podman network create "$net" >/dev/null
podman volume create maia-cron-test-db >/dev/null
# The starting values (the admin address, the server mail is handed back
# to) are written when the schema is first loaded, as in tests/run.sh.
podman run -d --name db --network "$net" -v maia-cron-test-db:/var/lib/mysql \
    -e MAIA_DB_PASSWORD="$pass" -e MAIA_ADMIN_EMAIL=maia@example.com \
    -e MAIA_BASE_URL=https://mail.example.com/mail/ \
    -e MAIA_REINJECT_HOST=smtp.test -e MAIA_REINJECT_PORT=2525 "$db_image" >/dev/null
mkdir -p "$work/certs"
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$work/certs/ca.key" -out "$work/certs/ca.crt" \
    -subj "/CN=Maia test CA" -days 2 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$work/certs/server.key" -out "$work/certs/server.csr" \
    -subj "/CN=smtp.test" 2>/dev/null
printf 'subjectAltName=DNS:smtp.test\n' >"$work/certs/san.ext"
openssl x509 -req -in "$work/certs/server.csr" -CA "$work/certs/ca.crt" -CAkey "$work/certs/ca.key" \
    -CAcreateserial -out "$work/certs/server.crt" -days 2 -extfile "$work/certs/san.ext" 2>/dev/null
chmod 0755 "$work/certs"; chmod 0644 "$work/certs"/*
pkg install -y python3 >/dev/null 2>&1 || true
python3 "$root/tests/smtp-sink.py" --cert "$work/certs/server.crt" --key "$work/certs/server.key" \
    >"$work/sink.log" 2>"$work/sink.err" &
sink_pid=$!
status=$(health db 300)
[ "$status" = healthy ] || { podman logs db 2>&1 | tail -n 20 | show; fail "the database is '$status'"; }
sleep 1
head -n 3 "$work/sink.err" | show

# --- 2 ------------------------------------------------------------------------------------
note "2. MAIA_SMTP_HOST is required"
out=$(timeout -k 5 60 podman run --rm --network "$net" -e MAIA_DB_TYPE=mysql -e MAIA_DB_HOST=db \
    -e MAIA_DB_PASSWORD="$pass" "$image" 2>&1)
status=$?
if [ "$status" != 0 ] && echo "$out" | grep -q 'MAIA_SMTP_HOST is not set'; then
    ok "it does not start without MAIA_SMTP_HOST, and says why"
else
    echo "$out" | tail -n 5 | show
    fail "without MAIA_SMTP_HOST: exit $status"
fi

# --- 3 ------------------------------------------------------------------------------------
note "3. The maintenance scripts"
for job in "stats-snapshot.pl" "expire-quarantine-cache.pl" "process-quarantine.pl --learn" \
           "send-quarantine-digests.pl" "send-quarantine-reminders.pl" "maiadbtool.pl --expire-bayes"; do
    # shellcheck disable=SC2086 # the job's arguments are meant to be split
    if cron maia-cron-run $job </dev/null >"$work/job.log" 2>&1; then
        ok "$job"
    else
        tail -n 15 "$work/job.log" | show
        fail "$job"
    fi
done

# --- 4 ------------------------------------------------------------------------------------
note "4. Outgoing mail"
if cron maia-mail-check --send cron-starttls@example.net </dev/null >"$work/mail.log" 2>&1 \
        && sink_saw cron-starttls@example.net starttls '"maia"'; then
    ok "maia-mail-check --send: arrived over STARTTLS, with the login"
else
    grep -E 'PROBLEM|maia-mail-check:' "$work/mail.log" | show; tail -n 5 "$work/mail.log" | show
    tail -n 5 "$work/sink.err" | show
    fail "maia-mail-check --send over STARTTLS"
fi
if cron -e MAIA_SMTP_SECURITY=ssl -e MAIA_SMTP_PORT=2465 -- maia-mail-check --send cron-ssl@example.net \
        </dev/null >"$work/mail.log" 2>&1 && sink_saw cron-ssl@example.net ssl '"maia"'; then
    ok "and over SSL, with the login"
else
    grep -E 'PROBLEM|maia-mail-check:' "$work/mail.log" | show; tail -n 5 "$work/mail.log" | show
    fail "maia-mail-check --send over SSL"
fi

# --- 5 ------------------------------------------------------------------------------------
note "5. A digest that is due; maiadbtool.pl; maia-txrep-expire.pl"
admin=admin@example.com
cron maia-cron-run maiadbtool.pl --add-address "$admin" </dev/null >"$work/add.log" 2>&1 \
    || { show <"$work/add.log"; fail "maiadbtool.pl --add-address"; }
item_token=$(printf 'digesttesttoken%049d' 1)
sql <<SQL
UPDATE maia_users SET quarantine_digest_interval = 1 WHERE user_name = '$admin';
INSERT INTO maia_mail (received_date, size, sender_email, envelope_to, subject, contents, score)
    VALUES (CURRENT_TIMESTAMP, 100, 'spammer@example.net', '$admin', 'A test message for the digest', 'x', 9.5);
INSERT INTO maia_mail_recipients (mail_id, recipient_id, type, token)
    SELECT MAX(m.id), (SELECT id FROM maia_users WHERE user_name = '$admin'), 'S', '$item_token'
    FROM maia_mail m;
SQL
if cron maia-cron-run send-quarantine-digests.pl </dev/null >"$work/digest.log" 2>&1 \
        && sink_saw "$admin" starttls '"maia"' && grep -F "\"to\": [\"$admin\"]" "$work/sink.log" | grep -q 'Quarantine Digest'; then
    ok "a digest that is due arrives, over STARTTLS with the login"
else
    tail -n 10 "$work/digest.log" | show; tail -n 3 "$work/sink.log" | show
    fail "no digest arrived for $admin"
fi
if cron maia-cron-run maiadbtool.pl --add-domain @example.com </dev/null >"$work/domain.log" 2>&1 \
        && [ "$(echo "SELECT COUNT(*) FROM maia_domains WHERE domain = '@example.com'" | sql)" = 1 ]; then
    ok "maiadbtool.pl --add-domain"
else
    tail -n 10 "$work/domain.log" | show
    fail "maiadbtool.pl --add-domain"
fi
if cron maia-cron-run maia-txrep-expire.pl 120 </dev/null >"$work/txrep.log" 2>&1; then
    ok "maia-txrep-expire.pl 120"
else
    tail -n 10 "$work/txrep.log" | show
    fail "maia-txrep-expire.pl 120"
fi

# --- 6 ------------------------------------------------------------------------------------
note "6. The cron daemon"
# Your folders, as maia-setup makes them under MAIA_DIR: a crontab with one
# job each minute, a SpamAssassin file of yours, a key.
opt=$work/opt
mkdir -p "$opt/cron" "$opt/templates" "$opt/spamassassin" "$opt/keys"
{ cat "$root/opt-maia/cron/crontab"; echo '* * * * *  maia-cron-run maia-test-echo.pl crontab'; } >"$opt/cron/crontab"
printf 'required_score 5.5\n' >"$opt/spamassassin/70_mine.cf"
printf 'not a real key, but a key file all the same\n' >"$opt/keys/blowfish.key"
chmod 0600 "$opt/keys/blowfish.key"
# shellcheck disable=SC2046 # one option per line
podman run -d --name cron $(cron_env) -e TZ=America/New_York \
    -e MAIA_KEY_FILE=/etc/maia/keys/blowfish.key \
    -v "$opt/cron:/etc/maia/cron" -v "$opt/templates:/etc/maia/templates" \
    -v "$opt/spamassassin:/etc/maia/spamassassin" -v "$opt/keys:/etc/maia/keys:ro" \
    "$image" >/dev/null
sleep 8
# A job that says who runs it, put where maia-cron-run looks for scripts.
podman exec -i cron sh -c 'cat >/var/lib/maia/scripts/maia-test-echo.pl; chmod 0755 /var/lib/maia/scripts/maia-test-echo.pl' <<'EOF'
#!/usr/bin/perl
print "maia-test-echo: $ARGV[0], run as ", scalar(getpwuid($<)), "\n";
EOF
# And one from /etc/cron.d, where the image puts its own weekly job.
podman exec cron sh -c 'printf "* * * * * root maia-cron-run maia-test-echo.pl cron.d\n" >/etc/cron.d/maia-test'
logs=$(podman logs cron 2>&1)
echo "$logs" | grep '^maia' | show
case "$logs" in *"maia: schedule from"*) ok "it installs the schedule from your folder and starts cron" ;;
    *) fail "no schedule was installed" ;; esac
[ "$(podman inspect -f '{{.State.Status}}' cron)" = running ] && ok "cron keeps running (in the foreground)" \
    || fail "the container is $(podman inspect -f '{{.State.Status}}' cron)"
t=$(now)
seen_tab=""; seen_d=""
until [ $(($(now) - t)) -ge 150 ]; do
    logs=$(podman logs cron 2>&1)
    echo "$logs" | grep -q '^\[maia-test-echo.pl\] maia-test-echo: crontab, run as maia$' && seen_tab=1
    echo "$logs" | grep -q '^\[maia-test-echo.pl\] maia-test-echo: cron.d, run as maia$' && seen_d=1
    [ -n "$seen_tab" ] && [ -n "$seen_d" ] && break
    sleep 5
done
timed "cron, until both jobs had run" "$t"
podman logs cron 2>&1 | grep '^\[' | tail -n 4 | show
[ -n "$seen_tab" ] && ok "a job from the crontab runs, as maia, and its output reaches the container log" \
    || fail "no output from the crontab's job in the container log"
[ -n "$seen_d" ] && ok "a job from /etc/cron.d runs too (the image's weekly job is there)" \
    || fail "no output from the /etc/cron.d job"
echo "     /etc/cron.d: $(podman exec cron ls /etc/cron.d | tr '\n' ' ')"
if podman exec cron test -f /etc/cron.d/maia-txrep && echo "$logs" | grep -q 'senders not seen for 120 days'; then
    ok "the weekly txrep job is in /etc/cron.d"
else
    fail "no /etc/cron.d/maia-txrep"
fi
if podman exec cron sh -c '! grep -v "^#" /etc/crontab | grep -q .'; then
    ok "the base system's own jobs (periodic, newsyslog, ...) are not there"
else
    podman exec cron cat /etc/crontab | show
    fail "/etc/crontab still holds jobs"
fi
tz=$(podman exec cron date +%Z)
case "$tz" in EST|EDT) ok "TZ=America/New_York is the container's time zone ($tz)" ;; *) fail "the time zone is '$tz'" ;; esac
[ "$(podman exec cron stat -f '%Su %Lp' /run/maia-key/blowfish.key 2>/dev/null)" = "maia 400" ] \
    && ok "MAIA_KEY_FILE: maia's own copy, 0400" || fail "no key copy for maia"

# --- 7 ------------------------------------------------------------------------------------
note "7. SpamAssassin"
sa_etc=/usr/local/etc/mail/spamassassin
if podman exec cron sh -c 'ls -d /var/db/spamassassin/*/updates_spamassassin_org >/dev/null'; then
    ok "SpamAssassin's rules are in the image (sa-update at build time)"
else
    fail "no rules from sa-update"
fi
if out=$(timeout -k 5 300 podman exec cron maia-as-maia spamassassin --lint 2>&1); then
    ok "spamassassin --lint passes, as maia"
else
    echo "$out" | tail -n 10 | show
    fail "spamassassin --lint"
fi
for f in 10_maia_bayes.cf 10_maia_txrep.cf maia.pre maia-encodings.pre; do
    podman exec cron test -f "$sa_etc/$f" && ok "$f is in $sa_etc" || fail "no $sa_etc/$f"
done
if podman exec cron grep -q '^required_score 5.5' "$sa_etc/70_mine.cf" 2>/dev/null \
        && podman logs cron 2>&1 | grep -q 'using your SpamAssassin file'; then
    ok "a SpamAssassin file of yours is copied in, and the log says so"
else
    fail "your 70_mine.cf is not in $sa_etc"
fi
dsn=$(podman exec cron sh -c "grep -h '^bayes_sql_dsn' $sa_etc/10_maia_bayes.cf")
case "$dsn" in *DBI:mysql:*host=db*) ok "Bayes data goes to the Maia database ($dsn)" ;;
    *) fail "bayes_sql_dsn: '$dsn'" ;; esac
t=$(now)
timeout -k 10 60 podman stop -t 30 cron >/dev/null 2>&1
timed "podman stop" "$t"
echo "     stopped, exit code $(podman inspect -f '{{.State.ExitCode}}' cron)"
podman rm -f cron >/dev/null 2>&1

# --- 8 ------------------------------------------------------------------------------------
note "8. Through Docker Compose, with the database"
podman rm -f db >/dev/null 2>&1
mkdir -p "$work/compose/opt/cron" "$work/compose/opt/templates" "$work/compose/opt/spamassassin" "$work/compose/opt/keys"
cp "$root/compose.yaml" "$root/compose.freebsd.yaml" "$work/compose/"
cat >"$work/compose/.env" <<EOF
COMPOSE_PROFILES=database,cron
COMPOSE_FILE=compose.yaml:compose.freebsd.yaml
MAIA_DIR=$work/compose/opt
MAIA_DB_PASSWORD=$pass
MAIA_SMTP_HOST=smtp.test
MAIA_BASE_URL=https://mail.example.com/mail/
MAIA_DATABASE_IMAGE=$db_image
MAIA_CRON_IMAGE=$image
EOF
t=$(now)
if (cd "$work/compose" && timeout -k 10 300 podman compose up -d) >"$work/up.log" 2>&1; then
    ok "podman compose up -d starts maia-database, then maia-cron once it is healthy"
else
    tail -n 20 "$work/up.log" | show
    fail "podman compose up -d"
fi
timed "Compose, database and cron" "$t"
cid=$(podman ps -q --filter label=com.docker.compose.service=maia-cron | head -n 1)
sleep 10
clogs=$(podman logs "$cid" 2>&1)
echo "$clogs" | grep '^maia' | show
if echo "$clogs" | grep -q 'maia: schedule from' && ! echo "$clogs" | grep -q 'could not reach the database'; then
    ok "under Compose, maia-cron reached the database and runs its schedule"
else
    fail "under Compose, maia-cron's start"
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
