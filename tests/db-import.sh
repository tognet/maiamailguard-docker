#!/usr/bin/env bash
# tests/db-import.sh
#
# maia-db-import, which maia-setup --import-db runs: old Maia databases of both
# kinds and layouts (tests/old-database.pl), copied by the maia-cron image into
# maia-database, and into a PostgreSQL server; from the servers and from dumps;
# and what happens when it cannot. Old servers themselves are
# tests/old-hosts.sh's.
#
# Images: CRON_IMAGE, DATABASE_IMAGE (default maia-cron:ci, maia-database:ci).
set -uo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
CRON_IMAGE=${CRON_IMAGE:-maia-cron:ci}
DATABASE_IMAGE=${DATABASE_IMAGE:-maia-database:ci}
failures=0
note() { printf '\n=== %s\n' "$*"; }
ok()   { printf 'ok   - %s\n' "$*"; }
fail() { printf 'FAIL - %s\n' "$*"; failures=$((failures + 1)); }
net=maia-dbimport-$$
work=$(mktemp -d)
trap 'docker rm -f "$net-new" "$net-newpg" "$net-mysql" "$net-pgsql" "$net-mysql8" >/dev/null 2>&1; docker network rm "$net" >/dev/null 2>&1; rm -rf "$work"' EXIT
docker network create "$net" >/dev/null

note "servers: maia-database, a PostgreSQL for a new database, and one of each kind with old ones"
docker run -d --name "$net-new" --network "$net" -e MAIA_DB_PASSWORD=pw -e MAIA_MAIL_DOMAIN=example.org -e MAIA_ADMIN_EMAIL=new@example.org \
    -e MAIA_BASE_URL=https://maia.example.org -e MAIA_REINJECT_HOST=maia-mx "$DATABASE_IMAGE" >/dev/null
