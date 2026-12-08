#!/bin/sh
# What of Maia's Linux setup has a FreeBSD counterpart under Podman? Run as
# root after trial.sh, in the same machine: Podman is installed, pf is on and
# the FreeBSD images are pulled. .github/workflows/freebsd-oci.yml runs both.
#
# Each line is a finding, not a test to pass:
#   yes   it works as Maia needs it
#   no    it does not, or not without a change on the host; the line says what
#   FAIL  the check itself could not be done, so nothing was learned
# Only FAIL makes the run fail.
#
#   A  packages: the FreeBSD counterpart of every package the Linux images use
#   B  the base system: which tools the runtime images have
#   C  health checks: run on their own? kept in a built image?
#   D  a memory ceiling for a container
#   E  log size caps
#   F  resolvers of your own next to container names (MAIA_DNS_RESOLVERS)
#   G  pf rules that let only some subnets reach a published port
#   H  restart policies, after a crash and at boot
#   I  Compose: a small file with every Compose feature Maia's compose.yaml uses
set -u

release=${FREEBSD_OCI_RELEASE:-15.1}
image=${FREEBSD_OCI_IMAGE:-ghcr.io/freebsd/freebsd-runtime:$release}
tools=${FREEBSD_OCI_TOOLS_IMAGE:-ghcr.io/freebsd/freebsd-notoolchain:$release}
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
work=$(mktemp -d /tmp/oci-features.XXXXXX)
results=""
broken=0

