#!/bin/sh
# Can FreeBSD OCI containers do what Maia's five images need? Run as root on a
# fresh FreeBSD, as .github/workflows/freebsd-oci.yml does in a virtual
# machine. Each check says ok or FAIL and the trial goes on where it can; a
# summary and the time each step took come at the end.
#
#   1  Podman installs from packages, and "podman info" works
#   2  the official FreeBSD base image is pulled
#   3  a container from it runs
#   4  an image is built, with pkg fetching a package inside the build
#   5  two containers on one network reach each other by name
#   6  a published port answers from the host
#   7  a named volume keeps a file when its container is replaced
#   8  how long all this takes
#
# Nothing of Maia's is built here; this only says whether the ground holds.
set -u

release=${FREEBSD_OCI_RELEASE:-15.1}
image=${FREEBSD_OCI_IMAGE:-ghcr.io/freebsd/freebsd-runtime:$release}
# The runtime image has a shell and pkg but neither nc nor getent; the
# network checks use the image with nearly all of the base system's tools.
tools=${FREEBSD_OCI_TOOLS_IMAGE:-ghcr.io/freebsd/freebsd-notoolchain:$release}
work=$(mktemp -d /tmp/oci-trial.XXXXXX)
results=""
failures=0

note() { printf '\n=== %s\n' "$*"; }
ok()   { printf 'ok   - %s\n' "$*"; results="$results
ok   - $*"; }
fail() { printf 'FAIL - %s\n' "$*"; results="$results
FAIL - $*"; failures=$((failures + 1)); }
show() { sed 's/^/     /'; }
now()  { date +%s; }
# timed NAME START: the seconds since START, noted for the summary.
times=""
timed() { times="$times
     $1: $(($(now) - $2)) s"; }

cleanup() {
    podman rm -f -a >/dev/null 2>&1
    podman network rm -f maia-trial >/dev/null 2>&1
    podman volume rm -f maia-trial-data >/dev/null 2>&1
    rm -rf "$work"
}
trap cleanup EXIT

note "the machine"
freebsd-version -ku | show
uname -m | show
mount -p | awk '$2 == "/" { print "     root file system: " $3 }'

# --- 1. Podman ---------------------------------------------------------------------
note "1. Podman from packages"
t=$(now)
if pkg install -y podman-suite >"$work/pkg.log" 2>&1; then
    ok "podman-suite installs"
    pkg info -x '^podman-[0-9]' '^buildah' '^netavark' '^containernetworking-plugins' '^cni-dnsname' '^ocijail' 2>/dev/null | show
else
    tail -n 20 "$work/pkg.log" | show
    fail "pkg install podman-suite"
fi
timed "installing podman-suite" "$t"

# Host setup, as the FreeBSD Handbook's chapter on OCI containers has it.
# Storage: ZFS where the root is on ZFS, otherwise the "vfs" driver.
if [ -f /usr/local/etc/containers/storage.conf ]; then
    if zfs list -H -o name / >/dev/null 2>&1; then
        pool=$(zfs list -H -o name / | cut -d/ -f1)
        zfs create -o mountpoint=/var/db/containers "$pool/containers" 2>/dev/null || true
        echo "     storage: ZFS, $pool/containers"
    else
        sed -I .bak -e 's/driver = "zfs"/driver = "vfs"/' /usr/local/etc/containers/storage.conf
        echo "     storage: vfs (the root is not on ZFS)"
    fi
fi
# fdescfs, which Podman needs.
mount | grep -q ' on /dev/fd ' || mount -t fdescfs fdesc /dev/fd
# pf, for NAT out of the containers and for published ports. The sample's
# egress interface is set to this machine's default route.
egress=$(route -n get default 2>/dev/null | awk '/interface:/ { print $2 }')
echo "     egress interface: ${egress:-unknown}"
if [ -f /usr/local/etc/containers/pf.conf.sample ] && [ -n "$egress" ]; then
    sed -e "s/^v4egress_if *=.*/v4egress_if = \"$egress\"/" \
        -e "s/^v6egress_if *=.*/v6egress_if = \"$egress\"/" \
        /usr/local/etc/containers/pf.conf.sample >/etc/pf.conf
    echo "     /etc/pf.conf, from the sample:"
    grep -v -e '^#' -e '^$' /etc/pf.conf | show
    kldload -n pf
    sysctl net.pf.filter_local=1 >/dev/null 2>&1 || echo "     (no net.pf.filter_local on this release)"
    sysrc -q pf_enable=YES >/dev/null
    if service pf start >"$work/pf.log" 2>&1 || pfctl -f /etc/pf.conf >>"$work/pf.log" 2>&1; then
        pfctl -e >/dev/null 2>&1 || true
        echo "     pf is on"
    else
        show <"$work/pf.log"
        fail "pf would not start with the sample's rules"
    fi
else
    fail "no pf.conf.sample from the package, or no default route: containers will have no way out"
fi

if podman info >"$work/info" 2>&1; then
    ok "podman info works"
    podman --version | show
    podman info --format 'network backend: {{.Host.NetworkBackend}}; OCI runtime: {{.Host.OCIRuntime.Name}}; storage driver: {{.Store.GraphDriverName}}' 2>/dev/null | show
else
    tail -n 20 "$work/info" | show
    fail "podman info"
fi

# --- 2. The base image ---------------------------------------------------------------
note "2. The official FreeBSD image: $image"
t=$(now)
if podman pull "$image" >"$work/pull.log" 2>&1; then
    ok "pulled $image"
    podman image ls --format '{{.Repository}}:{{.Tag}} {{.Size}}' "$image" | show
else
    tail -n 10 "$work/pull.log" | show
    fail "podman pull $image"
fi
timed "pulling the base image" "$t"
t=$(now)
if podman pull "$tools" >"$work/pull-tools.log" 2>&1; then
    ok "pulled $tools, for the network checks"
    podman image ls --format '{{.Repository}}:{{.Tag}} {{.Size}}' "$tools" | show
else
    tail -n 10 "$work/pull-tools.log" | show
    fail "podman pull $tools"
fi
timed "pulling the image with the base system's tools" "$t"

# --- 3. A container runs --------------------------------------------------------------
note "3. A container"
t=$(now)
if got=$(podman run --rm "$image" freebsd-version 2>&1); then
    ok "a container runs: freebsd-version says $got"
else
    echo "$got" | show
    fail "podman run $image freebsd-version"
fi
timed "one container, start to finish" "$t"

# --- 4. A build, with pkg inside it ----------------------------------------------------
note "4. A build that installs a package"
mkdir -p "$work/build"
cat >"$work/build/Containerfile" <<EOF
FROM $image
RUN env ASSUME_ALWAYS_YES=yes pkg bootstrap -f && pkg install -y curl && pkg clean -ay
CMD ["curl", "--version"]
EOF
t=$(now)
if podman build -t maia-trial-curl "$work/build" >"$work/build.log" 2>&1; then
    ok "an image is built, and pkg fetches a package from inside the build"
    podman image ls --format '{{.Repository}}:{{.Tag}} {{.Size}}' maia-trial-curl | show
    podman run --rm maia-trial-curl | head -n 1 | show
else
    tail -n 25 "$work/build.log" | show
    fail "podman build with pkg install inside"
fi
timed "building an image with one package" "$t"

# --- 5. Two containers, one network, by name --------------------------------------------
note "5. Two containers on one network, by name"
podman network create maia-trial >"$work/net.log" 2>&1 || { show <"$work/net.log"; fail "podman network create"; }
podman network inspect maia-trial 2>/dev/null | grep -i -e '"driver"' -e 'dns_enabled' -e '"subnet"' | show
# A listener: nc from the base system, answering one line.
listen='while :; do echo maia-trial-answer | nc -l 8080; done'
podman run -d --name maia-trial-server --network maia-trial "$tools" sh -c "$listen" >/dev/null 2>&1 \
    || fail "a container on the network would not start"
sleep 3
server_ip=$(podman inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' maia-trial-server 2>/dev/null)
echo "     the server's address: ${server_ip:-none}"
if got=$(podman run --rm --network maia-trial "$tools" sh -c "nc -w 3 $server_ip 8080 </dev/null" 2>&1) \
        && [ "$got" = maia-trial-answer ]; then
    ok "one container reaches another by address"
else
    echo "$got" | show
    fail "one container reaching another by address ($server_ip)"
fi
by_name() {
    podman run --rm --network maia-trial "$tools" sh -c \
        'cat /etc/resolv.conf; getent hosts maia-trial-server; nc -w 3 maia-trial-server 8080 </dev/null' 2>&1
}
got=$(by_name)
if printf '%s\n' "$got" | grep -q -x maia-trial-answer; then
    ok "one container reaches another by its name"
else
    echo "$got" | show
    # Podman's own name service is aardvark-dns with netavark, or the
    # cni-dnsname plugin with CNI. Try the plugin, then ask again.
    if pkg install -y cni-dnsname >"$work/dnsname.log" 2>&1; then
        echo "     cni-dnsname installed; the network is made again"
        podman rm -f maia-trial-server >/dev/null 2>&1
        podman network rm -f maia-trial >/dev/null 2>&1
        podman network create maia-trial >/dev/null 2>&1
        podman run -d --name maia-trial-server --network maia-trial "$tools" sh -c "$listen" >/dev/null 2>&1
        sleep 3
        got=$(by_name)
        if printf '%s\n' "$got" | grep -q -x maia-trial-answer; then
            ok "one container reaches another by its name, once cni-dnsname is installed"
        else
            echo "$got" | show
            fail "containers cannot reach each other by name, with or without cni-dnsname"
        fi
    else
        tail -n 5 "$work/dnsname.log" | show
        fail "containers cannot reach each other by name, and cni-dnsname would not install"
    fi
fi
podman rm -f maia-trial-server >/dev/null 2>&1

# --- 6. A published port -------------------------------------------------------------------
# The listener here never stops listening (nc -lk), and each address is asked
# forty times with no pause. An earlier version of this check used the
# one-shot listener above, which serves one connection and then starts again:
# asked twice with no pause, the second connection sometimes came while it
# was starting and was refused. That happened at the container's own address
# too, where pf redirects nothing, and never with a second's pause; pf's
# redirect had no part in it.
note "6. A published port"
always='nc -lk 8080 </dev/null >/dev/null'
podman run -d --name maia-trial-published --network maia-trial -p 18080:8080 "$tools" sh -c "$always" >/dev/null 2>&1 \
    || fail "a container with a published port would not start"
sleep 3
host_ip=$(ifconfig "$egress" 2>/dev/null | awk '$1 == "inet" { print $2; exit }')
published_ip=$(podman inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' maia-trial-published 2>/dev/null)
# ask_many WHAT ADDRESS PORT: forty connections with no pause.
ask_many() {
    _good=0; _bad=""
    for _i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
        if nc -z -w 3 "$2" "$3" >/dev/null 2>"$work/nc.err"; then
            _good=$((_good + 1))
        else
            _bad="$_bad [try $_i: $(tr '\n' ' ' <"$work/nc.err" | sed 's/^nc: //; s/ *$//')]"
        fi
    done
    if [ "$_good" = 40 ]; then
        ok "$1: 40 of 40 connections, with no pause between them"
    else
        fail "$1: only $_good of 40 connections:$_bad"
    fi
}
ask_many "the container's own address, $published_ip:8080, with no redirect" "$published_ip" 8080
ask_many "a published port on the host's address, $host_ip:18080" "$host_ip" 18080
ask_many "the same published port on 127.0.0.1:18080" 127.0.0.1 18080
echo "     net.pf.filter_local: $(sysctl -n net.pf.filter_local 2>/dev/null || echo none)"
echo "     pf's rules for it:"
for _anchor in $(pfctl -a cni-rdr -s Anchors 2>/dev/null); do pfctl -a "$_anchor" -s nat 2>/dev/null; done | show
podman rm -f maia-trial-published >/dev/null 2>&1
# Published on 127.0.0.1 alone, as MAIA_WEB_HTTPS_LISTEN=127.0.0.1:6141 does
# for a reverse proxy on the same host.
podman run -d --name maia-trial-loopback --network maia-trial -p 127.0.0.1:18081:8080 "$tools" sh -c "$always" >/dev/null 2>&1 \
    || fail "a container with a port published on 127.0.0.1 would not start"
sleep 3
ask_many "a port published on 127.0.0.1 alone, 127.0.0.1:18081" 127.0.0.1 18081
if nc -z -w 3 "$host_ip" 18081 >/dev/null 2>&1; then
    fail "a port published on 127.0.0.1 alone also answers on $host_ip"
else
    ok "and it does not answer on the host's address $host_ip"
fi
podman rm -f maia-trial-loopback >/dev/null 2>&1

# --- 7. A named volume ---------------------------------------------------------------------
note "7. A named volume"
podman volume create maia-trial-data >/dev/null 2>&1 || fail "podman volume create"
podman run --rm -v maia-trial-data:/data "$image" sh -c 'echo kept >/data/file' >/dev/null 2>&1
if got=$(podman run --rm -v maia-trial-data:/data "$image" cat /data/file 2>&1) && [ "$got" = kept ]; then
    ok "a named volume keeps a file when its container is replaced"
else
    echo "$got" | show
    fail "a file in a named volume did not outlast its container"
fi

# --- 8. Time --------------------------------------------------------------------------------
note "8. Time"
printf '%s\n' "$times" | sed '/^$/d'

note "summary"
printf '%s\n' "$results" | sed '/^$/d'
echo
if [ "$failures" = 0 ]; then
    echo "Every check passed."
else
    echo "$failures check(s) failed."
fi
exit "$failures"
