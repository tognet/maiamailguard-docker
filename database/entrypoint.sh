#!/bin/bash
# Entrypoint for the Maia database container: MariaDB, prepared for Maia.
#
# At every start, before the server accepts network connections:
#   1. an empty data volume gets a new MariaDB data directory
#   2. the "maia" database and account exist, with the password from
#      MAIA_DB_PASSWORD (changing the variable later changes the password)
#   3. maia-db-init looks at the database: empty, it loads upstream's schema
#      and the starting values; complete, it changes nothing; with only part
#      of Maia's tables, it explains and the container stops
# Then MariaDB starts for real. Arguments given to the container are passed on
# to mariadbd.
set -euo pipefail

. /usr/local/lib/maia/common.sh
maia_kernel_check

log() { echo "maia-database: $*" >&2; }

# Anything that is not a server option is run as a command.
if [ "$#" -gt 0 ] && [ "${1#-}" = "$1" ]; then
    exec "$@"
fi

maia_file_env MAIA_DB_PASSWORD
: "${MAIA_DB_NAME:=maia}" "${MAIA_DB_USER:=maia}"
if [ -z "${MAIA_DB_PASSWORD:-}" ]; then
    log "MAIA_DB_PASSWORD is not set. It is the password of the '$MAIA_DB_USER' database account,"
    log "the same value the other Maia containers are given."
    exit 1
fi
maia_db_password_check
for name in "$MAIA_DB_NAME" "$MAIA_DB_USER"; do
    case "$name" in
        "" | *[!A-Za-z0-9_]*)
            log "MAIA_DB_NAME and MAIA_DB_USER may only contain letters, digits and _ (got '$name')"
            exit 1
            ;;
    esac
done

if [ -n "${TZ:-}" ] && [ -f "/usr/share/zoneinfo/$TZ" ]; then
    ln -sfn "/usr/share/zoneinfo/$TZ" /etc/localtime
    echo "$TZ" >/etc/timezone
fi

datadir=/var/lib/mysql
socket=/run/mysqld/mysqld.sock
# While setting up, the server listens on this socket only: no network, and
# the health check (which uses the real socket) keeps saying "not yet".
setup_socket=/run/mysqld/maia-setup.sock

install -d -o mysql -g mysql -m 0755 /run/mysqld
chown mysql:mysql "$datadir"
rm -f "$socket" "$setup_socket"

# --- 1. data directory -------------------------------------------------------------
if [ ! -d "$datadir/mysql" ]; then
    if [ -n "$(ls -A "$datadir" 2>/dev/null | grep -v '^lost+found$' || true)" ]; then
        log "$datadir is not empty but holds no MariaDB data directory; not touching it."
        exit 1
    fi
    log "empty data volume: creating a new MariaDB data directory"
    # shellcheck disable=SC2086 # nothing on Linux, --basedir on FreeBSD
    if ! mariadb-install-db $MAIA_MARIADB_INSTALL_DB_OPTS --user=mysql --datadir="$datadir" --skip-test-db \
            --auth-root-authentication-method=socket >/tmp/maia-install-db.log 2>&1; then
        cat /tmp/maia-install-db.log >&2
        log "could not create the data directory"
        exit 1
    fi
    rm -f /tmp/maia-install-db.log
fi

# --- 2. and 3. set up, with the network off -------------------------------------------
mariadbd --user=mysql --datadir="$datadir" --skip-networking --socket="$setup_socket" \
    --pid-file=/run/mysqld/maia-setup.pid &
setup_pid=$!

stop_setup_server() {
    if kill -0 "$setup_pid" 2>/dev/null; then
        mariadb-admin --socket="$setup_socket" shutdown >/dev/null 2>&1 || kill -TERM "$setup_pid" 2>/dev/null || true
        wait "$setup_pid" 2>/dev/null || true
    fi
}
trap 'log "stopping"; stop_setup_server; exit 0' TERM INT

waited=0
until mariadb-admin --socket="$setup_socket" ping >/dev/null 2>&1; do
    if ! kill -0 "$setup_pid" 2>/dev/null; then
        log "MariaDB stopped while starting; its messages are above"
        exit 1
    fi
    waited=$((waited + 1))
    if [ "$waited" -ge "${MAIA_DB_START_TIMEOUT:-300}" ]; then
        log "MariaDB did not come up within ${MAIA_DB_START_TIMEOUT:-300} seconds"
        stop_setup_server
        exit 1
    fi
    sleep 1
done

# After an update of this image, MariaDB's own tables may need upgrading.
if mariadb-upgrade --socket="$setup_socket" --check-if-upgrade-is-needed >/dev/null 2>&1; then
    log "upgrading MariaDB's system tables for this server version"
    mariadb-upgrade --socket="$setup_socket" >/dev/null
fi

# The account, for connections from other containers ('%') and from inside
# this one ('localhost'). root has no password and works only from inside the
# container:  docker compose exec maia-database mariadb
sql_password=$(printf '%s' "$MAIA_DB_PASSWORD" | sed -e 's/\\/\\\\/g' -e "s/'/\\\\'/g")
mariadb --socket="$setup_socket" <<SQL
CREATE DATABASE IF NOT EXISTS \`$MAIA_DB_NAME\`;
DROP USER IF EXISTS ''@'localhost';
CREATE USER IF NOT EXISTS '$MAIA_DB_USER'@'%' IDENTIFIED BY '$sql_password';
CREATE USER IF NOT EXISTS '$MAIA_DB_USER'@'localhost' IDENTIFIED BY '$sql_password';
ALTER USER '$MAIA_DB_USER'@'%' IDENTIFIED BY '$sql_password';
ALTER USER '$MAIA_DB_USER'@'localhost' IDENTIFIED BY '$sql_password';
GRANT ALL PRIVILEGES ON \`$MAIA_DB_NAME\`.* TO '$MAIA_DB_USER'@'%';
GRANT ALL PRIVILEGES ON \`$MAIA_DB_NAME\`.* TO '$MAIA_DB_USER'@'localhost';
FLUSH PRIVILEGES;
SQL

setup_status=0
MAIA_DB_TYPE=mysql MAIA_DB_SOCKET="$setup_socket" MAIA_DB_NAME="$MAIA_DB_NAME" MAIA_DB_USER="$MAIA_DB_USER" \
    MAIA_DB_PASSWORD="$MAIA_DB_PASSWORD" maia-db-init || setup_status=$?

stop_setup_server
trap - TERM INT
rm -f "$setup_socket"

if [ "$setup_status" != 0 ]; then
    log "the database was not started because its first-time setup did not succeed (see above)"
    exit 1
fi

# --- MariaDB, for real ----------------------------------------------------------------
set --  --user=mysql --datadir="$datadir" --socket="$socket" "$@"
if [ -n "${MAIA_DB_MAX_PACKET:-}" ]; then
    set -- "$@" "--max-allowed-packet=$MAIA_DB_MAX_PACKET"
fi
log "starting MariaDB"
exec mariadbd "$@"
