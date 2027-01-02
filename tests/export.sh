#!/usr/bin/env bash
# tests/export.sh [SHELL...]
#
# maia-export, and maia-setup --import of what it writes, without an old host:
# tests/old-host.sh lays some out in folders, and MAIA_EXPORT_ROOT has the tool
# look there. Everything runs once for each shell found on this machine that
# /bin/sh could be. Containers of old Debian releases are tests/old-hosts.sh's.
set -uo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
failures=0
note() { printf '\n=== %s\n' "$*"; }
ok()   { printf 'ok   - %s\n' "$*"; }
fail() { printf 'FAIL - %s\n' "$*"; failures=$((failures + 1)); }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
stub=$work/stub
# shellcheck source=stand-ins.sh
. "$root/tests/stand-ins.sh"
export PATH="$stub:$PATH" MAIA_SETUP_HOST_MEMORY_MB=8192 MAIA_SETUP_HOST_SETUP=$stub/host-setup MAIA_SETUP_UID=1000
unset MAIA_EXPORT_ROOT MAIA_EXPORT_PS MAIA_EXPORT_HOST

shell=()
# export_from KIND HOST ARGS...: maia-export on that laid-out host; its files go
# to $files, what it says to $work/said
files=$work/files
export_from() {
    local kind=$1 name=$2
    shift 2
    MAIA_EXPORT_HOST=$name MAIA_EXPORT_ROOT=$work/$kind MAIA_EXPORT_PS=$work/$kind/ps \
        "${shell[@]}" "$root/maia-export" --out "$files" "$@" >"$work/said" 2>&1
}
said() { grep -q -F -- "$1" "$work/said"; }
# in_file FILE PATTERN: does the file inside the export have it?
unpacked=$work/unpacked
unpack() {
    rm -rf "$unpacked"
    mkdir -p "$unpacked"
    tar -xzf "$files/maia-export-$1-$(date +%Y%m%d).tar.gz" -C "$unpacked" --strip-components=1
}
has() { grep -q -- "$2" "$unpacked/$1" 2>/dev/null; }
parts_are() { [ "$(sed -n 's/^parts\t//p' "$unpacked/manifest")" = "$1" ]; }
sums() { ( cd "$work/$1" && find . -type f -exec cksum {} + | sort ); }
new_host() {
    rm -rf "${work:?}/$1"
    mkdir -p "$work/$1"
    cp "$root/compose.yaml" "$root/compose.multihost.yaml" "$work/$1/"
}
# import HOST ARGS...: maia-setup on a new host
import() {
    local host=$1
    shift
    "${shell[@]}" "$root/maia-setup" --yes --no-up --dir "$work/$host" MAIA_DIR="$work/$host/opt" "$@" >"$work/$host/out" 2>&1 </dev/null
}

checks() {
    rm -rf "$files" "$work"/freebsd-mxscan "$work"/debian-all "$work"/debian-webcron "$work"/amavis
    mkdir -p "$files"
    for kind in freebsd-mxscan debian-all debian-webcron amavis; do sh "$root/tests/old-host.sh" "$work/$kind" "$kind"; done

    note "[${shell[*]}] maia-export on old hosts"
    sums freebsd-mxscan >"$work/before"
    if export_from freebsd-mxscan mx2.example.net --yes && unpack mx2.example.net && parts_are scan,mx; then
        ok "a FreeBSD host with the filter and Postfix is seen as that"
    else
        fail "maia-export on FreeBSD:"; cat "$work/said"
    fi
    if cmp -s "$work/before" <(sums freebsd-mxscan); then ok "nothing on the host was changed"; else fail "the host was changed"; fi
    if [ "$(stat -c %a "$files"/maia-export-mx2.*.gz)" = 600 ] && [ "$(find "$files" | wc -l)" -eq 2 ]; then
        ok "one file, for its owner only, and nothing left beside it"
    else
        fail "the file:"; ls -la "$files"
    fi
    if has maiad.conf mx2.example.net && has blowfish.key 'not a real key' && has spamassassin/rules/site.cf SITE_RULE && has spamassassin/init.pre TextCat \
            && has postfix/main.cf content_filter && has postfix/master.cf 10025 && has postfix/files/usr/local/etc/postfix/transport 10.0.0.20 \
            && has postfix/files/usr/local/etc/postfix/recipients.pcre abuse && has postfix/files/usr/local/etc/postfix/relay_domains example.com \
            && has postfix/files/usr/local/etc/postfix/aliases.cf 'query = SELECT 1'; then
        ok "with maiad.conf, the key, SpamAssassin's files, Postfix's files and the maps they name"
    else
        fail "what is in the file:"; ( cd "$unpacked" && find . -type f )
    fi
    if ! grep -r -q 'swordfish\|PRIVATE KEY' "$unpacked" && [ ! -e "$unpacked/spamassassin/sa-update-keys" ] && [ ! -e "$unpacked/maia.conf" ] \
            && said "sasl_passwd: smtp_sasl_password_maps" && said "tls/key.pem"; then
        ok "without passwords for other servers and TLS keys, which it names, and without files of parts not here"
    else
        fail "what must not be in the file:"; cat "$work/said"
    fi
    if has database "^host	sql1.example.net$" && has database "^type	pgsql$" && has database "^here	no$" && said "sql1.example.net (the database)"; then
        ok "the database's host is named as another to look at"
    else
        fail "the database's host:"; cat "$unpacked/database" "$work/said"
    fi
    if export_from debian-all mail.example.org --yes && unpack mail.example.org && parts_are scan,mx,web,cron,database \
            && has amavisd.conf 1.0.2 && has maia.conf template_dir && has config.php maia_sql_dsn && has templates/digest.tpl digest \
            && has blowfish.key 'real key' && has postfix/files/etc/postfix/transport 10.0.0.9; then
        ok "a Debian host with everything is seen as that (the filter named in master.cf, the web interface under the server's root)"
    else
        fail "maia-export on a Debian host with everything:"; cat "$work/said"; ( cd "$unpacked" && find . -type f )
    fi
    if has database "^password	it's \"old\"$" && has database "^type	mysql$" && has database "^here	yes$" && has database-access.txt "GRANT SELECT ON maia" \
            && ! grep -q -F "it's \"old\"" "$work/said" && ! grep -q -F "it's \"old\"" "$unpacked/database-access.txt"; then
        ok "a password with quotes in it is read, and not shown"
    else
        fail "the database as it was found:"; cat "$unpacked/database" "$work/said"
    fi
    if [ "$(grep -c "^on	/var/spool/cron/crontabs/amavis	" "$unpacked/cron")" = 3 ] && has cron "^off	.*send-quarantine-reminders" \
            && has cron "^on	/usr/local/bin/maia-nightly, which it runs	.*expire-quarantine-cache" && ! has cron 'backup-everything\|learns what'; then
        ok "the jobs of a user's crontab: those that run, one switched off, one by a script of the site's; and no others"
    else
        fail "the jobs:"; cat "$unpacked/cron"
    fi
    if export_from debian-webcron web1.example.com --yes && unpack web1.example.com && parts_are web,cron && [ ! -e "$unpacked/maiad.conf" ] && [ ! -e "$unpacked/postfix" ] \
            && has config.php maia_sql_dsn && has maia.conf dsn && has templates/digest.tpl digest && said "but nothing runs"; then
        ok "a host with the web interface and the scripts, where a maiad.conf lies unused, is seen as that"
    else
        fail "maia-export on a host with web and cron:"; cat "$work/said"
    fi
    if ! export_from amavis other.example.com --yes && said "Nothing of Maia's is in use" && ! ls "$files"/maia-export-other* >/dev/null 2>&1; then
        ok "amavisd-new and a web site of others' are not taken for Maia"
    else
        fail "maia-export on a host without Maia:"; cat "$work/said"
    fi

    note "[${shell[*]}] a Postfix that asks a database for its domains"
    rm -rf "$work/freebsd-sqlmx" "$work/client"
    sh "$root/tests/old-host.sh" "$work/freebsd-sqlmx" freebsd-sqlmx
    mkdir "$work/client"
    cat >"$work/client/psql" <<X
#!/bin/sh
# (a stand-in for one of 8.3: what it was asked, and with which password)
case " \$* " in *" --help "*) echo "  -W  force password prompt"; exit 0 ;; *" -w "*) echo "psql: invalid option -- w" >&2; exit 1 ;; esac
{ echo "args: \$*"; echo "password: \$PGPASSWORD"; sed 's/^/sql: /'; } >>"$work/client/log"
[ ! -e "$work/client/away" ] || { echo "psql: could not connect to server: Connection refused" >&2; exit 2; }
if grep -q 'SELECT domain, transport' "$work/client/log"; then printf 'example.net\tsmtp:[mail.example.net]\nexample.com\tsmtp:[10.0.0.20]:2525\nplain.example\t\n'
else printf 'example.net\t1\nexample.com\t1\nplain.example\t1\n'; fi
X
    # The name of its filter: one host, or three with that name in the DNS
    cat >"$work/client/host" <<X
