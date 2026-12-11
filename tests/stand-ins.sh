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
#   DOCKER_UP       exit status of "docker compose up -d --build"
: "${stub:?the folder for the stand-ins}"
mkdir -p "$stub"
cat >"$stub/docker" <<'STUB'
#!/bin/sh
echo "docker $* (in $PWD)" >>"${DOCKER_LOG:-/dev/null}"
case "$*" in
    "compose version") [ "${DOCKER_COMPOSE:-}" = missing ] && exit 1; exit 0 ;;
    "compose up -d --build") exit "${DOCKER_UP:-0}" ;;
esac
exit 0
STUB
chmod +x "$stub/docker"
# FreeBSD's side, where MAIA_SETUP_OS=FreeBSD stands in for the system:
# Podman, as Docker above (its calls go to the same log); pfctl and kldstat,
# for whether pf runs and ipfw is loaded; and freebsd/host-setup.sh
# (MAIA_SETUP_HOST_SETUP), which notes each call in DOCKER_LOG, in order with
# Podman's, and whether HOST_ENV, the .env being written, was there yet.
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
echo "# What freebsd/host-setup.sh would do on this host (test), as the"
echo "# commands it would run. Nothing has been changed."
case "${HOST_STATE:-fresh}" in
    prepared)
        printf '\n%s\n' "# pf: runs, with Podman's anchors and table loaded: no rule of it is loaded or changed."
        printf '\n%s\n%s\n' "# 1. Podman" "#   in place: podman-suite is installed" ;;
    stop)
        printf '\n%s\n' "# pf: pf runs, with rules that lack the lines Podman needs"
        echo "# host-setup.sh would stop here, before changing anything. By hand:"
        echo "pfctl -nf /etc/pf.conf && pfctl -f /etc/pf.conf"
        printf '\n%s\n%s\n' "# 1. Podman" "pkg install -y podman-suite"
        exit 3 ;;
    error)
        echo "maia-host: no default route: cannot tell which interface containers' connections leave through" >&2
        exit 1 ;;
    *)
        printf '\n%s\n' "# pf: there is no /etc/pf.conf and pf is off: step 4 writes one from Podman's sample, checks it, and turns pf on."
        printf '\n%s\n%s\n' "# 1. Podman" "pkg install -y podman-suite" ;;
esac
STUB
chmod +x "$stub/podman" "$stub/pfctl" "$stub/kldstat" "$stub/host-setup"
