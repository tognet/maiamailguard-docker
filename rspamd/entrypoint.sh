#!/bin/bash
# Entrypoint for maia-rspamd (compose.rspamd.yaml): rspamd, for a trial of it
# beside SpamAssassin. maiad in maia-scan asks it about each message and logs
# both opinions (MAIA_RSPAMD_URL), and process-quarantine.pl in maia-cron
# teaches its Bayes classifier what users confirm (MAIA_RSPAMD_CONTROLLER_URL).
# Nothing rspamd says decides what happens to a message.
#
# At every start it writes rspamd's settings for this setup into
# /etc/rspamd/local.d, from the environment:
#   worker-normal.inc      the scan worker on port 11333, for maiad
#   worker-controller.inc  the controller on port 11334, for process-quarantine.pl
#                          and the web interface, with MAIA_RSPAMD_PASSWORD
#   worker-proxy.inc       the milter proxy is off: no mail server talks to rspamd
#   redis.conf             Valkey, where the Bayes data and history are kept
#                          (MAIA_VALKEY_HOST, maia-valkey by default)
#   classifier-bayes.conf  Bayes learns by itself from very clear spam and ham
#                          (MAIA_RSPAMD_AUTOLEARN, on by default)
#   logging.inc            to the container log
#   options.inc            the DNS resolvers named in MAIA_DNS_RESOLVERS, if any
# Then your own files: every .conf and .inc in /etc/maia/rspamd (/opt/maia/rspamd
# on the host) goes to local.d as well, in place of one of the same name above;
# the log names each. rspamd checks the result (rspamadm configtest) before it
# starts, and the container stops if it finds an error.
#
# Anything given to the container other than "rspamd" is run as a command
# once the settings are written.
set -euo pipefail

. /usr/local/lib/maia/common.sh

log() { echo "maia-rspamd: $*" >&2; }

if [ -n "${TZ:-}" ] && [ -f "/usr/share/zoneinfo/$TZ" ]; then
    ln -sfn "/usr/share/zoneinfo/$TZ" /etc/localtime
    echo "$TZ" >/etc/timezone
fi

# --- the controller's password -------------------------------------------------------
maia_file_env MAIA_RSPAMD_PASSWORD
password=${MAIA_RSPAMD_PASSWORD:-}
if [ -z "$password" ]; then
    log "MAIA_RSPAMD_PASSWORD is not set. It is the password of rspamd's controller, which"
    log "process-quarantine.pl in maia-cron and rspamd's web interface use: set it in .env."
    exit 1
fi
if [ "${#password}" -lt 12 ]; then
    log "MAIA_RSPAMD_PASSWORD is shorter than 12 characters; use a longer one."
    exit 1
fi
case "$password" in
    *[![:print:]]* | *[[:space:]]*)
        log "MAIA_RSPAMD_PASSWORD may not contain spaces or control characters."
        exit 1
        ;;
esac
# rspamd keeps only a hash of it.
hash=$(rspamadm pw -p "$password" 2>/dev/null | tail -n 1)
case "$hash" in
    '$'*) ;;
    *) log "rspamadm pw gave no password hash: $hash"; exit 1 ;;
esac

# --- Valkey ----------------------------------------------------------------------------
valkey=${MAIA_VALKEY_HOST:-maia-valkey}
case "$valkey" in
    "" | *[!A-Za-z0-9.:-]* | *:*:*)
        log "MAIA_VALKEY_HOST must be a host name or IPv4 address, with :PORT if not 6379 (got '$valkey')"
        exit 1
        ;;
esac
# NAME or NAME:PORT; Valkey's own port when none is given
case "$valkey" in
    *:*) ;;
    *) valkey="$valkey:6379" ;;
esac

# --- DNS resolvers ---------------------------------------------------------------------
nameservers=""
for r in ${MAIA_DNS_RESOLVERS:-}; do
    case "$r" in
        127.* | ::1)
            log "MAIA_DNS_RESOLVERS: '$r' is a loopback address, which inside this container is the"
            log "container itself; give the resolver's address on the network"
            exit 1
            ;;
    esac
    if printf '%s' "$r" | grep -Eqx '[0-9]{1,3}(\.[0-9]{1,3}){3}'; then
        nameservers="$nameservers${nameservers:+, }\"$r:53\""
    elif printf '%s' "$r" | grep -Eqx '[0-9A-Fa-f:]+' && printf '%s' "$r" | grep -q ':.*:'; then
        nameservers="$nameservers${nameservers:+, }\"[$r]:53\""
    else
        log "MAIA_DNS_RESOLVERS: '$r' is not an IP address such as 192.0.2.53"
        exit 1
    fi
done

# --- autolearn -------------------------------------------------------------------------
case "${MAIA_RSPAMD_AUTOLEARN:-1}" in
    1) autolearn=true ;;
    0) autolearn=false ;;
    *) log "MAIA_RSPAMD_AUTOLEARN must be 0 or 1"; exit 1 ;;
esac

# --- rspamd's settings -----------------------------------------------------------------
local_d=/etc/rspamd/local.d
mkdir -p "$local_d"
# What an earlier start wrote, yours included, goes: each start writes all of it.
find "$local_d" -mindepth 1 -maxdepth 1 -name '*.conf' -delete
find "$local_d" -mindepth 1 -maxdepth 1 -name '*.inc' -delete
header="# Written by maia-rspamd at its start; your own files go in /opt/maia/rspamd."
write() { printf '%s\n' "$header" "$2" >"$local_d/$1"; chmod 0644 "$local_d/$1"; }

write worker-normal.inc 'bind_socket = "*:11333";'
write worker-controller.inc "bind_socket = \"*:11334\";
password = \"$hash\";
enable_password = \"$hash\";"
chmod 0640 "$local_d/worker-controller.inc"
chgrp _rspamd "$local_d/worker-controller.inc"
write worker-proxy.inc 'enabled = false;'
write redis.conf "servers = \"$valkey\";"
write classifier-bayes.conf "autolearn = $autolearn;"
write logging.inc 'type = "console";
color = false;'
if [ -n "$nameservers" ]; then
    write options.inc "dns {
    nameserver = [$nameservers];
}"
    log "rspamd asks these DNS resolvers itself: ${MAIA_DNS_RESOLVERS}"
fi

# Your own files, in place of ours of the same name.
own=${MAIA_ETC_DIR:-/etc/maia}/rspamd
if [ -d "$own" ]; then
    for f in "$own"/*.conf "$own"/*.inc; do
        [ -f "$f" ] || continue
        name=${f##*/}
        if [ -e "$local_d/$name" ]; then
            log "using your $(maia_host_path "$f") in place of the one written above"
        else
            log "using your $(maia_host_path "$f")"
        fi
        install -m 0644 "$f" "$local_d/$name"
    done
fi

install -d -o _rspamd -g _rspamd -m 0755 /run/rspamd /var/lib/rspamd /var/log/rspamd
chown -R _rspamd:_rspamd /var/lib/rspamd

if ! out=$(rspamadm configtest 2>&1); then
    printf '%s\n' "$out" | tail -n 20 >&2
    log "rspamd's settings have errors (above): not starting"
    exit 1
fi
log "rspamd for comparison only: Valkey at $valkey, autolearn $autolearn"

if [ "${1:-rspamd}" != rspamd ]; then
    exec "$@"
fi
exec rspamd -f -u _rspamd -g _rspamd