docker run -d --name "$net-newpg" --network "$net" -e POSTGRES_USER=maia -e POSTGRES_PASSWORD=pw -e POSTGRES_DB=maia "${POSTGRES_IMAGE:-postgres:17}" >/dev/null
docker run -d --name "$net-mysql" --network "$net" -e MARIADB_ROOT_PASSWORD=root "${MARIADB_IMAGE:-mariadb:11.8}" --max-allowed-packet=64M >/dev/null
docker run -d --name "$net-pgsql" --network "$net" -e POSTGRES_PASSWORD=root "${POSTGRES_IMAGE:-postgres:17}" >/dev/null
# until COMMAND: for two minutes
within() { local n=0; until "$@" >/dev/null 2>&1; do n=$((n + 1)); [ "$n" -lt 60 ] || return 1; sleep 2; done; }
old_mysql() { docker exec -i "$net-mysql" mariadb --protocol=tcp -h 127.0.0.1 -uroot -proot --default-character-set=latin1 "$@"; }
old_pgsql() { docker exec -i -e PGPASSWORD=root "$net-pgsql" psql -X -q -v ON_ERROR_STOP=1 -h 127.0.0.1 -U postgres "$@"; }
within old_mysql -e 'SELECT 1' && within old_pgsql -c 'SELECT 1' || { fail "the old servers"; docker logs "$net-mysql" 2>&1 | tail -n 5; exit 1; }
# load KIND LAYOUT: that server's database "maia", new
load() {
    if [ "$1" = mysql ]; then
        old_mysql -e "DROP DATABASE IF EXISTS maia; CREATE DATABASE maia CHARACTER SET latin1; CREATE OR REPLACE USER maia IDENTIFIED BY 'it''s \"old\"'; GRANT SELECT ON maia.* TO maia"
        perl "$root/tests/old-database.pl" mysql "$2" | old_mysql --init-command="SET SESSION sql_mode=''" --max-allowed-packet=64M maia
    else
        old_pgsql -c 'DROP DATABASE IF EXISTS maia' -c 'DROP ROLE IF EXISTS maia' -c "CREATE ROLE maia LOGIN PASSWORD 'it''s \"old\"'" >/dev/null 2>&1
        old_pgsql -c 'CREATE DATABASE maia'
        perl "$root/tests/old-database.pl" pgsql "$2" | old_pgsql maia >/dev/null
        old_pgsql maia -c 'GRANT SELECT ON ALL TABLES IN SCHEMA public TO maia'
    fi
}
# tool TARGET ARGS...: a command of maia-cron's, for the new database named, by
# itself. set_up TARGET ARGS...: the same with the configuration that the
# image's entrypoint writes, for Maia's own scripts.
tool() { local to=$1; shift; in_cron "$to" --entrypoint "$1" "$CRON_IMAGE" "${@:2}"; }
set_up() { local to=$1; shift; in_cron "$to" "$CRON_IMAGE" "$@"; }
in_cron() {
    local to=$1 type=mysql
    shift
    [ "$to" = new ] || type=pgsql
    docker run --rm -i --network "$net" -e MAIA_DB_TYPE="$type" -e MAIA_DB_HOST="$net-$to" -e MAIA_DB_PASSWORD=pw -e MAIA_DB_NAME=maia -e MAIA_DB_USER=maia \
        -e MAIA_MAIL_DOMAIN=example.org -e MAIA_ADMIN_EMAIL=new@example.org -e MAIA_BASE_URL=https://maia.example.org -e MAIA_REINJECT_HOST=maia-mx \
        -e MAIA_SMTP_HOST=smtp.example.org \
        -v "$root/tests:/tests:ro" -v "$work:/work:ro" "$@"
}
old_password="it's \"old\""
source_of() { printf 'type\t%s\nhost\t%s\nport\t\nname\tmaia\nuser\tmaia\npassword\t%s\n' "$1" "$net-$1" "${2:-$old_password}"; }
within tool new maia-db-check </dev/null || { fail "maia-database did not come up"; docker logs "$net-new" 2>&1 | tail -n 10; exit 1; }
set_up newpg maia-db-init </dev/null >"$work/init" 2>&1 || { fail "a new database on PostgreSQL"; cat "$work/init"; exit 1; }
# in_new SQL, in_newpg SQL: what the new databases say, as one line
in_new() { tool new sh -c 'MYSQL_PWD=$MAIA_DB_PASSWORD mariadb --skip-ssl-verify-server-cert -h "$MAIA_DB_HOST" -u maia -N -B maia' <<<"$1" | tr '\t\n' '||'; }
in_newpg() { docker exec -i "$net-newpg" psql -X -q -A -t -U maia maia <<<"$1" | tr '\n' '|'; }
if [ "$(in_newpg 'SELECT reminder_template_file, newuser_template_file FROM maia_config')" = '/var/lib/maia/templates/reminder.tpl|/var/lib/maia/templates/newuser.tpl|' ]; then
    ok "a new database on PostgreSQL names the mail templates with their path, which maiad needs"
else
    fail "the templates of a new database on PostgreSQL: $(in_newpg 'SELECT reminder_template_file, newuser_template_file FROM maia_config')"
fi
# (maia-database has no SpamAssassin: the mail filter loads the rules' names.)
set_up new maia-as-maia /var/lib/maia/scripts/load-sa-rules.pl </dev/null >"$work/init" 2>&1 || { fail "today's rules in maia-database"; tail -n 20 "$work/init"; }
ok "they run"

# arrived TARGET KIND LAYOUT WHAT
arrived() {
    if tool "$1" perl /tests/old-database.pl --check "$2" "$3" </dev/null >"$work/checked" 2>&1; then
        ok "$4: all of it arrived ($(grep -c '^ok' "$work/checked") checks)"
    else
        fail "$4:"; grep -v '^ok' "$work/checked"
    fi
}
note "from the servers"
load mysql 1.0.2a
load pgsql 1.0
source_of mysql | tool new maia-db-import --report >"$work/report" 2>&1
if grep -q '^report status=ok$' "$work/report" && grep -q '^report source_schema=9$' "$work/report" && grep -q '^report source_mails=3$' "$work/report" && grep -q '^report target_accounts=0$' "$work/report"; then
    ok "--report says what both hold"
