#!/usr/bin/env bash
# tests/setup-check.sh
#
# maia-setup --check (setup/check.sh) without Docker: what it makes of .env,
# the folder for your own files, the containers' states and images, and of
# the lines that the containers' own checks print; and its exit status. Run by
# tests/setup.sh, once for each shell that /bin/sh could be. What the
# containers' checks find is tested in the containers (tests/compose.sh and
# tests/run.sh).
#
#   tests/setup-check.sh [SHELL...]      dash, bash, "busybox sh"
set -uo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
failures=0
ok()   { printf 'ok   - %s\n' "$*"; }
fail() { printf 'FAIL - %s\n' "$*"; failures=$((failures + 1)); }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# A stand-in for Docker. $FAKE has a folder for each container: state, health,
# restarts, uses (the image it runs), is (the image of that name now), env
# (what it was given), older (scripts that differ), source, and lines-NAME
# with what its check NAME prints; a file that is missing is as it should be.
stub=$work/stub
mkdir "$stub"
cat >"$stub/docker" <<'STUB'
#!/bin/bash
# (In one write: some of them run at the same time.)
call="docker $*"
printf '%s\n' "${call//$'\n'/ }" >>"$FAKE/calls"
has() { [ -f "$FAKE/$1" ] && cat "$FAKE/$1" || printf '%s\n' "$2"; }
case "$*" in
    "compose version") exit 0 ;;
    "compose ps") [ -f "$FAKE/refused" ] && { echo "permission denied while trying to connect to the Docker daemon" >&2; exit 1; }; exit 0 ;;
    "compose ps -a -q "*) [ -d "$FAKE/$5" ] && echo "id-$5"; exit 0 ;;
    "compose logs "*) has "${!#}/log" "" ;;
    "info "*) echo "$FAKE" ;;
    # The checks shared with Maia's installer: the log read, and --mail.
    "logs --since 24h "*) has "maia-scan/daylog" "" ;;
    "logs -f --since 2s "*) echo "a line of ${!#}"; exec sleep 60 ;;
    "exec -i "*"/maia-check.pl log -") cat >"$FAKE/log-read"; [ -f "$FAKE/nochecks" ] || has "lines-log" "ok maiad logged no trouble in the last day (12 lines, in the log that was given)" ;;
    "exec -i "*"cat >>"*) cat >"$FAKE/mail-log" ;;
    "exec "*" rm -f "*) exit 0 ;;
    "exec "*" sh -c "*) [ ! -f "$FAKE/nochecks" ] ;;
    "exec "*"/maia-check.pl mail "*) sleep 1; has "lines-mail" "ok the clean message was scanned in 1.2 seconds, and delivered" ;;
    "image inspect "*) s=${!#}; has "$s/is" "sha256:$s" ;;
    "inspect "*)
        s=${!#}; s=${s#id-}
        case "$3" in
            *State.Status*) has "$s/state" running ;;
            *Health.Log*) has "$s/said" "" ;;
            *Health.Status*) has "$s/health" healthy ;;
            *RestartCount*) has "$s/restarts" 0 ;;
            *Config.Image*) echo "$s" ;;
            *Config.Env*) if [ -f "$FAKE/$s/env" ]; then cat "$FAKE/$s/env"; else grep '^[A-Z]' "$FAKE/env"; fi ;;
            *Image*) has "$s/uses" "sha256:$s" ;;
        esac ;;
    "compose exec -T "*)
        s=$4; shift 4
        case "$*" in
            *maia_check_image*) has "$s/lines-image" "ok its system packages are of today" ;;
            "sh -c "*) has "$s/scripts" "source $(sed -n 's/^ARG MAIA_REPO=//p' "$ROOT/Dockerfile" | head -n 1) $(sed -n 's/^ARG MAIA_REF=//p' "$ROOT/Dockerfile" | head -n 1)" ;;
            *) n=${1#maia-}; [ -f "$FAKE/$s/missing" ] && exit 127
               has "$s/lines-$n" "ok $n has nothing to say against" ;;
        esac ;;
    *) echo "stand-in: docker $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$stub/docker"
