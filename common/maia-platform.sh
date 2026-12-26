# shellcheck shell=sh disable=SC2034
# (The locations below are used by the scripts that source this file.)
# What differs between the Linux (Debian) and FreeBSD images, in one place.
# Sourced, not run: by common.sh, and by the scripts that do not load common.sh
# (maia-scan-run, maia-cron-run, maia-as-maia). Works in sh and bash.
#
# Everything here does on Linux exactly what the scripts did before it
# existed; the FreeBSD side is what the FreeBSD images (Containerfile.freebsd)
# need. Locations that only one image uses are set here too, so that each
# image's port finds them in one place; that image's tests check them.

MAIA_OS=$(uname -s)

case "$MAIA_OS" in
    FreeBSD)
        MAIA_SPAMASSASSIN_ETC=/usr/local/etc/mail/spamassassin
        MAIA_POSTFIX_ETC=/usr/local/etc/postfix
        # Postfix's log: a pipe to the container log (maia_container_log_pipe).
        # /dev/stdout is a pipe there, which FreeBSD gives no hard link, and
        # Postfix refuses to log to a file without one.
        MAIA_POSTFIX_MAILLOG=/var/run/maia/maillog
        MAIA_CLAMAV_ETC=/usr/local/etc
        MAIA_APACHE_ETC=/usr/local/etc/apache24
        MAIA_APACHE_BIN=httpd
        MAIA_MARIADB_ETC=/usr/local/etc/mysql
        MAIA_WEB_USER=www
        MAIA_CA_BUNDLE=/etc/ssl/cert.pem
        # mariadb-install-db, told where MariaDB is installed: on FreeBSD its
        # server is in /usr/local/libexec, not next to the script.
        MAIA_MARIADB_INSTALL_DB_OPTS=--basedir=/usr/local
        # cron in the foreground: FreeBSD's says -n, Debian's -f.
        MAIA_CRON_FOREGROUND=-n
        ;;
    *)
        MAIA_SPAMASSASSIN_ETC=/etc/spamassassin
        MAIA_POSTFIX_ETC=/etc/postfix
        MAIA_POSTFIX_MAILLOG=/dev/stdout
        MAIA_CLAMAV_ETC=/etc/clamav
        MAIA_APACHE_ETC=/etc/apache2
        MAIA_APACHE_BIN=apache2
        MAIA_MARIADB_ETC=/etc/mysql
        MAIA_WEB_USER=www-data
        MAIA_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt
        MAIA_MARIADB_INSTALL_DB_OPTS=
        MAIA_CRON_FOREGROUND=-f
        ;;
esac
# The PATH Maia's scripts run with as the maia user (maia-as-maia).
MAIA_USER_PATH=/usr/local/bin:/usr/bin:/bin

# maia_sed_i SED-ARGUMENTS... FILE
#   sed -i: GNU sed takes "-i", FreeBSD's sed "-i ''".
maia_sed_i() {
    if [ "$MAIA_OS" = FreeBSD ]; then
        sed -i '' "$@"
    else
        sed -i "$@"
    fi
}

# maia_log_prefix NAME
#   Copies standard input to standard output with "[NAME] " in front of each
#   line, as each line comes, and each in one write, so that the lines of
#   programs that write to the same log at the same moment stay whole. (sed -u
#   does on Linux, but FreeBSD's writes a line and its newline separately;
#   mawk waits for a block of input before it writes anything.)
maia_log_prefix() {
    perl -e '$| = 1; my $p = "[$ARGV[0]] "; while (my $l = <STDIN>) { print $p . $l }' "$1"
}

# maia_time_at HH:MM [tomorrow]
#   The time, in seconds since 1970, when the clock next shows HH:MM today (or
#   tomorrow), in the container's time zone.
maia_time_at() {
    if [ "$MAIA_OS" = FreeBSD ]; then
        if [ "${2:-}" = tomorrow ]; then
            date -j -v+1d -f '%H:%M:%S' "$1:00" +%s
        else
            date -j -f '%H:%M:%S' "$1:00" +%s
        fi
    else
        date -d "${2:-today} $1" +%s
    fi
}

# maia_clock SECONDS
#   SECONDS since 1970 as HH:MM, for log messages.
maia_clock() {
    if [ "$MAIA_OS" = FreeBSD ]; then
        date -r "$1" +%H:%M
    else
        date -d "@$1" +%H:%M
    fi
}

