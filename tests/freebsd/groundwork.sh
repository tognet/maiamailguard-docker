#!/bin/sh
# The FreeBSD groundwork, on a fresh FreeBSD, as root
# (.github/workflows/freebsd.yml runs it in a virtual machine):
#
#   1  freebsd/host-setup.sh: --show prints its steps and changes nothing;
#      maia-setup --yes looks with it and changes nothing either; maia-setup
#      --host-setup prepares the host with it, and a second run of it
#      changes nothing; a pf of your own is never turned on, reloaded or
#      edited
#   2  Containerfile.freebsd is pinned to the same Maia source as the Dockerfile
#   3  its base stage builds, in Docker's image format, with the fixes FreeBSD
#      has published for the base system since the release, from the package
#      mirror MAIA_FREEBSD_PKG_MIRROR names (pkg.FreeBSD.org when it is
#      empty); a name that is not a host name stops the build at once
#   4  in a container of it, platform.sh and maia-as-maia do what the start-up
#      scripts need (tests/freebsd/platform-check.sh)
#   5  maia_container_log_pipe carries a child's output to the container log
#   6  maia_healthchecks runs containers' health checks, each at its interval
#   7  Docker Compose, through Podman's API socket, merges compose.freebsd.yaml
#      and starts a service that waits for another to be healthy
#   8  Podman's start at boot starts a "restart: always" container on a network
#
# ok or FAIL for each check; the exit status is the number of FAILs.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
image=maia-freebsd-base
work=$(mktemp -d /tmp/groundwork.XXXXXX)
results=""
failures=0
times=""

