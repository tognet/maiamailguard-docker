#!/bin/sh
# Entrypoint for maia-valkey (compose.rspamd.yaml): Valkey, the key-value store
# rspamd keeps its Bayes data, history and other state in. On the containers'
# private network only; it publishes no port and asks no password.
#
# Its data is kept in /var/lib/valkey (a volume), written to disk as it
# changes (append-only file), so that what rspamd has learned survives a
# restart. It uses at most MAIA_VALKEY_MAXMEMORY (400mb by default; keep it
# below the container's MAIA_VALKEY_MEMORY): when that is full, keys rspamd set
# to expire, old Bayes tokens among them, go first, and nothing else.
#
# Anything given to the container other than "valkey" is run as a command.
set -eu

. /usr/local/lib/maia/common.sh

log() { echo "maia-valkey: $*" >&2; }

if [ -n "${TZ:-}" ] && [ -f "/usr/share/zoneinfo/$TZ" ]; then
    ln -sfn "/usr/share/zoneinfo/$TZ" /etc/localtime
    echo "$TZ" >/etc/timezone
fi

maxmemory=${MAIA_VALKEY_MAXMEMORY:-400mb}
if ! printf '%s' "$maxmemory" | grep -Eqx '[0-9]+(kb|mb|gb)?'; then
    log "MAIA_VALKEY_MAXMEMORY must be a size such as 400mb or 2gb (got '$maxmemory')"
    exit 1
fi

conf=/run/maia-valkey/valkey.conf
install -d -o root -g valkey -m 0750 /run/maia-valkey
cat >"$conf" <<CONF
# Written by maia-valkey at its start.
bind * -::*
protected-mode no
port 6379
daemonize no
logfile ""
dir /var/lib/valkey
appendonly yes
appendfsync everysec
maxmemory $maxmemory
maxmemory-policy volatile-ttl
CONF
chgrp valkey "$conf"
chmod 0640 "$conf"
install -d -o valkey -g valkey -m 0750 /var/lib/valkey
chown -R valkey:valkey /var/lib/valkey
log "Valkey for rspamd, at most $maxmemory"

if [ "${1:-valkey}" != valkey ]; then
    exec "$@"
fi
exec setpriv --reuid=valkey --regid=valkey --init-groups valkey-server "$conf"
