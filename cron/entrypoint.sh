#!/bin/sh
# Entrypoint for the Maia maintenance container.
#   cron          (default) write the configuration, install the crontab, run cron
#   anything else run that command after writing the configuration, e.g.
#                 docker compose run --rm maia-cron maia-cron-run stats-snapshot.pl
set -e

. /usr/local/lib/maia/common.sh
maia_kernel_check

# The settings as .env gave them, before the steps below fill in defaults:
# maia-share publishes these (and this host's parts and address in the list
# of hosts), and the nightly job finds the database with them
# (docs/several-hosts.md, "Adding a host"). For root only.
install -d -m 0700 /run/maia-share
( umask 077; perl -e 'print map { "$_\0$ENV{$_}\0" } grep { /^(?:MAIA_\w+|TZ|COMPOSE_PROFILES)\z/ } sort keys %ENV' >/run/maia-share/env )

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

# The key for mail stored encrypted (MAIA_KEY_FILE), as the maia user's own
# copy: process-quarantine.pl reads the mail it learns from.
maia_install_key maia

# maia.conf, and SpamAssassin's Bayes settings (the Maia database by default).
maia-write-conf

# Mail templates: Maia's own, with yours on top.
maia-install-templates

maia_spamassassin_files

if [ "${1:-cron}" != "cron" ]; then
    exec "$@"
fi

# SpamAssassin's sender reputation (TxRep) lives in a table that upstream's
# schema does not have. A database that was set up before gets it now. Without
# a database to reach, that waits for the next start.
# The same run points the web interface at the key for mail stored encrypted
# (MAIA_KEY_FILE), or at none when it is unset again.
if [ "${MAIA_TXREP_SQL:-1}" != 0 ] || [ -n "${MAIA_KEY_FILE:-}" ]; then
    MAIA_DB_WAIT=30 maia-db-init --txrep \
        || echo "maia: could not reach the database to look for the txrep table and the key file setting (above)" >&2
fi
# The settings and files the other hosts share (maia-setup --share switched
# it on, with /opt/maia/keys/maia-share.conf): published now, if they
# changed, and each night at 03:17. Without that file this does nothing.
if [ -f /etc/maia/keys/maia-share.conf ]; then
    maia-share publish --if-enabled \
        || echo "maia: could not publish the settings the other hosts share (above); maia-cron tries again tonight" >&2
fi
{
    echo "# Written at container start by maia-cron: the settings other hosts share"
    echo "# (maia-setup --share). Does nothing while sharing is off."
    echo "SHELL=/bin/sh"
    echo "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    echo "17 3 * * * root . /usr/local/lib/maia/platform.sh; log=\$(maia_container_log_target); maia-share publish --if-enabled >\"\${log:-/dev/null}\" 2>&1"
} >/etc/cron.d/maia-share
chmod 0644 /etc/cron.d/maia-share

# Senders not seen for this many days are dropped from it, once a week.
# SpamAssassin itself never removes any. This job is the image's own, beside
# your schedule, so that it is there whatever your crontab holds.
txrep_days=${MAIA_TXREP_EXPIRE_DAYS:-120}
case "$txrep_days" in
    "" | *[!0-9]*)
        echo "maia: MAIA_TXREP_EXPIRE_DAYS must be a whole number of days (0: never)" >&2
        exit 1 ;;
esac
rm -f /etc/cron.d/maia-txrep
if [ "${MAIA_TXREP_SQL:-1}" != 0 ] && [ "$txrep_days" -gt 0 ]; then
    {
        echo "# Written at container start by maia-cron (MAIA_TXREP_EXPIRE_DAYS)."
        echo "SHELL=/bin/sh"
        echo "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
        echo "37 4 * * sun root maia-cron-run maia-txrep-expire.pl $txrep_days"
    } >/etc/cron.d/maia-txrep
    chmod 0644 /etc/cron.d/maia-txrep
    echo "maia: senders not seen for $txrep_days days leave SpamAssassin's reputation table on Sundays at 04:37 (MAIA_TXREP_EXPIRE_DAYS)" >&2
fi

# On FreeBSD, where PID 1 is not this container's, the pipe maia-cron-run
# and the nightly maia-share write to, so their output reaches the container
# log (nothing on Linux). Opened before "schedule from" is logged, so that
# once that line is there, so is the pipe.
maia_container_log_pipe

crontab_file=$(maia_local cron crontab crontab)
if [ -z "$crontab_file" ]; then
    crontab_file=/usr/share/maia/local/cron/crontab
fi
echo "maia: schedule from $(maia_host_path "$crontab_file")" >&2
if ! crontab -u root "$crontab_file"; then
    echo "maia: $(maia_host_path "$crontab_file") is not a schedule cron accepts (see above)" >&2
    exit 1
fi

# shellcheck disable=SC2086 # -f on Linux, -n on FreeBSD
exec cron $MAIA_CRON_FOREGROUND
