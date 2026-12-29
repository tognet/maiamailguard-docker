#!/bin/sh
# tests/old-hosts.sh RELEASE [FOLDER]
#
# maia-export on real hosts of about 2010: Debian lenny (2009), squeeze (2011)
# or wheezy (2013), from Debian's own images of its retired releases, with the
# shell, tools, Perl, Postfix, MySQL and PostgreSQL of that time. Then
# maia-setup --import, on this machine, of what it wrote. FOLDER keeps the
# release's packages between runs. Needs Docker and the network; the packages
# come from archive.debian.org.
#
# lenny has no Docker image that a kernel of today cannot run: these need the
# "vsyscall" page, which the runners of GitHub's have.
set -u
fail() { echo "FAIL - $*"; failures=$((failures + 1)); }
ok() { echo "ok   - $*"; }
failures=0

if [ "${1:-}" != --inside ]; then
    release=${1:?lenny, squeeze or wheezy}
    root=$(cd "$(dirname "$0")/.." && pwd)
    work=$(mktemp -d)
    debs=${2:-$work/debs}
    mkdir -p "$debs" "$work/files"
    debs=$(cd "$debs" && pwd)
    name=maia-old-$release
    trap 'docker rm -f "$name" >/dev/null 2>&1; rm -rf "$work"' 0
    echo "=== [$release] an old host with everything"
    n=0
    until docker pull -q "debian/eol:$release" >/dev/null; do
        n=$((n + 1))
        [ "$n" -lt 4 ] || { fail "the image debian/eol:$release"; exit 1; }
        sleep $((n * 10))
    done
    docker run -d --name "$name" --hostname mail.example.org -v "$root:/repo:ro" -v "$debs:/debs" -v "$work/files:/files" \
        "debian/eol:$release" sleep 7200 >/dev/null || { fail "the container"; exit 1; }
    docker exec "$name" sh /repo/tests/old-hosts.sh --inside "$release" || failures=$((failures + 1))
    docker exec "$name" sh -c "chown -R $(id -u):$(id -g) /files /debs"

    echo "=== [$release] maia-setup --import of its files"
    for db in mysql pgsql; do
        new=$work/new-$db
        mkdir -p "$new"
        cp "$root/compose.yaml" "$new/"
        file=$(ls "$work/files/$db"/maia-export-mail.example.org-*.tar.gz 2>/dev/null)
        if [ -n "$file" ] && MAIA_SETUP_UID=1000 "$root/maia-setup" --yes --no-up --dir "$new" MAIA_DIR="$new/opt" --import "$file" \
                COMPOSE_PROFILES=mx,scan,web,cron >"$new/out" 2>&1 </dev/null \
                && grep -q '^MAIA_DB_HOST=mail.example.org$' "$new/opt/.env" && grep -q "^MAIA_DB_TYPE=$db\$" "$new/opt/.env" \
                && grep -q "^MAIA_DB_USER=amavis\$" "$new/opt/.env" && [ -f "$new/opt/keys/blowfish.key" ] && [ ! -e "$new/opt/import/mail.example.org/database.sql.gz" ]; then
            ok "maia-setup --import takes the $release host's file ($db)"
        else
            fail "maia-setup --import of the $release host's file ($db):"
            tail -n 30 "$new/out"
        fi
    done
    echo
    if [ "$failures" = 0 ]; then echo "all checks passed"; exit 0; fi
    echo "failed"
    exit 1
fi

# --------------------------------------------------------------------------
# Inside the old host
# --------------------------------------------------------------------------
release=$2
export DEBIAN_FRONTEND=noninteractive LC_ALL=C
case "$release" in
    lenny) my=mysql-server-5.0 pg=postgresql-8.3 pgv=8.3 ;;
    squeeze) my=mysql-server-5.1 pg=postgresql-8.4 pgv=8.4 ;;
    wheezy) my=mysql-server-5.5 pg=postgresql-9.1 pgv=9.1 ;;