note() { printf '\n=== %s\n' "$*"; }
ok()   { printf 'ok   - %s\n' "$*"; results="$results
ok   - $*"; }
fail() { printf 'FAIL - %s\n' "$*"; results="$results
FAIL - $*"; failures=$((failures + 1)); }
show() { sed 's/^/     /'; }
now()  { date +%s; }
timed() { times="$times
     $1: $(($(now) - $2)) s"; }

cleanup() {
    (cd "$work/project" 2>/dev/null && timeout -k 10 60 podman compose down -v >/dev/null 2>&1)
    podman rm -f hc-fine hc-broken hc-slow log-pipe boot-always >/dev/null 2>&1
    podman network rm -f groundwork-boot >/dev/null 2>&1
    rm -rf "$work"
}
trap cleanup EXIT
# Stopped by the workflow's time limit (SIGTERM): clean up all the same.
trap 'exit 143' INT TERM

note "the machine"
freebsd-version -ku | show

# --- 1 ------------------------------------------------------------------------------------
note "1. freebsd/host-setup.sh"
# host_state: what host-setup.sh may change, to tell whether it changed it.
host_state() {
    { cat /etc/pf.conf /etc/fstab /etc/sysctl.conf /etc/rc.conf /etc/rc.conf.d/* 2>/dev/null
      # pf on or off, without how long it has been so: that line counts
      # the seconds.
      pfctl -s info 2>/dev/null | sed -n 's/^Status: \([A-Za-z]*\).*/\1/p'; pfctl -s rules 2>/dev/null; pfctl -s nat 2>/dev/null
      sysctl -n net.pf.filter_local 2>/dev/null; mount -t fdescfs; pkg info -e podman-suite && echo podman
    } | sha256 -q
}
before=$(host_state)
if sh "$root/freebsd/host-setup.sh" --show >"$work/show.log" 2>&1 && [ "$(host_state)" = "$before" ] \
        && grep -q 'pkg install -y' "$work/show.log" && grep -q "^cat >/etc/pf.conf <<'EOF'" "$work/show.log" \
        && grep -q '^service pf start' "$work/show.log"; then
    ok "--show on a fresh host prints the commands, the pf.conf it would write among them, and changes nothing"
else
    show <"$work/show.log"
    fail "--show on a fresh host failed, changed something, or left out a step"
fi
# maia-setup on the same fresh host, as an administrator runs it: --yes
# alone looks (host-setup.sh --show) and changes nothing of the host, and
# its next steps begin with preparing it; --host-setup prepares it, with
# host-setup.sh, once .env is written.
mkdir -p "$work/setup-check"
cp "$root/compose.yaml" "$root/compose.multihost.yaml" "$work/setup-check/"
maia_setup() {
    MAIA_SETUP_DEFAULT_DIR="$work/setup-check/default" "$root/maia-setup" --yes --no-up --dir "$work/setup-check" \
        MAIA_DIR="$work/setup-check/opt" MAIA_MX_HOSTNAME=mx.example.com MAIA_BASE_URL=https://mailcp.example.com/maia "$@"
}
before=$(host_state)
if maia_setup >"$work/maia-setup.log" 2>&1 && [ "$(host_state)" = "$before" ] \
        && grep -q '^  1\. Prepare this host for Podman, as root:$' "$work/maia-setup.log"; then
    ok "maia-setup --yes sees that this host is not prepared, changes nothing of it, and begins its next steps with that"
else
    show <"$work/maia-setup.log"
    fail "maia-setup --yes on a fresh host: it failed, changed the host, or did not see that it is not prepared"
fi
t=$(now)
if maia_setup --host-setup >"$work/setup.log" 2>&1 && grep -q '^This host is prepared for Podman\.$' "$work/setup.log" \
        && [ -f "$work/setup-check/opt/.env" ]; then
    ok "maia-setup --host-setup prepares a fresh host with host-setup.sh"
else
    fail "maia-setup --host-setup on a fresh host"
fi
show <"$work/setup.log"
timed "host-setup.sh, through maia-setup" "$t"
# The images are of this host's release: maia-setup writes it to .env.
host_release=$(uname -r | sed 's/-.*//')
if [ "$(sed -n 's/^MAIA_FREEBSD_RELEASE=//p' "$work/setup-check/opt/.env")" = "$host_release" ]; then
    ok "maia-setup writes this host's release to .env: MAIA_FREEBSD_RELEASE=$host_release"
else
    grep 'FREEBSD' "$work/setup-check/opt/.env" | show
    fail "MAIA_FREEBSD_RELEASE in .env is not this host's release, $host_release"
fi
# maia-setup --import reads an earlier installation's files with this system's
# sh and awk (the one-true-awk): the answers and your own files' settings are
# those tests/setup.sh finds on Linux.
sh "$root/tests/import-fixture.sh" "$work/old-maia" freebsd-1.0.4
mkdir -p "$work/from-check"
cp "$root/compose.yaml" "$root/compose.multihost.yaml" "$work/from-check/"
if MAIA_SETUP_DEFAULT_DIR="$work/from-check/default" "$root/maia-setup" --yes --print --no-host-setup \
        --dir "$work/from-check" MAIA_DIR="$work/from-check/opt" COMPOSE_PROFILES=mx,scan,web,cron \
        MAIA_DELIVER_HOST=mail.example.net MAIA_SMTP_HOST=mail.example.net --import "$work/old-maia" \
        >"$work/from.out" 2>"$work/from.err" \
        && grep -q '^MAIA_DB_HOST=sql1.example.net$' "$work/from.out" \
        && grep -q '^MAIA_IMAP_HOST=ssl://mail.example.net$' "$work/from.out" \
        && grep -q '^MAIA_SCAN_PROCESSES=6$' "$work/from.out" \
        && grep -q '^MAIA_KEY_FILE=/etc/maia/keys/blowfish.key$' "$work/from.out" \
        && grep -q '^\$MAXFILES = 3000;' "$work/from.out" && grep -q '^\$report_options = 0;' "$work/from.out" \
        && grep -q '^\$chart_font = ' "$work/from.out" && grep -q '^Taken as answers' "$work/from.err" \
        && grep -q '\$this_site_only: the new maiad has no such setting' "$work/from.err" && [ ! -e "$work/from-check/opt" ]; then
    ok "maia-setup --import reads a Maia 1.0.4 installation's files with FreeBSD's sh and awk"
else
    show <"$work/from.out"
    show <"$work/from.err"
    fail "maia-setup --import with FreeBSD's sh and awk"
fi
# maia-export with this system's sh and tools, on an old FreeBSD host laid out
# in a folder (tests/export.sh has the whole of it, on Linux), and its file
# brought in.
sh "$root/tests/old-host.sh" "$work/old-host" freebsd-mxscan
mkdir -p "$work/old-bin" "$work/export-check"
cat >"$work/old-bin/postconf" <<'X'
#!/bin/sh
main=$MAIA_EXPORT_ROOT/usr/local/etc/postfix/main.cf
case "$1 ${2:-}" in
    "-h config_directory") echo /usr/local/etc/postfix ;;
    "-h "*) sed -n "s/^$2 = //p" "$main" ;;
    "-n ") cat "$main" ;;
