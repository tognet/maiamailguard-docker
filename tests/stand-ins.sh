# tests/stand-ins.sh
# shellcheck shell=sh
#
# Stand-ins for what maia-setup runs on a host, so that it can be tested
# without changing the machine it runs on. Sourced, by sh or bash, with
# $stub naming a folder for them; the caller puts that folder first in PATH.
# Used by tests/setup.sh, and on FreeBSD by tests/freebsd/menus.sh.
#

# A stand-in for Docker that only notes what it is asked to do, so that
# starting the containers can be tested without starting any.
#   DOCKER_LOG      where it writes each call and the folder it was made in
#   DOCKER_COMPOSE  "missing": behave like a host without Docker Compose
#   DOCKER_UP       exit status of "docker compose up -d --build" and "up -d"
#   DOCKER_BUILD    exit status of "docker compose build"
# and for maia-db-check, run in a container by "docker compose run":
#   DB_REPORT         a file: what "maia-db-check --report" prints (else a
#                     database with nothing to say)
#   DB_REPORT_STATUS  its exit status
#   DB_BACKUP_STATUS, DB_UPGRADE_STATUS, DB_MIGRATE_STATUS, DB_INIT_STATUS
#                     exit status of --backup, --upgrade-layout,
#                     --migrate-names and of maia-db-init
: "${stub:?the folder for the stand-ins}"
mkdir -p "$stub"
cat >"$stub/docker" <<'STUB'
#!/bin/sh
echo "docker $* (in $PWD)" >>"${DOCKER_LOG:-/dev/null}"
case "$*" in
    "compose version") [ "${DOCKER_COMPOSE:-}" = missing ] && exit 1; exit 0 ;;
    "compose up -d --build" | "compose up -d") exit "${DOCKER_UP:-0}" ;;
    "compose build") exit "${DOCKER_BUILD:-0}" ;;
    "compose run "*"maia-db-check --report")
        if [ -n "${DB_REPORT:-}" ]; then
            cat "$DB_REPORT"
        else
            printf '%s\n' "report status=ok" "report version=MariaDB 11.8.3" "report size_mb=12" \
                "report tables=all" "report layout=current" "report bayes_user=maia" "report txrep_user=maia" \
                "report bayes_sql=1" "report txrep_sql=1" "report backup=yes"
        fi
        exit "${DB_REPORT_STATUS:-0}" ;;
    "compose run "*"maia-db-check --backup "*)
        echo "maia-db-check: backup complete (stand-in)" >&2
        exit "${DB_BACKUP_STATUS:-0}" ;;
    "compose run "*"maia-db-check --upgrade-layout") exit "${DB_UPGRADE_STATUS:-0}" ;;
    "compose run "*"maia-db-check --migrate-names "*) exit "${DB_MIGRATE_STATUS:-0}" ;;
    "compose run "*"maia-db-init") exit "${DB_INIT_STATUS:-0}" ;;
esac
exit 0
STUB
chmod +x "$stub/docker"
# FreeBSD's side, where MAIA_SETUP_OS=FreeBSD stands in for the system:
# Podman, as Docker above (its calls go to the same log); pfctl and kldstat,
# for whether pf runs and ipfw is loaded. And for both systems the host's
# preparation, freebsd/host-setup.sh or linux/host-setup.sh
# (MAIA_SETUP_HOST_SETUP), which notes each call in DOCKER_LOG, in order with
# Docker's or Podman's, and whether HOST_ENV, the .env being written, was
# there yet; what it finds is FreeBSD's with MAIA_SETUP_OS=FreeBSD, else
# Linux's.
#   PF_RUNNING=1, IPFW_LOADED=1
#   HOST_STATE         what --show finds: fresh (the default), prepared,
#                      stop (exit 3, at pf) or error (exit 1)
#   HOST_SETUP_STATUS  exit status of a run without --show
sed 's/^echo "docker /echo "podman /' "$stub/docker" >"$stub/podman"
cat >"$stub/pfctl" <<'STUB'
#!/bin/sh
[ "$*" = "-s info" ] || exit 1
if [ "${PF_RUNNING:-0}" = 1 ]; then echo "Status: Enabled for 0 days 01:00:00"; else echo "Status: Disabled"; fi
STUB
cat >"$stub/kldstat" <<'STUB'
#!/bin/sh
[ "$*" = "-q -m ipfw" ] && [ "${IPFW_LOADED:-0}" = 1 ]
STUB
cat >"$stub/host-setup" <<'STUB'
#!/bin/sh
if [ -e "${HOST_ENV:-/nonexistent}" ]; then _env="with .env"; else _env="without .env"; fi
echo "host-setup${1:+ $1} ($_env)" >>"${DOCKER_LOG:-/dev/null}"
if [ "${1:-}" != --show ]; then
    echo "maia-host: (stand-in) done"
    exit "${HOST_SETUP_STATUS:-0}"
fi
echo "# What host-setup.sh would do on this host (test), as the"
echo "# commands it would run. Nothing has been changed."
# FreeBSD's (Podman, pf) or Linux's (Docker), as maia-setup takes this
# system to be.
if [ "${MAIA_SETUP_OS:-}" = FreeBSD ]; then
    found_ready="# pf: runs, with Podman's anchors and table loaded: no rule of it is loaded or changed."
    found_stop="# pf: pf runs, with rules that lack the lines Podman needs"
    by_hand="pfctl -nf /etc/pf.conf && pfctl -f /etc/pf.conf"
    found_fresh="# pf: there is no /etc/pf.conf and pf is off: step 4 writes one from Podman's sample, checks it, and turns pf on."
    first="# 1. Podman"
    install="pkg install -y podman-suite"
else
    found_ready=""
    found_stop="# Docker: not installed here; Docker's packages would come from its repository, but these, which they conflict with, are installed: podman-docker"
    by_hand="apt-get remove podman-docker"
    found_fresh="# Docker: not installed here; from Docker's apt repository for Debian GNU/Linux 13 (trixie) (download.docker.com/linux/debian), with its Compose and Buildx plugins"
    first="# 1. Docker's apt repository for debian trixie"
    install="apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin"
fi
case "${HOST_STATE:-fresh}" in
    prepared)
        [ -z "$found_ready" ] || printf '\n%s\n' "$found_ready"
        printf '\n%s\n%s\n' "$first" "#   in place: everything" ;;
    stop)
        printf '\n%s\n' "$found_stop"
        echo "# host-setup.sh would stop here, before changing anything. By hand:"
        echo "$by_hand"
        exit 3 ;;
    error)
        echo "maia-host: no default route: cannot tell which interface containers' connections leave through" >&2
        exit 1 ;;
    *)
        printf '\n%s\n' "$found_fresh"
        printf '\n%s\n%s\n' "$first" "$install" ;;
esac
STUB
chmod +x "$stub/podman" "$stub/pfctl" "$stub/kldstat" "$stub/host-setup"
