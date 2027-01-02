#!/bin/sh
# freebsd/pkg-mirrors.sh [--best] [SECONDS]
#
# Which of FreeBSD's package mirrors is fastest from this host, for
# MAIA_FREEBSD_PKG_MIRROR in .env. Changes nothing; any user can run it, on a
# FreeBSD host.
#
# pkg.FreeBSD.org picks a mirror by where the asker is (GeoDNS), not by how
# fast it is; in much of the United States that is New York's, which is often
# slow. This takes FreeBSD's list of mirrors from DNS, downloads the same file
# (the package catalogue of FreeBSD's latest branch, about 10 MB) from each
# for at most SECONDS (default 5), and from pkg.FreeBSD.org itself, and prints
# how fast each was. A mirror that does not have both the packages and the
# base system's fixes for this release is left out.
#
# Without --best it ends with the line to put into .env. With --best the
# table goes to standard error and standard output has only the name to use,
# or nothing when pkg.FreeBSD.org is as good (at least 80% of the fastest):
# it keeps FreeBSD's fallback to other mirrors, which a named one does not
# have. The exit status is 1 when no mirror answered at all.
#
# The download is one connection, as pkg's is: a mirror that is fast now can
# be slow in an hour. freebsd/pkg-mirror.sh says how the images use the name.
set -u

best=0
if [ "${1:-}" = --best ]; then best=1; shift; fi
secs=${1:-5}
case "$secs" in ''|*[!0-9]*) echo "usage: $0 [--best] [SECONDS]" >&2; exit 2 ;; esac
[ "$(uname -s)" = FreeBSD ] || { echo "pkg-mirrors.sh: for a FreeBSD host" >&2; exit 2; }

# What this host would ask for: FreeBSD:15:amd64, and FreeBSD-base's path
# for this release, as /etc/pkg/FreeBSD.conf names it.
release=$(uname -r)
major=${release%%.*}
minor=${release#*.}; minor=${minor%%[!0-9]*}
abi=FreeBSD:$major:$(uname -p)
base_path=$(awk '
    /^[[:space:]]*FreeBSD-base[[:space:]]*:/ { inbase = 1 }
    inbase && /^[[:space:]]*}/ { inbase = 0 }
    inbase && /^[[:space:]]*url[[:space:]]*:/ {
        line = $0
        if (sub(/.*:\/\/[Pp][Kk][Gg]\.[Ff][Rr][Ee][Ee][Bb][Ss][Dd]\.[Oo][Rr][Gg]/, "", line)) {
            sub(/".*/, "", line); print line; exit
        }
    }' /etc/pkg/FreeBSD.conf 2>/dev/null)
base_path=$(printf '%s' "$base_path" | sed -e "s/\${ABI}/$abi/g" -e "s/\${VERSION_MINOR}/$minor/g" \
                                           -e "s/\${VERSION_MAJOR}/$major/g")

work=$(mktemp -d /tmp/pkg-mirrors.XXXXXX)
trap 'rm -rf "$work"' EXIT

# FreeBSD's list of its package mirrors: the SRV records of
# _http._tcp.pkg.all.freebsd.org.
srv=_http._tcp.pkg.all.freebsd.org
if command -v drill >/dev/null 2>&1; then
    mirrors=$(drill "$srv" SRV 2>/dev/null | awk '$4 == "SRV" { sub(/\.$/, "", $8); print tolower($8) }')
elif command -v host >/dev/null 2>&1; then
    mirrors=$(host -t SRV "$srv" 2>/dev/null | awk '/has SRV record/ { sub(/\.$/, "", $NF); print tolower($NF) }')
else
    mirrors=""
fi
mirrors=$(printf '%s\n' "$mirrors" | grep -Ex '[a-z0-9.-]+' | sort -u)
if [ -z "$mirrors" ]; then
    echo "pkg-mirrors.sh: no list of mirrors from DNS ($srv); only pkg.FreeBSD.org is tried" >&2
fi

# speed URL: bytes per second over at most $secs seconds (0: no answer).
speed() {
    rm -f "$work/probe" "$work/time"
    /usr/bin/time -p -o "$work/time" timeout -s INT "$secs" \
        fetch -R -q -T "$secs" -o "$work/probe" "$1" >/dev/null 2>&1
    bytes=$(stat -f %z "$work/probe" 2>/dev/null || echo 0)
    real=$(awk '/^real/ { print $2 }' "$work/time" 2>/dev/null)
    awk -v b="${bytes:-0}" -v t="${real:-0}" 'BEGIN { if (t < 0.01) t = 0.01; printf "%d\n", b / t }'
}
# has URL: the file is there.
has() { timeout 15 fetch -q -T 10 -o /dev/null "$1" >/dev/null 2>&1; }
# rate BYTES_PER_SECOND: as people read it.
rate() { awk -v s="$1" 'BEGIN { if (s >= 1048576) printf "%.1f MB/s", s / 1048576; else printf "%.0f kB/s", s / 1024 }'; }

out() { if [ "$best" = 1 ]; then echo "$*" >&2; else echo "$*"; fi; }
out "Package mirrors for $abi, each for at most $secs seconds:"
results=$work/results
: >"$results"
for host in pkg.freebsd.org $mirrors; do
    if [ "$host" = pkg.freebsd.org ]; then
        url=https://pkg.FreeBSD.org/$abi/latest
        label="pkg.FreeBSD.org (FreeBSD's choice)"
    else
        url=http://$host/$abi/latest
        label=$host
        if ! has "$url/meta.conf"; then
            out "$(printf '  %-40s %s' "$label" "no answer, or no packages for $abi")"
            continue
        fi
        case "$base_path" in
            /*) if ! has "http://$host$base_path/meta.conf"; then
                    out "$(printf '  %-40s %s' "$label" "no base system fixes for this release")"
                    continue
                fi ;;
        esac
    fi
    s=$(speed "$url/packagesite.pkg")
    out "$(printf '  %-40s %s' "$label" "$(rate "$s")")"
    echo "$s $host" >>"$results"
done

top=$(sort -rn "$results" | head -n 1)
top_speed=${top%% *}; top_host=${top#* }
default_speed=$(awk '$2 == "pkg.freebsd.org" { print $1 }' "$results")
if [ -z "$top" ] || [ "${top_speed:-0}" -eq 0 ]; then
    out "No mirror answered."
    exit 1
fi
# pkg.FreeBSD.org when it is at least 80% of the fastest: it falls back to
# other mirrors, a named one does not.
if [ "$top_host" = pkg.freebsd.org ] || [ "${default_speed:-0}" -ge $((top_speed * 4 / 5)) ]; then
    out "pkg.FreeBSD.org is as fast as any: leave MAIA_FREEBSD_PKG_MIRROR unset."
    exit 0
fi
out "Fastest: $top_host. In .env:"
out "  MAIA_FREEBSD_PKG_MIRROR=$top_host"
if [ "$best" = 1 ]; then echo "$top_host"; fi
exit 0