esac
X
chmod +x "$work/old-bin/postconf"
cp "$root/compose.yaml" "$root/compose.multihost.yaml" "$work/export-check/"
if ( cd "$work/export-check" && PATH="$work/old-bin:$PATH" MAIA_EXPORT_HOST=mx2.example.net MAIA_EXPORT_ROOT="$work/old-host" \
        MAIA_EXPORT_PS="$work/old-host/ps" "$root/maia-export" --yes ) >"$work/export.out" 2>&1 \
        && grep -q '^That is: scan, mx\.$' "$work/export.out" && grep -q 'sasl_passwd: smtp_sasl_password_maps' "$work/export.out" \
        && MAIA_SETUP_DEFAULT_DIR="$work/export-check/default" "$root/maia-setup" --yes --no-up --no-host-setup \
            --dir "$work/export-check" MAIA_DIR="$work/export-check/opt" COMPOSE_PROFILES=mx,scan \
            MAIA_INTERNAL_ADDRESS=10.0.0.2 MAIA_BASE_URL=https://maia.example.net/ --import "$work"/export-check/maia-export-*.tar.gz >>"$work/export.out" 2>&1 \
        && grep -q '^MAIA_DB_HOST=sql1.example.net$' "$work/export-check/opt/.env" \
        && [ -f "$work/export-check/opt/import/mx2.example.net/postfix/files/usr/local/etc/postfix/transport" ] \
        && [ -f "$work/export-check/opt/keys/blowfish.key" ]; then
    ok "maia-export packs an old host's part of Maia, and maia-setup --import takes it, with FreeBSD's sh and tools"
else
    show <"$work/export.out"
    fail "maia-export and --import of its file with FreeBSD's sh and tools"
fi
# What .env holds of yours stays, read with this system's sh and awk as well
# (tests/setup.sh has the whole of it, on Linux).
mkdir -p "$work/keeps/opt"
cp "$root/compose.yaml" "$root/compose.multihost.yaml" "$work/keeps/"
cat >"$work/keeps/opt/.env" <<'ENV'
# Written by maia-setup. To change an answer, run maia-setup again or edit

# --- What runs on this host ---
COMPOSE_PROFILES=mx,scan
COMPOSE_FILE=compose.yaml:compose.freebsd.yaml:compose.multihost.yaml:mine.yaml
MAIA_INTERNAL_ADDRESS=10.0.0.2
MAIA_DB_HOST=sql1.example.com
MAIA_DB_PASSWORD="it's \"5\" \\ and $$6" # as on sql1
MAIA_MX_HOSTNAME=mx.example.com
MAIA_SCAN_HOST='maia-scan mx1.example.com'
# Seven, or the machine swaps
MAIA_SCAN_PROCESSES=7
export MY_A=1
MY-B.c: "one
two"
ENV
if MAIA_SETUP_DEFAULT_DIR="$work/keeps/default" "$root/maia-setup" --yes --no-up --no-host-setup --database-in-use \
        --dir "$work/keeps" MAIA_DIR="$work/keeps/opt" >"$work/keeps.out" 2>&1 \
        && [ "$(grep -c -x -F -e 'COMPOSE_FILE=compose.yaml:compose.freebsd.yaml:compose.multihost.yaml:mine.yaml' \
            -e "MAIA_DB_PASSWORD=\"it's \\\"5\\\" \\\\ and \$\$6\" # as on sql1" -e "MAIA_SCAN_HOST='maia-scan mx1.example.com'" \
            -e '# Seven, or the machine swaps' -e 'MAIA_SCAN_PROCESSES=7' -e 'export MY_A=1' -e 'MY-B.c: "one' -e 'two"' \
            "$work/keeps/opt/.env")" = 8 ]; then
    ok "maia-setup keeps what .env holds of yours, with FreeBSD's sh and awk"
else
    show <"$work/keeps.out"
    show <"$work/keeps/opt/.env"
    fail "maia-setup over an .env with lines of yours, with FreeBSD's sh and awk"
fi
podman --version | show
check() { _what=$1; shift; if "$@" >/dev/null 2>&1; then ok "$_what"; else fail "$_what"; fi; }
check "pf is enabled" sh -c 'pfctl -s info | grep -q "^Status: Enabled"'
check "/etc/pf.conf says host-setup.sh wrote it, and blocks nothing" sh -c \
    'head -n 1 /etc/pf.conf | grep -q "^# Written by Maia.s freebsd/host-setup.sh" && ! pfctl -s rules | grep -q "^block"'
