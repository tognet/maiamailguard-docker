#!/bin/sh
# Used while the FreeBSD images are built: lists every file and directory of
# the system under ROOT, one line each, with its owner, mode, link target and
# number of hard links, so that two copies of the system can be compared.
# Left out: what Podman mounts or writes into a running container (/dev,
# /tmp, /var/run, /etc/hosts, /etc/resolv.conf), the pkg settings the build
# puts in place of the image's, and the mode of a symbolic link: FreeBSD
# does not use it for access, and Podman's copy does not keep it.
#   tree-list.sh ROOT
set -eu
cd "$1"
for d in bin sbin lib libexec usr etc var root boot; do
    [ -e "$d" ] || continue
    find -x "$d" \( -path etc/hosts -o -path etc/resolv.conf -o -path usr/local/etc/pkg/repos \
            -o -path var/run -o -path var/tmp -o -path var/cache/pkg -o -path var/db/pkg/repos \) -prune \
        -o -exec stat -f '%N%SY %Sp %Su:%Sg %l' {} +
done | sed -E 's/ l[^ ]{9} / l /' | sort
