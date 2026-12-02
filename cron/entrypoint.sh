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

# Your own files: /opt/maia/cron, /opt/maia/templates and
# /opt/maia/spamassassin on the host. What is missing there is put there now;
# what is there is used.
maia_populate cron maia.local.conf
maia_populate cron crontab

# maia.conf, and SpamAssassin's Bayes settings (the Maia database by default).
maia-write-conf

# Mail templates: Maia's own, with yours on top.
maia-install-templates

maia_spamassassin_local

if [ "${1:-cron}" != "cron" ]; then
    exec "$@"
fi

crontab_file=$(maia_local cron crontab crontab)
if [ -z "$crontab_file" ]; then
    crontab_file=/usr/share/maia/local/cron/crontab
fi
echo "maia: schedule from $(maia_host_path "$crontab_file")" >&2
if ! crontab -u root "$crontab_file"; then
    echo "maia: $(maia_host_path "$crontab_file") is not a schedule cron accepts (see above)" >&2
    exit 1
fi

exec cron -f
