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

# Your own files: /opt/maia/scan and /opt/maia/spamassassin on the host. What
# is missing there is put there now; what is there is used.
maia_populate scan maiad.local.conf

# maia.conf and SpamAssassin's Bayes settings (shared with maia-cron), then
# maiad.conf.
maia-write-conf --filter
maia-write-maiad-conf

maia_spamassassin_local

if [ "${1:-scan}" != "scan" ]; then
    exec "$@"
fi
exec maia-scan-run
