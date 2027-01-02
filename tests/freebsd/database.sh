#!/bin/sh
# maia-database on FreeBSD, as root, on a host that freebsd/host-setup.sh has
# prepared (.github/workflows/freebsd.yml runs it after groundwork.sh):
#
#   1  it builds from Containerfile.freebsd, with DBD::mysql 4.053 against
#      MariaDB's client library, and keeps its health check
#   2  on an empty volume: a data directory, Maia's schema and starting values,
#      healthy with nobody calling the check (maia_healthchecks)
#   3  the maia account over the network; root only through the socket, inside
#   4  MariaDB 12.3 with Maia's settings; MAIA_DB_MAX_PACKET; TZ
#   5  started again on the same volume: data kept, schema left alone; a new
#      MAIA_DB_PASSWORD takes the place of the old one
#   6  what it refuses: no password, the example password, a volume holding
#      something else
#   7  it stops cleanly
#   8  through Docker Compose, with compose.freebsd.yaml: healthy, and
#      "podman compose exec maia-database mariadb" works as the documentation says
#
# ok or FAIL for each check; the exit status is the number of FAILs.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
image=localhost/maia-database
net=maia-db-test
work=$(mktemp -d /tmp/database.XXXXXX)
results=""
failures=0
times=""
password=test-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
# "podman compose" announces, in color, that it hands over to Docker Compose.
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

cleanup() {
    (cd "$work/compose" 2>/dev/null && timeout -k 10 60 podman compose down -v >/dev/null 2>&1)
    podman rm -f db db-refused >/dev/null 2>&1
    podman volume rm -f maia-db-test-data maia-db-test-other >/dev/null 2>&1
    podman network rm -f "$net" >/dev/null 2>&1
    rm -rf "$work"
}
trap cleanup EXIT
# Stopped by the workflow's time limit (SIGTERM): clean up all the same.
trap 'exit 143' INT TERM

# health NAME [SECONDS]: wait until the container reports healthy; print the
# last status.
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
# sql USER PASSWORD QUERY: as USER over the network, from another container.
sql() {
    timeout -k 5 30 podman run --rm --network "$net" --entrypoint mariadb "$image" \
        -h db -u "$1" ${2:+"-p$2"} --batch --skip-column-names -e "$3" maia 2>&1
}
# root_sql QUERY: as root inside the container, through the socket.
root_sql() {
    timeout -k 5 30 podman exec db mariadb --batch --skip-column-names -e "$1" 2>&1
}
start_db() {
    podman run -d --name db --network "$net" -v maia-db-test-data:/var/lib/mysql \
        -e MAIA_DB_PASSWORD="$password" "$@" "$image" >/dev/null
}

# --- 1 ------------------------------------------------------------------------------------
note "1. Building maia-database"
t=$(now)
if (cd "$root" && timeout -k 10 2400 podman build --format docker --build-arg "MAIA_FREEBSD_PKG_MIRROR=${MAIA_FREEBSD_PKG_MIRROR:-}" --build-arg "FREEBSD_RELEASE=${FREEBSD_RELEASE:-15.1}" -f Containerfile.freebsd \
        --target maia-database -t "$image" .) >"$work/build.log" 2>&1; then
    ok "maia-database builds"
    grep -E -e '^MariaDB client:' -e '^DBD::mysql ' -e 'libmariadb|libmysqlclient' -e 'mariadbd +Ver' \
        "$work/build.log" | sort -u | show
    podman image ls --format '{{.Repository}}:{{.Tag}} {{.Size}}' "$image" | show
    echo "     what came out of MariaDB's packages (freebsd/database/trim.sh):"
    grep '^maia: ' "$work/build.log" | sed 's/^maia: //' | show
    echo "     where the size is (the build's own report):"
    grep '^size: ' "$work/build.log" | sed 's/^size: //' | show
    echo "     its layers, largest first:"
    podman history --format '{{.Size}}  {{.CreatedBy}}' "$image" | grep -v '^0B' | sort -h -r | cut -c1-110 | head -n 8 | show
else
    tail -n 40 "$work/build.log" | show
    fail "maia-database does not build"
    note "summary"; printf '%s\n' "$results" | sed '/^$/d'; exit "$failures"
fi
timed "building maia-database" "$t"
if podman image inspect "$image" | grep -q '"maia-database-healthcheck"'; then
    ok "the image keeps its health check"
else
    fail "the image has no health check"
fi

# --- 2 ------------------------------------------------------------------------------------
note "2. First start, on an empty volume"
podman network create "$net" >/dev/null
podman volume create maia-db-test-data >/dev/null
t=$(now)
start_db
status=$(health db 300)
timed "first start, to healthy" "$t"
podman logs db 2>&1 | grep -e '^maia-database:' -e '^maia-db-init:' -e '\[ERROR\]' | show
if [ "$status" = healthy ]; then
    ok "it becomes healthy, with nobody calling the check"
else
    podman logs db 2>&1 | tail -n 30 | show
    fail "it is '$status', not healthy"
