#!/bin/bash
# Entrypoint for the Maia mail filter container.
#   scan          (default) write the configuration, then run clamd, freshclam
#                 and maiad under maia-scan-run
#   anything else run that command after writing the configuration
set -e

. /usr/local/lib/maia/common.sh
maia_kernel_check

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
# Signatures that another clamav account left in the volume become this
# one's, so that freshclam can replace them: the images had Debian's ClamAV
# before, whose account had another number than the one they make now.
find /var/lib/clamav -xdev ! -user clamav -exec chown -h clamav:clamav {} +

# clamd.conf has clamd keep one copy of the signatures in memory while it
# loads new ones; MAIA_CLAMAV_CONCURRENT_RELOAD=1 lets it keep two.
case "${MAIA_CLAMAV_CONCURRENT_RELOAD:-0}" in
    1) concurrent_reload=yes ;;
    0) concurrent_reload=no ;;
    *) echo "maia: MAIA_CLAMAV_CONCURRENT_RELOAD must be 0 or 1" >&2; exit 1 ;;
esac
maia_sed_i "s/^ConcurrentDatabaseReload .*/ConcurrentDatabaseReload $concurrent_reload/" "$MAIA_CLAMAV_ETC/clamd.conf"

# Your own files: /opt/maia/scan and /opt/maia/spamassassin on the host. What
# is missing there is put there now; what is there is used.
maia_populate scan maiad.local.conf

# The key for mail stored encrypted (MAIA_KEY_FILE), as maiad's own copy.
maia_install_key maia

# maia.conf and SpamAssassin's Bayes settings (shared with maia-cron), then
# maiad.conf.
maia-write-conf --filter
maia-write-maiad-conf

maia_spamassassin_files
# SpamAssassin update channels of your own (maia-sa-update): KAM's, ready to
# be turned on by taking .example off its name.
maia_populate spamassassin channel.d/KAM_channel.conf.example

if [ "${1:-scan}" != "scan" ]; then
    exec "$@"
fi
# Whether the DNS blocklists answer the resolvers SpamAssassin asks: said in
# the log, and never a reason not to start.
maia-scan-dns-check || true
exec maia-scan-run
