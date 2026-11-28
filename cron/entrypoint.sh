#!/bin/sh
# Entrypoint for the Maia maintenance container.
#   cron          (default) write the configuration, install the crontab, run cron
#   anything else run that command after writing the configuration, e.g.
#                 docker compose run --rm maia-cron maia-cron-run stats-snapshot.pl
set -e

. /usr/local/lib/maia/common.sh

maia_file_env MAIA_DB_PASSWORD
maia_db_env
maia_smtp_env

# cron and the jobs it starts use the system time zone, not $TZ.
if [ -n "${TZ:-}" ] && [ -f "/usr/share/zoneinfo/$TZ" ]; then
    ln -sfn "/usr/share/zoneinfo/$TZ" /etc/localtime
    echo "$TZ" >/etc/timezone
fi

install -d -o maia -g maia -m 0755 /run/maia

# maia.conf, and SpamAssassin's Bayes settings (the Maia database by default).
maia-write-conf

# Mail templates: Maia's own, plus any *.tpl from a folder mounted at
# /etc/maia/templates.
maia-install-templates

# Your own SpamAssassin settings, if mounted. The file may be root-only on the
# host; the copy is readable by the maia user the scripts run as. SpamAssassin
# reads it after the generated Bayes settings, so its lines win.
if [ -f /etc/maia/spamassassin-local.cf ]; then
    install -o root -g maia -m 0640 /etc/maia/spamassassin-local.cf /etc/spamassassin/local.cf
    echo "maia: using your spamassassin-local.cf" >&2
fi

if [ "${1:-cron}" != "cron" ]; then
    exec "$@"
fi

crontab_file=/usr/share/maia/crontab.default
if [ -f /etc/maia/crontab ]; then
    crontab_file=/etc/maia/crontab
fi
echo "maia: installing $crontab_file" >&2
crontab -u root "$crontab_file"

exec cron -f