#!/bin/sh
[ -e "$work/client/pool" ] || { echo "Host filter.example.net not found: 3(NXDOMAIN)"; exit 1; }
case " \$* " in *" mx filter.example.net "*)
    echo "filter.example.net mail is handled by 20 mx7.example.net."
    echo "filter.example.net mail is handled by 10 mx5.example.net."
    echo "filter.example.net mail is handled by 30 mx8.example.net." ;;
esac
X
    chmod 755 "$work/client/psql" "$work/client/host"
    if PATH=$work/client:$PATH MAIA_EXPORT_ASK=1 export_from freebsd-sqlmx mx5.example.net --yes && unpack mx5.example.net \
            && [ "$(cat "$unpacked/postfix/files/usr/local/etc/postfix/routes.cf.list")" = $'example.net\tsmtp:[mail.example.net]\nexample.com\tsmtp:[10.0.0.20]:2525' ] \
            && [ "$(grep -c . "$unpacked/postfix/files/usr/local/etc/postfix/relaydomains.cf.list")" = 3 ] \
            && [ ! -e "$unpacked/postfix/files/usr/local/etc/postfix/aliases.cf.list" ]; then
        ok "the domains and routes that Postfix asks a database for are listed, and not the addresses of people"
    else
        fail "the lists from the database:"; cat "$work/said" "$work/client/log"; find "$unpacked/postfix"
    fi
    if grep -q '^args: -h db5.example.net -p 5433 -U postfix -d postfix ' "$work/client/log" && grep -q '^password: swordfish 2$' "$work/client/log" \
            && grep -q '^sql: SELECT domain, transport FROM transport WHERE domain IS NOT NULL AND active;$' "$work/client/log" && grep -q '^sql: BEGIN READ ONLY;$' "$work/client/log" \
            && ! grep -q '^args:.*swordfish' "$work/client/log" && ! grep -r -q swordfish "$unpacked" && ! said swordfish; then
        ok "with Postfix's own account, only reading, and its password is in no command line, no message and no file"
    else
        fail "how the database was asked:"; cat "$work/client/log"
    fi
    if grep -q "^left	/usr/local/etc/postfix/canonical	canonical_maps: only its table is there" "$unpacked/manifest" && ! grep -q 'no-such.sock\|body_checks:' "$unpacked/manifest"; then
        ok "a map of which only the table is there is named; a socket is not taken for one"
    else
        fail "what was not packed:"; grep '^left' "$unpacked/manifest"
    fi
    new_host sql
    if import sql --import "$files"/maia-export-mx5* COMPOSE_PROFILES=mx,scan,web,cron MAIA_BASE_URL=https://maia.example.com/ \
            && grep -q '^MAIA_DELIVER_HOST=mail.example.net$' "$work/sql/opt/.env" && grep -q '    example.com  *smtp:\[10.0.0.20\]:2525' "$work/sql/out" \
            && grep -q '    plain.example  *(by its MX record)' "$work/sql/out" && grep -q 'Those lists were in a database' "$work/sql/out" \
            && [ "$(cut -f 1 "$work/sql/opt/import/domains" | tr '\n' ' ')" = "example.net example.com plain.example " ]; then
        ok "--import takes them as it does those from files"
    else
        fail "--import of domains from a database:"; grep '^MAIA_DEL' "$work/sql/opt/.env"; sed -n '/^Postfix on/,/^SpamAssassin/p' "$work/sql/out"
    fi
    # A domain without a route there went by its MX record; here it would go to
    # MAIA_DELIVER_HOST, unless its Transport says the same as before.
    if tr '\n' ' ' <"$work/sql/out" | tr -s ' ' | grep -q '1 of them had no route there: Postfix sent its mail to the host that the domain.s MX record names. maia-mx sends .* offers the Domain Transport smtp:DOMAIN, .* It is: plain.example\.' \
            && grep -q -x $'plain.example\tsmtp:plain.example' "$work/sql/opt/import/domains" && grep -q -x $'example.net\t' "$work/sql/opt/import/domains"; then
        ok "a domain that went by its MX record is named, and keeps doing so by its Transport; one that went to MAIA_DELIVER_HOST has none"
    else
        fail "--import of domains from a database:"; grep '^MAIA_DEL' "$work/sql/opt/.env"; sed -n '/^Postfix on/,/^SpamAssassin/p' "$work/sql/out"
    fi
    if flat=$(tr '\n' ' ' <"$work/sql/out" | tr -s ' ') && grep -q 'Its filter was on another host, filter.example.net:10024' <<<"$flat" \
            && grep -q 'virtual_alias_maps asks a database (pgsql:/usr/local/etc/postfix/aliases.cf): not taken' <<<"$flat" \
            && grep -q 'canonical_maps = hash:/usr/local/etc/postfix/canonical: not taken; only its table is there' <<<"$flat" \
            && ! grep -q 'body_checks' <<<"$flat" && ! grep -q '/virtual:' <<<"$flat" && ! grep -q 'body_checks\|virtual_alias' "$work/sql/opt/mx/main.local.cf.imported" \
            && grep -q '^#header_checks = regexp:' "$work/sql/opt/mx/main.local.cf.imported"; then
        ok "a filter on another host is named, an empty map is not, and what was not taken has its reason"
    else
        fail "the list on this Postfix:"; sed -n '/^Postfix on/,/^SpamAssassin/p' "$work/sql/out"; cat "$work/sql/opt/mx/main.local.cf.imported"
    fi
    touch "$work/client/away"
    new_host sqlaway
    if PATH=$work/client:$PATH MAIA_EXPORT_ASK=1 export_from freebsd-sqlmx mx6.example.net --yes && unpack mx6.example.net \
            && said "transport_maps: its domains could not be listed. db5.example.net:5433 did not answer it: psql: could not connect" \
            && import sqlaway --import "$files"/maia-export-mx6* COMPOSE_PROFILES=mx,scan,web,cron MAIA_BASE_URL=https://maia.example.com/ \
            && tr '\n' ' ' <"$work/sqlaway/out" | tr -s ' ' | grep -q 'relay_domains asks a database (pgsql:/usr/local/etc/postfix/relaydomains.cf): its domains could not be listed. db5.example.net:5433 did not answer it: .* Look them up there'; then
        ok "a database that does not answer is said, by both"
    else
        fail "a database that is away:"; cat "$work/said"; sed -n '/^Postfix on/,/^SpamAssassin/p' "$work/sqlaway/out"
    fi
    rm -f "$files"/maia-export-mx5* "$files"/maia-export-mx6* "$work/client/away"
    touch "$work/client/pool"
    new_host pool
    if PATH=$work/client:$PATH MAIA_EXPORT_ASK=1 export_from freebsd-sqlmx mx5.example.net --yes && unpack mx5.example.net \
            && [ "$(sed -n 's/^filter_host\tamavis:filter.example.net:10024\t//p' "$unpacked/manifest" | tr '\t\n' ' |')" = 'mx5.example.net here|mx7.example.net other|mx8.example.net other|' ] \
            && import pool --import "$files"/maia-export-mx5* COMPOSE_PROFILES=mx,scan,web,cron MAIA_BASE_URL=https://maia.example.com/ \
            && flat=$(tr '\n' ' ' <"$work/pool/out" | tr -s ' ') \
            && grep -q 'filter.example.net:10024, is a name for several hosts: mx5.example.net (this host), mx7.example.net, mx8.example.net' <<<"$flat" \
            && grep -q 'MAIA_SCAN_HOST="maia-scan mx7.example.net mx8.example.net" in .env' <<<"$flat"; then
        ok "the hosts behind the name of a filter are listed, with what MAIA_SCAN_HOST makes of them"
    else
        fail "a filter's name for several hosts:"; grep '^filter' "$unpacked/manifest"; cat "$work/said"; sed -n '/^Postfix on/,/^SpamAssassin/p' "$work/pool/out"
    fi
    rm -f "$files"/maia-export-mx5*

    note "[${shell[*]}] maia-export: what is asked and named"
    if printf '\n' | export_from freebsd-mxscan mx3.example.net && unpack mx3.example.net && parts_are scan,mx && said "Is that right?"; then
        ok "Enter confirms what was found"
    else
        fail "Enter:"; cat "$work/said"
    fi
    if printf 'no\nscan, frobnicate\nweb\nscan cron\n' | export_from freebsd-mxscan mx4.example.net && unpack mx4.example.net && parts_are scan,cron \
            && said "no part 'frobnicate'" && said "name its folder with --web" && has maia.conf dsn && [ ! -e "$unpacked/postfix" ]; then
        ok "other parts can be named, and one that is not here is refused"
    else
        fail "naming the parts:"; cat "$work/said"
    fi
    if ! export_from freebsd-mxscan mx5.example.net </dev/null && said "nothing was written" && ! ls -A "$files" | grep -q mx5; then
        ok "without an answer nothing is written"
    else
        fail "no answer:"; cat "$work/said"
    fi
    if export_from debian-all mx6.example.net --show && said "nothing was written" && said "GRANT SELECT" && ! ls -A "$files" | grep -q mx6; then
        ok "--show says what it finds and writes nothing"
    else
        fail "--show:"; cat "$work/said"
    fi
    if export_from debian-webcron web2.example.com --parts=scan,web && unpack web2.example.com && parts_are scan,web && has maiad.conf mydomain; then
        ok "--parts does without the question"
    else
        fail "--parts:"; cat "$work/said"
    fi
    if ! export_from amavis other.example.com --parts scan --yes && said "name it with --maiad-conf" \
            && export_from amavis other.example.com --parts scan --maiad-conf /etc/amavis/amavisd.conf && unpack other.example.com && has amavisd.conf example.com; then
        ok "--maiad-conf names a file in an unusual place"
    else
        fail "--maiad-conf:"; cat "$work/said"
    fi
    if ! export_from debian-all mx7.example.net --yes --dump && said "the database did not answer" && ! ls -A "$files" | grep -q mx7; then
        ok "--dump without a database that answers is refused"
    else
        fail "--dump:"; cat "$work/said"
    fi
    if "${shell[@]}" "$root/maia-export" --help >"$work/said" 2>&1 && said "--maiad-conf FILE" && ! said "set -u" && [ "$(awk 'length($0) > 79' "$work/said" | wc -l)" = 0 ]; then
        ok "--help"
    else
        fail "--help:"; cat "$work/said"
    fi

    note "[${shell[*]}] maia-setup --import of maia-export's files"
    rm -f "$files"/maia-export-{mx3,mx4,web2,other}.*
    new_host three
    if import three --import "$files"/*.tar.gz && grep -q '^MAIA_BASE_URL=http://mail.example.org/maia$' "$work/three/opt/.env" \
            && grep -q '^MAIA_MAIL_DOMAIN=example.org$' "$work/three/opt/.env"; then
        ok "three old hosts into one: the first file's answers count"
    else
        fail "--import of three files:"; tail -n 40 "$work/three/out"
    fi
    if grep -q 'mx2.example.net (.*): mail filter, mail server$' "$work/three/out" && grep -q 'MAIA_MAIL_DOMAIN=example.net (maiad.conf $mydomain); taken: example.org' "$work/three/out" \
            && grep -q 'MAIA_AUTH_METHOD=internal' "$work/three/out" && grep -q '    $MAXFILES = 3000;' "$work/three/out" && ! grep -q "S3cret\|it's \"old\"" "$work/three/out"; then
        ok "what the other hosts had otherwise is listed, without their passwords"
    else
        fail "the list of what differs:"; cat "$work/three/out"
    fi
    if cmp -s "$work/three/opt/keys/blowfish.key" "$work/debian-all/var/amavisd/blowfish.key" && [ "$(stat -c %a "$work/three/opt/import")" = 700 ] \
            && [ -f "$work/three/opt/import/mx2.example.net/postfix/main.cf" ] && [ -f "$work/three/opt/import/web1.example.com/config.php" ] \
            && [ -z "$(find "$work/three/opt/import" -perm /077 -type f)" ]; then
        ok "the key is in its place, and the old hosts' files are kept for root only"
    else
        fail "what is kept:"; ls -laR "$work/three/opt/import"
    fi
    # A key that maiad does not start with
    new_host badkey
    rm -rf "$work/badkey-file"
    mkdir "$work/badkey-file"
    tar -xzf "$files"/maia-export-mail* -C "$work/badkey-file"
    printf 'much too short\n' >"$work/badkey-file/maia-export-mail.example.org/blowfish.key"
    ( cd "$work/badkey-file" && tar -czf ../badkey/old.tar.gz maia-export-mail.example.org )
    if import badkey --import "$work/badkey/old.tar.gz" && ! grep -q '^MAIA_KEY_FILE=.' "$work/badkey/opt/.env" && [ ! -e "$work/badkey/opt/keys/blowfish.key" ] \
            && tr '\n' ' ' <"$work/badkey/out" | tr -s ' ' | grep -q 'is not a key that maiad starts with: it has 15 bytes'; then
        ok "a key that maiad would not start with is not taken, and the list says why"
    else
        fail "a bad key:"; grep KEY "$work/badkey/opt/.env"; tail -n 60 "$work/badkey/out"
    fi
    new_host folder
    if import folder --import "$files" && cmp -s <(grep -v '^#\|PASSWORD' "$work/three/opt/.env" | sed 's,/three/,/folder/,') <(grep -v '^#\|PASSWORD' "$work/folder/opt/.env"); then
        ok "a folder with the three files does as well"
    else
        fail "--import of a folder with files:"; tail -n 20 "$work/folder/out"
    fi
    new_host order
    if import order --import "$files"/maia-export-web1* --import="$(ls "$files"/maia-export-mx2*)" COMPOSE_PROFILES=mx,scan,web,cron MAIA_BASE_URL=https://maia.example.com/ \
            && grep -q '^MAIA_MAIL_DOMAIN=example.net$' "$work/order/opt/.env" && grep -q '^MAIA_DB_HOST=10.9.8.7$' "$work/order/opt/.env" \
            && grep -q '^MAIA_PER_USER_BAYES=1$' "$work/order/opt/.env"; then
        ok "--import can be repeated, and what one host lacks comes from the next"
    else
        fail "--import twice:"; tail -n 60 "$work/order/out"
    fi
    new_host itself
    if import itself --import "$files"/maia-export-mail* COMPOSE_PROFILES=mx,scan,web,cron \
            && grep -q '^MAIA_DB_HOST=mail.example.org$' "$work/itself/opt/.env" && grep -q '^MAIA_DB_TYPE=mysql$' "$work/itself/opt/.env"; then
        ok "a database on the old host itself is offered under that host's name"
    else
        fail "the database of the old host:"; grep '^MAIA_DB' "$work/itself/opt/.env"; tail -n 20 "$work/itself/out"
    fi
    # The first host's database, whole: not its server with another's password.
    new_host whole
    if import whole --import "$files"/maia-export-mx2* "$files"/maia-export-mail* COMPOSE_PROFILES=mx,scan,web,cron \
            && grep -q '^MAIA_DB_HOST=sql1.example.net$' "$work/whole/opt/.env" && grep -q '^MAIA_DB_TYPE=pgsql$' "$work/whole/opt/.env" \
            && grep -q '^MAIA_DB_USER=maia$' "$work/whole/opt/.env" && grep -q '^MAIA_DB_PASSWORD=.S3cret!pw' "$work/whole/opt/.env" \
            && grep -q 'another database password' "$work/whole/out"; then
        ok "the database is the first host's, its password as well"
    else
        fail "the database of the first host:"; grep '^MAIA_DB' "$work/whole/opt/.env"; tail -n 60 "$work/whole/out"
    fi
    new_host twice
    cp "$files"/maia-export-mx2* "$work/twice/again.tar.gz"
    if import twice --import "$files"/maia-export-mx2* "$work/twice/again.tar.gz" COMPOSE_PROFILES=mx,scan,web,cron MAIA_BASE_URL=https://maia.example.com/ && [ -d "$work/twice/opt/import/mx2.example.net" ] && [ -d "$work/twice/opt/import/mx2.example.net-2" ] \
            && ! grep -q 'The old hosts differ' "$work/twice/out"; then
        ok "two exports of one name are told apart"
    else
        fail "the same host twice:"; tail -n 20 "$work/twice/out"
    fi
    new_host printed
    if import printed --import "$files" --print && [ ! -e "$work/printed/opt" ]; then ok "with --print nothing is written"; else fail "--print:"; tail "$work/printed/out"; fi

    note "[${shell[*]}] what --import makes of Postfix, the schedule, templates and SpamAssassin's files"
    local host=$work/three
    if grep -q '^MAIA_MX_HOSTNAME=mail.example.org$' "$host/opt/.env" && grep -q '^MAIA_DELIVER_HOST=10.0.0.9$' "$host/opt/.env" \
            && grep -q 'MAIA_DELIVER_HOST=10.0.0.9 .*transport_maps' "$host/out" && grep -q '    example.com  *smtp:\[10.0.0.20\]:2525' "$host/out"; then
        ok "Postfix: the name, and where the domain's mail goes, are offered; the domains and routes of both hosts are listed"
    else
        fail "what was taken from Postfix:"; grep '^MAIA_MX\|^MAIA_DEL' "$host/opt/.env"; sed -n '/^Postfix on/,/^SpamAssassin/p' "$host/out"
    fi
    if [ "$(cat "$host/opt/import/domains")" = $'example.org\t\nexample.net\tsmtp:[mail.example.net]\nexample.com\tsmtp:[10.0.0.20]:2525' ] \
            && grep -q 'maia-db-check --domains - --write <.*/opt/import/domains' "$host/out"; then
        ok "the domains are written down for Maia's database, without a route where MAIA_DELIVER_HOST is it, and the next steps say how"
    else
        fail "the domains for the database:"; cat "$host/opt/import/domains"; sed -n '/^What comes next/,$p' "$host/out"
    fi
    if grep -q '^#   check_recipient_access regexp:/etc/maia/mx/imported/mx2.example.net/recipients.pcre$' "$host/opt/mx/main.local.cf.imported" \
            && [ -f "$host/opt/mx/imported/mx2.example.net/recipients.pcre" ] && [ ! -e "$host/opt/mx/main.local.cf" ] \
            && ! grep -v '^#' "$host/opt/mx/main.local.cf.imported" | grep -q .; then
        ok "Postfix's own rules go beside main.local.cf, switched off, with their maps"
    else
        fail "main.local.cf.imported:"; cat "$host/opt/mx/main.local.cf.imported"
    fi
    if grep -q '^#30 8 \* \* tue,fri .*send-quarantine-reminders.pl' "$host/opt/cron/crontab" && grep -q '^#\*/5 .*send-quarantine-digests.pl' "$host/opt/cron/crontab" \
            && [ "$(grep -c '^[0-9*].*maia-cron-run' "$host/opt/cron/crontab")" = 4 ] && grep -q 'switched off there, so maia-cron sends none' "$host/out"; then
        ok "reminders and digests that the old host did not send are switched off; the upkeep stays"
    else
        fail "the schedule:"; grep -v '^# [A-Z]' "$host/opt/cron/crontab"
    fi
    if [ -f "$host/opt/templates/reminder.tpl" ] && [ -f "$host/opt/templates/digest.tpl.imported" ] && [ ! -e "$host/opt/templates/digest.tpl" ] \
            && grep -q 'digest.tpl: changed by that site, but made from an older version' "$host/out"; then
        ok "mail templates the site changed are used on; a digest without the links of today is not"
    else
        fail "the templates:"; ls "$host/opt/templates"; sed -n '/^Mail templates/,/^$/p' "$host/out"
    fi
    # The reminders' time of its own, an untouched template of Maia's, and one
    # of yours that is there already
    rm -rf "$work/webcron"
    cp -R "$work/debian-webcron" "$work/webcron"
    printf '45 8 * * 1 maia /var/lib/maia/scripts/send-quarantine-reminders.pl\n@hourly maia /var/lib/maia/scripts/send-quarantine-digests.pl\n' >>"$work/webcron/etc/cron.d/maia"
    printf 'mine\n' >"$work/webcron/var/lib/maia/templates/newuser.tpl"
    printf 'other\n' >"$work/webcron/var/lib/maia/templates/welcome.tpl"
    rm -rf "${files:?}.webcron"
    mv "$files" "$files.kept" && mkdir "$files"
    export_from webcron web9.example.com --yes || cat "$work/said"
    new_host again
    mkdir -p "$work/again/opt/templates" "$work/again/opt/cron"
    printf 'mine already\n' >"$work/again/opt/templates/newuser.tpl"
    sed 's/^22 5/23 6/' "$root/opt-maia/cron/crontab" >"$work/again/opt/cron/crontab"
    if import again --import "$files" COMPOSE_PROFILES=web,cron MAIA_BASE_URL=https://maia.example.com/ MAIA_REINJECT_HOST=mx.example.com MAIA_SMTP_HOST=mail.example.com MAIA_ADMIN_EMAIL=postmaster@example.com \
            && grep -q '^45 8 \* \* 1  maia-cron-run send-quarantine-reminders.pl' "$work/again/opt/cron/crontab.imported" \
            && grep -q '^\*/5 .*send-quarantine-digests.pl' "$work/again/opt/cron/crontab.imported" && grep -q '^23 6' "$work/again/opt/cron/crontab" \
            && [ "$(cat "$work/again/opt/templates/newuser.tpl")" = "mine already" ] && [ "$(cat "$work/again/opt/templates/newuser.tpl.imported")" = mine ] \
            && grep -q 'welcome.tpl: left out, as Maia uses no template of that name' "$work/again/out"; then
        ok "the reminders' time is the old host's; a crontab and a template of yours stay, with the old ones beside them"
    else
        fail "files of yours that are there already:"; tail -n 60 "$work/again/out"; ls -R "$work/again/opt/cron" "$work/again/opt/templates"
    fi
    mv "$files" "$files.webcron" && mv "$files.kept" "$files"

    # With the start: the images are built, SpamAssassin's files made ready,
    # the containers started, and then the domains added to a new database.
    printf 'add\texample.net\tsmtp:[mail.example.net]\nroute\texample.org\t\tmail.example.org\ndiffers\texample.com\tsmtp:[10.0.0.20]:2525\tsmtp:[10.0.0.21]\n' >"$work/found"
    calls() { grep -o -e 'compose build' -e 'compose up -d' -e 'maia-sa-clean /old' -e 'maia-db-check --[a-z]*.*(in' "$1" | sed 's/ (in$//' | tr '\n' '|'; }
    # up HOST ARGS...: an import that starts Maia
    up() {
        local name=$1
        shift
        DOCKER_LOG="$work/$name/log" CONTAINERS_UP=1 DB_DOMAINS="$work/found" "${shell[@]}" "$root/maia-setup" --yes --up --dir "$work/$name" \
            MAIA_DIR="$work/$name/opt" --import "$files" "$@" >"$work/$name/out" 2>&1 </dev/null
    }
    new_host up-new
    if up up-new && [ "$(calls "$work/up-new/log")" = 'compose build|maia-sa-clean /old|compose up -d|maia-db-check --domains -|maia-db-check --domains - --write|' ] \
            && grep -q '^domain: example.net	smtp:\[mail.example.net\]$' "$work/up-new/log" && grep -q 'bayes_sql_dsn' "$work/up-new/opt/spamassassin/local.cf" \
            && [ ! -e "$work/up-new/opt/spamassassin/REPORT.txt" ] && grep -q '  Added: 1 domains, and 1 routes' "$work/up-new/out" \
            && grep -q '    MAIA_BAYES_USER=vscan' "$work/up-new/out" && ! grep -q 'maia-db-check --domains' <(sed -n '/^What comes next/,$p' "$work/up-new/out"); then
        ok "with the start: SpamAssassin's files are made ready and used, and a new database gets the domains and routes"
    else
        fail "--import --up with a new database:"; calls "$work/up-new/log"; tail -n 60 "$work/up-new/out"
    fi
    new_host up-used
    if up up-used --database-in-use COMPOSE_PROFILES=mx,scan,web,cron \
            && [ "$(calls "$work/up-used/log")" = 'compose build|maia-db-check --report|maia-sa-clean /old|maia-db-check --domains -|compose up -d|' ] \
            && grep -q 'example.org: sent to 10.0.0.9 there; in Maia it says mail.example.org, which maia-mx cannot use' "$work/up-used/out" \
            && grep -q 'Left as it is. To add them: .*--db-domains add' "$work/up-used/out"; then
        ok "a database in use is compared before the start, and with --yes not changed"
    else
        fail "--import --up with a database in use:"; calls "$work/up-used/log"; tail -n 60 "$work/up-used/out"
    fi
    new_host up-add
    mkdir -p "$work/up-add/opt/spamassassin"
    printf 'score MINE 1\n' >"$work/up-add/opt/spamassassin/local.cf"
    if up up-add --database-in-use --db-domains add COMPOSE_PROFILES=mx,scan,web,cron \
            && [ "$(calls "$work/up-add/log")" = 'compose build|maia-db-check --report|maia-sa-clean /old|maia-db-check --domains -|maia-db-check --domains - --write|compose up -d|' ] \
            && [ "$(cat "$work/up-add/opt/spamassassin/local.cf")" = 'score MINE 1' ] && grep -q 'files of yours already (local.cf), so nothing is copied' "$work/up-add/out"; then
        ok "--db-domains add adds them; SpamAssassin files of yours stay as they are"
    else
        fail "--db-domains add:"; calls "$work/up-add/log"; tail -n 60 "$work/up-add/out"
    fi
    new_host up-broken
    if SA_CLEAN=fails up up-broken && grep -q 'That did not work (above)' "$work/up-broken/out" && grep -q "SpamAssassin files need a cleaning before the new filter" "$work/up-broken/out"; then
        ok "a cleaning that fails is said, and the start goes on"
    else
        fail "maia-sa-clean that fails:"; tail -n 60 "$work/up-broken/out"
    fi
    if ! "${shell[@]}" "$root/maia-setup" --db-domains rename >"$work/said" 2>&1 && said "takes keep or add"; then ok "--db-domains takes keep or add"; else fail "--db-domains:"; cat "$work/said"; fi

    note "[${shell[*]}] maia-setup --import-db: the old database into this one"
    # import_db HOST ARGS...: on a host that an import set up, with stand-ins
    import_db() {
        local name=$1
        shift
        : >"$work/$name/log"
        DOCKER_LOG="$work/$name/log" CONTAINERS_UP=1 "${shell[@]}" "$root/maia-setup" --import-db --dir "$work/$name" "$@" >"$work/$name/out" 2>&1
    }
    db_calls() { grep -o -e 'compose build[ a-z-]*(in' -e 'compose up -d[ a-z-]*(in' -e 'compose stop[ a-z-]*(in' -e 'maia-db-import .*(in' -e 'maia-db-check .*(in' "$1" | sed -e 's/ *(in$//' -e 's/^compose //' | tr '\n' '|'; }
    new_host filled
    if import filled --import "$files"/maia-export-mail* "$files"/maia-export-mx2* && grep -q './maia-setup --import-db$' "$work/filled/out"; then
        ok "after an import with a database here, the next steps name --import-db"
    else
        fail "the next steps of an import:"; sed -n '/^What comes next/,$p' "$work/filled/out"
    fi
    if import_db filled --yes </dev/null \
            && [ "$(db_calls "$work/filled/log")" = 'build maia-cron|up -d maia-database|maia-db-import --report|stop maia-mx maia-scan maia-web maia-cron|maia-db-import --copy|build|maia-db-check --report|maia-db-check --domains -|up -d|' ] \
            && [ "$(sed -n 's/^old database: //p' "$work/filled/log" | head -n 6 | tr '\t\n' '=|')" = "type=mysql|host=mail.example.org|port=|name=maia|user=amavis|password=it's \"old\"|" ] \
            && grep -q 'the old one: 56 accounts, 4 domains and 1234 messages, 420 MB, from MySQL 5.0.51a' "$work/filled/out" && ! grep -q "it's \"old\"" "$work/filled/out" \
            && grep -q 'The old Maia, whose database was copied' "$work/filled/out" && grep -q 'Log in as before' "$work/filled/out" && grep -q 'its key is in place' "$work/filled/out"; then
        ok "it is reached as the old host's file says, copied while this host's containers stand still, looked at as one in use, and Maia started"
    else
        fail "--import-db --yes:"; db_calls "$work/filled/log"; grep 'old database' "$work/filled/log" | head -n 6; cat "$work/filled/out"
    fi
    if grep -q '^MAIA_DB_PASSWORD=' "$work/filled/opt/.env" && ! grep -q OLD_DB "$work/filled/opt/.env"; then ok "how to reach the old one is not kept in .env"; else fail ".env after --import-db:"; grep _DB_ "$work/filled/opt/.env"; fi
    printf '%s\n' "report source=maia@old:3306/maia" "report source_version=MySQL 5.1.73" "report source_mb=1" "report source_mails=1" "report source_accounts=1" "report source_domains=1" \
        "report target_mails=7" "report target_accounts=2" "report status=ok" >"$work/used"
    if ! OLD_DB_REPORT="$work/used" import_db filled --yes </dev/null && grep -q 'has accounts or mail of its own already, which would go: --replace' "$work/filled/out" \
            && ! grep -q -e '--copy' -e 'compose stop' "$work/filled/log"; then
        ok "a database with accounts of its own is not replaced without --replace"
    else
        fail "--import-db over a database in use:"; cat "$work/filled/out"
    fi
    if OLD_DB_REPORT="$work/used" import_db filled --yes --replace MAIA_OLD_DB_HOST=10.1.1.1 MAIA_OLD_DB_TYPE=pgsql </dev/null && grep -q 'maia-db-check --backup /backup' "$work/filled/log" \
            && grep -q 'maia-db-import --copy --replace' "$work/filled/log" && grep -q '^old database: host	10.1.1.1$' "$work/filled/log" && grep -q '^old database: type	pgsql$' "$work/filled/log"; then
        ok "with --replace it is backed up first; the command line can name another way to the old one"
    else
        fail "--import-db --replace:"; cat "$work/filled/log" "$work/filled/out"
    fi
    if ! OLD_DB_COPY=1 import_db filled --yes </dev/null && grep -q 'The old database was not copied (above); this one is as it was. Start the containers again' "$work/filled/out" && ! grep -q 'up -d (in' "$work/filled/log"; then
        ok "a copy that stops is said, with how to go back"
    else
        fail "a copy that fails:"; cat "$work/filled/out"
    fi
    printf '%s\n' "report source=amavis@mail.example.org:3306/maia" "report status=unreachable" "report error=the old database does not answer: Can't connect" >"$work/gone"
    if ! OLD_DB_REPORT="$work/gone" import_db filled --yes </dev/null && grep -q "Can't connect" "$work/filled/out" && grep -q 'GRANT SELECT ON maia' "$work/filled/out" && grep -q 'nothing was changed' "$work/filled/out"; then
        ok "a server that does not answer is said, with what maia-export wrote about letting this host in"
    else
        fail "a server that does not answer:"; cat "$work/filled/out"
    fi
    # Digests and reminders: the old hosts send them until the switch
    tab=$work/filled/opt/cron/crontab
    mails() { sed -n -e 's/^\(#held: \)\{0,1\}[^#]*maia-cron-run  *send-quarantine-\([a-z]*\).pl.*/\1\2/p' "$tab" | sort | tr '\n' '|'; }
    stock_mails() { sed 's/^#held: //; /^# (Digests and reminders wait/d; /^# sends them too: /d' "$tab" | cksum; }
    # (what the old hosts of this one did not send stays off, without a word)
    if [ "$(mails)" = "" ] && import_db filled --yes </dev/null && [ "$(mails)" = "" ] && ! grep -q '^#held: ' "$tab" && ! grep -q 'wait here until then\|wait on this host' "$work/filled/out"; then
        ok "where the old hosts sent no digests and reminders, none wait either"
    else
        fail "digests that nobody sent: $(mails)"; cat "$work/filled/out"
    fi
    # As --import writes it for an old host that sent both
    sed 's/^30 8 \(.*send-quarantine-reminders\)/45 8 \1/' "$root/opt-maia/cron/crontab" >"$tab"
    was=$(stock_mails)
    if [ "$(mails)" = 'digests|reminders|' ] && import_db filled --yes </dev/null && [ "$(mails)" = '#held: digests|#held: reminders|' ] && [ "$(grep -c '^# (Digests and reminders wait until' "$tab")" = 1 ] \
            && import_db filled --yes </dev/null && [ "$(mails)" = '#held: digests|#held: reminders|' ] && [ "$(grep -c '^# (Digests and reminders wait until' "$tab")" = 1 ] \
            && grep -q 'Digests and reminders of the quarantine wait on this host' "$work/filled/out" && grep -q 'digests and reminders of the quarantine wait here until then' "$work/filled/out"; then
        ok "digests and reminders wait on this host after a copy, as the old hosts send them, and that is said"
    else
        fail "digests after a copy: $(mails)"; cat "$work/filled/out"
    fi
    # (that import has both off, and the schedule here is another: it goes beside)
    if import filled --import "$files"/maia-export-mail* "$files"/maia-export-mx2* && [ "$(mails)" = '#held: digests|#held: reminders|' ] && [ "$(stock_mails)" = "$was" ] && [ -e "$tab.imported" ]; then
        ok "importing the settings again leaves them waiting"
    else
        fail "digests after another --import: $(mails)"; ls "$work/filled/opt/cron"
    fi
    rm -f "$tab.imported"
    if import_db filled --yes --take-over </dev/null && [ "$(mails)" = 'digests|reminders|' ] && [ "$(cksum <"$tab")" = "$was" ] \
            && grep -q 'this host takes over: digests and reminders of the quarantine are' "$work/filled/out" && ! grep -q 'wait here\|wait on this host' "$work/filled/out"; then
        ok "--take-over has them sent from here, and the schedule is as it was"
    else
        fail "--take-over: $(mails)"; cat "$work/filled/out"
    fi
    if printf '%s\n' "" "" "" "" "" "" "" "2" | import_db filled --plain && [ "$(mails)" = 'digests|reminders|' ] && grep -q 'Does this host take over now?' "$work/filled/out" \
            && printf '%s\n' "" "" "" "" "" "" "" "" | import_db filled --plain && [ "$(mails)" = '#held: digests|#held: reminders|' ]; then
        ok "without --yes it is asked, and to wait is what is offered"
    else
        fail "the question whether this host takes over: $(mails)"; cat "$work/filled/out"
    fi
    # An old host that sent no digests: they stay off. No schedule yet: the stock one.
    sed 's/^#held: \(.*send-quarantine-digests\)/#\1/' "$tab" >"$work/tab" && cp "$work/tab" "$tab"
    if import_db filled --yes --take-over </dev/null && [ "$(mails)" = 'reminders|' ] && rm -f "$tab" && import_db filled --yes </dev/null && [ "$(mails)" = '#held: digests|#held: reminders|' ]; then
        ok "what the old host did not send stays off, and a schedule that is not there yet waits as well"
    else
        fail "digests that were off, or no schedule: $(mails)"; cat "$work/filled/out"
    fi
    # Domains here that have routes of their own
    if OLD_DB_ROUTES=3 import_db filled --yes </dev/null && grep -q "3 of this database's domains have a route of their own .*(--keep-routes keeps them)" "$work/filled/out" && grep -q 'maia-db-import --copy (in' "$work/filled/log" \
            && OLD_DB_ROUTES=3 import_db filled --yes --keep-routes </dev/null && ! grep -q 'have a route of their own' "$work/filled/out" && grep -q 'maia-db-import --copy --keep-routes (in' "$work/filled/log"; then
        ok "with --yes, --keep-routes keeps the routes that domains have here, and without it that is said"
    else
        fail "--keep-routes:"; cat "$work/filled/out"; grep maia-db-import "$work/filled/log"
    fi
    if printf '%s\n' "" "" "" "" "" "" "" "" "" | OLD_DB_ROUTES=3 import_db filled --plain && grep -q "Where the domains' mail goes" "$work/filled/out" && grep -q -e '--copy --keep-routes (in' "$work/filled/log" \
            && printf '%s\n' "" "" "" "" "" "" "" "2" "" | OLD_DB_ROUTES=3 import_db filled --plain && grep -q -e '--copy (in' "$work/filled/log"; then
        ok "without --yes it is asked, and to keep them is what is offered"
    else
        fail "the question about routes:"; cat "$work/filled/out"; grep maia-db-import "$work/filled/log"
    fi
    # As plain text: another server, Enter for the rest, and the copy
    if printf '%s\n' "" db.example.org "" "" "" "" "" "" | import_db filled --plain && grep -q '^old database: host	db.example.org$' "$work/filled/log" && grep -q -e '--copy' "$work/filled/log" && grep -q 'Copy the old database?' "$work/filled/out"; then
        ok "as plain text: each answer is offered, and the copy is asked about"
    else
        fail "--import-db as plain text:"; cat "$work/filled/out"; cat "$work/filled/log"
    fi
    # With a dump in the file
    new_host dumped
    rm -rf "$work/dump-file"
    mkdir -p "$work/dump-file"
    tar -xzf "$files"/maia-export-mail* -C "$work/dump-file"
    echo "a dump" | gzip >"$work/dump-file/maia-export-mail.example.org/database.sql.gz"
    ( cd "$work/dump-file" && tar -czf ../dumped/with-dump.tar.gz maia-export-mail.example.org )
    if import dumped --import "$work/dumped/with-dump.tar.gz" && [ ! -e "$work/dumped/opt/import/mail.example.org/database.sql.gz" ] && import_db dumped --yes </dev/null \
            && grep -q -- '-v [^ ]*/mail.example.org/database.sql.gz:/old-database.sql.gz:ro maia-cron maia-db-import --copy --dump /old-database.sql.gz' "$work/dumped/log" \
            && [ ! -e "$work/dumped/opt/import/mail.example.org/database.sql.gz" ]; then
        ok "a dump in the old host's file is read from there, and not left unpacked"
    else
        fail "--import-db from a dump:"; cat "$work/dumped/log" "$work/dumped/out"
    fi
    refused() {
        local what=$1 text=$2
        shift 2
        if ! "${shell[@]}" "$root/maia-setup" "$@" >"$work/said" 2>&1 </dev/null && said "$text"; then ok "$what"; else fail "$what:"; cat "$work/said"; fi
    }
    new_host never
    refused "--import-db on a host that is not set up" "this host is not set up yet" --import-db --yes --dir "$work/never"
    refused "--import-db and --import in one run" "--import-db comes after --import" --import-db --import "$files" --yes
    refused "--import-db with an answer of .env's" "changes no answers: MAIA_MX_HOSTNAME" --import-db --yes MAIA_MX_HOSTNAME=mx.example.com
    refused "MAIA_OLD_DB_HOST without --import-db" "goes with --import-db" --yes MAIA_OLD_DB_HOST=x
    refused "--replace without --import-db" "--replace goes with --import-db" --replace --yes
    refused "--take-over without --import-db" "--take-over goes with --import-db" --take-over --yes
    refused "--keep-routes without --import-db" "--keep-routes goes with --import-db" --keep-routes --yes

    # What is no file of maia-export's. (A fresh folder for each: tar's own
    # protections are not relied on.)
    local bad=$work/bad case_
    rm -rf "$bad"
    mkdir -p "$bad/maia-export-x/sub" "$bad/other"
    printf 'format\t1\nhost\tx\nparts\tcron\n' >"$bad/maia-export-x/manifest"
    printf '$dsn = "DBI:mysql:maia:db1";\n' >"$bad/maia-export-x/maia.conf"
    ln -s /etc/passwd "$bad/maia-export-x/config.php"
    ( cd "$bad" && tar -czf link.tar.gz maia-export-x && rm maia-export-x/config.php && tar -czf two.tar.gz maia-export-x other
      tar -czf fine.tar.gz maia-export-x
      tar -czf up.tar.gz --transform 's,^maia-export-x/maia.conf,maia-export-x/../../maia.conf,' maia-export-x
      tar -czf slash.tar.gz -P --transform 's,^maia-export-x/maia.conf,/tmp/maia.conf,' maia-export-x
      printf 'format\t2\nhost\tx\nparts\tcron\n' >maia-export-x/manifest && tar -czf newer.tar.gz maia-export-x
      rm maia-export-x/manifest && tar -czf bare.tar.gz maia-export-x
      echo "not a tar file" >text.tar.gz ) 2>/dev/null
    new_host bad-one
    if import bad-one --import "$bad/fine.tar.gz" MAIA_MX_HOSTNAME=mail.example.com MAIA_BASE_URL=https://maia.example.com/; then ok "(the file these are made from is taken)"; else fail "the file these are made from"; cat "$work/bad-one/out"; fi
    for case_ in "link:holds something else" "two:holds something else" "up:holds something else" "slash:holds something else" \
            "newer:written by a newer maia-export" "bare:has no manifest" "text:cannot be unpacked" "none:there is no file or folder"; do
        new_host bad-one
        if ! import bad-one --import "$bad/${case_%%:*}.tar.gz" && grep -q "${case_#*:}" "$work/bad-one/out" && [ ! -e "$work/bad-one/opt" ]; then
            ok "refused: ${case_#*:} (${case_%%:*})"
        else
            fail "not refused as it should be: ${case_%%:*}"; tail -n 5 "$work/bad-one/out"
        fi
    done
    if ! ls -d "${TMPDIR:-/tmp}"/maia-setup-import.* "${TMPDIR:-/tmp}"/maia-export.* >/dev/null 2>&1; then ok "no temporary folders are left"; else fail "left in ${TMPDIR:-/tmp}:"; ls -d "${TMPDIR:-/tmp}"/maia-*; fi
}

