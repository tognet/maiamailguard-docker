#!/bin/sh
# freebsd/host-setup.sh
#
# Prepares a FreeBSD host to run Maia's FreeBSD images (Containerfile.freebsd)
# with Podman and Docker Compose. Run as root. Safe to run again: what is in
# place already is left as it is.
#
#   1  packages: Podman, its name service for container networks
#      (cni-dnsname and the dnsmasq it runs), Docker Compose
#   2  fdescfs on /dev/fd, which Podman needs, now and at boot
#   3  where Podman keeps images: a ZFS dataset, at /var/db/containers. One
#      of yours mounted there is used; when the root is on ZFS one is made
#      there; otherwise images are plain directories (vfs), which take far
#      more room and time, since each build step copies the whole tree
#   4  pf, which Podman uses for containers' outgoing connections and for
#      published ports: /etc/pf.conf from Podman's sample when there is none.
#      An /etc/pf.conf of your own is never changed; if it lacks Podman's
#      lines, this says which and stops before anything else is changed.
#   5  the PATH of Podman's rc.d services (in /etc/rc.conf.d): rc.d starts
#      services with a PATH without /usr/local/sbin, where dnsmasq is, and
#      cni-dnsname could not run it for containers that Podman's API service
#      or its start at boot start on a network
#   6  services, now and at boot: Podman's API socket, which Docker Compose
#      talks to; Podman's start of containers marked "restart: always" at
#      boot; maia_healthchecks, which runs the containers' health checks
#      (nothing else does on FreeBSD)
#
# Afterwards "podman compose" runs Maia's Compose files.
set -eu

say() { echo "maia-host: $*"; }
die() { echo "maia-host: $*" >&2; exit 1; }

[ "$(uname -s)" = FreeBSD ] || die "this is for FreeBSD hosts"
[ "$(id -u)" = 0 ] || die "run this as root"
here=$(cd "$(dirname "$0")" && pwd)

# --- 4 first, as a check: pf ------------------------------------------------------
# The interface the default route leaves through, for the sample's NAT rules.
egress=$(route -n get default 2>/dev/null | awk '/interface:/ { print $2 }')
pf_sample=/usr/local/etc/containers/pf.conf.sample
pf_new=0
if [ -f /etc/pf.conf ]; then
    if grep -q 'cni-rdr' /etc/pf.conf && grep -q 'cni-nat' /etc/pf.conf; then
        say "/etc/pf.conf has Podman's lines"
    else
        cat >&2 <<EOF
maia-host: /etc/pf.conf is yours and lacks the lines Podman needs. Add these,
      in pf.conf's order (translation rules before filter rules; "egress" is
      the interface your default route leaves through${egress:+, here $egress}):

  table <cni-nat>
  nat on egress inet from <cni-nat> to any -> (egress)
  rdr-anchor "cni-rdr/*"
  nat-anchor "cni-rdr/*"

      then run this again. Nothing has been changed.
EOF
        exit 1
    fi
else
    [ -n "$egress" ] || die "no default route: cannot tell which interface containers' connections leave through"
    pf_new=1
fi

# --- 1 packages ------------------------------------------------------------------------
say "installing Podman, cni-dnsname, dnsmasq and Docker Compose"
env ASSUME_ALWAYS_YES=yes pkg install -y podman-suite cni-dnsname dnsmasq docker-compose >/dev/null

# --- 2 fdescfs --------------------------------------------------------------------------
if ! mount -t fdescfs | grep -q ' on /dev/fd '; then
    mount -t fdescfs fdesc /dev/fd
fi
if ! grep -Eq '^[^#]*[[:space:]]/dev/fd[[:space:]]+fdescfs' /etc/fstab; then
    printf 'fdesc\t/dev/fd\tfdescfs\trw\t0\t0\n' >>/etc/fstab
    say "fdescfs on /dev/fd is in /etc/fstab"
fi

