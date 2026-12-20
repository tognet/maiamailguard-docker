# shellcheck shell=bash
# tests/platform.sh: what differs between running the test suite on Linux,
# with Docker and the Debian images, and on FreeBSD, with Podman and the
# FreeBSD images (Containerfile.freebsd). Sourced by tests/run.sh once $root
# is set; tests/regressions.sh, which run.sh sources, has it too.
#
# The host runs the same system as its containers, so the locations inside
# the images come from common/maia-platform.sh, which the images use
# themselves: MAIA_OS, MAIA_SPAMASSASSIN_ETC, MAIA_WEB_USER and the rest.

# shellcheck source=../common/maia-platform.sh
. "$root/common/maia-platform.sh"

# SpamAssassin's settings folder in the images.
sa_etc=$MAIA_SPAMASSASSIN_ETC

# A command run as maiad's user inside a Maia container, with the
# environment it has otherwise and maia's home: maia-as-maia is in every
# image, and switches user the way each system does.
as_maia="maia-as-maia --keep-env env HOME=/var/lib/maia"

# The command lines of the processes in a container, one per line, for
# "sh -c": from /proc on Linux, from ps on FreeBSD (no /proc in a container).
# shellcheck disable=SC2016  # expanded in the container
command_lines='
if [ "$(uname -s)" = FreeBSD ]; then
    ps -ax -o args=
else
    for p in /proc/[0-9]*; do tr "\0" " " <"$p/cmdline" 2>/dev/null; echo; done
fi
'

# File modes and owners inside a container, for scripts run there with
# "sh -c": put "$stat_fns" in front of the script, then
#   mode_of FILE          the permission bits, in octal: 600
#   uid_of FILE           the owner's numeric ID
#   owner_mode_of FILE    owner's name and permission bits: maia 400
# (GNU's stat in the Debian images, FreeBSD's in the FreeBSD ones.)
# shellcheck disable=SC2016  # expanded in the container
stat_fns='
if [ "$(uname -s)" = FreeBSD ]; then
    mode_of() { stat -f %Lp "$1"; }
    uid_of() { stat -f %u "$1"; }
    owner_mode_of() { stat -f "%Su %Lp" "$1"; }
else
    mode_of() { stat -c %a "$1"; }
    uid_of() { stat -c %u "$1"; }
    owner_mode_of() { stat -c "%U %a" "$1"; }
fi
'

if [ "$MAIA_OS" = FreeBSD ]; then
    # The unrar program maiad uses, its license text, and that of ClamAV's
    # built-in RAR support, in the FreeBSD images: FreeBSD's packages keep
    # license texts in /usr/local/share/licenses.
    unrar_program=/usr/local/bin/unrar
    unrar_license='/usr/local/share/licenses/unrar-*/*'
    # ClamAV's RAR support is RARLAB's UnRAR source, under UnRAR's license.
    # FreeBSD's ClamAV package keeps only ClamAV's own license text (GPLv2);
    # maia-scan keeps a copy of UnRAR's from the unrar package, with or
    # without the unrar program (Containerfile.freebsd).
    clamav_rar_license='/usr/local/share/licenses/clamav-unrar/*'

    # The helper images, made from FreeBSD's own packages by
    # tests/freebsd/Containerfile.test: a Python for the test mail server
    # and for clean-ups, where Linux has python:3-alpine.
    PYTHON_IMAGE=${PYTHON_IMAGE:-maia-test-python:ci}
    # Dovecot, for the logins with a mailbox's password (tests/regressions.sh):
    # on Linux the suite builds it from debian:12-slim itself.
    DOVECOT_IMAGE=${DOVECOT_IMAGE:-maia-test-dovecot:ci}
    # Stock database servers from FreeBSD's packages, which take the same
    # settings as the Docker Hub images (mariadb:11.8, postgres:17).
    MARIADB_IMAGE=${MARIADB_IMAGE:-maia-test-mariadb:ci}
    POSTGRES_IMAGE=${POSTGRES_IMAGE:-maia-test-postgres:ci}
    # PostgreSQL makes a small System V shared memory segment at its start,
    # which a jail has only with a namespace of its own (ocijail 0.6).
    postgres_server_opts=(--annotation org.freebsd.jail.sysvshm=new)

    # Postfix's master, stopped, ends by raising SIGTERM again: 143. (On
    # Linux it runs as the container's process 1 and exits 0.)
    mx_stop_status=143

    # The suite is written for GNU's tools (sed -i, date -d, stat -c, head
    # -c ...). On FreeBSD they are packages with a "g" in front of their
    # names (coreutils, gsed, gnugrep, findutils; tests/freebsd/suite.sh
    # installs them): links under the usual names, ahead in the PATH, make
    # them the ones this shell finds. Inside the containers FreeBSD's own
    # tools are used, as there.
    gnubin=/var/tmp/maia-test-gnubin
    mkdir -p "$gnubin"
    # And "docker" is Podman, which takes the docker commands as this suite
    # writes them: a program, not a shell function, so that "timeout 60
    # docker ..." finds it too. Podman gets FreeBSD's own tools.
    if [ ! -x "$gnubin/docker" ]; then
        printf '%s\n' '#!/bin/sh' \
            'PATH=/sbin:/bin:/usr/sbin:/usr/bin:/usr/local/sbin:/usr/local/bin; export PATH' \
            'exec podman "$@"' >"$gnubin/docker"
        chmod 0755 "$gnubin/docker"
    fi
    for gnu_tool in base64 cksum comm cut date expr find grep head md5sum mktemp od \
                    readlink realpath sed seq sha256sum sort split stat tail tee \
                    timeout tr uniq wc xargs; do
        gnu_path=$(command -v "g$gnu_tool" 2>/dev/null) || continue
        [ -e "$gnubin/$gnu_tool" ] || ln -s "$gnu_path" "$gnubin/$gnu_tool"
    done
    unset gnu_tool gnu_path
    PATH=$gnubin:$PATH
    export PATH
else
    mx_stop_status=0
    postgres_server_opts=()
    unrar_program=/usr/bin/unrar-nonfree
    unrar_license=/usr/share/doc/unrar/copyright
    clamav_rar_license=/usr/share/doc/clamav/COPYING/COPYING.unrar
fi