fi
logs=$(podman logs db 2>&1)
case "$logs" in *"empty data volume: creating a new MariaDB data directory"*) ok "an empty volume gets a new data directory" ;;
    *) fail "no new data directory on an empty volume" ;; esac
want=$(podman run --rm --entrypoint sh "$image" -c "grep -c '^CREATE TABLE' /usr/share/maia/schema/maia-mysql.sql")
got=$(root_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'maia'")
echo "     tables: $got (the schema has $want CREATE TABLE statements, and txrep is added)"
if [ -n "$got" ] && [ "$got" -ge "$want" ]; then ok "Maia's schema is loaded"; else fail "tables in maia: '$got', want at least $want"; fi
if [ "$(root_sql 'SELECT id FROM maia.maia_config WHERE id = 0')" = 0 ]; then
    ok "and its starting values"
else
    fail "maia_config has no row 0"
fi

# --- 3 ------------------------------------------------------------------------------------
note "3. Accounts"
if [ "$(sql maia "$password" 'SELECT 1')" = 1 ]; then
    ok "maia logs in over the network with its password"
else
    fail "maia over the network: $(sql maia "$password" 'SELECT 1' | tail -n 1)"
fi
case "$(sql maia wrong-password 'SELECT 1')" in
    *"Access denied"*) ok "and not with another" ;;
    *) fail "maia logged in with a wrong password" ;;
esac
for pw in "" "$password"; do
    case "$(sql root "$pw" 'SELECT 1')" in
        1) fail "root logged in over the network (${pw:+with the maia password}${pw:-no password})" ;;
        *) ok "root over the network is refused (${pw:+with the maia password}${pw:-no password})" ;;
    esac
done
if [ "$(root_sql 'SELECT CURRENT_USER()')" = "root@localhost" ]; then
    ok "root works inside the container, through the socket, with no password"
else
    fail "root inside the container: $(root_sql 'SELECT CURRENT_USER()' | tail -n 1)"
fi

# --- 4 ------------------------------------------------------------------------------------
note "4. Settings"
vars=$(root_sql "SELECT CONCAT(@@version, ' ', @@character_set_server, ' ', @@collation_server, ' ',
    @@bind_address, ' ', @@skip_name_resolve, ' ', @@max_allowed_packet, ' ', @@datadir, ' ', @@socket)")
echo "     version, charset, collation, bind, skip-name-resolve, max packet, datadir, socket:"
echo "     $vars"
# shellcheck disable=SC2086 # one value per word
set -- $vars
case "$1" in 12.3.*) ok "MariaDB 12.3 ($1)" ;; *) fail "MariaDB is '$1', not 12.3" ;; esac
[ "$2" = utf8mb4 ] && ok "utf8mb4 by default" || fail "character_set_server is '$2'"
[ "$4" = 0.0.0.0 ] && ok "it listens on every address, for the other containers" || fail "bind_address is '$4'"
case "$5" in ON|1) ok "no reverse lookups (skip-name-resolve)" ;; *) fail "skip_name_resolve is '$5'" ;; esac
[ "$6" = 67108864 ] && ok "max_allowed_packet is 64M, Maia's setting" || fail "max_allowed_packet is '$6'"
[ "$7" = /var/lib/mysql/ ] && ok "its data is in the volume, /var/lib/mysql" || fail "datadir is '$7'"
[ "$8" = /run/mysqld/mysqld.sock ] && ok "its socket is /run/mysqld/mysqld.sock, as on Linux" || fail "socket is '$8'"

# --- 5 ------------------------------------------------------------------------------------
note "5. Started again, on the same volume"
root_sql "CREATE TABLE maia.maia_test_kept (id INT); INSERT INTO maia.maia_test_kept VALUES (42)" >/dev/null
podman rm -f db >/dev/null
password_old=$password
password=new-$password
start_db -e MAIA_DB_MAX_PACKET=32M -e TZ=America/New_York
status=$(health db 180)
logs=$(podman logs db 2>&1)
echo "$logs" | grep -e '^maia-database:' -e '^maia-db-init:' | show
[ "$status" = healthy ] && ok "healthy again" || fail "after starting again: '$status'"
case "$logs" in *"empty data volume"*) fail "it made a new data directory over the old one" ;;
    *) ok "the data directory is kept" ;; esac
[ "$(root_sql 'SELECT id FROM maia.maia_test_kept')" = 42 ] && ok "and what was in it" || fail "a row written before is gone"
if [ "$(sql maia "$password" 'SELECT 1')" = 1 ] && [ "$(sql maia "$password_old" 'SELECT 1')" != 1 ]; then
    ok "a new MAIA_DB_PASSWORD takes the place of the old one"
else
    fail "after changing MAIA_DB_PASSWORD: new '$(sql maia "$password" 'SELECT 1' | tail -n 1)', old '$(sql maia "$password_old" 'SELECT 1' | tail -n 1)'"