export PATH="$stub:$PATH" ROOT=$root MAIA_SETUP_HOST_MEMORY_MB=8192 MAIA_SETUP_UID=1000

for candidate in "${@:-dash}"; do
    read -r -a shell <<<"$candidate"
    command -v "${shell[0]}" >/dev/null 2>&1 || continue
    printf '\n=== [%s] maia-setup --check\n' "$candidate"
    # new NAME: a host as it should be: its folder in $host, its containers
    # in $FAKE.
    new() {
        host=$work/$1-$RANDOM
        export FAKE=$host/fake MAIA_SETUP_DEFAULT_DIR=$host/opt
        mkdir -p "$host/opt/cron" "$FAKE/maia-database" "$FAKE/maia-mx" "$FAKE/maia-scan" "$FAKE/maia-web" "$FAKE/maia-cron"
        cp -r "$root/compose.yaml" "$root/Dockerfile" "$root/Containerfile.freebsd" "$root/cron" "$root/common" "$host/"
        printf '%s\n' COMPOSE_PROFILES=database,mx,scan,web,cron MAIA_DB_PASSWORD=secret MAIA_MX_HOSTNAME=mx.example.com \
            MAIA_SCAN_MEMORY=5700M MAIA_EXTRA_PATHS=/hostedmail MAIA_INSTANCE_HOSTEDMAIL_AUTH_METHOD=internal TZ=UTC >"$host/opt/.env"
        chmod 0600 "$host/opt/.env"
        ln -s "$host/opt/.env" "$host/.env"
        cp "$host/opt/.env" "$FAKE/env"
    }
    # check WANTED-STATUS TEXT PATTERN...: --check ends so, and its report,
    # unwrapped, has each pattern (one that begins with ! must not be there).
    check() {
        local want=$1 text=$2 got=0 flat pattern
        shift 2
        "${shell[@]}" "$root/maia-setup" --check ${check_args[@]+"${check_args[@]}"} --dir "$host" >"$host/out" 2>"$host/err" </dev/null || got=$?
        flat=$(sed -e 's/^            \( *\)/\1/' "$host/out" | tr -s ' \n' ' ')
        if [ "$got" != "$want" ]; then
            fail "$text: status $got, expected $want"; tail -n 30 "$host/out"; cat "$host/err"; return
        fi
        for pattern in "$@"; do
            case "$pattern" in
                !*) if grep -q -e "${pattern#!}" <<<"$flat"; then fail "$text: it says '${pattern#!}'"; cat "$host/out"; return; fi ;;
                *) if ! grep -q -e "$pattern" <<<"$flat"; then fail "$text: nothing like '$pattern'"; cat "$host/out" "$host/err"; return; fi ;;
            esac
        done
        if [ -s "$host/err" ]; then fail "$text: errors"; cat "$host/err"; return; fi
        ok "$text"
    }
    before() { find "$host" -path "$FAKE" -prune -o -type f -exec cksum {} + | sort; }

    check_args=()
    new fine
    was=$(before)
    check 0 "a host as it should be: nothing is wrong, status 0" 'Nothing is wrong with what was checked' '!warning' '!problem' '!Mail:' '!messages' \
        'maiad logged no trouble in the last day (12 lines, in docker compose logs maia-scan)' 'every setting in it is one that something here reads' 'maia-mx runs and is healthy' 'mx-check has nothing to say' 'db-check has nothing'
    if [ "$(before | grep -v -e /out -e /err)" = "$was" ]; then ok "it changes nothing in the folder"; else fail "files changed: $(before)"; fi
    if grep -v -q -E '^docker (compose (version|ps|exec|logs)|exec|logs|inspect|image inspect|info)' "$FAKE/calls"; then
        fail "it asks more of Docker than to look: $(grep -v -E '^docker (compose (version|ps|exec|logs)|exec|logs|inspect|image inspect|info)' "$FAKE/calls")"
    else ok "and only looks at the containers"; fi

    new env
    printf '%s\n' MAIA_SCAN_PROCESES=9 MAIA_INSTANCE_HOSTEDMAIL_AUTH_METOD=x TZ=UTC MAIA_REF=0123456789abcdef MAIA_DB_PASSWORD_FILE=/x >>"$host/opt/.env"
    sed -i.x 's/^MAIA_SCAN_MEMORY=.*/MAIA_SCAN_MEMORY=12G/' "$host/opt/.env"; rm -f "$host/opt/.env.x"
    cp "$host/opt/.env" "$FAKE/env"
    cp "$host/opt/.env" "$host/opt/.env.old"; chmod 0644 "$host/opt/.env" "$host/opt/.env.old"
    check 1 ".env: open to others, misspelled and doubled settings, an old MAIA_REF, a ceiling above the host's memory" \
        'other accounts on this host can read it' 'can read an old copy of it' 'nothing here reads: MAIA_SCAN_PROCESES MAIA_INSTANCE_HOSTEDMAIL_AUTH_METOD ->' \
        'the last line counts: TZ' 'MAIA_REF is 0123456789abcdef' 'ceiling, 12G, is more than this host has (8.0 GB)' '!MAIA_DB_PASSWORD_FILE' '0 problems'
    new started
    sed 's/^MAIA_MX_HOSTNAME=.*/MAIA_MX_HOSTNAME=old.example.com/' "$FAKE/env" >"$FAKE/maia-mx/env"
    echo sha256:older >"$FAKE/maia-web/uses"
    echo "maia-cron-run 1-1" >"$FAKE/maia-cron/scripts"
    echo "source https://github.com/tognet/maia_mailguard 0000000000" >"$FAKE/maia-scan/scripts"
    printf '%s\n' "warn its system packages are of 90 days ago" "do docker compose build --pull" >"$FAKE/maia-database/lines-image"
    check 1 "containers that are behind: .env changed since, an older image, one not of this checkout, another Maia source, old packages" \
        'going by the old values: maia-mx. Changed since: MAIA_MX_HOSTNAME' 'an older image than the one that was built since: maia-web' \
        'last change to this checkout (a git pull, say): maia-cron. What differs: maia-cron-run' 'another Maia source, 0000000, than the one named now' \
        'maia-database: its system packages are of 90 days ago' '!old.example.com' '5 warnings'

    new down
    echo restarting >"$FAKE/maia-mx/state"
    printf '%s\n' "maia: /opt/maia/mx/main.local.cf, line 2: missing '='" "maia: it cannot be read; the mail server is not started" >"$FAKE/maia-mx/log"
    rmdir "$FAKE/maia-web"
    echo unhealthy >"$FAKE/maia-scan/health"; echo "clamd does not answer" >"$FAKE/maia-scan/said"; echo 7 >"$FAKE/maia-scan/restarts"
    check 2 "containers that do not run: said, with their own last words, and what does not run is not asked" \
        "maia-mx does not run (restarting): /opt/maia/mx/main.local.cf, line 2: missing '='" 'maia-web is not there' \
        'maia-scan runs, and is unhealthy: clamd does not answer' 'started again 7 times' '!mx-check has nothing' '3 problems, 1 warning'
    new lines
    printf '%s\n' "warn a thing that wants a look, and is told of in a line that is longer than the screen is wide, so that it is folded" \
        "do docker compose restart maia-mx" "bad a thing that does not work" "note neither" "a line of another kind" >"$FAKE/maia-mx/lines-mx-check"
    touch "$FAKE/maia-cron/missing"
    printf 'x\n' >"$host/opt/cron/maia.local.conf.from-earlier"
    check 2 "the lines of a container's check: shown and counted; an image without one is said to be older" \
        'warning a thing that wants a look' '-> docker compose restart maia-mx' 'problem a thing that does not work' '-- neither' '!another kind' \
        'the image of maia-cron is older than this check' 'maia.local.conf.from-earlier' 'Mail server: a thing that does not work' '1 problem, 2 warnings'
    # (A path may be longer: it is never broken.)
    if awk 'length > 80 && NF > 2' "$host/out" | grep -q .; then fail "lines wider than 80: $(awk 'length > 80' "$host/out")"; else ok "no line is wider than 80"; fi

    # --mail
    new mail
    check_args=(--mail=joe@example.com)
    check 0 "--mail: the messages go from maia-cron through maia-mx, and what becomes of them is in the report" \
        'three messages are sent to joe@example.com' 'the clean message was scanned in 1.2 seconds, and delivered' '!Terminated'
    if grep -q '^docker exec id-maia-cron perl /usr/local/lib/maia/maia-check.pl mail joe@example.com maia-mx:25 120 /etc/maia/maia.conf /tmp/maia-check-mail.log' "$FAKE/calls" \
            && grep -q 'a line of id-maia-mx' "$FAKE/mail-log" && grep -q 'a line of id-maia-scan' "$FAKE/mail-log"; then
        ok "it has the mail server's and the filter's logs to find them in"
    else
        fail "--mail: $(grep 'docker exec\|docker logs' "$FAKE/calls"); the logs: $(cat "$FAKE/mail-log")"
    fi
    new mail-bad
    printf '%s\n' "bad the clean message was not taken at port 25: 554 5.7.1 Relay access denied" "do this host has to take mail for that address" >"$FAKE/lines-mail"
    printf '%s\n' "warn maiad logged trouble in the last day, 3 times (in the log that was given)" "do 3 times, last at 01:02:03: TROUBLE in check_mail" >"$FAKE/lines-log"
    check 2 "what goes wrong with them counts, and so does trouble in the filter's log" 'Relay access denied' \
        'maiad logged trouble in the last day, 3 times (in docker compose logs maia-scan)' '1 problem, 1 warning'
    new mail-nowhere; sed -i.x 's/^COMPOSE_PROFILES=.*/COMPOSE_PROFILES=database,web,cron/' "$host/opt/.env"; rm -f "$host/opt/.env.x"; cp "$host/opt/.env" "$FAKE/env"
    check 1 "a host without the mail server sends none, and says so" 'not sent: the mail server, maia-mx, does not run on this host'
    new mail-old; touch "$FAKE/nochecks"
    check 0 "an image without the shared checks sends none, and says so" 'not sent: the image is older than this check'
    check_args=()
    local_fail=""
    for bad in "--mail joe@example.com" "--check --mail joe" "--check --mail a@b@example.com" "--check --mail=-x@example.com" "--check --mail"; do
        # shellcheck disable=SC2086 # as words
        if "${shell[@]}" "$root/maia-setup" --dir "$host" $bad >/dev/null 2>&1 </dev/null; then local_fail="$local_fail '$bad'"; fi
    done
    if [ -z "$local_fail" ]; then ok "--mail takes an address, and goes with --check only"; else fail "accepted: $local_fail"; fi

    new none; rm "$host/.env" "$host/opt/.env"
    check 3 "a folder that Maia was not set up from: status 3" 'there is no .env here'
    new refused; touch "$FAKE/refused"
    check 2 "a Docker that this account may not use is said" 'cannot be used here: permission denied'
    new alone
    if "${shell[@]}" "$root/maia-setup" --check --join --dir "$host" >/dev/null 2>"$host/err"; then fail "--check with --join was accepted"
    elif grep -q -e '--check does only that' "$host/err"; then ok "--check goes with nothing else"; else fail "--check with --join: $(cat "$host/err")"; fi
done
[ "$failures" = 0 ]
