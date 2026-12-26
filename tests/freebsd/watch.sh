#!/bin/sh
# tests/freebsd/watch.sh KIND OUTPUT TRACE PID
#
# Beside the test suite, for tests/freebsd/suite.sh: when the suite has said
# nothing for long, shows what the machine is doing, and ends the suite. A
# hang would otherwise last until the job's time limit of hours, and leave no
# trace of its cause.
#
#   KIND    the database, as for suite.sh
#   OUTPUT  the file the suite's output goes to: its age is how long it has
#           been quiet. It ends by itself once OUTPUT.done is there.
#   TRACE   the file with the trace of the suite's commands (bash -x)
#   PID     the suite's shell; it and all it started are ended
#
# MAIA_TESTS_QUIET_LIMIT is the limit in seconds, 360 unless set. The longest
# that a good run has been quiet is about 180. A look is taken at the limit
# and another a minute later, as what has changed in between tells a hang
# from something slow. The suite goes on if it speaks again before that.
set -u

kind=$1 out=$2 trace=$3 pid=$4
limit=${MAIA_TESTS_QUIET_LIMIT:-360}
db=maia-test-$kind-db
pass=maia-test-password        # tests/run.sh's

note() { printf '\n######## %s\n' "$*"; }
part() { printf -- '--- %s\n' "$*"; }
quiet() { echo $(($(date +%s) - $(stat -f %m "$out"))); }

# pids PID: it and everything it started, those started last first.
pids() {
    for _child in $(pgrep -P "$1"); do pids "$_child"; done
    echo "$1"
}

ask_postgres() {
    timeout 20 podman exec -i -e PGPASSWORD="$pass" "$db" \
        psql -h 127.0.0.1 -U maia -d maia -X -P pager=off -c "$1" 2>&1
}
# As root, who sees every session, and InnoDB's own account of its locks.
ask_mariadb() {
    timeout 20 podman exec -i "$db" mariadb -u root -e "$1" 2>/dev/null \
        || timeout 20 podman exec -i "$db" mariadb -h 127.0.0.1 -u maia -p"$pass" -e "$1" 2>&1
}

database() {
    case "$kind" in
        postgres*)
            part "sessions, and who blocks them"
            ask_postgres "SELECT pid, state, wait_event_type AS wait_type, wait_event AS wait, pg_blocking_pids(pid) AS blocked_by,
                    client_addr, date_trunc('second', now() - xact_start) AS transaction, date_trunc('second', now() - state_change) AS since,
                    left(regexp_replace(query, '\s+', ' ', 'g'), 150) AS query
                FROM pg_stat_activity WHERE backend_type = 'client backend' ORDER BY backend_start"
            part "locks, those waited for first"
            ask_postgres "SELECT pid, locktype, relation::regclass, mode, granted, transactionid
                FROM pg_locks WHERE pid <> pg_backend_pid() ORDER BY granted, pid LIMIT 60"
            ;;
        *)
            part "sessions"
            ask_mariadb "SHOW FULL PROCESSLIST" | cut -c1-260
            part "InnoDB's transactions and locks"
            ask_mariadb "SHOW ENGINE INNODB STATUS\G" | sed -n '/^TRANSACTIONS/,/^FILE I\/O/p' | cut -c1-200 | head -n 80
            ;;
    esac
}

look() {
    part "the last commands of the tests"
    tail -n 25 "$trace" | cut -c1-400
    part "processes"
    ps -axwwd -o pid,ppid,jid,stat,wchan,etime,command | grep -v ' \[' | cut -c1-220
    part "containers"
    timeout 20 podman ps -a --format '{{.Names}}  {{.Image}}  {{.Status}}  {{.Command}}' 2>&1 | cut -c1-200
    database
    # Where in the kernel each waits, and its pipes and sockets.
    for _p in $(pgrep -f 'process-quarantine|maiadbtool|maia-cron-run|podman (run|exec)' | head -n 20); do
        part "$_p: $(ps -o command= -p "$_p" | cut -c1-120)"
        procstat -kk "$_p" 2>&1 | tail -n +2 | cut -c1-260 | head -n 6
        procstat -f "$_p" 2>&1 | awk '$4 == "p" || $4 == "s" || $4 == "f"' | cut -c1-150 | head -n 20
    done
}

while sleep 15; do
    [ ! -e "$out.done" ] || exit 0
    age=$(quiet)
    [ "$age" -ge "$limit" ] || continue
    note "no output for $age seconds: what the machine is doing"
    look
    sleep 60
    [ ! -e "$out.done" ] || exit 0
    if [ "$(quiet)" -lt "$age" ]; then
        note "the tests go on"
        continue
    fi
    note "a minute later"
    look
    echo
    echo "FAIL - the tests hang: no output for $(quiet) seconds; they are ended here (tests/freebsd/watch.sh)"
    all=$(pids "$pid")
    # shellcheck disable=SC2086  # a list
    kill $all 2>/dev/null
    sleep 5
    # shellcheck disable=SC2086
    kill -9 $all 2>/dev/null
    # Whatever still holds the pipe open does not get to hold up the suite.
    sleep 20
    pkill -f "tee $out"
    exit 0
done
