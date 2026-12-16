#!/bin/sh
# Entrypoint for the Maia Mailguard web interface: runs Apache in the foreground.
set -e

# Anything that is not an Apache option is run as a command, e.g.
#   docker run --rm maia-web cat /usr/share/maia/schema/maia-mysql.sql
if [ "$#" -gt 0 ] && [ "${1#-}" = "$1" ]; then
    exec "$@"
fi

. /usr/local/lib/maia/common.sh
maia_kernel_check

maia_file_env MAIA_DB_PASSWORD
maia_db_env
maia_smtp_env

# Your own files: /opt/maia/web and /opt/maia/templates on the host. What is
# missing there is put there now; what is there is used.
maia_populate web config.local.php
maia_populate web php.ini

# config.local.php. PHP reads a copy made here, so the file can be root-only
# on the host, and a mistake in it stops the container now, with a message,
# where it would otherwise break every page.
config_copy=/var/lib/maia/config.local.php
rm -f "$config_copy"
config_local=$(maia_local web config.local.php config.local.php)
if [ -n "$config_local" ]; then
    if ! problem=$(php -l "$config_local" 2>&1); then
        printf '%s\n' "$problem" >&2
        echo "maia: $(maia_host_path "$config_local") is not valid PHP (see above); the web interface is not started" >&2
        exit 1
    fi
    install -o root -g "$MAIA_WEB_USER" -m 0640 "$config_local" "$config_copy"
    # The starter file holds only the opening tag and // comments.
    if grep -q -v -E '^[[:space:]]*((//|#).*|<\?php)?[[:space:]]*$' "$config_local"; then
        echo "maia: using your settings for the web interface, $(maia_host_path "$config_local")" >&2
    fi
fi

# php.ini: PHP settings read after the image's own.
php_copy=/etc/php/maia-local.ini
: >"$php_copy"
php_local=$(maia_local web php.ini php.ini)
if [ -n "$php_local" ] && maia_has_settings "$php_local"; then
    if ! php -n -r 'exit(parse_ini_file($argv[1], false, INI_SCANNER_RAW) === false ? 1 : 0);' "$php_local"; then
        echo "maia: $(maia_host_path "$php_local") cannot be read as PHP settings (see above); the web interface is not started" >&2
        exit 1
    fi
    install -m 0644 "$php_local" "$php_copy"
    echo "maia: using your PHP settings, $(maia_host_path "$php_local")" >&2
    # The image's own auto_prepend_file loads the PEAR modules Maia needs
    # (web/php-maia-modules.ini); yours, read later, replaces it.
    if php -n -r 'exit(array_key_exists("auto_prepend_file", (array) parse_ini_file($argv[1], false, INI_SCANNER_RAW)) ? 0 : 1);' "$php_local"; then
        echo "maia: warning: $(maia_host_path "$php_local") sets auto_prepend_file, which the image uses to load the PEAR modules Maia needs. The file yours names must load /usr/share/maia/vendor/autoload.php itself, or no page of the web interface works." >&2
    fi
fi

# Mail templates: Maia's own, with yours on top.
maia-install-templates

# URL paths (MAIA_URL_PATH, MAIA_EXTRA_PATHS).
maia-web-paths apache >"$MAIA_APACHE_ETC/maia-paths.conf"
echo "maia: serving the web interface at: $(maia-web-paths list | tr '\n' ' ')" >&2

# Apache's user, run directory and PID file, under Debian's names: from
# Debian's envvars, or on FreeBSD from the image's envvars.d/maia.env, which
# apachectl reads too.
if [ "$MAIA_OS" = FreeBSD ]; then
    . "$MAIA_APACHE_ETC/envvars.d/maia.env"
else
    : "${APACHE_CONFDIR:=/etc/apache2}"
    . "$APACHE_CONFDIR/envvars"
fi

for dir in "$APACHE_RUN_DIR" "$APACHE_LOCK_DIR"; do
    mkdir -p "$dir"
    chown "$APACHE_RUN_USER:$APACHE_RUN_GROUP" "$dir"
done

# The key for mail stored encrypted (MAIA_KEY_FILE), as Apache's own copy:
# the web interface decrypts quarantined mail to show and release it.
maia_install_key "$APACHE_RUN_USER"
rm -f "$APACHE_PID_FILE"

# HTTPS on port 443, beside plain HTTP on port 80: with your certificate from
# /opt/maia/web, or one signed here. Without a certificate port 80 still works.
if maia-web-tls; then
    set -- -D MaiaHttps "$@"
fi

if [ "${MAIA_ADMIN_TOOLS:-0}" = "1" ]; then
    echo "maia: MAIA_ADMIN_TOOLS=1, admin/configtest.php is reachable" >&2
    set -- -D MaiaAdminTools "$@"
fi

exec "$MAIA_APACHE_BIN" -D FOREGROUND "$@"
