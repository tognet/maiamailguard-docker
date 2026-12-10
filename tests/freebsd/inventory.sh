#!/bin/sh
# Temporary: which of FreeBSD's base packages beyond its runtime image each
# of Maia's FreeBSD images uses (tests/freebsd/inventory-in-image.sh), to
# choose the packages of a smaller base. Run after the tests that build them.
set -u
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$here/inventory-in-image.sh" "$work/"
podman run --rm ghcr.io/freebsd/freebsd-runtime:15.1 cat /var/db/pkg/local.sqlite >"$work/local.sqlite"
podman run --rm -v "$work:/inv" localhost/maia-freebsd-base \
    pkg -o PKG_DBDIR=/inv query -a '%n' >"$work/runtime.list"
echo "=== runtime image: $(wc -l <"$work/runtime.list" | tr -d ' ') packages"
tr '\n' ' ' <"$work/runtime.list"; echo
echo "=== FreeBSD-set-minimal-jail pulls in:"
podman run --rm localhost/maia-freebsd-base pkg query '%dn' FreeBSD-set-minimal-jail | tr '\n' ' '; echo
for image in maia-freebsd-base maia-database maia-cron maia-web maia-scan maia-mx; do
    echo "=== $image"
    timeout --foreground -k 10 600 podman run --rm -v "$work:/inv:ro" --entrypoint /bin/sh \
        "localhost/$image" /inv/inventory-in-image.sh 2>&1
done
echo "Every check passed."