note()     { printf '\n=== %s\n' "$*"; }
say_yes()  { printf 'yes  - %s\n' "$*"; results="$results
yes  - $*"; }
say_no()   { printf 'no   - %s\n' "$*"; results="$results
no   - $*"; }
broken()   { printf 'FAIL - %s\n' "$*"; results="$results
FAIL - $*"; broken=$((broken + 1)); }
show()     { sed 's/^/     /'; }
now()      { date +%s; }
times=""
timed()    { times="$times
     $1: $(($(now) - $2)) s"; }
address_of() { podman inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$1" 2>/dev/null; }

egress=$(route -n get default 2>/dev/null | awk '/interface:/ { print $2 }')
host_ip=$(ifconfig "$egress" 2>/dev/null | awk '$1 == "inet" { print $2; exit }')
jails=""
epairs=""
stub_pid=""
api_pid=""
runner_pid=""

cleanup() {
    for _j in $jails; do jail -r "$_j" >/dev/null 2>&1; done
    for _e in $epairs; do ifconfig "$_e" destroy >/dev/null 2>&1; done
    [ -z "$stub_pid" ] || kill "$stub_pid" 2>/dev/null
    [ -z "$api_pid" ] || kill "$api_pid" 2>/dev/null
    [ -z "$runner_pid" ] || kill "$runner_pid" 2>/dev/null
    if [ -f /etc/pf.conf.features ]; then
        mv -f /etc/pf.conf.features /etc/pf.conf
        pfctl -f /etc/pf.conf >/dev/null 2>&1
    fi
    podman rm -f -a >/dev/null 2>&1
    podman network rm -f maia-features >/dev/null 2>&1
    podman volume prune -f >/dev/null 2>&1
    rm -rf "$work"
}
trap cleanup EXIT

pkg install -y cni-dnsname >/dev/null 2>&1 || true
echo "net.inet.ip.forwarding: $(sysctl -n net.inet.ip.forwarding)"

# --- A. Packages --------------------------------------------------------------------------
# What the Linux images install (Dockerfile on main), and what FreeBSD's
# package repository has for each. A line is IMAGE|WHAT|PATTERN, the pattern a
# pkg glob for the package name.
note "A. Packages: FreeBSD's counterparts of the Linux images' packages"
t=$(now)
pkg update -q >/dev/null 2>&1 || true
echo "     repository: $(pkg -vv 2>/dev/null | awk '/url *:/ { print $3; exit }')"
set -f
while IFS='|' read -r _image _what _patterns; do
    case "$_image" in ''|'#'*) continue ;; esac
    _found=""; _missing=""
    for _pattern in $_patterns; do
        _one=$(pkg rquery -g '%n-%v' "$_pattern" 2>/dev/null | sort -V | tr '\n' ' ')
        if [ -n "$_one" ]; then _found="$_found$_one"; else _missing="$_missing $_pattern"; fi
    done
    if [ -z "$_missing" ]; then
        say_yes "$_image: $_what: ${_found% }"
    else
        say_no "$_image: $_what: nothing matches${_missing}${_found:+; found: ${_found% }}"
    fi
done <<'EOF'
database|MariaDB 12.3 server|mariadb123-server
database|MariaDB servers in the repository|mariadb*-server
database|MariaDB 12.3 client|mariadb123-client
database|Perl's DBD::mysql|p5-DBD-mysql*
database|Perl's DBD::MariaDB|p5-DBD-MariaDB
mx|Postfix|postfix*
web|Apache|apache24
web|PHP versions|php8?
web|PHP for Apache|mod_php8?
web|PHP 8.5 (the newest PHP that FreeBSD builds mcrypt for)|php85 mod_php85
web|PHP 8.5's mcrypt|php85-mcrypt
web|PHP 8.5 modules for the databases|php85-mysqli php85-pdo_mysql php85-pgsql php85-pdo_pgsql
web|PHP 8.5 modules Debian's packages hold|php85-mbstring php85-bcmath php85-gd php85-ldap php85-xml php85-dom php85-simplexml php85-xmlreader php85-xmlwriter
web|PHP 8.5 modules Debian builds into PHP|php85-session php85-ctype php85-iconv php85-filter php85-tokenizer php85-fileinfo php85-zlib php85-openssl
web|PEAR for PHP 8.5|php85-pear
web|PEAR modules Maia installs, for PHP 8.5|php85-pear-Mail_Mime php85-pear-Mail_mimeDecode php85-pear-Pager php85-pear-Net_Socket php85-pear-Net_SMTP php85-pear-Net_POP3 php85-pear-Auth_SASL php85-pear-Log
web|Smarty 3 for PHP 8.5|smarty3-php85
web|PHP 8.6's mcrypt (not built by FreeBSD's port when last checked)|php86-mcrypt
web|Smarty 3|*smarty3*
perl-base|Perl|perl5*
perl-base|DBI and DBD::Pg|p5-DBI p5-DBD-Pg
perl-base|PostgreSQL clients|postgresql1?-client
perl-base|IO::Socket::SSL, Authen::SASL|p5-IO-Socket-SSL p5-Authen-SASL
perl-base|SpamAssassin|spamassassin
perl-base|Template Toolkit, Data::UUID|p5-Template-Toolkit p5-Data-UUID
perl-base|Text::CSV, Net::LDAP|p5-Text-CSV p5-perl-ldap
perl-base|Crypt::Blowfish|p5-Crypt-Blowfish
perl-base|Encode::HanExtra|p5-Encode-HanExtra
scan|MIME::Tools, Net::Server, Archive::Zip|p5-MIME-Tools p5-Net-Server p5-Archive-Zip
scan|Convert::TNEF, Convert::UUlib, Unix::Syslog|p5-Convert-TNEF p5-Convert-UUlib p5-Unix-Syslog
scan|Mail::SPF, Mail::DKIM, Net::CIDR::Lite|p5-Mail-SPF p5-Mail-DKIM p5-Net-CIDR-Lite
scan|Encode::Detect, LWP, LWP https, Net::DNS|p5-Encode-Detect p5-libwww p5-LWP-Protocol-https p5-Net-DNS
scan|Razor|razor-agents
scan|Pyzor|*pyzor*
scan|ClamAV|clamav
scan|GnuPG, curl|gnupg curl
scan|unpackers|lzop cabextract arc arj nomarch lha rpm2cpio
scan|7-Zip|7-zip* p7zip
scan|unrar (non-free)|unrar*
scan|DCC (never in published images)|dcc-dccd
compose|Compose for Podman|*podman-compose*
compose|Docker Compose|docker-compose*
EOF
set +f
# The package options that decide whether a package is enough.
for _p in postfix clamav spamassassin; do
    _opts=$(pkg rquery '%Ok=%Ov' "$_p" 2>/dev/null | tr '\n' ' ')
    [ -z "$_opts" ] || echo "     $_p options: $_opts"
done
_postfix_maps=$(pkg rquery '%Ok=%Ov' postfix 2>/dev/null | grep -i -e '^MYSQL=' -e '^PGSQL=' | tr '\n' ' ')
case "$_postfix_maps" in
    *MYSQL=on*PGSQL=on* | *PGSQL=on*MYSQL=on*) say_yes "mx: the postfix package has MySQL and PostgreSQL lookup tables ($_postfix_maps)" ;;
    *) say_no "mx: the postfix package lacks MySQL or PostgreSQL lookup tables (${_postfix_maps:-no such options}); a flavor or our own build is needed" ;;
esac
_clamav_rar=$(pkg rquery '%Ok=%Ov' clamav 2>/dev/null | grep -i 'rar' | tr '\n' ' ')
echo "     clamav's RAR option: ${_clamav_rar:-none listed}"
timed "querying the package repository" "$t"

# --- B. The base system -----------------------------------------------------------------
note "B. Tools in the runtime images"
for _img in "$image" "$tools"; do
    _have=""; _lack=""
    for _tool in sh bash cron newsyslog syslogd logger daemon pw su install getent awk sed find xargs \
                 tr env chown id hostname date stat mktemp timeout nc openssl fetch curl pkg sysrc service local-unbound perl; do
        if podman run --rm "$_img" sh -c "command -v $_tool" >/dev/null 2>&1; then _have="$_have $_tool"; else _lack="$_lack $_tool"; fi
    done
    echo "     $_img"
    echo "       has:$_have"
    echo "       lacks:${_lack:- nothing}"
done

# --- C. Health checks -------------------------------------------------------------------
# Maia's start order waits for maia-database to report healthy. On Linux,
# Podman runs health checks from systemd timers; FreeBSD has no systemd.
note "C. Health checks"
podman run -d --name hc --health-cmd 'test -f /tmp/ready' --health-interval 2s --health-retries 1 \
    --health-start-period 0s "$tools" sh -c 'touch /tmp/ready; sleep 600' >"$work/hc.log" 2>&1 \
    || { show <"$work/hc.log"; broken "a container with a health check would not start"; }
sleep 15
status=$(podman inspect -f '{{.State.Health.Status}}' hc 2>&1)
echo "     after 15 s with a 2 s interval, the status is: $status"
if [ "$status" = healthy ]; then
    say_yes "health checks run on their own"
else
    say_no "health checks do not run on their own (status '$status' after 15 s); nothing schedules them without systemd"
    if podman healthcheck run hc >"$work/hcrun.log" 2>&1; then :; fi
    status=$(podman inspect -f '{{.State.Health.Status}}' hc 2>&1)
    if [ "$status" = healthy ]; then
        say_yes "\"podman healthcheck run\" works when something calls it: the status is then healthy"
    else
        show <"$work/hcrun.log"
        say_no "\"podman healthcheck run\" does not make it healthy either ($status)"
    fi
fi
podman rm -f hc >/dev/null 2>&1
mkdir -p "$work/hcimage"
printf 'FROM %s\nHEALTHCHECK --interval=5s CMD true\nCMD ["sleep", "600"]\n' "$tools" >"$work/hcimage/Containerfile"
for _format in oci docker; do
    podman build --format "$_format" -t "maia-features-hc-$_format" "$work/hcimage" >"$work/hcbuild.log" 2>&1 \
        || { tail -n 5 "$work/hcbuild.log" | show; broken "building an image with HEALTHCHECK, --format $_format"; continue; }
    if podman image inspect "maia-features-hc-$_format" 2>/dev/null | grep -q -i '"healthcheck"'; then
        say_yes "an image built with --format $_format keeps its HEALTHCHECK"
    else
        grep -i healthcheck "$work/hcbuild.log" | show
        say_no "an image built with --format $_format loses its HEALTHCHECK"
    fi
done

# --- D. A memory ceiling ------------------------------------------------------------------
# maia-scan gets mem_limit (MAIA_SCAN_MEMORY) on Linux. FreeBSD's resource
# limits (rctl) need kern.racct.enable=1, a boot-time setting.
note "D. A memory ceiling"
echo "     kern.racct.enable: $(sysctl -n kern.racct.enable 2>/dev/null || echo 'not in this kernel')"
rctl 2>&1 | head -n 2 | show
out=$(podman run --rm --memory 64m "$tools" sh -c 'x=$(head -c 200000000 /dev/zero | tr "\000" a); echo "held ${#x} bytes"' 2>&1)
status=$?
echo "     --memory 64m, then 200 MB held in a shell variable: exit $status, '$(echo "$out" | tail -n 2 | tr '\n' ' ')'"
case "$out" in
    *"held 200000000 bytes"*) say_no "--memory 64m is accepted but not enforced here (kern.racct.enable is not 1)" ;;
    *) if [ "$status" != 0 ]; then say_yes "--memory 64m stops a container that goes past it"; else broken "the memory check gave no clear answer"; fi ;;