check "net.pf.filter_local is 1, now and at boot" sh -c '[ "$(sysctl -n net.pf.filter_local)" = 1 ] && grep -q "^net.pf.filter_local=1" /etc/sysctl.conf'
check "fdescfs is on /dev/fd, now and at boot" sh -c 'mount -t fdescfs | grep -q " on /dev/fd " && grep -q fdescfs /etc/fstab'
check "Podman's API socket is there" test -S /var/run/podman/podman.sock
check "podman, podman_service and maia_healthchecks start at boot" sh -c '[ "$(sysrc -n podman_enable podman_service_enable maia_healthchecks_enable | tr "\n" " ")" = "YES YES YES " ]'
check "maia_healthchecks is running" service maia_healthchecks status
check "dnsmasq, which cni-dnsname runs, is installed" pkg info -e dnsmasq
# Podman's images: in ZFS when a dataset is mounted at /var/db/containers
# (the workflow gives this machine one), in plain directories otherwise.
driver=$(podman info --format '{{.Store.GraphDriverName}}' 2>/dev/null)
if zfs list -H -o mountpoint 2>/dev/null | grep -q -x /var/db/containers; then want=zfs; else want=vfs; fi
if [ "$driver" = "$want" ]; then
    ok "Podman keeps its images with the $driver driver"
else
    fail "Podman's storage driver is '$driver', not $want"
fi
# What rc.d's services are started with, and what Podman's API service has.
grep -v '^[[:space:]]*#' /usr/local/etc/rc.d/podman_service 2>/dev/null | grep -e command -e _cmd -e daemon | show
# (Read for up to 30 s: just after the service starts, procstat sometimes
# shows no environment for it yet, once for over 10 s.)
api_pid=""; api_path=""
for _ in $(seq 1 30); do
    api_pid=$(pgrep -f '/podman system service' | head -n 1)
    api_path=$(procstat -e "$api_pid" 2>/dev/null | tr ' ' '\n' | grep '^PATH=' | head -n 1)
    [ -n "$api_path" ] && break
    sleep 1
done
[ -n "$api_path" ] || ps -ax -o pid,args | grep -e podman -e daemon | grep -v grep | show
echo "     Podman's API service (pid ${api_pid:-none}): ${api_path:-no PATH seen}"
case "$api_path" in
    *:/usr/local/sbin:* | *:/usr/local/sbin) ok "Podman's API service has /usr/local/sbin, where dnsmasq is, in its PATH" ;;
    *) fail "Podman's API service lacks /usr/local/sbin in its PATH: '${api_path:-none}'" ;;
esac
pf_before=$(sha256 -q /etc/pf.conf)
fstab_before=$(sha256 -q /etc/fstab)
rcconfd_before=$(cat /etc/rc.conf.d/podman /etc/rc.conf.d/podman_service | sha256 -q)
if sh "$root/freebsd/host-setup.sh" >"$work/setup2.log" 2>&1 \
        && [ "$(sha256 -q /etc/pf.conf)" = "$pf_before" ] && [ "$(sha256 -q /etc/fstab)" = "$fstab_before" ] \
        && [ "$(cat /etc/rc.conf.d/podman /etc/rc.conf.d/podman_service | sha256 -q)" = "$rcconfd_before" ] \
        && [ "$(grep -c '^net.pf.filter_local=1' /etc/sysctl.conf)" = 1 ]; then
    ok "a second run changes nothing"
else
    show <"$work/setup2.log"
    fail "a second run of host-setup.sh fails or changes pf.conf, fstab, sysctl.conf or rc.conf.d"
fi
# An /etc/pf.conf of someone's own, without Podman's lines, is left alone.
cp /etc/pf.conf "$work/pf.conf.saved"
printf 'pass all\n' >/etc/pf.conf
if sh "$root/freebsd/host-setup.sh" >"$work/setup3.log" 2>&1; then
    fail "host-setup.sh accepts a pf.conf without Podman's lines"
elif [ "$(cat /etc/pf.conf)" = "pass all" ] && grep -q 'rdr-anchor "cni-rdr/\*"' "$work/setup3.log"; then
    ok "a pf.conf of your own without Podman's lines is left alone, and the lines to add are shown"
else
    show <"$work/setup3.log"
    fail "with a pf.conf of your own: changed it, or did not show the lines"
fi
cp "$work/pf.conf.saved" /etc/pf.conf
pfctl -f /etc/pf.conf
# After the first run, --show has nothing left to do: comments only.
if sh "$root/freebsd/host-setup.sh" --show >"$work/show2.log" 2>&1 \
        && [ -z "$(grep -v -e '^#' -e '^$' "$work/show2.log")" ]; then
    ok "--show on a prepared host has nothing left to do"
else
    show <"$work/show2.log"
    fail "--show on a prepared host still lists commands, or fails"
