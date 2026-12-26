#!/bin/sh
# Used while Maia's FreeBSD images are built: points pkg at one package
# mirror, named in MAIA_FREEBSD_PKG_MIRROR, in place of pkg.FreeBSD.org.
#
#   pkg-mirror.sh MIRROR [CONF]
#
# MIRROR is a host name such as pkg0.your.freebsd.org; empty, or
# pkg.FreeBSD.org, leaves FreeBSD's own choice of mirror. CONF is the
# repository settings that Containerfile.freebsd puts in place
# (freebsd/pkg-repos.conf), /usr/local/etc/pkg/repos/FreeBSD.conf by default.
#
# pkg.FreeBSD.org picks a mirror by where the asker is (GeoDNS), not by how
# fast it is, and it is the same one for every download: in much of the
# United States, that is New York's, which is often slow. Named, a mirror is
# reached over plain HTTP, since its certificate is pkg.FreeBSD.org's, and
# with no other mirror to fall back on. pkg checks every package's signature
# against FreeBSD's keys in the image, whichever mirror it came from.
#
# Every repository in CONF that names pkg.FreeBSD.org is rewritten to the
# mirror, and FreeBSD-base is added, with the path the system's own
# /etc/pkg/FreeBSD.conf gives it, so that the base system's fixes come from
# the same mirror as the packages. freebsd/pkg-mirrors.sh finds the fastest.
set -eu

mirror=${1:-}
conf=${2:-/usr/local/etc/pkg/repos/FreeBSD.conf}
# FreeBSD's own settings, where FreeBSD-base's path comes from.
system=${MAIA_PKG_SYSTEM_CONF:-/etc/pkg/FreeBSD.conf}

host=$(printf '%s' "$mirror" | tr 'A-Z' 'a-z')
case "$host" in
    ''|pkg.freebsd.org)
        echo "maia: packages from pkg.FreeBSD.org, as FreeBSD chooses the mirror (MAIA_FREEBSD_PKG_MIRROR is not set)"
        exit 0 ;;
esac
# A host name: labels of letters, digits and hyphens, at least two, and
# nothing else, so that it can go into the settings as it is.
if [ ${#host} -gt 253 ] || ! printf '%s\n' "$host" \
        | grep -Eqx '[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+'; then
    echo "maia: MAIA_FREEBSD_PKG_MIRROR ('$mirror') is not a host name such as pkg0.your.freebsd.org" >&2
    exit 1
fi
[ -r "$conf" ] || { echo "maia: pkg-mirror.sh: no $conf" >&2; exit 1; }

# FreeBSD-base's path on the mirrors, as the system's settings give it
# (base_release_${VERSION_MINOR} on a release).
base_path=$(awk '
    /^[[:space:]]*FreeBSD-base[[:space:]]*:/ { inbase = 1 }
    inbase && /^[[:space:]]*}/ { inbase = 0 }
    inbase && /^[[:space:]]*url[[:space:]]*:/ {
        line = $0
        if (sub(/.*:\/\/[Pp][Kk][Gg]\.[Ff][Rr][Ee][Ee][Bb][Ss][Dd]\.[Oo][Rr][Gg]/, "", line)) {
            sub(/".*/, "", line); print line; exit
        }
    }' "$system" 2>/dev/null || true)
case "$base_path" in
    /*) ;;
    *) echo "maia: pkg-mirror.sh: $system gives FreeBSD-base no path on pkg.FreeBSD.org" >&2; exit 1 ;;
esac

# Each url that names pkg.FreeBSD.org (over HTTP or HTTPS, SRV or not) gets
# the mirror, and its repository mirror_type "none": no SRV lookup. A
# repository is read whole first (from its "NAME: {" to its "}"), so that a
# mirror_type of its own is replaced, not doubled.
tmp=$conf.mirror.$$
awk -v host="$host" '
    function flush(   i) {
        for (i = 1; i <= n; i++) {
            if (changed && buf[i] ~ /^[[:space:]]*mirror_type[[:space:]]*:/) continue
            print buf[i]
            if (changed && i == urlline) print indent "mirror_type: \"none\""
        }
        n = 0; changed = 0; urlline = 0
    }
    {
        line = $0
        if (line ~ /^[[:space:]]*url[[:space:]]*:/ &&
            sub(/"(pkg\+)?https?:\/\/[Pp][Kk][Gg]\.[Ff][Rr][Ee][Ee][Bb][Ss][Dd]\.[Oo][Rr][Gg]\//, "\"http://" host "/", line)) {
            sub(/",?[[:space:]]*$/, "\",", line)
            indent = line; sub(/[^[:space:]].*/, "", indent)
            changed = 1; urlline = n + 1
        }
        buf[++n] = line
        if (line ~ /^[[:space:]]*}/) flush()
    }
    END { flush() }' "$conf" >"$tmp"
if ! grep -Eq '^[[:space:]]*FreeBSD-base[[:space:]]*:' "$tmp"; then
    printf 'FreeBSD-base: {\n  url: "http://%s%s",\n  mirror_type: "none"\n}\n' "$host" "$base_path" >>"$tmp"
fi
if grep -Ei '^[[:space:]]*url[[:space:]]*:' "$tmp" | grep -Eiq 'pkg\.freebsd\.org'; then
    rm -f "$tmp"
    echo "maia: pkg-mirror.sh: a repository in $conf still names pkg.FreeBSD.org" >&2
    exit 1
fi
cat "$tmp" >"$conf"
rm -f "$tmp"
echo "maia: packages from $host (MAIA_FREEBSD_PKG_MIRROR), over plain HTTP; pkg checks each package's signature, and there is no other mirror to fall back on"
grep -E '^[[:space:]]*url' "$conf" | sed 's/^[[:space:]]*/maia:   /'