esac

# --- E. Log size caps ---------------------------------------------------------------------
note "E. Log size caps"
podman run --name logs --log-driver k8s-file --log-opt max-size=1m "$tools" sh -c \
    'i=0; while [ $i -lt 40000 ]; do echo 0123456789012345678901234567890123456789012345678901234567890123456789; i=$((i + 1)); done' \
    >/dev/null 2>"$work/logs.err" || { show <"$work/logs.err"; broken "a container with a capped log would not run"; }
path=$(podman inspect -f '{{.HostConfig.LogConfig.Path}}' logs 2>/dev/null)
size=$(stat -f %z "$path" 2>/dev/null || echo 0)
echo "     2.8 MB written; the log file holds $size bytes ($path)"
if [ "$size" -gt 0 ] && [ "$size" -le 1100000 ]; then
    say_yes "k8s-file with max-size=1m keeps the log at 1 MB"
else
    say_no "k8s-file with max-size=1m does not cap the log ($size bytes)"
fi
podman rm -f logs >/dev/null 2>&1
if podman run --rm --log-driver json-file --log-opt max-size=1m "$tools" true >"$work/json.log" 2>&1; then
    say_yes "--log-driver json-file, as compose.yaml names it, is accepted"
else
    show <"$work/json.log"
    say_no "--log-driver json-file is refused"
