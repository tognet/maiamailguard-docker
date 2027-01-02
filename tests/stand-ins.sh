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
#   DB_BACKUP_STATUS, DB_UPGRADE_STATUS, DB_MIGRATE_STATUS, DB_RENAME_STATUS,
#   DB_INIT_STATUS    exit status of --backup, --upgrade-layout,
#                     --migrate-names, --rename-accounts and of maia-db-init
# and for maia-share, which maia-setup --join runs with "docker run" and
# --share with "docker compose run":
#   SHARE_FIXTURE     a folder as "maia-share fetch" writes it (info, env,
#                     files.list, files/), copied to the folder it is given
#   SHARE_PASSPHRASE  the passphrase that opens it (else "correct horse
#                     battery"); SHARE_STATE none or unreachable: nothing
#                     shared, no database
#   SHARE_PUBLISH     what publishing ends in: published (the default) or
#                     no-table; with --old-passphrase-stdin, the line it
#                     reads goes to DOCKER_LOG as "old passphrase: ..."
#   SHARE_HOSTS       a file: the list of hosts (NAME, ROLE, PARTS, ADDRESS,
#                     MX, SEEN, by tabs) that publishing, registering and
#                     fetching find (else cron1.example.net alone); "fetch"
#                     writes it to its folder as hosts
#   SHARE_FILE_FIXTURE, SHARE_FILE_PASSPHRASE
#                     the same, for "fetch --from-file" (a file of the
#                     stand-in's "export", which starts with MAIASHR1; else
#                     not-a-bundle); the list of hosts is then empty
#   SHARE_EXPORT      exit status of "maia-share export", which writes such
#                     a file (its passphrase goes to DOCKER_LOG as "export
#                     passphrase: ...")
#   SHARE_REGISTER    exit status of "maia-share register" (its passphrase
#                     goes to DOCKER_LOG as "register passphrase: ...")
#   CRON_RUNNING=1    "docker compose ps -q maia-cron" and "docker compose
#                     ps -q" find the containers running
#   CONTAINERS_UP=1   the containers are there after a start, for "docker
#                     compose ps -a -q maia-..." and "docker inspect": healthy,
#                     but for maia-scan, which is still starting when it is
#                     first looked at (by the calls in DOCKER_LOG)
: "${stub:?the folder for the stand-ins}"
mkdir -p "$stub"
cat >"$stub/docker" <<'STUB'
#!/bin/sh
echo "docker $* (in $PWD)" >>"${DOCKER_LOG:-/dev/null}"
tab=$(printf '\t')
hosts() {
    if [ -n "${SHARE_HOSTS:-}" ]; then
        cat "$SHARE_HOSTS"
    else
        echo "cron1.example.net${tab}shares${tab}database,web,cron${tab}10.0.0.1${tab}${tab}2026-12-17T21:00:00Z"
    fi
}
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
    "compose run "*"maia-db-check --rename-accounts") exit "${DB_RENAME_STATUS:-0}" ;;
    # The old mail server's domains: DB_DOMAINS, a file, is what it finds (else
    # that Maia has them all); what it is given goes to DOCKER_LOG.
    "compose run "*"maia-db-check --domains -"* | "compose exec "*"maia-db-check --domains -"*)
        sed 's/^/domain: /' >>"${DOCKER_LOG:-/dev/null}"
        if [ -n "${DB_DOMAINS:-}" ]; then cat "$DB_DOMAINS"; fi
        printf 'same\t0\n'
        exit 0 ;;
    # The old database, copied: OLD_DB_REPORT, a file, is what "--report" says
    # (else that all is well, and the new one empty); OLD_DB_COPY the exit status
    # of "--copy". How to reach it goes to DOCKER_LOG, its password too.
    "compose run "*"maia-db-import "*)
        case "$*" in *--dump*) ;; *) sed 's/^/old database: /' >>"${DOCKER_LOG:-/dev/null}" ;; esac
        case "$*" in
            *--report*)
                if [ -n "${OLD_DB_REPORT:-}" ]; then cat "$OLD_DB_REPORT"; else
                    printf '%s\n' "report source=amavis@mail.example.org:3306/maia" "report source_version=MySQL 5.0.51a" "report source_schema=9" "report source_mb=420" \
                        "report source_mails=1234" "report source_accounts=56" "report source_domains=4" "report target_mails=0" "report target_accounts=0" "report target_routes=${OLD_DB_ROUTES:-0}" "report status=ok"
                fi ;;
            *) echo "Copied from the stand-in"; exit "${OLD_DB_COPY:-0}" ;;
        esac
        exit 0 ;;
    "compose build "*) exit "${DOCKER_BUILD:-0}" ;;
    "compose stop "* | "compose up -d maia-database") exit 0 ;;
    # SpamAssassin's old files: SA_CLEAN is its exit status; "fails" when it
    # writes nothing.
    "compose run "*"maia-scan maia-sa-clean /old")
        [ "${SA_CLEAN:-0}" != fails ] || { echo "maia-sa-clean: it broke (stand-in)"; exit 1; }
        for a in "$@"; do case "$a" in *:/old) old=${a%:/old} ;; esac; done
        mkdir -p "$old/cleaned" && cp "$old"/*.cf "$old/cleaned/"
        printf '%s\n' "maia-sa-clean (stand-in)" "" "For .env, from lines left out (see docs/settings.md):" "  MAIA_BAYES_USER=vscan   (from local.cf)" "" "The rest" >"$old/cleaned/REPORT.txt"
        exit "${SA_CLEAN:-0}" ;;
    "compose run "*"maia-db-init") exit "${DB_INIT_STATUS:-0}" ;;
    "run "*"--entrypoint maia-share "*" fetch "*)
        out="" in="" prev=""
        for a in "$@"; do
            if [ "$prev" = -v ]; then
                case "$a" in
                    *:/share-out) out=${a%%:*} ;;
                    *:/share-in:ro) in=${a%%:*} ;;
                esac
            fi
            prev=$a
        done
        IFS= read -r pass || pass=""
        case "$*" in
            *" --from-file /share-in/bundle "*)
                # A file of "maia-share export": the stand-in's starts so.
                echo "share where=/share-in/bundle"
                if ! head -c 8 "$in/bundle" 2>/dev/null | grep -q '^MAIASHR1$'; then
                    echo "share status=not-a-bundle"
                    exit 7
                fi
                if [ "$pass" != "${SHARE_FILE_PASSPHRASE:-${SHARE_PASSPHRASE:-correct horse battery}}" ]; then
                    echo "share status=wrong-passphrase"
                    exit 5
                fi
                cp -R "${SHARE_FILE_FIXTURE:-${SHARE_FIXTURE:?}}/." "$out/"
                : >"$out/hosts" ;;
            *)
                echo "share where=maia@db.example.net:3306/maia"
                case "${SHARE_STATE:-}" in
                    none) echo "share status=none"; echo "share error=nothing is shared (stand-in)"; exit 4 ;;
                    unreachable) echo "share status=unreachable"; echo "share error=could not connect (stand-in)"; exit 3 ;;
                esac
                echo "share published_row=2026-12-17 21:00:00"
                echo "share host_row=cron1.example.net"
                if [ "$pass" != "${SHARE_PASSPHRASE:-correct horse battery}" ]; then
                    echo "share status=wrong-passphrase"
                    exit 5
                fi
                cp -R "${SHARE_FIXTURE:?}/." "$out/"
                hosts >"$out/hosts" ;;
        esac
        echo "share status=opened"
        echo "share published=$(sed -n 's/^published=//p' "$out/info")"
        echo "share host=$(sed -n 's/^host=//p' "$out/info")"
        echo "share settings=$(grep -c . "$out/env")"
        echo "share files=$(grep -c . "$out/files.list")"
        exit 0 ;;
    "run "*"--entrypoint maia-share "*" register "*)
        IFS= read -r pass || pass=""
        echo "register passphrase: $pass" >>"${DOCKER_LOG:-/dev/null}"
        [ "${SHARE_REGISTER:-0}" = 0 ] || { echo "share status=unreachable"; exit "$SHARE_REGISTER"; }
        echo "share status=registered"
        hosts | sed 's/^/share host_entry=/'
        exit 0 ;;
    "compose run "*"--entrypoint maia-share "*"maia-cron export "*)
        out="" prev=""
        for a in "$@"; do
            [ "$prev" = -v ] && case "$a" in *:/share-out) out=${a%%:*} ;; esac
            prev=$a
        done
        IFS= read -r pass || pass=""
        echo "export passphrase: $pass" >>"${DOCKER_LOG:-/dev/null}"
        [ "${SHARE_EXPORT:-0}" = 0 ] || { echo "share status=error"; echo "share error=could not write (stand-in)"; exit 1; }
        printf 'MAIASHR1 stand-in\n' >"$out/bundle"
        printf '%s\n' "share status=exported" "share published=2026-12-18T09:00:00Z" "share host=cron1.example.net" \
            "share settings=12" "share files=3" "share bytes=18"
        exit 0 ;;
    "compose run "*"--entrypoint maia-share maia-cron publish"*)
        case "$*" in
            *--old-passphrase-stdin*)
                IFS= read -r pass || pass=""
                echo "old passphrase: $pass" >>"${DOCKER_LOG:-/dev/null}" ;;
        esac
        echo "share where=maia@db.example.net:3306/maia"
        case "${SHARE_PUBLISH:-published}" in
            no-table)
                echo "share sql=CREATE TABLE maia_docker_shared (name VARCHAR(32) NOT NULL PRIMARY KEY)"
                echo "share sql=GRANT SELECT, INSERT, UPDATE, DELETE ON maia_docker_shared TO 'maia'"
                echo "share status=no-table"
                exit 6 ;;
        esac
        printf '%s\n' "share status=published" "share published=2026-12-17T21:00:00Z" "share host=cron1.example.net" \
            "share settings=12" "share files=3"
        hosts | sed 's/^/share host_entry=/'
        exit 0 ;;
    "compose ps -a -q maia-"*) [ "${CONTAINERS_UP:-0}" = 1 ] && echo "id-$5"; exit 0 ;;
    "inspect -f {{.State.Status}} {{if .State.Health}}"*)
        case "$*" in
            *" id-maia-scan")
                [ "$(grep -c 'State.Status}} {{if.* id-maia-scan ' "${DOCKER_LOG:-/dev/null}")" -gt 1 ] || { echo "running starting"; exit 0; } ;;
        esac
        echo "running healthy"
        exit 0 ;;
    "inspect -f {{.State.Status}} id-maia-"*) echo running; exit 0 ;;
    "compose ps -q maia-cron" | "compose ps -q") [ "${CRON_RUNNING:-0}" = 1 ] && echo 0123456789ab; exit 0 ;;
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

# Postfix's postconf, for the main.cf of an old host laid out in a folder
# (tests/old-host.sh), where maia-export looks at one (MAIA_EXPORT_ROOT).
cat >"$stub/postconf" <<'X'
#!/bin/sh
[ -n "${MAIA_EXPORT_ROOT:-}" ] || exit 1
main=$(ls "$MAIA_EXPORT_ROOT"/usr/local/etc/postfix/main.cf "$MAIA_EXPORT_ROOT"/etc/postfix/main.cf 2>/dev/null | head -n 1)
[ -n "$main" ] || exit 1
case "$1 ${2:-}" in
    "-h config_directory") printf '%s\n' "${main#"$MAIA_EXPORT_ROOT"}" | sed 's,/main.cf$,,' ;;
    "-h mail_version") echo 2.7.1 ;;
    "-h "*) sed -n "s/^$2 = //p" "$main" ;;
    "-n ") cat "$main" ;;
esac
X
chmod +x "$stub/postconf"
