#!/bin/sh
# freebsd/host-setup.sh
#
# Prepares a FreeBSD host to run Maia's FreeBSD images (Containerfile.freebsd)
# with Podman and Docker Compose. Run as root. Safe to run again: what is in
# place already is left as it is.
#
#   sh freebsd/host-setup.sh          prepare this host
#   sh freebsd/host-setup.sh --show   print what it would do on this host, as
#                                     the commands it would run, with the
#                                     reason for each, and change nothing
#
# What it does, in this order:
#
#   pf, first, as a check that changes nothing. Podman uses pf for
#      containers' outgoing connections (NAT) and for published ports. A pf
#      ruleset of yours is never loaded, reloaded, enabled or edited:
#        - pf running with Podman's anchors and table loaded, and in the
#          rules file it loads at boot: it carries on;
#        - pf running without them, or with a rules file that lacks them, or
#          not running with a pf.conf of yours: it prints what to add and the
#          commands to run, and stops before anything is changed;
#        - no /etc/pf.conf, pf not running: it writes one from Podman's
#          sample (NAT and redirect anchors only, no filter rules: pf passes
#          what no rule blocks), checks it with pfctl, refuses it if it
#          would block anything, and turns pf on in step 4.
#      A loaded ipfw is noted: containers' traffic passes it as well.
#   1  packages: Podman, its name service for container networks
#      (cni-dnsname and the dnsmasq it runs), Docker Compose
#   2  fdescfs on /dev/fd, which Podman needs, now and at boot
#   3  where Podman keeps images: a ZFS dataset, at /var/db/containers. One
#      of yours mounted there is used; when the root is on ZFS one is made
#      there; otherwise images are plain directories (vfs), which take far
#      more room and time, since each build step copies the whole tree
#   4  pf, with the pf.conf written above: on now and at boot, and
#      net.pf.filter_local, so that published ports answer this host's own
#      connections too. With a pf of yours, only noted.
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
#
# Exit status: 0 done (or, with --show, nothing in the way); 1 an error;
# 3 stopped at pf, before changing anything (with --show: would stop there).
set -eu

say() { echo "maia-host: $*"; }
die() { echo "maia-host: $*" >&2; exit 1; }

show=0
case "${1:-}" in
    "") ;;
    --show) show=1 ;;
    -h | --help) sed -n '2,/^set -eu/p' "$0" | sed -e '/^set -eu/d' -e 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
esac

[ "$(uname -s)" = FreeBSD ] || die "this is for FreeBSD hosts"
[ "$(id -u)" = 0 ] || die "run this as root (also with --show: it reads pf's state)"
here=$(cd "$(dirname "$0")" && pwd)

# step TEXT: with --show, a comment line saying what the commands after it
# are for.
step() {
    if [ "$show" = 1 ]; then
        printf '\n# %s\n' "$*"
    fi
}
# run COMMAND: run a command line, or with --show print it.
run() {
    if [ "$show" = 1 ]; then
        printf '%s\n' "$1"
    else
        eval "$1"
    fi
}
# done_ TEXT: a step needs nothing; said only with --show.
done_() {
    if [ "$show" = 1 ]; then
        printf '#   in place: %s\n' "$*"
    fi
}

if [ "$show" = 1 ]; then
    echo "# What freebsd/host-setup.sh would do on this host ($(hostname)), as the"
    echo "# commands it would run. Nothing has been changed."
fi

# --- pf, first, as a check ------------------------------------------------------------------
# The interface the default route leaves through, for the sample's NAT rules.
egress=$(route -n get default 2>/dev/null | awk '/interface:/ { print $2 }')
pf_sample=${MAIA_PF_SAMPLE:-/usr/local/etc/containers/pf.conf.sample}
pf_conf=/etc/pf.conf
pf_rules=$(sysrc -n pf_rules 2>/dev/null || echo /etc/pf.conf)
pf_marker="# Written by Maia's freebsd/host-setup.sh from Podman's sample pf.conf"