fi

# --- F. Resolvers of your own next to container names ----------------------------------------
# maia-scan and maia-mx get "dns:" from compose.dns.yaml and still have to
# find maia-database by name. A stub resolver on this machine stands in for
# the resolver named; it answers whoami.maia-test and nothing else.
note "F. Resolvers of your own (--dns) and container names"
t=$(now)
if pkg install -y p5-Net-DNS >"$work/netdns.log" 2>&1; then
    STUB_LISTEN=$host_ip STUB_PORT=53 perl "$root/tests/dns-stub.pl" >"$work/stub.log" 2>&1 &
    stub_pid=$!
    sleep 2
    head -n 1 "$work/stub.log" | show
else
    tail -n 5 "$work/netdns.log" | show
    broken "Net::DNS for the stub resolver would not install"
fi
timed "installing Net::DNS for the stub resolver" "$t"
podman network create maia-features >/dev/null 2>&1 || broken "podman network create maia-features"
podman run -d --name peer --network maia-features "$tools" sh -c 'nc -lk 8080 </dev/null >/dev/null' >/dev/null 2>&1
sleep 2
lookup='cat /etc/resolv.conf; for n in whoami.maia-test peer github.com; do printf "%s -> %s\n" "$n" "$(getent hosts $n | awk "{print \$1}")"; done'
echo "     without --dns:"
plain=$(podman run --rm --network maia-features "$tools" sh -c "$lookup" 2>&1)
echo "$plain" | show
echo "     with --dns $host_ip:"
named=$(podman run --rm --network maia-features --dns "$host_ip" "$tools" sh -c "$lookup" 2>&1)
echo "$named" | show
case "$named" in
    *"whoami.maia-test -> 192.0.2.10"*) say_yes "with --dns, outside names go to the resolver named" ;;
    *) say_no "with --dns, the resolver named is not asked for outside names" ;;
esac
case "$named" in
    *"peer -> 10."*) say_yes "with --dns, another container's name still resolves" ;;
    *) say_no "with --dns, another container's name no longer resolves: --dns replaces the network's name service" ;;
esac
case "$plain" in
    *"github.com -> "[0-9]*)
        case "$named" in
            *"github.com -> "[0-9]*) say_no "with --dns, a name only this host's resolvers know still resolves: they are still asked" ;;
            *) say_yes "with --dns, this host's resolvers are left out" ;;
        esac ;;
    *) echo "     github.com does not resolve here even without --dns; whether the host's resolvers are left out is not known" ;;
esac
echo "     what the stub resolver was asked:"
grep '^query' "$work/stub.log" | sort | uniq -c | show