else
    fail "--report:"; cat "$work/report"
fi
if source_of mysql | tool new maia-db-import --copy >"$work/copy" 2>&1; then arrived new mysql 1.0.2a "MySQL, the layout of 1.0.2a, into maia-database"
    if grep -q '^  size_limit: 26214400 (the old database has 1000000)$' "$work/copy" && grep -q '^  smtp_server: maia-mx (the old database has old.example.org)$' "$work/copy"; then
        ok "the settings that stay are named, with what the old database has; its limit of 1 MB is not taken"
    elif [ "$(in_new "SELECT column_default FROM information_schema.columns WHERE table_name = 'maia_config' AND column_name = 'size_limit'" | tr -dc 0-9)" = 1000000 ]; then
        ok "(this source's own limit is 1 MB)"
    else
        fail "the settings that stay:"; cat "$work/copy"
    fi
else fail "--copy from MySQL:"; cat "$work/copy"; fi
if tool new maia-db-check --check </dev/null 2>/dev/null | grep '^bad' >"$work/bad"; then fail "maia-db-check finds:"; cat "$work/bad"; else ok "maia-db-check has nothing against it"; fi
set_up new maia-as-maia /var/lib/maia/scripts/maiadbtool.pl --check-layout </dev/null >"$work/layout" 2>&1 && ok "its layout is the current one" || { fail "the layout after the copy:"; cat "$work/layout"; }
if tool new sh -c 'grep -q -- "--check-data" /var/lib/maia/scripts/maiadbtool.pl' </dev/null; then
    set_up new maia-as-maia /var/lib/maia/scripts/maiadbtool.pl --check-data </dev/null >"$work/data" 2>&1 && ok "and its rows point at each other as they should" || { fail "maiadbtool.pl --check-data:"; cat "$work/data"; }
fi
if ! source_of pgsql | tool new maia-db-import --copy >"$work/copy" 2>&1 && grep -q 'of its own already, which would go: --replace' "$work/copy"; then
    ok "a database with accounts is not replaced unasked"
else
    fail "--copy over a database in use:"; cat "$work/copy"
fi
if source_of pgsql | tool new maia-db-import --copy --replace >"$work/copy" 2>&1; then arrived new pgsql 1.0 "PostgreSQL, the layout of 1.0, into maia-database in its place"; else fail "--copy --replace from PostgreSQL:"; cat "$work/copy"; fi
if source_of mysql | tool newpg maia-db-import --copy >"$work/copy" 2>&1; then arrived newpg mysql 1.0.2a "MySQL into a PostgreSQL database"; else fail "--copy into PostgreSQL:"; cat "$work/copy"; fi
load pgsql 1.0.2a
if source_of pgsql | tool newpg maia-db-import --copy --replace >"$work/copy" 2>&1; then arrived newpg pgsql 1.0.2a "PostgreSQL, the layout of 1.0.2a, into a PostgreSQL database"; else fail "--copy from PostgreSQL to PostgreSQL:"; cat "$work/copy"; fi

note "routes, and domains that only the new database has"
own="UPDATE maia_domains SET transport = 'smtp:[new-home.example.net]' WHERE domain = '@example.net'; INSERT INTO maia_domains (domain, routing_domain, transport) VALUES ('@only-here.example', 'only-here.example', 'smtp:[10.9.9.9]');"
routes="SELECT CONCAT(domain, ' ', transport) FROM maia_domains WHERE domain <> '@.' ORDER BY domain"
load pgsql 1.0
for to in new newpg; do
    source_of pgsql | tool "$to" maia-db-import --copy --replace >"$work/copy" 2>&1 || { fail "[$to] --copy:"; cat "$work/copy"; }
    "in_$to" "$own" >/dev/null
    source_of pgsql | tool "$to" maia-db-import --report 2>/dev/null | grep -q '^report target_routes=3$' || fail "[$to] --report does not count the routes"
    if source_of pgsql | tool "$to" maia-db-import --copy --replace --keep-routes >"$work/copy" 2>&1 \
            && [ "$("in_$to" "$routes")" = '@example.net smtp:[new-home.example.net]|@example.org smtp:[10.0.0.9]|' ] \
            && grep -q '^Only the new database had the domain only-here.example, which is gone with this (its route: smtp:\[10.9.9.9\]).$' "$work/copy"; then
        ok "[$to] --keep-routes: a domain with a route here keeps it, and one that only this database had is named"
    else
        fail "[$to] --keep-routes: $("in_$to" "$routes")"; cat "$work/copy"
    fi
    if source_of pgsql | tool "$to" maia-db-import --copy --replace >"$work/copy" 2>&1 && [ "$("in_$to" "$routes")" = '@example.net :|@example.org smtp:[10.0.0.9]|' ]; then
        ok "[$to] without it, the old database's routes take their place"
    else
        fail "[$to] the old routes: $("in_$to" "$routes")"; cat "$work/copy"
    fi
