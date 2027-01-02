#!/bin/bash
# Entrypoint for the Maia inbound mail server (Postfix).
#   mx            (default) write the configuration, then run Postfix
#   anything else run that command after writing the configuration, e.g.
#                 docker compose exec maia-mx postqueue -p   needs no entrypoint,
#                 docker compose run --rm maia-mx postconf -n   goes through it
set -euo pipefail

if [ -n "${TZ:-}" ] && [ -f "/usr/share/zoneinfo/$TZ" ]; then
    ln -sfn "/usr/share/zoneinfo/$TZ" /etc/localtime
    echo "$TZ" >/etc/timezone
fi

# The queue and Postfix's own data (the recipient cache) live in volumes.
install -d -o postfix -g postfix -m 0700 /var/lib/postfix
chown postfix:postfix /var/lib/postfix

# Your own files: /opt/maia/mx on the host. What is missing there is put there
# now; maia-mx-configure applies what is there.
. /usr/local/lib/maia/common.sh
maia_kernel_check
maia_populate mx main.local.cf
maia_populate mx master.local.cf

# Resolvers of your own (MAIA_DNS_RESOLVERS): on FreeBSD the mail server asks
# them through a forwarder in this container, which still finds the other
# containers through Podman (maia-mx-dns). On Linux, Docker does both itself
# for the "dns:" maia-setup writes into compose.dns.yaml.
if [ "$MAIA_OS" = FreeBSD ] && [ -n "${MAIA_DNS_RESOLVERS:-}" ]; then
    maia-mx-dns
fi

maia-mx-configure

if [ "${1:-mx}" != "mx" ]; then
    exec "$@"
fi

# On FreeBSD, Postfix logs into a pipe whose every line goes to the container
# log (MAIA_POSTFIX_MAILLOG); on Linux it writes to /dev/stdout itself.
MAIA_LOG_PIPE=$MAIA_POSTFIX_MAILLOG maia_container_log_pipe

# Creates whatever is missing in an empty queue volume and checks the rest.
postfix check
# A container that was killed leaves its lock behind.
rm -f /var/spool/postfix/pid/master.pid

# Each domain's Transport, as Postfix will read it: one it cannot use leaves
# that domain's mail undeliverable. Said in the log; Postfix starts meanwhile.
maia-mx-transports &
exec postfix start-fg