mkdir -p "$work/tmp"
export TMPDIR=$work/tmp

# --- setup/import-postfix.awk on a mail server with everything odd in it,
# under every awk of this machine
note "setup/import-postfix.awk and import-cron.awk, under every awk on this machine"
pf=$work/postfix
mkdir -p "$pf/files/etc/postfix"
cat >"$pf/postconf-n" <<'X'
always_bcc = archive@example.org
canonical_maps = hash:/etc/postfix/canonical
config_directory = /etc/postfix
default_destination_concurrency_limit = 10
header_checks = pcre:$config_directory/header_checks
message_size_limit = 0
mydestination = $myhostname, localhost.$mydomain, localhost, lists.example.org
mydomain = example.org
myhostname = MX.$mydomain
mynetworks = 127.0.0.0/8, 10.0.0.0/24
relay_domains = $mydestination, hash:/etc/postfix/relay_domains, .branch.example.org,
    mysql:/etc/postfix/domains.cf
relayhost = [smart.example.net]:587
smtpd_client_restrictions = permit_mynetworks, check_client_access cidr:/etc/postfix/allowed, reject_rbl_client dnsbl.njabl.org, reject_rbl_client sbl-xbl.spamhaus.org, reject_rbl_client bl.spamcop.net
smtpd_recipient_restrictions = permit_sasl_authenticated, reject_unauth_destination, reject_rbl_client zen.spamhaus.org=127.0.0.[2..11], reject_rhsbl_sender dsn.rfc-ignorant.org, check_policy_service inet:127.0.0.1:10023
smtpd_sasl_auth_enable = yes
smtpd_tls_cert_file = /etc/ssl/mx.pem
smtpd_tls_key_file = /etc/ssl/mx.key
transport_maps = hash:/etc/postfix/transport
virtual_alias_maps = hash:/etc/postfix/virtual
X
cat >"$pf/master.cf" <<'X'
# a comment
smtp      inet  n       -       -       -       -       smtpd
submission inet n       -       -       -       -       smtpd
  -o smtpd_sasl_auth_enable=yes