# maia_pids_of NAME
#   The process IDs, one per line, of the processes in this container whose
#   command name starts with NAME: on Linux from /proc (Debian's images have
#   no ps); on FreeBSD from ps, where a script's command name is its
#   interpreter's (perl, sh, bash), so the script's name in the arguments
#   counts too.
maia_pids_of() {
    if [ "$MAIA_OS" = FreeBSD ]; then
        ps -ax -o pid= -o comm= -o args= 2>/dev/null | awk -v name="$1" '
            {
                pid = $1; comm = $2
                args = $0; sub(/^[ \t]*[0-9]+[ \t]+[^ \t]+[ \t]+/, "", args)
                n = split(args, word, /[ \t]+/)
                prog = word[1]; sub(/.*\//, "", prog)
                # The script an interpreter runs: its first argument that is
                # not an option (maiad starts as "perl -T .../maiad").
                script = ""
                for (i = 2; i <= n; i++) if (word[i] !~ /^-/) { script = word[i]; break }
                sub(/.*\//, "", script)
                if (index(comm, name) == 1 || index(prog, name) == 1 ||
                    (prog ~ /^(perl|sh$|bash$)/ && index(script, name) == 1))
                    print pid
            }'
    else
        for _maia_comm in /proc/[0-9]*/comm; do
            case "$(cat "$_maia_comm" 2>/dev/null)" in
                "$1"*) _maia_comm=${_maia_comm#/proc/}; echo "${_maia_comm%/comm}" ;;
            esac
        done
    fi
}

# maia_has_ipv6
#   True when this container has IPv6 beyond its loopback interface. On
#   Linux: any IPv6 address on another interface (Docker gives a container
#   none without an IPv6 network). On FreeBSD: an address that is not
#   link-local, which every interface there gets by itself.
maia_has_ipv6() {
    if [ "$MAIA_OS" = FreeBSD ]; then
        ifconfig -a inet6 2>/dev/null | awk '$1 == "inet6" && $2 !~ /^fe80:/ && $2 != "::1" { found = 1 } END { exit !found }'
    else
        [ -r /proc/net/if_inet6 ] && grep -qv ' lo$' /proc/net/if_inet6
    fi
}

# maia_addresses_of NAME
#   The addresses NAME resolves to, on one line; nothing when there are none.
#   Up to 5 seconds, on FreeBSD 10. FreeBSD's "getent hosts" asks DNS over TCP
#   alone, and a resolver, or a firewall on the way to it, may not take that.
#   When it finds nothing, "route get" there asks over UDP, as programs
#   usually do, and gives one IPv4 address. (It only looks the address up in
#   the routing table, so it finds none in a container with no way out.)
maia_addresses_of() {
    _maia_found=$(timeout 5 getent hosts "$1" 2>/dev/null | awk '{ print $1 }' | sort -u | tr '\n' ' ') || true
    if [ -z "$_maia_found" ] && [ "$MAIA_OS" = FreeBSD ]; then
        _maia_found=$(timeout 5 route -n get "$1" 2>/dev/null | awk '$1 == "route" && $2 == "to:" { print $3 }') || true
    fi
    echo "${_maia_found% }"
}

# maia_container_log_target
#   Where a process that is not on a terminal writes to reach the container's
#   log: on Linux the standard output of PID 1, the entrypoint; on FreeBSD,
#   where a container is a jail and PID 1 is the host's init, the pipe that
#   maia_container_log_pipe opened. Prints nothing when there is neither.
maia_container_log_target() {
    if [ "$MAIA_OS" != FreeBSD ] && [ -w /proc/1/fd/1 ]; then
        echo /proc/1/fd/1
    elif [ -p "${MAIA_LOG_PIPE:-/run/maia/container-log}" ]; then
        echo "${MAIA_LOG_PIPE:-/run/maia/container-log}"
    fi
}

# maia_container_log_pipe
#   FreeBSD only, run by an entrypoint before it starts its service: opens a
#   pipe whose every line goes to this entrypoint's standard output, the
#   container's log, for maia_container_log_target. Does nothing on Linux.
maia_container_log_pipe() {
    [ "$MAIA_OS" = FreeBSD ] || return 0
    _maia_pipe=${MAIA_LOG_PIPE:-/run/maia/container-log}
    mkdir -p "$(dirname "$_maia_pipe")"
    rm -f "$_maia_pipe"
    mkfifo -m 0622 "$_maia_pipe"
    # Opened for writing here too, so the reader never sees the pipe's end
    # when one writer is done; it runs as long as the container does.
    ( exec 3<>"$_maia_pipe"; exec cat <&3 ) &
}

# maia_kernel_check
#   On FreeBSD, at a container's start: a warning when this image's base
#   system is newer than the host's kernel, which the container runs on.
#   FreeBSD runs a base system on a kernel of its own release or newer, not
#   an older one (images of FreeBSD 15.1 run on a 15.2 host, those of 15.2 not
#   on a 15.1 host). Images made on another host, or kept from before the
#   host went back to an older kernel, can be such. Nothing is stopped: the
#   warning says what to do.
maia_kernel_check() {
    [ "$MAIA_OS" = FreeBSD ] || return 0
    _maia_userland=$(uname -U 2>/dev/null)
    _maia_kernel=$(uname -K 2>/dev/null)
    case "$_maia_userland:$_maia_kernel" in
        *[!0-9:]* | :* | *:) return 0 ;;
    esac
    [ "$_maia_userland" -gt "$_maia_kernel" ] || return 0
    echo "maia: warning: this image's base system is FreeBSD $(freebsd-version -u 2>/dev/null), newer than this host's kernel, $(uname -r). FreeBSD does not run a base system on an older kernel than its own, so programs here may fail. Build the images for this host: run ./maia-setup, which sets MAIA_FREEBSD_RELEASE in .env to the host's release, then podman compose up -d --build." >&2
}
