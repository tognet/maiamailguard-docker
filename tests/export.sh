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
# Postfix's postconf, for the main.cf of the folder that stands for a host
cat >"$stub/postconf" <<'X'
#!/bin/sh
main=$(ls "$MAIA_EXPORT_ROOT"/usr/local/etc/postfix/main.cf "$MAIA_EXPORT_ROOT"/etc/postfix/main.cf 2>/dev/null | head -n 1)
[ -n "$main" ] || exit 1
case "$1 ${2:-}" in
    "-h config_directory") printf '%s\n' "${main#"$MAIA_EXPORT_ROOT"}" | sed 's,/main.cf$,,' ;;
    "-h mail_version") echo 2.7.1 ;;
    "-h "*) sed -n "s/^$2 = //p" "$main" ;;
    "-n ") cat "$main" ;;
esac
X
chmod +x "$stub/postconf"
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