done

load pgsql 1.0.2a

note "from MySQL 8.4, which lets a new account in with encryption only"
docker run -d --name "$net-mysql8" --network "$net" -e MYSQL_ROOT_PASSWORD=root "${MYSQL_IMAGE:-mysql:8.4}" --max-allowed-packet=64M >/dev/null
old_mysql8() { docker exec -i -e MYSQL_PWD=root "$net-mysql8" mysql --protocol=tcp -h 127.0.0.1 -uroot --default-character-set=latin1 "$@"; }
if within old_mysql8 -e 'SELECT 1' \
        && old_mysql8 -e "CREATE DATABASE maia CHARACTER SET latin1; CREATE USER maia IDENTIFIED BY 'it''s \"old\"'; GRANT SELECT ON maia.* TO maia" \
        && perl "$root/tests/old-database.pl" mysql 1.0 | old_mysql8 --init-command="SET SESSION sql_mode=''" --max-allowed-packet=64M maia; then
    if source_of mysql8 | sed 's/^type\tmysql8$/type\tmysql/' | tool new maia-db-import --copy --replace >"$work/copy" 2>&1; then
        arrived new mysql 1.0 "$(sed -n 's/^Copied from .*, \(MySQL [0-9.]*\).*/\1/p' "$work/copy"), the layout of 1.0"
    else
        fail "--copy from MySQL 8.4:"; cat "$work/copy"
    fi
else
    fail "MySQL 8.4 did not come up"; docker logs "$net-mysql8" 2>&1 | tail -n 5
fi
docker rm -f "$net-mysql8" >/dev/null 2>&1

note "from dumps, with maia-export's options"
docker exec -e MYSQL_PWD=root "$net-mysql" mariadb-dump --protocol=tcp -h 127.0.0.1 -uroot --skip-lock-tables --skip-add-locks --single-transaction --quick --hex-blob \
    --complete-insert --default-character-set=binary --max-allowed-packet=64M maia | gzip >"$work/mysql.gz"