fi
before=$(host_state)
if maia_setup --host-setup >"$work/maia-setup2.log" 2>&1 && [ "$(host_state)" = "$before" ] \
        && grep -q 'prepared for Podman already' "$work/maia-setup2.log" && ! grep -q 'Prepare this host' "$work/maia-setup2.log"; then
    ok "maia-setup --host-setup on a prepared host finds nothing to do, and changes nothing"
else
    show <"$work/maia-setup2.log"
    fail "maia-setup --host-setup on a prepared host"
fi
# A pf.conf of your own, with Podman's lines, and pf off: never turned on.
egress=$(route -n get default | awk '/interface:/ { print $2 }')
cat >"$work/pf.conf.yours" <<EOF
# An administrator's own pf.conf, with the lines Podman needs.
ext_if = "$egress"
table <cni-nat>
nat on \$ext_if inet from <cni-nat> to any -> (\$ext_if)
rdr-anchor "cni-rdr/*"
nat-anchor "cni-rdr/*"
pass all
EOF
cp "$work/pf.conf.yours" /etc/pf.conf
pfctl -d >/dev/null 2>&1
before=$(host_state)
sh "$root/freebsd/host-setup.sh" >"$work/setup4.log" 2>&1
status=$?
if [ "$status" = 3 ] && [ "$(host_state)" = "$before" ] && grep -q 'service pf start' "$work/setup4.log"; then
    ok "pf off, with a pf.conf of your own: not turned on, nothing changed, and the commands are shown (exit 3)"
else
    show <"$work/setup4.log"
    fail "pf off, with a pf.conf of your own: exit $status, or something changed"
fi
# Your rules running, with Podman's lines: it carries on, and loads nothing.
pfctl -f /etc/pf.conf >/dev/null 2>&1 && pfctl -e >/dev/null 2>&1
rules_before=$(pfctl -s rules; pfctl -s nat)
if sh "$root/freebsd/host-setup.sh" >"$work/setup5.log" 2>&1 \
        && cmp -s /etc/pf.conf "$work/pf.conf.yours" && [ "$(pfctl -s rules; pfctl -s nat)" = "$rules_before" ] \
        && grep -q 'a pf of your own runs, with Podman' "$work/setup5.log"; then
    ok "pf running with rules of your own that have Podman's lines: it carries on, and loads and edits nothing"
else
    show <"$work/setup5.log"
    fail "pf running with rules of your own: it stopped, or changed them"
fi
cp "$work/pf.conf.saved" /etc/pf.conf
pfctl -f /etc/pf.conf >/dev/null 2>&1

# --- 2 ------------------------------------------------------------------------------------
note "2. The same Maia source, and the same Composer, as the Dockerfile"
for arg in MAIA_REPO MAIA_REF COMPOSER_VERSION COMPOSER_SHA256; do
    linux=$(grep "^ARG $arg=" "$root/Dockerfile")
    freebsd=$(grep "^ARG $arg=" "$root/Containerfile.freebsd")
    if [ -n "$linux" ] && [ "$linux" = "$freebsd" ]; then
        ok "$arg is the same in both: ${linux#ARG }"
    else
        fail "$arg differs: Dockerfile '${linux#ARG }', Containerfile.freebsd '${freebsd#ARG }'"
    fi
done

# --- 3 ------------------------------------------------------------------------------------
note "3. Containerfile.freebsd, base stage"
t=$(now)
if (cd "$root" && timeout -k 10 1200 podman build --format docker --build-arg "MAIA_FREEBSD_PKG_MIRROR=${MAIA_FREEBSD_PKG_MIRROR:-}" --build-arg "FREEBSD_RELEASE=${FREEBSD_RELEASE:-15.1}" -f Containerfile.freebsd --target base -t "$image" .) \
        >"$work/build.log" 2>&1; then
    ok "the base stage builds"
    grep -e '^bash ' -e '^perl ' -e '^locale ' -e '^maia: ' "$work/build.log" | show
    podman image ls --format '{{.Repository}}:{{.Tag}} {{.Size}}' "$image" | show
    grep '^size: ' "$work/build.log" | sed 's/^size: //' | show
else
    tail -n 30 "$work/build.log" | show
    fail "the base stage does not build"
fi
timed "building the base stage" "$t"