# Podman's sample pf.conf. Before step 1 installs it, --show prints it as
# the package has it today; what is written is always the installed file.
pf_sample_text() {
    if [ -f "$pf_sample" ]; then
        cat "$pf_sample"
        return
    fi
    cat <<'EOF'
# Change these to the interface(s) with the default route
v4egress_if = "ix0"
v6egress_if = "ix0"

nat on $v4egress_if inet from <cni-nat> to any -> ($v4egress_if)
nat on $v6egress_if inet6 from <cni-nat> to !ff00::/8 -> ($v6egress_if)

rdr-anchor "cni-rdr/*"
nat-anchor "cni-rdr/*"
table <cni-nat>
EOF
}
# The sample, for the interface the default route leaves through.
pf_sample_here() {
    pf_sample_text | sed -e "s/^v4egress_if *=.*/v4egress_if = \"$egress\"/" \
        -e "s/^v6egress_if *=.*/v6egress_if = \"$egress\"/"
}
# The pf.conf this script writes.
pf_ours() {
    echo "$pf_marker"
    echo "# ($pf_sample), for $egress. NAT and redirect anchors for Podman's"
    echo "# containers only: pf passes what no rule blocks. Replace it with a"
    echo "# pf.conf of your own whenever you like; host-setup.sh then leaves it alone."
    pf_sample_here
}
pf_is_ours() {
    [ -f "$pf_conf" ] && [ -n "$egress" ] || return 1
    # Earlier versions wrote the sample without the lines above it.
    [ "$(cat "$pf_conf")" = "$(pf_ours)" ] || [ "$(cat "$pf_conf")" = "$(pf_sample_here)" ]
}
pf_has_podman_lines() {
    grep -q 'cni-rdr' "$1" && grep -q 'cni-nat' "$1"
}
pf_running() {
    pfctl -s info 2>/dev/null | grep -q '^Status: Enabled'
}
# Podman's anchors, and its NAT rule for the table it fills, are in the
# ruleset pf runs now.
pf_loaded_has_podman() {
    _nat=$(pfctl -s nat 2>/dev/null) || return 1
    echo "$_nat" | grep -q 'nat-anchor "cni-rdr/\*"' \
        && echo "$_nat" | grep -q 'rdr-anchor "cni-rdr/\*"' \
        && echo "$_nat" | grep -q '<cni-nat>'
}
podman_lines() {
    cat <<EOF
  table <cni-nat>
  nat on ${egress:-EGRESS} inet from <cni-nat> to any -> (${egress:-EGRESS})
  rdr-anchor "cni-rdr/*"
  nat-anchor "cni-rdr/*"
EOF
}
# pf_stop WHY COMMANDS: a pf of yours needs something done by hand. Without
# --show, stop here, before anything is changed.
pf_stop() {
    if [ "$show" = 1 ]; then
        printf '\n# pf: %s\n' "$1"
        printf '# host-setup.sh would stop here, before changing anything. By hand:\n'
        printf '%s\n' "$2"
        pf_plan="stop"
        return 0
    fi
    {
        echo "maia-host: pf: $1"
        echo "      Nothing has been changed. By hand, then run this again:"
        echo
        printf '%s\n' "$2" | sed 's/^/  /'
    } >&2
    exit 3
}
lines_hint="in pf.conf's order (translation rules before filter rules; the
# interface is the one your default route leaves through${egress:+, here $egress}):
$(podman_lines | sed 's/^/#/')"

# pf_plan: write (write ours, turn pf on), enable (ours is there, turn pf
# on), keep (pf runs with Podman's lines: change nothing of pf), stop.
pf_plan=""
pf_yours=0
if pf_running; then
    if pf_loaded_has_podman && [ -f "$pf_rules" ] && pf_has_podman_lines "$pf_rules"; then
        pf_plan="keep"
        pf_is_ours || pf_yours=1
    elif pf_loaded_has_podman; then
        pf_stop "pf runs with Podman's lines, but $pf_rules lacks them: they would be gone at its next reload, or after a reboot" \
            "# Add these to $pf_rules, $lines_hint
pfctl -nf $pf_rules && pfctl -f $pf_rules"
    elif [ "$pf_rules" = /etc/pf.conf ] && [ -f "$pf_conf" ] && pf_has_podman_lines "$pf_conf"; then
        pf_stop "pf runs, but without Podman's lines, which $pf_conf has: it has not been reloaded since they were added" \
            "pfctl -nf $pf_conf && pfctl -f $pf_conf"
    else
        pf_stop "pf runs, with rules that lack the lines Podman needs" \
            "# Add these to $pf_rules, $lines_hint
pfctl -nf $pf_rules && pfctl -f $pf_rules"
    fi
elif [ "$pf_rules" != /etc/pf.conf ]; then
    pf_stop "pf is off, and its rules are yours (pf_rules=$pf_rules)" \
        "# Make sure $pf_rules has these, $lines_hint
pfctl -nf $pf_rules
sysrc pf_enable=YES
service pf start"
elif [ ! -f "$pf_conf" ]; then
    [ -n "$egress" ] || die "no default route: cannot tell which interface containers' connections leave through"
    pf_plan="write"
elif pf_is_ours; then
    pf_plan="enable"
