#!/bin/sh
# Runs inside one of Maia's FreeBSD images (tests/freebsd/inventory.sh), to
# find which of FreeBSD's base packages beyond its runtime image the image
# uses. Reads the runtime image's package list from /inv/runtime.list.
set -u
out() { printf '%s\n' "$*"; }

pkg query -a '%n' | grep '^FreeBSD-' | sort >/tmp/base.list
sort /inv/runtime.list >/tmp/runtime.list
comm -23 /tmp/base.list /tmp/runtime.list >/tmp/extra.list

out "== base packages beyond runtime: $(wc -l </tmp/extra.list | tr -d ' ') of $(wc -l </tmp/base.list | tr -d ' ')"
while read -r p; do
    pkg query '%sb %n' "$p"
done </tmp/extra.list | sort -n | awk '{ printf "   %6.1f MB  %s\n", $1 / 1048576, $2 }'

# Programs of those packages: bin, sbin, libexec.
: >/tmp/progs
while read -r p; do
    pkg query '%Fp' "$p" | grep -E '/(s?bin|libexec)/[^/]+$' | while read -r f; do
        out "${f##*/} $p $f"
    done
done </tmp/extra.list >/tmp/progs
sort -u -k1,1 /tmp/progs -o /tmp/progs
cut -d' ' -f1 /tmp/progs >/tmp/names

# Where the image's own software names programs: scripts (a #! line), and
# configuration and code of Maia and the services.
: >/tmp/scripts
for d in /usr/local /var/lib/maia /usr/share/maia /etc/maia /etc/periodic /etc/crontab /var/cron/tabs; do
    [ -e "$d" ] || continue
    find "$d" -type f -size -2000k \
        ! -path '*/share/doc/*' ! -path '*/man/*' ! -path '*/share/locale/*' ! -path '*/include/*' \
        ! -path '/usr/local/lib/perl5/*' ! -path '/usr/local/share/examples/*' 2>/dev/null
done >/tmp/files
while read -r f; do
    if head -c 2 "$f" 2>/dev/null | grep -q '^#!'; then out "$f"; continue; fi
    case "$f" in
        *.sh | *.pl | *.pm | *.php | *.inc | *.conf | *.cf | *.cnf | *.cfg | *crontab* | */rc.d/* | /usr/local/lib/maia/* | /var/lib/maia/* | /usr/share/maia/*)
            out "$f" ;;
    esac
done </tmp/files >/tmp/scripts
out "== programs of those packages named in the image's scripts and configuration ($(wc -l </tmp/scripts | tr -d ' ') files)"
# Whole words only; a name is reported with up to three of the files.
tr '\n' '\0' </tmp/scripts | xargs -0 grep -I -o -w -H -F -f /tmp/names 2>/dev/null \
    | awk -F: '{ n = $NF; if (count[n]++ < 3) files[n] = files[n] " " $1 } END { for (n in count) print n, count[n], files[n] }' \
    | sort >/tmp/hits
while read -r name count files; do
    pkg=$(awk -v n="$name" '$1 == n { print $2; exit }' /tmp/progs)
    out "   $pkg: $name ($count):$files"
done </tmp/hits | sort

out "== absolute paths to base programs, anywhere under /usr/local (binaries too)"
find /usr/local /var/lib/maia -type f -size -50000k 2>/dev/null | tr '\n' '\0' \
    | xargs -0 grep -a -o -h -E '/(usr/)?(s?bin|libexec)/[A-Za-z0-9_.+-]+' 2>/dev/null \
    | grep -v '^/usr/local' | sort | uniq -c | sort -rn >/tmp/paths
while read -r count path; do
    [ -e "$path" ] || continue
    p=$(pkg which -q "$path" 2>/dev/null) || p=""
    p=${p%-[0-9]*}
    grep -qx "$p" /tmp/extra.list 2>/dev/null && out "   $p: $path ($count)"
done </tmp/paths | sort -u

out "== libraries from those packages that the image's programs load"
find /usr/local /var/lib/maia -type f \( -perm -100 -o -name '*.so*' \) 2>/dev/null >/tmp/elves
tr '\n' '\0' </tmp/elves | xargs -0 ldd 2>/dev/null | awk '
    /:$/ { user = substr($0, 1, length($0) - 1); next }
    $2 == "=>" && $3 ~ /^\// { if (!(($3) in first)) first[$3] = user; n[$3]++ }
    $2 == "=>" && $3 == "not" { missing[$1 " (" user ")"] = 1 }
    END { for (l in n) print "lib", l, n[l], first[l]; for (m in missing) print "missing", m }' >/tmp/libs
grep '^missing' /tmp/libs | head -n 20 | sed 's/^/   /'
grep '^lib' /tmp/libs | while read -r _ lib count user; do
    case "$lib" in /usr/local/*) continue ;; esac
    p=$(pkg which -q "$lib" 2>/dev/null) || p=""
    p=${p%-[0-9]*}
    grep -qx "$p" /tmp/extra.list 2>/dev/null && out "   $p: $lib ($count, e.g. $user)"
done | sort -u
exit 0