docker exec -e PGPASSWORD=root "$net-pgsql" pg_dump -h 127.0.0.1 -U postgres -O -x maia | gzip >"$work/pgsql.gz"
gzip -dc "$work/mysql.gz" | head -c 100000 | gzip >"$work/half.gz"
chmod 755 "$work"; chmod 644 "$work"/*.gz
# (A limit that this database has already stays, where the old one is 1 MB.)
in_new 'UPDATE maia_config SET size_limit = DEFAULT WHERE id = 0' >/dev/null
for kind in mysql pgsql; do
    if tool new maia-db-import --copy --replace --dump "/work/$kind.gz" </dev/null >"$work/copy" 2>&1; then arrived new "$kind" 1.0.2a "a dump of $kind"; else fail "--dump of $kind:"; cat "$work/copy"; fi
done

note "what cannot be done changes nothing"
sums() { tool new sh -c 'MYSQL_PWD=$MAIA_DB_PASSWORD mariadb-dump --skip-ssl-verify-server-cert -h "$MAIA_DB_HOST" -u maia --skip-dump-date --skip-comments maia | sha256sum' </dev/null; }
before=$(sums)
status=0
tool new maia-db-import --copy --replace --dump /work/half.gz </dev/null >"$work/copy" 2>&1 || status=$?
if [ "$status" = 1 ] && grep -q -e 'is not a complete dump' -e 'cannot be read' "$work/copy" && [ "$(sums)" = "$before" ]; then ok "half a dump is refused"; else fail "half a dump: status $status"; cat "$work/copy"; fi
# The new database as the old one, by its address where the other says its name
for to in new newpg; do
    kind=mysql; [ "$to" = new ] || kind=pgsql
    status=0
    there=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$net-$to")
    was=$("in_$to" "SELECT COUNT(*), MAX(id) FROM maia_users")
    printf 'type\t%s\nhost\t%s\nport\t\nname\tmaia\nuser\tmaia\npassword\tpw\n' "$kind" "$there" | tool "$to" maia-db-import --copy --replace >"$work/copy" 2>&1 || status=$?
    if [ "$status" = 1 ] && grep -q 'is the one these containers use already' "$work/copy" && [ "$("in_$to" "SELECT COUNT(*), MAX(id) FROM maia_users")" = "$was" ]; then
        ok "[$to] a database is not copied onto itself, whatever name leads to it"
    else
        fail "[$to] a copy onto itself: status $status"; cat "$work/copy"
    fi
done
in_new 'ALTER TABLE maia_viruses_detected ENGINE=MyISAM' >/dev/null
status=0
source_of mysql | tool new maia-db-import --copy --replace >"$work/copy" 2>&1 || status=$?
if [ "$status" = 1 ] && grep -q 'could not put back as they were: maia_viruses_detected (MyISAM)' "$work/copy"; then
    ok "tables without transactions in the new database are refused"
else
    fail "MyISAM in the new database: status $status"; cat "$work/copy"
fi
in_new 'ALTER TABLE maia_viruses_detected ENGINE=InnoDB' >/dev/null
before=$(sums)
status=0
source_of mysql wrong | tool new maia-db-import --copy --replace >"$work/copy" 2>&1 || status=$?
if [ "$status" = 3 ] && grep -q 'does not answer' "$work/copy" && ! grep -q wrong "$work/copy"; then ok "a server that lets nobody in: status 3, and the password is not shown"; else fail "a wrong password: status $status"; cat "$work/copy"; fi
old_mysql maia -e 'DELETE FROM maia_users'
status=0
source_of mysql | tool new maia-db-import --copy --replace >"$work/copy" 2>&1 || status=$?
if [ "$status" = 1 ] && grep -q 'the copy stopped, and nothing was changed: the old database has no accounts' "$work/copy" && [ "$(sums)" = "$before" ]; then
    ok "a copy that stops at its end leaves the new database as it was"
else
    fail "a copy that stops: status $status"; cat "$work/copy"
fi
old_mysql maia -e 'DROP TABLE maia_mail_recipients'
status=0
source_of mysql | tool new maia-db-import --report >"$work/copy" 2>&1 || status=$?
if grep -q '^report status=source-unfit$' "$work/copy" && grep -q 'maia_mail_recipients' "$work/copy"; then ok "a database without Maia's tables is told apart"; else fail "tables missing: status $status"; cat "$work/copy"; fi
load mysql 1.0
old_mysql maia -e "ALTER TABLE users DROP INDEX email; INSERT INTO users (id, email, maia_user_id, maia_domain_id) VALUES (50, 'bob@example.org', 4, 2)"
status=0
source_of mysql | tool new maia-db-import --copy --replace >"$work/copy" 2>&1 || status=$?
if [ "$status" = 2 ] && grep -q 'users, 1 rows: .*[Dd]uplicate' "$work/copy" && grep -q 'users .* 5 rows, and 1 left out' "$work/copy"; then
    ok "a row that the new database refuses is left out and named, and the rest is copied"
else
    fail "an address that is there twice: status $status"; cat "$work/copy"
fi

echo
if [ "$failures" -eq 0 ]; then echo "all checks passed"; else echo "$failures checks failed"; exit 1; fi