esac
echo "Debian $(cat /etc/debian_version), $(perl -e 'printf "Perl %vd", $^V'), /bin/sh is $(ls -l /bin/sh | sed 's/.*-> //')"
cp /debs/*.deb /var/cache/apt/archives/ 2>/dev/null
n=0
until apt-get -o Acquire::Check-Valid-Until=false update >/tmp/apt.log 2>&1 \
        && apt-get install -y --force-yes --no-install-recommends "$my" "$pg" postfix cron net-tools >>/tmp/apt.log 2>&1; do
    n=$((n + 1))
    [ "$n" -lt 4 ] || { tail -n 20 /tmp/apt.log; fail "the packages"; exit 1; }
    sleep $((n * 10))
done
cp /var/cache/apt/archives/*.deb /debs/ 2>/dev/null

# --- the databases: a small one of Maia's in each, with bytes that are no text
/etc/init.d/mysql restart >/tmp/mysql.log 2>&1 || /etc/init.d/mysql start >>/tmp/mysql.log 2>&1
n=0; until mysqladmin ping >/dev/null 2>&1 || [ $n -ge 60 ]; do sleep 1; n=$((n + 1)); done
mysql -uroot <<'SQL' || { cat /tmp/mysql.log; fail "MySQL"; exit 1; }
CREATE DATABASE maia;
GRANT ALL ON maia.* TO 'amavis'@'localhost' IDENTIFIED BY 'it\'s "old"';
SET PASSWORD FOR 'amavis'@'localhost' = OLD_PASSWORD('it\'s "old"');
USE maia;
CREATE TABLE schema_info (version INT NOT NULL DEFAULT 0);
INSERT INTO schema_info VALUES (9);
CREATE TABLE maia_mail (id INT NOT NULL AUTO_INCREMENT PRIMARY KEY, subject VARCHAR(255), contents LONGBLOB);
INSERT INTO maia_mail (subject, contents) VALUES (UNHEX('636166C3A9'), UNHEX('00FF10800A27225C'));
SQL
conf=/etc/postgresql/$pgv/main
[ -d "$conf" ] || pg_createcluster "$pgv" main
{ /etc/init.d/postgresql restart || /etc/init.d/postgresql-"$pgv" restart; } >/tmp/pg.log 2>&1
n=0; until su postgres -c "psql -c 'SELECT 1'" >/dev/null 2>&1 || [ $n -ge 60 ]; do sleep 1; n=$((n + 1)); done
cat >/tmp/pg.sql <<'SQL'
CREATE USER amavis PASSWORD 'it''s "old"';
CREATE DATABASE maia OWNER amavis;
\c maia
CREATE TABLE schema_info (version INT NOT NULL DEFAULT 0);
INSERT INTO schema_info VALUES (9);
CREATE TABLE maia_mail (id serial PRIMARY KEY, subject VARCHAR(255), contents bytea);
INSERT INTO maia_mail (subject, contents) VALUES ('cafe', decode('00ff10800a27225c', 'hex'));
ALTER TABLE schema_info OWNER TO amavis;
ALTER TABLE maia_mail OWNER TO amavis;
SQL
chmod 644 /tmp/pg.sql
su postgres -c "psql -q -f /tmp/pg.sql" || { cat /tmp/pg.log; fail "PostgreSQL"; exit 1; }

# --- Maia's files, and programs under the names of those that would run
sh /repo/tests/old-host.sh / debian-all
chmod 600 /var/spool/cron/crontabs/amavis
postconf -e 'transport_maps = hash:/etc/postfix/transport' 'relay_domains = example.org' 'myhostname = mail.example.org'
/etc/init.d/postfix start >/dev/null 2>&1
bash -c 'exec -a "amavisd (master)" sleep 7200' &
bash -c 'exec -a "/usr/sbin/apache2 -k start" sleep 7200' &
sleep 1

for db in mysql pgsql; do
    mkdir -p "/files/$db"
    if [ "$db" = pgsql ]; then
        sed -i 's/DBI:mysql:maia:localhost/DBI:Pg:dbname=maia;host=localhost/' /etc/maia.conf /etc/amavisd.conf
        sed -i 's,mysql://,pgsql://,' /var/www/maia/config.php
    fi
    find / -xdev -type f -not -path '/proc/*' -not -path '/var/lib/*' -not -path '/var/log/*' -not -path '/var/spool/postfix/*' -not -path '/tmp/*' \
        -not -path '/files/*' -not -path '/var/run/*' -not -path '/sys/*' | sort | xargs cksum >/tmp/before 2>/dev/null
    if ( cd /files/$db && sh /repo/maia-export --yes --dump ) >/tmp/said 2>&1 && file=$(ls /files/$db/maia-export-mail.example.org-*.tar.gz); then
        ok "maia-export runs on Debian $release with $db"
    else
        fail "maia-export on Debian $release with $db:"; cat /tmp/said; continue
    fi
    find / -xdev -type f -not -path '/proc/*' -not -path '/var/lib/*' -not -path '/var/log/*' -not -path '/var/spool/postfix/*' -not -path '/tmp/*' \
        -not -path '/files/*' -not -path '/var/run/*' -not -path '/sys/*' | sort | xargs cksum >/tmp/after 2>/dev/null
    if cmp -s /tmp/before /tmp/after; then ok "it changes nothing on the host"; else fail "it changed files:"; diff /tmp/before /tmp/after | head -n 10; fi
    rm -rf /tmp/un; mkdir /tmp/un; tar -xzf "$file" -C /tmp/un; in=/tmp/un/maia-export-mail.example.org
    value() { sed -n "s/^$1	//p" "$in/$2"; }
    if [ "$(value parts manifest)" = scan,mx,web,cron,database ] && [ -f $in/postfix/files/etc/postfix/transport ] && [ -f $in/templates/digest.tpl ] \
            && [ -f $in/blowfish.key ] && [ "$(grep -c "^on" $in/cron)" = 4 ] && grep '^myhostname = mail.example.org' $in/postfix/postconf-n >/dev/null; then
        ok "all five parts are found, with their files"
    else
        fail "the parts:"; cat /tmp/said; cat $in/manifest
    fi
    if [ "$(value type database)" = $db ] && [ "$(value schema database)" = 9 ] && [ "$(value mails database)" = 1 ] && [ -n "$(value version database)" ] \
            && [ -n "$(value size_mb database)" ] && [ -n "$(value listens database)" ]; then
        ok "the database answers: $(value version database | cut -c1-40), listening on $(value listens database)"
    else
        fail "the database's facts:"; grep -v '^password' $in/database; cat /tmp/said
    fi
    if [ $db = mysql ]; then
        if [ $release = wheezy ]; then
            [ "$(value old_password database)" != yes ] || ok "a password hash of MySQL 4.0's kind is noticed (MySQL 5.5 does not say as a rule)"
        elif [ "$(value old_password database)" = yes ] && grep "in the form of MySQL 4.0" $in/database-access.txt >/dev/null; then ok "a password hash of MySQL 4.0's kind is noticed"; else fail "the old password hash"; grep -v '^password' $in/database; fi
        gzip -dc $in/database.sql.gz >/tmp/dump
        # (a text as it is, or in hexadecimal as well)
        if grep -i '0x00FF10800A27225C' /tmp/dump >/dev/null && { grep "caf$(printf '\303\251')" /tmp/dump || grep -i 0x636166C3A9 /tmp/dump; } >/dev/null; then
            ok "the dump has every byte"
        else
            fail "the dump:"; grep INSERT /tmp/dump | od -c | head -n 30
        fi
    else
        gzip -dc $in/database.sql.gz >/tmp/dump
        if grep '^COPY.*maia_mail ' /tmp/dump >/dev/null && grep '377\|ff10800a27225c' /tmp/dump >/dev/null; then ok "the dump has every byte"; else fail "the dump:"; tail -n 40 /tmp/dump; fi
    fi
    if [ -f $in/database-access.txt ] && ! grep '"old"' /tmp/said $in/database-access.txt >/dev/null; then ok "it says what would let the new host in, without the password"; else fail "the way in:"; cat /tmp/said; fi
    [ $db = pgsql ] || { echo "--- what it said"; cat /tmp/said; echo "---"; }
done
[ "$failures" = 0 ]
