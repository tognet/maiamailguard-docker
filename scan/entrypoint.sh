#!/bin/bash
# Entrypoint for the Maia mail filter container.
#   scan          (default) write the configuration, then run clamd, freshclam
#                 and maiad under maia-scan-run
#   anything else run that command after writing the configuration
set -e

. /usr/local/lib/maia/common.sh

maia_file_env MAIA_DB_PASSWORD
maia_db_env

if [ -n "${TZ:-}" ] && [ -f "/usr/share/zoneinfo/$TZ" ]; then
    ln -sfn "/usr/share/zoneinfo/$TZ" /etc/localtime
    echo "$TZ" >/etc/timezone
fi

# Directories maiad and clamd use. /var/lib/maia/tmp is where maiad unpacks
# each message; clamd reads the files there through the clamav group (as in
# upstream's installer).
install -d -o maia -g maia -m 0755 /run/maia /run/lock/maia /var/log/maia /var/lib/maia/.spamassassin /var/lib/maia/.razor
install -d -o maia -g clamav -m 2775 /var/lib/maia/tmp
install -d -o clamav -g clamav -m 0755 /run/clamav /var/lib/clamav
chown clamav:clamav /var/lib/clamav

# maia.conf and SpamAssassin's Bayes settings (shared with maia-cron), then
# maiad.conf.
maia-write-conf --filter
maia-write-maiad-conf

# Your own SpamAssassin settings, if mounted; they are read after the generated
# Bayes settings, so their lines win.
if [ -f /etc/maia/spamassassin-local.cf ]; then
    install -o root -g maia -m 0640 /etc/maia/spamassassin-local.cf /etc/spamassassin/local.cf
    echo "maia: using your spamassassin-local.cf" >&2
fi

if [ "${1:-scan}" != "scan" ]; then
    exec "$@"
fi
exec maia-scan-run