fi
[ "$(root_sql 'SELECT @@max_allowed_packet')" = 33554432 ] && ok "MAIA_DB_MAX_PACKET=32M is applied" \
    || fail "max_allowed_packet with MAIA_DB_MAX_PACKET=32M: '$(root_sql 'SELECT @@max_allowed_packet')'"
tz=$(root_sql 'SELECT @@system_time_zone')
case "$tz" in EST|EDT) ok "TZ=America/New_York is the server's time zone ($tz)" ;; *) fail "the server's time zone is '$tz'" ;; esac

# --- 6 ------------------------------------------------------------------------------------
note "6. What it refuses"
# refused WHAT TEXT OPTIONS...: the container stops, saying TEXT.
refused() {
    _what=$1; _text=$2; shift 2
    podman rm -f -v db-refused >/dev/null 2>&1
    _out=$(timeout -k 5 120 podman run --name db-refused "$@" "$image" 2>&1)
    _status=$?
    if [ "$_status" != 0 ] && echo "$_out" | grep -q -- "$_text"; then
        ok "$_what"
    else
        echo "$_out" | tail -n 5 | show
        fail "$_what: exit $_status"
    fi
    podman rm -f -v db-refused >/dev/null 2>&1
}
refused "no MAIA_DB_PASSWORD: it stops and says so" "MAIA_DB_PASSWORD is not set"
refused "the example password: it stops and names ./maia-setup" "maia-setup" -e MAIA_DB_PASSWORD=change-this-password
podman volume create maia-db-test-other >/dev/null
podman run --rm -v maia-db-test-other:/data "$image" sh -c 'echo mine >/data/notes.txt' >/dev/null 2>&1
refused "a volume holding something else: left alone" "not empty but holds no MariaDB data directory" \
    -v maia-db-test-other:/var/lib/mysql -e MAIA_DB_PASSWORD="$password"
[ "$(podman run --rm -v maia-db-test-other:/data "$image" cat /data/notes.txt 2>/dev/null)" = mine ] \
    && ok "and what was in it is still there" || fail "the other volume's file is gone"

# --- 7 ------------------------------------------------------------------------------------
note "7. Stopping"
t=$(now)
timeout -k 10 90 podman stop -t 60 db >/dev/null 2>&1
timed "podman stop" "$t"
code=$(podman inspect -f '{{.State.ExitCode}}' db 2>/dev/null)
podman logs db 2>&1 | tail -n 4 | show
if [ "$code" = 0 ] && podman logs db 2>&1 | grep -q 'Shutdown complete'; then
    ok "it stops cleanly (exit 0, MariaDB's shutdown complete)"
else
    fail "stopping: exit code '$code'"
fi
podman rm -f db >/dev/null 2>&1

# --- 8 ------------------------------------------------------------------------------------
note "8. Through Docker Compose, with compose.freebsd.yaml"
mkdir -p "$work/compose"
cp "$root/compose.yaml" "$root/compose.freebsd.yaml" "$work/compose/"
cat >"$work/compose/.env" <<EOF
COMPOSE_PROFILES=database
COMPOSE_FILE=compose.yaml:compose.freebsd.yaml
MAIA_DB_PASSWORD=$password
MAIA_DATABASE_IMAGE=$image
EOF
t=$(now)
if (cd "$work/compose" && timeout -k 10 120 podman compose up -d) >"$work/up.log" 2>&1; then
    ok "podman compose up -d starts maia-database"
else
    tail -n 20 "$work/up.log" | show
    fail "podman compose up -d"
fi
cid=$(podman ps -q --filter label=com.docker.compose.service=maia-database | head -n 1)
status=$(health "$cid" 300)
timed "Compose, to healthy" "$t"
[ "$status" = healthy ] && ok "healthy under Compose" || fail "under Compose: '$status'"
echo "     restart policy: $(podman inspect -f '{{.HostConfig.RestartPolicy.Name}}' "$cid" 2>/dev/null)"
[ "$(podman inspect -f '{{.HostConfig.RestartPolicy.Name}}' "$cid" 2>/dev/null)" = always ] \
    && ok "restart: always, from compose.freebsd.yaml" || fail "the restart policy is not always"
got=$(cd "$work/compose" && timeout -k 5 60 podman compose exec -T maia-database mariadb --batch --skip-column-names \
    -e 'SELECT COUNT(*) FROM maia.maia_config' 2>/dev/null | sed "s/$(printf '\033')\\[[0-9;]*m//g" | tail -n 1)
[ "$got" = 1 ] && ok "podman compose exec maia-database mariadb works, as the documentation says" \
    || fail "compose exec mariadb: '$got'"
(cd "$work/compose" && timeout -k 10 120 podman compose down -v) >/dev/null 2>&1

note "time"
printf '%s\n' "$times" | sed '/^$/d'
note "summary"
printf '%s\n' "$results" | sed '/^$/d'
echo
if [ "$failures" = 0 ]; then echo "Every check passed."; else echo "$failures check(s) failed."; fi
exit "$failures"