# --- G. pf rules for published ports ------------------------------------------------------
# Podman's redirects are "rdr pass" rules in anchors under cni-rdr: "pass"
# means pf's filter rules never see the redirected connection, as Docker's
# published ports go around ufw. A "no rdr" rule before the anchor keeps the
# redirect from happening for everyone but your server subnets. Two vnet jails
# stand in for other servers: 192.168.251.2 (allowed) and 192.168.252.2.
note "G. pf: only some subnets reach a published port"
# stand_in NAME N: a vnet jail at 192.168.N.2, routed through 192.168.N.1 here.
stand_in() {
    _a=$(ifconfig epair create) || return 1
    _b=${_a%a}b
    epairs="$epairs $_a"
    jail -c name="maiafw$1" path=/ vnet persist host.hostname="maiafw$1" >/dev/null || return 1
    jails="$jails maiafw$1"
    ifconfig "$_a" inet "192.168.$2.1/24" up
    ifconfig "$_b" vnet "maiafw$1"
    jexec "maiafw$1" ifconfig "$_b" inet "192.168.$2.2/24" up
    jexec "maiafw$1" ifconfig lo0 inet 127.0.0.1/8 up
    jexec "maiafw$1" route -q add default "192.168.$2.1" >/dev/null
}
# reach NAME PORT: can that stand-in connect to this host's published port?
reach() { jexec "maiafw$1" nc -z -w 3 "$host_ip" "$2" >/dev/null 2>&1; }
if kldload -n if_epair 2>/dev/null; stand_in allowed 251 && stand_in other 252; then
    podman run -d --name target --network maia-features -p 3306:8080 -p 10025:8080 "$tools" \
        sh -c 'nc -lk 8080 </dev/null >/dev/null' >/dev/null 2>&1 || broken "the target container would not start"
    sleep 3
    if reach allowed 3306 && reach other 3306; then
        echo "     without rules of our own, both stand-ins reach $host_ip:3306"
    else
        broken "the stand-ins cannot reach $host_ip:3306 even without rules of our own"
    fi
    echo "     pf.conf, our lines before rdr-anchor:"
    cp /etc/pf.conf /etc/pf.conf.features
    # Translation rules come before filter rules in pf.conf: the "no rdr"
    # goes before Podman's rdr-anchor, the "block" at the end.
    awk -v ext="$egress" '
        /^rdr-anchor "cni-rdr\/\*"/ {
            print "table <maia_servers> { 192.168.251.0/24 }"
            print "no rdr inet proto tcp from ! <maia_servers> to (" ext ") port { 3306 10024 10025 }"
        }
        { print }
        END { print "block in quick inet proto tcp from ! <maia_servers> to (" ext ") port { 3306 10024 10025 }" }' \
        /etc/pf.conf.features >/etc/pf.conf
    grep -v -e '^#' -e '^$' /etc/pf.conf | show
    anchors_before=$(pfctl -a cni-rdr -s Anchors 2>/dev/null | wc -l | tr -d ' ')
    if pfctl -f /etc/pf.conf >"$work/pfload.log" 2>&1; then
        anchors_after=$(pfctl -a cni-rdr -s Anchors 2>/dev/null | wc -l | tr -d ' ')
        if [ "$anchors_after" = "$anchors_before" ] && [ "$anchors_after" -gt 0 ]; then
            say_yes "reloading pf.conf keeps Podman's redirects ($anchors_after anchors under cni-rdr)"
        else
            say_no "reloading pf.conf drops Podman's redirects ($anchors_before anchors before, $anchors_after after)"
        fi
        for port in 3306 10025; do
            if reach allowed "$port"; then
                say_yes "with the rules, the allowed subnet still reaches $host_ip:$port"
            else
                say_no "with the rules, the allowed subnet no longer reaches $host_ip:$port"
            fi
            if reach other "$port"; then
                say_no "with the rules, another subnet still reaches $host_ip:$port"
            else
                say_yes "with the rules, another subnet does not reach $host_ip:$port"
            fi
        done
        if podman run --rm --network maia-features "$tools" nc -z -w 3 target 8080 >/dev/null 2>&1; then
            say_yes "with the rules, containers still reach each other by name"
        else
            say_no "with the rules, a container no longer reaches another by name"
        fi
        mv -f /etc/pf.conf.features /etc/pf.conf
        pfctl -f /etc/pf.conf >/dev/null 2>&1
        if reach other 3306; then
            echo "     taken out again, the other stand-in reaches $host_ip:3306 once more"
        else
            broken "after taking the rules out, the other stand-in still cannot reach $host_ip:3306"
        fi
    else
        show <"$work/pfload.log"
        mv -f /etc/pf.conf.features /etc/pf.conf
        broken "pf would not load the rules"
    fi
    podman rm -f target >/dev/null 2>&1
else
    broken "the vnet jails standing in for other servers could not be made"
fi

# --- H. Restart policies --------------------------------------------------------------------
note "H. Restart policies"
echo "     what the podman rc script starts at boot:"
grep -v '^[[:space:]]*#' /usr/local/etc/rc.d/podman 2>/dev/null | grep -i -e 'podman.*start' -e 'restart-policy' | show
for _policy in unless-stopped always on-failure no; do
    podman run -d --name "crash-$_policy" --restart "$_policy" "$tools" sh -c 'sleep 4; exit 1' >/dev/null 2>&1 \
        || broken "a container with --restart $_policy would not start"
done
sleep 25
for _policy in unless-stopped always on-failure no; do
    count=$(podman inspect -f '{{.RestartCount}}' "crash-$_policy" 2>/dev/null)
    state=$(podman inspect -f '{{.State.Status}}' "crash-$_policy" 2>/dev/null)
    case "$_policy:${count:-0}" in
        no:0) say_yes "--restart no: not started again after it exits (state $state)" ;;
        no:*) say_no "--restart no: started again $count times" ;;
        *:0) say_no "--restart $_policy: not started again after it exits with status 1 (state $state)" ;;
        *) say_yes "--restart $_policy: started again after it exits with status 1 ($count times in 25 s)" ;;
    esac