smtp      unix  -       -       -       -       -       smtp
dovecot   unix  -       n       n       -       -       pipe
  flags=DRhu user=vmail argv=/usr/lib/dovecot/deliver
fast      unix  -       -       n       -       4       smtp
127.0.0.1:10025 inet n  -       n       -       -       smtpd
X
{ printf 'example.org x\nEXAMPLE.com x\nother.example.net x\nshop.example.org x\nlocal.example.edu x\n'; for i in $(seq 1 12); do echo "d$i.example.edu x"; done; } >"$pf/files/etc/postfix/relay_domains"
printf 'example.org\tsmtp:[mail.example.org]:2525\n.example.org fast:[branch.example.org]\nexample.com :mail.example.com\nboss@example.org smtp:[x.example.org]\nlists.example.org dovecot:\nlocal.example.edu smtp:[127.0.0.1]:26\n' >"$pf/files/etc/postfix/transport"
printf 'info@example.org jane@example.org\nvanity.example\tanything\n' >"$pf/files/etc/postfix/virtual"
for f in canonical header_checks allowed; do echo "x y" >"$pf/files/etc/postfix/$f"; done
printf 'on\t/etc/crontab\t45 8 * * 1 maia /x/send-quarantine-reminders.pl\non\t/etc/cron.daily/m\t/x/expire_quarantine_cache.pl\n' >"$work/jobs"
first=""
for a in gawk mawk "busybox awk" original-awk awk; do
    command -v "${a%% *}" >/dev/null 2>&1 || continue
    [ "$a" != "busybox awk" ] || busybox awk 'BEGIN { exit 0 }' 2>/dev/null || continue
    out=$(mktemp -d "$work/awk.XXXXXX")
    read -r -a run <<<"$a"
    "${run[@]}" -f "$root/setup/import-postfix.awk" -v base="$pf" -v out="$out" -v host=mx.example.org -v main_domain="" </dev/null
    mkdir "$out/jobs"
    "${run[@]}" -f "$root/setup/import-cron.awk" -v base="$root/opt-maia/cron/crontab" -v out="$out/jobs" -v host=h "$work/jobs"
    if [ -z "$first" ]; then first=$out first_awk=$a; continue; fi
    if diff -r "$first" "$out" >/dev/null; then ok "$a reads them as $first_awk does"; else fail "$a reads them differently: $(diff -r "$first" "$out" | head -n 6)"; fi