elif pf_has_podman_lines "$pf_conf"; then
    pf_stop "pf is off, and $pf_conf is yours: it is never turned on from here" \
        "pfctl -nf $pf_conf
sysrc pf_enable=YES
service pf start"
else
    pf_stop "pf is off, and $pf_conf is yours and lacks the lines Podman needs" \
        "# Add these to $pf_conf, $lines_hint
pfctl -nf $pf_conf
sysrc pf_enable=YES
service pf start"
fi
if [ "$show" = 1 ]; then
    case "$pf_plan" in
        write) printf '\n# pf: there is no %s and pf is off: step 4 writes one from Podman%ss sample, checks it, and turns pf on.\n' "$pf_conf" "'" ;;
        enable) printf '\n# pf: %s is the one host-setup.sh wrote, and pf is off: step 4 checks it and turns pf on.\n' "$pf_conf" ;;
        keep) printf '\n# pf: runs, with Podman%ss anchors and table loaded: no rule of it is loaded or changed.\n' "'" ;;
    esac
fi
# ipfw, if loaded, filters containers' traffic as well: its rules are never
# touched here.
if kldstat -q -m ipfw 2>/dev/null; then
    _default=$(sysctl -n net.inet.ip.fw.default_to_accept 2>/dev/null || echo "")
    case "$_default" in 0) _default="denies what no rule allows" ;; 1) _default="accepts what no rule denies" ;; *) _default="" ;; esac
    _note="ipfw is loaded${_default:+ (its default rule $_default)}: containers' connections, and connections to their published ports, pass your ipfw rules as well as pf. Allow the container networks there: Maia's is MAIA_NETWORK_SUBNET in .env (10.25.25.0/24 unless you chose another). Nothing of ipfw is changed here."
    if [ "$show" = 1 ]; then printf '\n# Note: %s\n' "$_note"; else say "$_note"; fi
fi

# --- 1 packages ------------------------------------------------------------------------
step "1. Podman, its name service for container networks (cni-dnsname, and the dnsmasq it runs), Docker Compose"
missing=""
for p in podman-suite cni-dnsname dnsmasq docker-compose; do
    pkg info -e "$p" || missing="$missing $p"
done
if [ -n "$missing" ]; then
    [ "$show" = 1 ] || say "installing:$missing"
    run "env ASSUME_ALWAYS_YES=yes pkg install -y$missing"
else
    done_ "podman-suite cni-dnsname dnsmasq docker-compose are installed"
fi

# --- pf: what will be loaded, checked now that Podman's sample is installed -----------
# The pf.conf to write, or the one written before: pf must accept it, and no
# rule in it may block anything.
if { [ "$pf_plan" = write ] || [ "$pf_plan" = enable ]; } && [ "$show" = 0 ]; then
    [ -f "$pf_sample" ] || die "Podman's sample pf.conf is not at $pf_sample"
    pf_tmp=$(mktemp /tmp/maia-pf.conf.XXXXXX)
    if [ "$pf_plan" = write ]; then pf_ours >"$pf_tmp"; else cat "$pf_conf" >"$pf_tmp"; fi
    kldload -n pf
    if ! parsed=$(pfctl -nvf "$pf_tmp" 2>&1); then
        echo "$parsed" >&2
        rm -f "$pf_tmp"
        die "pf does not accept $([ "$pf_plan" = write ] && echo "the pf.conf written from Podman's sample" || echo "$pf_conf") (above); nothing of pf was changed"
    fi
    if echo "$parsed" | grep -q '^block'; then
        echo "$parsed" | grep '^block' >&2
        rm -f "$pf_tmp"
        die "$([ "$pf_plan" = write ] && echo "the pf.conf written from Podman's sample" || echo "$pf_conf") would block traffic (above), which Podman's sample never did; it was not loaded, and nothing of pf was changed"
    fi
fi

# --- 2 fdescfs --------------------------------------------------------------------------
step "2. fdescfs on /dev/fd, which Podman needs, now and at boot"
if ! mount -t fdescfs | grep -q ' on /dev/fd '; then
    run "mount -t fdescfs fdesc /dev/fd"
else
    done_ "fdescfs is mounted on /dev/fd"
fi
if ! grep -Eq '^[^#]*[[:space:]]/dev/fd[[:space:]]+fdescfs' /etc/fstab; then
    run "printf 'fdesc\\t/dev/fd\\tfdescfs\\trw\\t0\\t0\\n' >>/etc/fstab"
    [ "$show" = 1 ] || say "fdescfs on /dev/fd is in /etc/fstab"
else
    done_ "fdescfs is in /etc/fstab"