done
podman rm -f crash-unless-stopped crash-always crash-on-failure crash-no >/dev/null 2>&1
# At boot: containers made but never started stand in for those that were
# running when the host went down.
for _policy in unless-stopped always no; do
    podman create --name "boot-$_policy" --restart "$_policy" "$tools" sleep 600 >/dev/null 2>&1
done
sysrc -q podman_enable=YES >/dev/null
service podman start >"$work/podman-rc.log" 2>&1 || service podman onestart >>"$work/podman-rc.log" 2>&1
tail -n 3 "$work/podman-rc.log" | show
sleep 3
for _policy in unless-stopped always no; do
    state=$(podman inspect -f '{{.State.Status}}' "boot-$_policy" 2>/dev/null)
    case "$_policy:$state" in
        no:running) say_no "at boot (service podman start), --restart no is started too" ;;
        no:*) say_yes "at boot (service podman start), --restart no is left alone" ;;
        *:running) say_yes "at boot (service podman start), --restart $_policy is started" ;;
        *) say_no "at boot (service podman start), --restart $_policy is not started (state $state)" ;;
    esac
done
podman rm -f boot-unless-stopped boot-always boot-no >/dev/null 2>&1

# --- I. Compose -------------------------------------------------------------------------------
# A small project with every Compose feature Maia's compose.yaml uses:
# profiles chosen in .env, COMPOSE_FILE in .env with a second file named by
# its full path, env_file, depends_on with service_healthy and required:
# false, a health check, restart, json-file logging with caps, mem_limit, a
# published port, a named volume, a fixed subnet, and dns: from the second file.
note "I. Compose"
t=$(now)
providers=""
for _pattern in '*podman-compose*' 'docker-compose*'; do
    _name=$(pkg rquery -g '%n' "$_pattern" 2>/dev/null | head -n 1)
    [ -n "$_name" ] || continue
    if pkg install -y "$_name" >"$work/compose-pkg.log" 2>&1; then
        echo "     installed $_name $(pkg query '%v' "$_name")"
    else
        tail -n 5 "$work/compose-pkg.log" | show
        broken "pkg install $_name"
    fi
done
timed "installing Compose" "$t"
# Docker Compose is installed as a plugin of the docker command, not on PATH.
for _bin in docker-compose /usr/local/lib/docker/cli-plugins/docker-compose podman-compose; do
    if command -v "$_bin" >/dev/null 2>&1 || [ -x "$_bin" ]; then
        case "$providers" in *docker-compose*) [ "${_bin##*/}" = docker-compose ] && continue ;; esac
        providers="$providers $_bin"
    fi
done
echo "     Compose programs found:${providers:- none}"
[ -n "$providers" ] || say_no "no Compose program for Podman in FreeBSD's packages"
echo "     podman compose picks: $(timeout 30 podman compose version 2>&1 | head -n 3 | tr '\n' ' ')"

project=$work/compose
mkdir -p "$project"
cat >"$project/compose.yaml" <<'EOF'
name: maiatrial
x-common: &common
  restart: unless-stopped
  env_file:
    - path: .env
      required: false
  logging:
    driver: json-file
    options:
      max-size: 1m
      max-file: "3"
x-needs-db: &needs-db
  db:
    condition: service_healthy
    required: false
services:
  db:
    <<: *common
    profiles: [database]
    image: ${TRIAL_IMAGE}
    command: ["sh", "-c", "sleep 3; touch /tmp/ready; exec nc -lk 3306 </dev/null >/dev/null"]
    healthcheck:
      test: ["CMD", "test", "-f", "/tmp/ready"]
      interval: 3s
      timeout: 2s
      retries: 3
      start_period: 1s
    volumes:
      - data:/data
  app:
    <<: *common
    profiles: [app]
    image: ${TRIAL_IMAGE}
    command: ["sh", "-c", "exec nc -lk 8080 </dev/null >/dev/null"]
    mem_limit: 256m
    memswap_limit: 256m
    ports:
      - "18090:8080"
    depends_on: *needs-db
  other:
    <<: *common
    profiles: [other]
    image: ${TRIAL_IMAGE}
    command: ["sleep", "600"]
networks:
  default:
    ipam:
      config:
        - subnet: 10.25.25.0/24
volumes:
  data:
EOF
cat >"$project/compose.dns.yaml" <<'EOF'
services:
  app:
    dns: ["192.0.2.53"]
EOF
cat >"$project/.env" <<EOF
COMPOSE_PROFILES=database,app
COMPOSE_FILE=compose.yaml:$project/compose.dns.yaml
TRIAL_IMAGE=$tools
MAIA_TRIAL=from-env-file
EOF
# cid SERVICE: the container Compose made for that service.
cid() {
    podman ps -a -q --filter label=com.docker.compose.project=maiatrial --filter "label=com.docker.compose.service=$1" | head -n 1
}
# run_compose ARGS...: the current Compose program in the project's folder,
# given at most 2 minutes, then killed. With $exported set, COMPOSE_PROFILES and
# COMPOSE_FILE are also in the environment, not only in .env.
run_compose() {
    (
        cd "$project" || exit 1
        if [ -n "$exported" ]; then
            COMPOSE_PROFILES=database,app
            COMPOSE_FILE=compose.yaml:$project/compose.dns.yaml
            export COMPOSE_PROFILES COMPOSE_FILE
        fi
        # shellcheck disable=SC2086
        env $compose_env timeout -k 10 120 "$provider" "$@"
    )
    _status=$?
    if [ "$_status" -ge 124 ]; then
        echo "     (stopped after 2 minutes; what was still running:)"
        ps -ax -o pid,etime,command | grep -e podman -e compose | grep -v -e grep -e 'system service' | cut -c1-160 | show
    fi
    return "$_status"
}
compose_down() {
    run_compose down -v >"$work/down.log" 2>&1 || tail -n 5 "$work/down.log" | show
    _left=$(podman ps -a -q --filter label=com.docker.compose.project=maiatrial)
    # shellcheck disable=SC2086
    [ -z "$_left" ] || podman rm -f $_left >/dev/null 2>&1
    podman volume ls -q | grep maiatrial | xargs podman volume rm -f >/dev/null 2>&1
    podman network ls -q | grep maiatrial | xargs podman network rm -f >/dev/null 2>&1
}

# Nothing runs health checks on FreeBSD (C), so "depends_on: service_healthy"
# would wait for ever. A FreeBSD port would need a job on the host that runs
# them; this loop stands in for it, every 3 seconds.
(
    while :; do
        for _c in $(podman ps -q 2>/dev/null); do podman healthcheck run "$_c" >/dev/null 2>&1; done
        sleep 3
    done
) &
runner_pid=$!
echo "     a stand-in for a host job runs \"podman healthcheck run\" on every running container every 3 s"