# maia_kernel_check, which each image runs at start: quiet for an image of
# this host's release, and for an older one; a warning for a newer one, whose
# base system FreeBSD does not run on this host's kernel. Run in the image of
# this release, and in FreeBSD's own image of the other release.
# The image is downloaded first, so that only the check's own words are
# looked at.
kernel_check() {
    timeout -k 10 300 podman run --rm -v "$root/common:/maia-lib:ro" "$1" \
        sh -c 'MAIA_LIB_DIR=/maia-lib; . /maia-lib/maia-platform.sh; maia_kernel_check' 2>&1
}
out=$(kernel_check "$image")
if ! echo "$out" | grep -q '^maia: warning'; then
    ok "an image of this host's release ($(uname -r)) starts without a warning about the kernel"
else
    echo "$out" | show
    fail "an image of this host's release gets a warning about the kernel"
fi
case "$host_release" in
    15.1) other=15.2 ;;
    *) other=15.1 ;;
esac
timeout -k 10 600 podman pull -q "ghcr.io/freebsd/freebsd-notoolchain:$other" >/dev/null 2>&1 || true
if out=$(kernel_check "ghcr.io/freebsd/freebsd-notoolchain:$other"); then
    if [ "$other" = 15.2 ] && [ "$host_release" = 15.1 ]; then
        if echo "$out" | grep -q "maia: warning: this image's base system is FreeBSD 15.2.*newer than this host's kernel"; then
            ok "an image of FreeBSD 15.2 on this 15.1 host: the warning, with what to do"
            echo "$out" | show
        else
            echo "$out" | show
            fail "an image of FreeBSD 15.2 on this 15.1 host gets no warning"
        fi
    elif ! echo "$out" | grep -q '^maia: warning'; then
        ok "an image of FreeBSD $other, older than this host's $host_release: no warning"
    else
        echo "$out" | show
        fail "an image of FreeBSD $other, older than this host's $host_release, gets a warning"
    fi
else
    echo "$out" | show
    fail "FreeBSD's image of $other did not run"
fi

# The base system has the fixes FreeBSD has published since the release
# (base-root): FreeBSD-base, which the image leaves off, has nothing newer.
# And the image's own pkg settings keep FreeBSD-base off.
podman run --rm "$image" freebsd-version -u | sed 's/^/     base system: /'
if out=$(timeout -k 10 600 podman run --rm "$image" sh -c '
        printf "FreeBSD-base: {\n  enabled: yes\n}\n" >/usr/local/etc/pkg/repos/base.conf
        IGNORE_OSVERSION=yes pkg upgrade -n -r FreeBSD-base' 2>&1) \
        && echo "$out" | grep -q 'Your packages are up to date'; then
    ok "the base system is at FreeBSD's newest patch level: FreeBSD-base has nothing newer"
else
    echo "$out" | tail -n 15 | show
    fail "FreeBSD-base has newer packages than the image's base system"
fi
if podman run --rm "$image" pkg -vv 2>&1 | awk '/^ *FreeBSD-base: *[{]/ { b = 1 }
        b && /enabled *: *yes/ { on = 1 }  b && /^ *[}]/ { b = 0 }  END { exit !on }'; then
    fail "the image's pkg settings have FreeBSD-base on"
else
    ok "the image's pkg settings leave FreeBSD-base off (the base system is updated by rebuilding)"
fi