done
if [ "$(cut -f 1,2 "$first/answers" | tr '\t\n' '=|')" = 'MAIA_MX_HOSTNAME=mx.example.org|MAIA_MAIL_DOMAIN=example.org|MAIA_DELIVER_HOST=mail.example.org|MAIA_DELIVER_PORT=2525|MAIA_MX_RBLS=zen.spamhaus.org bl.spamcop.net|' ]; then
    ok "the answers: the name, the first domain and its server and port, the blocklists that are still there; no size limit from 0"
else
    fail "the answers: $(cat "$first/answers")"
fi
if [ "$(head -n 7 "$first/domains" | cut -f 1,2 | tr '\t\n' ' |')" = 'lists.example.org here|example.org smtp:[mail.example.org]:2525|example.com smtp:mail.example.com|other.example.net smtp:[smart.example.net]:587|shop.example.org smtp:[branch.example.org]|local.example.edu here|d1.example.edu smtp:[smart.example.net]:587|' ] \
        && grep -q '^vanity.example		' "$first/domains"; then
    ok "the domains and routes: from maps, a pattern for a branch, a transport of the site's own, the relay host, and what stayed on that host"
else
    fail "the domains: $(cat "$first/domains")"
fi
missing=""
for text in 'dnsbl.njabl.org: left out. It is closed' 'sbl-xbl.spamhaus.org is part of' 'Whole branches of names (.branch.example.org)' 'single addresses (boss@example.org)' \
        'mynetworks: 10.0.0.0/24 could send' 'Logins for sending mail (submission)' 'greylisting, by its name or port' 'copy /etc/ssl/mx.pem and /etc/ssl/mx.key' \
        'relay_domains asks a database (mysql:/etc/postfix/domains.cf): its domains are not in the export' 'always_bcc, check_client_access' '+    default_destination_concurrency_limit = 10' '... and 7 more'; do
    tr '\n' ' ' <"$first/text" | tr -s ' ' | grep -q -F -- "$(printf '%s' "$text" | tr -s ' ')" || missing="$missing|$text"
done
if [ -z "$missing" ]; then ok "the list says what became of the rest"; else fail "the list lacks: $missing"; cat "$first/text"; fi
if grep -q '^#virtual_alias_maps = texthash:$config_directory/maia-virtual, texthash:/etc/maia/mx/imported/mx.example.org/virtual$' "$first/settings" \
        && grep -q '^#header_checks = regexp:/etc/maia/mx/imported/mx.example.org/header_checks$' "$first/settings" && grep -q '^45 8 \* \* 1  maia-cron-run' "$first/jobs/crontab"; then
    ok "settings for main.local.cf, and the reminders' time"
else
    fail "settings for main.local.cf:"; cat "$first/settings"
fi
if [ "$#" -gt 0 ]; then
    for one in "$@"; do read -r -a shell <<<"$one"; checks; done
else
    for one in dash bash "busybox sh"; do
        command -v "${one%% *}" >/dev/null 2>&1 || continue
        read -r -a shell <<<"$one"
        checks
    done
fi

echo
if [ "$failures" -eq 0 ]; then echo "all checks passed"; else echo "$failures checks failed"; exit 1; fi