for provider in $providers; do
    name=${provider##*/}
    note "I. Compose with $name"
    compose_env=""
    if [ "$name" = docker-compose ]; then
        mkdir -p /var/run/podman
        podman system service --time 0 unix:///var/run/podman/podman.sock >"$work/api.log" 2>&1 &
        api_pid=$!
        sleep 3
        compose_env=DOCKER_HOST=unix:///var/run/podman/podman.sock
    fi
    exported=""
    run_compose version 2>&1 | head -n 2 | show
    t=$(now)
    run_compose up -d >"$work/up.log" 2>&1
    status=$?
    timed "$name up -d" "$t"
    echo "     up -d: exit $status; what it printed (last lines):"
    tail -n 15 "$work/up.log" | show
    if [ -z "$(cid db)$(cid app)" ]; then
        say_no "$name: with COMPOSE_PROFILES and COMPOSE_FILE in .env only, nothing is started"
        compose_down
        exported=yes
        echo "     again, with COMPOSE_PROFILES and COMPOSE_FILE exported as well:"
        t=$(now)
        run_compose up -d >"$work/up.log" 2>&1
        status=$?
        timed "$name up -d, settings exported" "$t"
        echo "     up -d: exit $status; what it printed (last lines):"
        tail -n 15 "$work/up.log" | show
        if [ -z "$(cid db)$(cid app)" ]; then
            say_no "$name: with COMPOSE_PROFILES and COMPOSE_FILE exported, nothing is started either"
            echo "     every container there is now:"
            podman ps -a --format '{{.Names}}  {{.Status}}  {{.Labels}}' | cut -c1-200 | show
            compose_down
            exported=""
            echo "     again, with --profile and -f on the command line:"
            t=$(now)
            run_compose -f compose.yaml -f "$project/compose.dns.yaml" --profile database --profile app up -d >"$work/up.log" 2>&1
            status=$?
            timed "$name up -d, --profile and -f" "$t"
            echo "     up -d: exit $status; what it printed:"
            show <"$work/up.log"
            if [ -n "$(cid db)$(cid app)" ]; then
                say_yes "$name: starts with --profile and -f on the command line"
            else
                say_no "$name: starts nothing even with --profile and -f on the command line"
            fi
        fi
    else
        say_yes "$name: reads COMPOSE_PROFILES and COMPOSE_FILE from .env"
    fi
    sleep 5
    echo "     containers:"
    podman ps -a --format '{{.Names}}  {{.Status}}  {{.Labels}}' | grep -i maiatrial | cut -c1-160 | show
    db=$(cid db); app=$(cid app); other=$(cid other)
    if [ "$status" = 0 ]; then say_yes "$name: up -d works${exported:+ (settings exported)}"; else say_no "$name: up -d exits $status${exported:+ (settings exported)}"; fi
    if [ -n "$db" ] && [ -n "$app" ] && [ -z "$other" ]; then
        say_yes "$name: profiles start db and app and leave other out"
    else
        say_no "$name: profiles: db '${db:-none}', app '${app:-none}', other '${other:-none}'"
    fi
    if [ -n "$app" ]; then
        if [ "$(podman exec "$app" printenv MAIA_TRIAL 2>/dev/null)" = from-env-file ]; then
            say_yes "$name: env_file hands .env to the container"
        else
            say_no "$name: env_file does not hand .env to the container"
        fi
        if podman exec "$app" cat /etc/resolv.conf 2>/dev/null | grep -q 192.0.2.53; then
            say_yes "$name: the second file in COMPOSE_FILE, named by its full path, is used (dns: from it is there)"
        else
            podman exec "$app" cat /etc/resolv.conf 2>&1 | show
            say_no "$name: the second file in COMPOSE_FILE was not used (no dns: from it)"
        fi
        memory=$(podman inspect -f '{{.HostConfig.Memory}}' "$app" 2>/dev/null)
        if [ "$memory" = 268435456 ]; then say_yes "$name: mem_limit reaches the container (not enforced without racct; see D)"; else say_no "$name: mem_limit is not set on the container ($memory)"; fi
        echo "     app's log: $(podman inspect -f '{{.HostConfig.LogConfig.Type}} size {{.HostConfig.LogConfig.Size}}' "$app" 2>/dev/null)"
        echo "     app's restart policy: $(podman inspect -f '{{.HostConfig.RestartPolicy.Name}}' "$app" 2>/dev/null)"
        if nc -z -w 3 "$host_ip" 18090 >/dev/null 2>&1; then say_yes "$name: the published port answers"; else say_no "$name: the published port does not answer"; fi
    fi
    if [ -n "$db" ]; then
        health=$(podman inspect -f '{{.State.Health.Status}}' "$db" 2>/dev/null)
        app_state=$(podman inspect -f '{{.State.Status}}' "$app" 2>/dev/null)
        echo "     db's health: ${health:-none}; app: ${app_state:-not made}"
        if [ "$health" = healthy ] && [ "$app_state" = running ]; then
            say_yes "$name: db reports healthy and app, which waits for that, runs"
        else
            say_no "$name: depends_on with service_healthy: db '${health:-no health}', app '${app_state:-not made}'"
        fi
        if [ -n "$app" ] && podman exec "$db" nc -z -w 3 app 8080 >/dev/null 2>&1; then
            say_yes "$name: a service reaches another by its service name"
        else
            say_no "$name: a service does not reach another by its service name"
        fi
        echo "     app, with its own dns:, finds db at: '$(podman exec "$app" getent hosts db 2>/dev/null | awk '{print $1}')'"
        net=$(podman inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}}{{end}}' "$db" 2>/dev/null)
        if podman network inspect "$net" 2>/dev/null | grep -q '10.25.25.0/24'; then
            say_yes "$name: the network gets the fixed subnet 10.25.25.0/24"
        else
            say_no "$name: the network does not get the fixed subnet ($net)"
        fi
    fi
    if podman volume ls --format '{{.Name}}' | grep -q 'maiatrial.data'; then
        say_yes "$name: the named volume is made ($(podman volume ls --format '{{.Name}}' | grep maiatrial | tr '\n' ' '))"
    else
        say_no "$name: no named volume"
    fi
    compose_down
    if [ "$name" = docker-compose ] && [ -n "$api_pid" ]; then kill "$api_pid" 2>/dev/null; api_pid=""; fi
done

note "Time"
printf '%s\n' "$times" | sed '/^$/d'

note "findings"
printf '%s\n' "$results" | sed '/^$/d'
echo
if [ "$broken" = 0 ]; then
    echo "Every check could be done."
else
    echo "$broken check(s) could not be done."
fi
exit "$broken"