# Where the image's packages come from: the mirror the build was given, for
# the packages and the base system's fixes alike, or pkg.FreeBSD.org.
mirror=$(printf '%s' "${MAIA_FREEBSD_PKG_MIRROR:-}" | tr 'A-Z' 'a-z')
[ "$mirror" = pkg.freebsd.org ] && mirror=""
urls=$(podman run --rm "$image" pkg -vv 2>&1 | awk '
    /^ *FreeBSD-ports: *[{]/ { r = "ports" }  /^ *FreeBSD-base: *[{]/ { r = "base" }
    r && /^ *url *:/ { u = $0; sub(/^[^"]*"/, "", u); sub(/".*/, "", u); print r, u }
    /^ *[}]/ { r = "" }')
echo "$urls" | show
if [ -n "$mirror" ]; then
    if echo "$urls" | grep -qx "ports http://$mirror/FreeBSD:[0-9]*:[a-z0-9]*/latest" \
            && echo "$urls" | grep -qx "base http://$mirror/FreeBSD:[0-9]*:[a-z0-9]*/base_release_[0-9]*"; then
        ok "the image's packages and base system fixes come from $mirror (MAIA_FREEBSD_PKG_MIRROR)"
    else
        fail "the image's pkg settings do not name $mirror for FreeBSD-ports and FreeBSD-base"
    fi
else
    if echo "$urls" | grep -q '^ports pkg+https://pkg.FreeBSD.org/.*/latest$' \
            && ! echo "$urls" | grep -v 'pkg.FreeBSD.org' | grep -q .; then
        ok "the image's packages come from pkg.FreeBSD.org (MAIA_FREEBSD_PKG_MIRROR is empty)"
    else
        fail "the image's pkg settings name another mirror than pkg.FreeBSD.org"
    fi
fi
# A mirror named wrong stops the build at once, at its first step that
# downloads anything (base-root's, which the build above has cached up to it).
t=$(now)
if out=$(cd "$root" && timeout -k 10 300 podman build --format docker \
        --build-arg "MAIA_FREEBSD_PKG_MIRROR=not a host;name" --build-arg "FREEBSD_RELEASE=${FREEBSD_RELEASE:-15.1}" \
        -f Containerfile.freebsd --target base-root . 2>&1); then
    fail "a build with MAIA_FREEBSD_PKG_MIRROR='not a host;name' went through"
elif echo "$out" | grep -q "MAIA_FREEBSD_PKG_MIRROR ('not a host;name') is not a host name"; then
    ok "MAIA_FREEBSD_PKG_MIRROR that is not a host name stops the build, and says so ($(($(now) - t)) s)"
else
    echo "$out" | tail -n 10 | show
    fail "a build with MAIA_FREEBSD_PKG_MIRROR='not a host;name' failed, but not with the message"
fi

# --- 4 ------------------------------------------------------------------------------------
note "4. platform.sh and maia-as-maia in a container"
if podman run --rm -v "$root/tests/freebsd/platform-check.sh:/platform-check.sh:ro" "$image" sh /platform-check.sh \
        >"$work/platform.log" 2>&1; then
    ok "every platform check passes"
else
    fail "platform checks: $(grep -c '^FAIL' "$work/platform.log") failed"
fi
show <"$work/platform.log"

# --- 5 ------------------------------------------------------------------------------------
note "5. maia_container_log_pipe"
podman run -d --name log-pipe "$image" sh -c '
    . /usr/local/lib/maia/common.sh
    maia_container_log_pipe
    sleep 1
    # A child that is not on a terminal, the way cron starts maia-cron-run.
    sh -c "exec >\"\$(. /usr/local/lib/maia/platform.sh; maia_container_log_target)\" 2>&1; echo first line from a child; echo second line from a child" </dev/null
    sh -c "exec >\"\$(. /usr/local/lib/maia/platform.sh; maia_container_log_target)\" 2>&1; echo a second child" </dev/null
    exec sleep 600' >/dev/null
sleep 5
logs=$(podman logs log-pipe 2>&1)
echo "$logs" | show
if echo "$logs" | grep -q '^first line from a child$' && echo "$logs" | grep -q '^second line from a child$' \
        && echo "$logs" | grep -q '^a second child$'; then
    ok "what children write to the pipe is in the container log, the second child's too"
else
    fail "children's output did not reach the container log"
fi
podman rm -f log-pipe >/dev/null 2>&1

# --- 6 ------------------------------------------------------------------------------------
note "6. maia_healthchecks"
podman run -d --name hc-fine --health-cmd 'test -f /tmp/ready' --health-interval 2s --health-retries 1 \
    "$image" sh -c 'touch /tmp/ready; exec sleep 600' >/dev/null
podman run -d --name hc-broken --health-cmd 'false' --health-interval 2s --health-retries 2 \
    --health-start-period 0s "$image" sleep 600 >/dev/null
podman run -d --name hc-slow --health-cmd 'echo x >>/tmp/runs' --health-interval 60s \
    "$image" sleep 600 >/dev/null
started=$(now)
fine=""; broken=""
for _ in $(seq 1 12); do
    sleep 3
    fine=$(podman inspect -f '{{.State.Health.Status}}' hc-fine 2>/dev/null)
    broken=$(podman inspect -f '{{.State.Health.Status}}' hc-broken 2>/dev/null)
    [ "$fine" = healthy ] && [ "$broken" = unhealthy ] && break
done
if [ "$fine" = healthy ]; then ok "a container whose check passes becomes healthy, with nobody calling the check"; else fail "hc-fine is '$fine'"; fi
if [ "$broken" = unhealthy ]; then ok "a container whose check fails becomes unhealthy"; else fail "hc-broken is '$broken'"; fi
# Long enough for several looks (every 5 s), well short of 60 s.
while [ $(($(now) - started)) -lt 30 ]; do sleep 2; done
runs=$(podman exec hc-slow sh -c 'wc -l </tmp/runs' 2>/dev/null | tr -d ' ')
if [ "${runs:-0}" = 1 ]; then
    ok "a check with a 60 s interval ran once in the first ~30 s, not at every look"
else
    fail "a check with a 60 s interval ran ${runs:-0} times in ~30 s"
fi
podman rm -f hc-fine hc-broken hc-slow >/dev/null 2>&1

# --- 7 ------------------------------------------------------------------------------------
note "7. Docker Compose through Podman's API socket"
echo "     $(timeout -k 5 30 podman compose version 2>&1 | grep -i version | tail -n 1)"
# compose.freebsd.yaml merged over compose.yaml, with every profile.
# (The host has no Perl or jq: the YAML is read with awk.)
got=$(cd "$root" && MAIA_DB_PASSWORD=x COMPOSE_PROFILES=database,mx,scan,web,cron \
    timeout -k 5 60 podman compose -f compose.yaml -f compose.freebsd.yaml config 2>"$work/config.err" \
    | awk '/^services:/ { in_s = 1; next } /^[^ ]/ { in_s = 0 }
           in_s && /^  [a-z][a-z-]*:$/ { name = $1; sub(/:$/, "", name) }
           in_s && /^    restart:/ { print name "=" $2 }' | sort | tr '\n' ' ')
want="maia-cron=always maia-database=always maia-mx=always maia-scan=always maia-web=always "
if [ "$got" = "$want" ]; then
    ok "compose.freebsd.yaml gives every service restart: always"
else
    show <"$work/config.err"
    fail "restart policies after the merge: '$got'"
fi
# A service that waits for another to be healthy: only maia_healthchecks
# makes that happen on FreeBSD.
mkdir -p "$work/project"
cat >"$work/project/compose.yaml" <<EOF
name: groundwork
services:
  first:
    image: localhost/$image
    command: ["sh", "-c", "sleep 3; touch /tmp/ready; exec sleep 600"]
    healthcheck:
      test: ["CMD", "test", "-f", "/tmp/ready"]
      interval: 3s
      retries: 3
  second:
    image: localhost/$image
    command: ["sleep", "600"]
    depends_on:
      first:
        condition: service_healthy
EOF
t=$(now)
if (cd "$work/project" && timeout -k 10 120 podman compose up -d) >"$work/up.log" 2>&1; then
    ok "podman compose up -d returns once the first service is healthy and the second has started"
else
    tail -n 20 "$work/up.log" | show
    fail "podman compose up -d fails, or takes over 2 minutes"
fi
timed "podman compose up -d, waiting for a health check" "$t"
podman ps -a --format '{{.Names}}  {{.Status}}' | grep groundwork | show
(cd "$work/project" && timeout -k 10 60 podman compose down -v) >/dev/null 2>&1

# --- 8 ------------------------------------------------------------------------------------
note "8. Podman's start at boot"
# A container that ran and is stopped stands in for one that ran when the host
# went down: after a reboot Podman has those as "exited" too. (One made and
# never started is not started at boot, since podman-5.8.10_2.) "service
# podman start" is what boot runs. On a network, so that cni-dnsname has to
# find dnsmasq from rc.d.
podman network create groundwork-boot >/dev/null
podman run -d --name boot-always --restart always --network groundwork-boot "$image" sleep 600 >/dev/null
podman stop boot-always >/dev/null 2>&1
before=$(podman inspect -f '{{.State.Status}}' boot-always 2>/dev/null)
[ "$before" = exited ] || fail "the container that is to be started as at boot is '$before', not exited"
service podman start >"$work/boot.log" 2>&1
sleep 3
state=$(podman inspect -f '{{.State.Status}}' boot-always 2>/dev/null)
if [ "$state" = running ]; then
    ok "service podman start, as at boot, starts a restart: always container on a network"
else
    # The service names the containers it starts, and waits for them: no
    # name here means that it did not choose this one.
    echo "     service podman start said:"
    show <"$work/boot.log"
    pkg info -x '^podman-[0-9]' 2>&1 | show
    podman ps -a --format '{{.Names}}  {{.Status}}' 2>&1 | show
    fail "after service podman start, the restart: always container is '$state'"
fi
podman rm -f boot-always >/dev/null 2>&1
podman network rm -f groundwork-boot >/dev/null 2>&1

note "time"
printf '%s\n' "$times" | sed '/^$/d'
note "summary"
printf '%s\n' "$results" | sed '/^$/d'
echo
if [ "$failures" = 0 ]; then echo "Every check passed."; else echo "$failures check(s) failed."; fi
exit "$failures"
