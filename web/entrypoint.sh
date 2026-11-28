#!/bin/sh
# Entrypoint for the Maia Mailguard web interface: runs Apache in the foreground.
set -e

# Anything that is not an Apache option is run as a command, e.g.
#   docker run --rm maia-web cat /usr/share/maia/schema/maia-mysql.sql
if [ "$#" -gt 0 ] && [ "${1#-}" = "$1" ]; then
    exec "$@"
fi

. /usr/local/lib/maia/common.sh

maia_file_env MAIA_DB_PASSWORD
maia_db_env
maia_smtp_env

# Mail templates: Maia's own, plus any *.tpl from a folder mounted at
# /etc/maia/templates.
maia-install-templates

# URL paths (MAIA_URL_PATH, MAIA_EXTRA_PATHS).
maia-web-paths apache >/etc/apache2/maia-paths.conf
echo "maia: serving the web interface at: $(maia-web-paths list | tr '\n' ' ')" >&2

: "${APACHE_CONFDIR:=/etc/apache2}"
. "$APACHE_CONFDIR/envvars"

for dir in "$APACHE_RUN_DIR" "$APACHE_LOCK_DIR"; do
    mkdir -p "$dir"
    chown "$APACHE_RUN_USER:$APACHE_RUN_GROUP" "$dir"
done
rm -f "$APACHE_PID_FILE"

if [ "${MAIA_ADMIN_TOOLS:-0}" = "1" ]; then
    echo "maia: MAIA_ADMIN_TOOLS=1, admin/configtest.php is reachable" >&2
    set -- -D MaiaAdminTools "$@"
fi

exec apache2 -D FOREGROUND "$@"