fi

# --- 3 storage ---------------------------------------------------------------------------
step "3. Where Podman keeps images: a ZFS dataset at /var/db/containers (plain directories, vfs, without ZFS)"
storage_conf=/usr/local/etc/containers/storage.conf
# The ZFS dataset mounted at /var/db/containers, if any: Podman's zfs driver
# keeps its images in datasets below it.
containers_dataset() {
    zfs list -H -o name,mountpoint /var/db/containers 2>/dev/null \
        | awk '$2 == "/var/db/containers" { print $1 }'
}
# switch_driver FROM TO WHY: storage.conf names the TO driver, not FROM.
switch_driver() {
    if [ -f "$storage_conf" ]; then
        if grep -q "^driver = \"$1\"" "$storage_conf"; then
            run "sed -i '' -e 's/^driver = \"$1\"/driver = \"$2\"/' $storage_conf"
            [ "$show" = 1 ] || say "$3"
        else
            done_ "$storage_conf names the $2 driver"
        fi
    elif [ "$show" = 1 ]; then
        echo "# $storage_conf comes with step 1; if it names the $1 driver:"
        echo "grep -q '^driver = \"$1\"' $storage_conf && sed -i '' -e 's/^driver = \"$1\"/driver = \"$2\"/' $storage_conf"
    fi
}
dataset=$(containers_dataset) || dataset=""
if [ -z "$dataset" ] && root_dataset=$(zfs list -H -o name / 2>/dev/null); then
    new_dataset=${root_dataset%%/*}/containers
    if ! zfs list -H -o name "$new_dataset" >/dev/null 2>&1; then
        run "zfs create -o mountpoint=/var/db/containers $new_dataset"
        [ "$show" = 1 ] || say "images are kept in the ZFS dataset $new_dataset"
        dataset=$new_dataset
    fi
fi
if [ -n "$dataset" ]; then
    [ "$dataset" = "${new_dataset:-}" ] || done_ "images in the ZFS dataset $dataset"
    switch_driver vfs zfs "images are kept in the ZFS dataset $dataset (those kept as plain directories before are no longer seen)"
elif ! zfs list -H -o name / >/dev/null 2>&1; then
    switch_driver zfs vfs "the root is not on ZFS and no ZFS dataset is at /var/db/containers: images are kept as plain directories (vfs)"
fi

# --- 4 pf ----------------------------------------------------------------------------------
step "4. pf: on now and at boot, with net.pf.filter_local (published ports answer this host's own connections too)"
case "$pf_plan" in
    write)
        if [ "$show" = 1 ]; then
            echo "kldload -n pf"
            echo "cat >$pf_conf <<'EOF'"
            pf_ours
            echo "EOF"
            echo "pfctl -nvf $pf_conf    # it is checked first: no rule in it may block anything"
        else
            install -m 0644 "$pf_tmp" "$pf_conf"
            rm -f "$pf_tmp"
            say "$pf_conf written from Podman's sample, for $egress"
        fi
        ;;
    enable)
        done_ "$pf_conf is the one host-setup.sh wrote"
        if [ "$show" = 1 ]; then echo "kldload -n pf"; echo "pfctl -nvf $pf_conf    # checked again: no rule in it may block anything"; else rm -f "$pf_tmp"; fi
        ;;
    keep) done_ "pf runs, with Podman's anchors and table loaded" ;;
    stop) printf '#   (by hand: see "pf" above)\n' ;;
esac
if [ "$pf_plan" = write ] || [ "$pf_plan" = enable ] || { [ "$pf_plan" = keep ] && [ "$pf_yours" = 0 ]; }; then
    if [ "$(sysctl -n net.pf.filter_local 2>/dev/null || echo 0)" != 1 ]; then
        run "sysctl net.pf.filter_local=1"
    else
        done_ "net.pf.filter_local is 1"
    fi
    if ! grep -q '^net.pf.filter_local=1' /etc/sysctl.conf 2>/dev/null; then
        run "echo 'net.pf.filter_local=1' >>/etc/sysctl.conf"
    else
        done_ "net.pf.filter_local=1 is in /etc/sysctl.conf"
    fi
    if [ "$(sysrc -n pf_enable 2>/dev/null)" != YES ]; then
        run "sysrc -q pf_enable=YES"
    else
        done_ "pf_enable=YES"
    fi
    if [ "$pf_plan" != keep ]; then
        run "service pf start >/dev/null"
        [ "$show" = 1 ] || say "pf is on"
    fi
elif [ "$pf_plan" = keep ]; then
    # A pf of yours: net.pf.filter_local changes what your own redirect
    # rules do, so it is only noted.
    _notes=""
    [ "$(sysctl -n net.pf.filter_local 2>/dev/null || echo 0)" = 1 ] \
        || _notes="net.pf.filter_local is 0: published ports do not answer connections from this host itself (sysctl net.pf.filter_local=1, and the same line in /etc/sysctl.conf, if you want them to; it applies to your own redirect rules as well)."
    [ "$(sysrc -n pf_enable 2>/dev/null)" = YES ] \
        || _notes="${_notes:+$_notes }pf_enable is not YES: after a reboot pf will not run, and containers will have no outgoing connections (sysrc pf_enable=YES)."
    if [ -n "$_notes" ]; then
        if [ "$show" = 1 ]; then printf '# Note: %s\n' "$_notes"; else say "a pf of your own runs, with Podman's lines. Not changed: $_notes"; fi
    elif [ "$show" = 0 ]; then
        say "a pf of your own runs, with Podman's lines; it was not changed"
    fi
fi

# --- 5 the PATH of Podman's services ----------------------------------------------------------
# rc.subr sources /etc/rc.conf.d/NAME in the service's own shell before it
# starts it, so a PATH exported there reaches the service whatever its rc.d
# script does (Podman's start their daemons with start functions of their own,
# which rc.subr's NAME_env does not reach). A file of yours there keeps what it
# holds; these lines are added once.
step "5. Podman's rc.d services run with /usr/local/sbin (dnsmasq) in their PATH"
marker="# Maia's freebsd/host-setup.sh: Podman runs dnsmasq, in /usr/local/sbin"
path_changed=0
for service in podman podman_service; do
    if ! grep -qxF "$marker" "/etc/rc.conf.d/$service" 2>/dev/null; then
        run "mkdir -p /etc/rc.conf.d && printf '%s\\n' \"$marker\" 'PATH=/sbin:/bin:/usr/sbin:/usr/bin:/usr/local/sbin:/usr/local/bin' 'export PATH' >>/etc/rc.conf.d/$service"
        path_changed=1
    else
        done_ "/etc/rc.conf.d/$service sets the PATH"
    fi
done
[ "$path_changed" = 0 ] || [ "$show" = 1 ] || say "Podman's services run with /usr/local/sbin in their PATH (/etc/rc.conf.d)"

# --- 6 services ----------------------------------------------------------------------------
step "6. Podman's API socket (for Docker Compose), Podman's start of restart: always containers at boot, and maia_healthchecks (the containers' health checks)"
if cmp -s "$here/maia-healthchecks" /usr/local/libexec/maia-healthchecks \
        && cmp -s "$here/rc.d/maia_healthchecks" /usr/local/etc/rc.d/maia_healthchecks; then
    done_ "maia_healthchecks is installed"
else
    run "install -m 0755 $here/maia-healthchecks /usr/local/libexec/maia-healthchecks"
    run "install -m 0555 $here/rc.d/maia_healthchecks /usr/local/etc/rc.d/maia_healthchecks"
fi
_enable=""
for s in podman podman_service maia_healthchecks; do
    [ "$(sysrc -n "${s}_enable" 2>/dev/null)" = YES ] || _enable="$_enable ${s}_enable=YES"
done
if [ -n "$_enable" ]; then
    run "sysrc -q$_enable >/dev/null"
else
    done_ "podman, podman_service and maia_healthchecks start at boot"
fi
if [ "$show" = 1 ]; then
    if ! service podman_service status >/dev/null 2>&1; then
        echo "service podman_service start"
    elif [ "$path_changed" = 1 ]; then
        echo "service podman_service restart"
    else
        done_ "podman_service runs"
    fi
    service maia_healthchecks status >/dev/null 2>&1 && done_ "maia_healthchecks runs" || echo "service maia_healthchecks start"
    echo
    if [ "$pf_plan" = stop ]; then
        echo "# host-setup.sh would stop at pf, before all of this: do what \"pf\" says, then run it."
        exit 3
    fi
    echo "# Afterwards \"podman compose\" runs Maia's Compose files."
    exit 0
fi
[ -x /usr/local/etc/rc.d/podman_service ] || die "Podman's API service (rc.d/podman_service) is not installed; Docker Compose needs it"
if ! service podman_service status >/dev/null 2>&1; then
    service podman_service start >/dev/null
elif [ "$path_changed" = 1 ]; then
    service podman_service restart >/dev/null
fi
service maia_healthchecks status >/dev/null 2>&1 || service maia_healthchecks start >/dev/null
say "Podman's API socket, the start at boot and maia_healthchecks are on"
