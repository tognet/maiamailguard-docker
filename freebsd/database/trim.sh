#!/bin/sh
# Used while maia-database is built from Containerfile.freebsd: takes out of
# FreeBSD's MariaDB packages what Maia's database never uses. Debian's
# mariadb-server, which the Linux image has, leaves all of it out as well.
#
#   - the embedded server (a server inside a program, libmariadbd) and the
#     programs built on it;
#   - test programs and test plugins;
#   - Galera clustering (wsrep): its library, its scripts, and what only it
#     needs, boost and ICU among them. The server loads Galera only when
#     clustering is configured, which Maia never does;
#   - storage engines and key stores that need libraries of their own
#     (CONNECT: ODBC and XML; HashiCorp Vault: curl), and Spider and Sphinx;
#   - mariadb-backup, a hot-backup tool (Debian packages it apart);
#   - static libraries and headers, which only building software needs.
#
# What stays is checked: every program and library left finds the libraries
# it loads, and the server, mariadb-install-db, mariadb-upgrade and the
# client programs are in place.
set -eu
die() { echo "maia: $*" >&2; exit 1; }
cd /usr/local

before=$(du -Ask . | awk '{ print $1 }')

# The files, by where FreeBSD's packages put them.
files='
lib/mysql/libmariadbd.*
lib/mysql/libmysqld.*
bin/mariadb-embedded
bin/mysql_embedded
bin/mariadb-client-test
bin/mariadb-client-test-embedded
bin/mysql_client_test
bin/mysql_client_test_embedded
bin/mariadb-test-embedded
bin/mysqltest_embedded
bin/mariadb-test
bin/mysqltest
bin/test-connect-t
bin/galera_new_cluster
bin/wsrep_sst_*
lib/mysql/plugin/wsrep_info.so
bin/mariadb-backup
bin/mariabackup
bin/mbstream
lib/mysql/plugin/ha_connect.so
lib/mysql/plugin/ha_spider.so
lib/mysql/plugin/ha_sphinx.so
lib/mysql/plugin/hashicorp_key_management.so
lib/mysql/plugin/aws_key_management.so
lib/mysql/plugin/debug_key_management.so
lib/mysql/plugin/qa_auth_*.so
lib/mysql/plugin/test_*.so
lib/mysql/plugin/func_test.so
lib/mysql/plugin/ha_test_sql_discovery.so
lib/mysql/plugin/type_test.so
lib/mysql/plugin/plugin_name_*.so
lib/mysql/plugin/auth_0x0100.so
lib/mysql/plugin/daemon_example.ini
lib/mysql/*.a
include/mysql
'
for pattern in $files; do
    for f in $pattern; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        kb=$(du -Ask "$f" | awk '{ print $1 }')
        echo "$kb /usr/local/$f" | awk '{ printf "maia: removing %6.1f MB  %s\n", $1 / 1024, $2 }'
        rm -rf "$f"
    done
done

# Packages that only what went above needs. The server's package names them
# as its own dependencies, so pkg would keep them; -f takes them out alone,
# and pkg autoremove then takes what nothing else needs any more.
server=$(pkg query -g '%n' 'mariadb*-server' | head -n 1)
[ -n "$server" ] || die "no MariaDB server package"
for name in galera26 galera rsync unixODBC libxml2 curl; do
    pkg info -e "$name" || continue
    others=$(pkg query '%rn' "$name" | grep -v -x -F "$server" || true)
    if [ -n "$others" ]; then
        echo "maia: keeping $name: $(echo "$others" | tr '\n' ' ')needs it"
        continue
    fi
    echo "maia: removing the package $name ($(pkg query '%sb' "$name" | awk '{ printf "%.1f MB", $1 / 1048576 }'))"
    pkg delete -f -y "$name" >/dev/null
done
# Never a package of the base system: the base stage marks them as
# installed on purpose, and this makes sure.
# (A dry run that finds something to remove ends with status 1.)
plan=$(pkg autoremove -n) || true
if echo "$plan" | grep -q '^[[:space:]]*FreeBSD-'; then
    echo "$plan"
    die "pkg autoremove would remove packages of the base system"
fi
pkg autoremove -y | sed -n 's/^\t/maia: removing the package, which nothing needs any more: /p'

# Nothing left lacks a library it loads.
missing=$(find /bin /sbin /lib /libexec /usr/bin /usr/sbin /usr/lib /usr/libexec /usr/local \
        -type f \( -perm -100 -o -name '*.so*' \) -print0 \
    | xargs -0 ldd 2>/dev/null | awk '/:$/ { f = $0 } / not found/ { print f, $1 }')
[ -z "$missing" ] || { echo "$missing"; die "libraries not found (above)"; }
for p in mariadbd mariadb-install-db mariadb-upgrade mariadb mariadb-admin mariadb-dump my_print_defaults resolveip; do
    command -v "$p" >/dev/null || [ -x "/usr/local/libexec/$p" ] || die "$p is gone"
done

after=$(du -Ask . | awk '{ print $1 }')
echo "$before $after" | awk '{ printf "maia: /usr/local: %.0f MB before, %.0f MB after\n", $1 / 1024, $2 / 1024 }'