# --- 3 storage ---------------------------------------------------------------------------
storage_conf=/usr/local/etc/containers/storage.conf
# The ZFS dataset mounted at /var/db/containers, if any: Podman's zfs driver
# keeps its images in datasets below it.
containers_dataset() {
    zfs list -H -o name,mountpoint /var/db/containers 2>/dev/null \
        | awk '$2 == "/var/db/containers" { print $1 }'
}
if [ -z "$(containers_dataset)" ] && root_dataset=$(zfs list -H -o name / 2>/dev/null); then
    dataset=${root_dataset%%/*}/containers
    if ! zfs list -H -o name "$dataset" >/dev/null 2>&1; then
        zfs create -o mountpoint=/var/db/containers "$dataset"
        say "images are kept in the ZFS dataset $dataset"
    fi
fi
if dataset=$(containers_dataset) && [ -n "$dataset" ]; then
    if grep -q '^driver = "vfs"' "$storage_conf" 2>/dev/null; then
        sed -i '' -e 's/^driver = "vfs"/driver = "zfs"/' "$storage_conf"
        say "images are kept in the ZFS dataset $dataset (those kept as plain directories before are no longer seen)"
    fi
elif ! zfs list -H -o name / >/dev/null 2>&1 && grep -q '^driver = "zfs"' "$storage_conf" 2>/dev/null; then
    sed -i '' -e 's/^driver = "zfs"/driver = "vfs"/' "$storage_conf"
    say "the root is not on ZFS and no ZFS dataset is at /var/db/containers: images are kept as plain directories (vfs)"
fi

# --- 4 pf ----------------------------------------------------------------------------------
kldload -n pf
if [ "$pf_new" = 1 ]; then
    [ -f "$pf_sample" ] || die "Podman's sample pf.conf is not at $pf_sample"
    sed -e "s/^v4egress_if *=.*/v4egress_if = \"$egress\"/" \
        -e "s/^v6egress_if *=.*/v6egress_if = \"$egress\"/" "$pf_sample" >/etc/pf.conf
    say "/etc/pf.conf written from Podman's sample, for $egress"
fi
# Redirects for published ports apply to connections from this host too.
sysctl net.pf.filter_local=1 >/dev/null
if ! grep -q '^net.pf.filter_local=1' /etc/sysctl.conf 2>/dev/null; then
    echo 'net.pf.filter_local=1' >>/etc/sysctl.conf
fi
sysrc -q pf_enable=YES >/dev/null
if pfctl -s info 2>/dev/null | grep -q '^Status: Enabled'; then
    pfctl -f /etc/pf.conf
else
    service pf start >/dev/null
fi
say "pf is on"

# --- 5 the PATH of Podman's services ----------------------------------------------------------
# rc.subr sources /etc/rc.conf.d/NAME in the service's own shell before it
# starts it, so a PATH exported there reaches the service whatever its rc.d
# script does (Podman's start their daemons with start functions of their own,
# which rc.subr's NAME_env does not reach). A file of yours there keeps what it
# holds; these lines are added once.
marker="# Maia's freebsd/host-setup.sh: Podman runs dnsmasq, in /usr/local/sbin"
path_changed=0
mkdir -p /etc/rc.conf.d
for service in podman podman_service; do
    if ! grep -qxF "$marker" "/etc/rc.conf.d/$service" 2>/dev/null; then
        {
            echo "$marker"
            echo "PATH=/sbin:/bin:/usr/sbin:/usr/bin:/usr/local/sbin:/usr/local/bin"
            echo "export PATH"
        } >>"/etc/rc.conf.d/$service"
        path_changed=1
    fi
done
[ "$path_changed" = 0 ] || say "Podman's services run with /usr/local/sbin in their PATH (/etc/rc.conf.d)"

# --- 6 services ----------------------------------------------------------------------------
install -m 0755 "$here/maia-healthchecks" /usr/local/libexec/maia-healthchecks
install -m 0555 "$here/rc.d/maia_healthchecks" /usr/local/etc/rc.d/maia_healthchecks
sysrc -q podman_enable=YES maia_healthchecks_enable=YES >/dev/null
if [ -x /usr/local/etc/rc.d/podman_service ]; then
    sysrc -q podman_service_enable=YES >/dev/null
    if ! service podman_service status >/dev/null 2>&1; then
        service podman_service start >/dev/null
    elif [ "$path_changed" = 1 ]; then
        service podman_service restart >/dev/null
    fi
else
    die "Podman's API service (rc.d/podman_service) is not installed; Docker Compose needs it"
fi
service maia_healthchecks status >/dev/null 2>&1 || service maia_healthchecks start >/dev/null
say "Podman's API socket, the start at boot and maia_healthchecks are on"
