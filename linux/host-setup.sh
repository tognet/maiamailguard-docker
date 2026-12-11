#!/bin/sh
# linux/host-setup.sh
#
# Prepares a Linux host to run Maia's images: Docker Engine, with its Compose
# and Buildx plugins, and its service on. Run as root. Safe to run again:
# what is in place already is left as it is. maia-setup offers to run it.
#
#   sh linux/host-setup.sh          prepare this host
#   sh linux/host-setup.sh --show   print what it would do on this host, as
#                                   the commands it would run, with the
#                                   reason for each, and change nothing
#                                   (root is not needed for this)
#
# Where Docker comes from, by /etc/os-release:
#
#   debian, ubuntu    Docker's apt repository (download.docker.com), its key
#                     in /etc/apt/keyrings/docker.asc, the repository in
#                     /etc/apt/sources.list.d/docker.sources
#   fedora, rhel, centos, rocky, almalinux, ol (Oracle Linux)
#                     Docker's rpm repository for that system, and its
#                     signing key, checked against the fingerprint Docker
#                     publishes
#   arch              Arch's own packages (docker, docker-compose,
#                     docker-buildx), which follow Docker's releases
#   any other         nothing is changed: it says what to install. Docker's
#                     instructions for a derivative (Mint, Kali, ...) are
#                     its parent's, with the matching release.
#
# From Docker's repositories: docker-ce, docker-ce-cli, containerd.io,
# docker-buildx-plugin and docker-compose-plugin, as Docker's instructions
# have them.
#
# A Docker that is here already is kept:
#   - from Docker's packages: what is missing of them is added;
#   - this system's own (docker.io, Fedora's moby-engine, Arch's docker):
#     Compose and Buildx are added from this system's own packages, when it
#     has them; Docker's repository is never added beside it;
#   - Podman's docker command (podman-docker), or one from no package this
#     knows: it says what is in the way, and stops.
# A package is never removed. Packages Docker's instructions name as
# conflicting with its own: shown, and it stops before changing anything.
# Then, where systemd runs: systemctl enable --now docker.
#
# Exit status: 0 done (or, with --show, nothing in the way); 1 an error;
# 3 stopped before changing anything, with what to do by hand (with --show:
# would stop there).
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

[ "$(uname -s)" = Linux ] || die "this is for Linux hosts (on FreeBSD: freebsd/host-setup.sh)"
[ "$show" = 1 ] || [ "$(id -u)" = 0 ] || die "run this as root (--show needs no root)"
here=$(cd "$(dirname "$0")" && pwd)
export DEBIAN_FRONTEND=noninteractive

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
# found TEXT: what this host has, and where Docker will come from; with
# --show a line maia-setup quotes in its question.
found() {
    if [ "$show" = 1 ]; then
        printf '\n# Docker: %s\n' "$*"
    else
        say "$*"
    fi
}
# stop_ WHY COMMANDS: something here needs doing by hand, before anything is
# changed: it says so and ends (exit 3).
stop_() {
    if [ "$show" = 1 ]; then
        printf '\n# Docker: %s\n' "$1"
        printf '# host-setup.sh would stop here, before changing anything. By hand:\n'
        printf '%s\n' "$2"
        exit 3
    fi
    {
        echo "maia-host: $1"
        echo "      Nothing has been changed. By hand:"
        echo
        printf '%s\n' "$2" | sed 's/^/  /'
    } >&2
    exit 3
}

if [ "$show" = 1 ]; then
    echo "# What linux/host-setup.sh would do on this host ($(hostname 2>/dev/null || uname -n)), as the"
    echo "# commands it would run. Nothing has been changed."
fi

# --- which system ---------------------------------------------------------------------------
os_release=/etc/os-release
[ -r "$os_release" ] || os_release=/usr/lib/os-release
[ -r "$os_release" ] || die "there is neither /etc/os-release nor /usr/lib/os-release: which system this is cannot be told"
# field NAME: a field of os-release, without running the file in this shell.
field() {
    sed -n "s/^$1=//p" "$os_release" | head -n 1 | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/"
}
id=$(field ID)
pretty=$(field PRETTY_NAME)
pretty=${pretty:-$id}
case "$id" in
    debian | ubuntu) family=apt repo=$id ;;
    fedora | rhel | centos | rocky) family=dnf repo=$id ;;
    almalinux) family=dnf repo=alma ;;
    ol) family=dnf repo=oracle ;;
    arch) family=pacman repo="" ;;
    *) family=other repo="" ;;
esac

# installed PACKAGE: is it installed, by this system's package manager?
installed() {
    case "$family" in
        apt) [ "$(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null)" = installed ] ;;
        dnf) rpm -q "$1" >/dev/null 2>&1 ;;
        pacman) pacman -Q "$1" >/dev/null 2>&1 ;;
        *) return 1 ;;
    esac
}
# owner FILE: the package that installed it, if any.
owner() {
    case "$family" in
        apt) dpkg-query -S "$1" 2>/dev/null | sed -n '1s/: .*//p' ;;
        dnf) rpm -qf --qf '%{NAME}\n' "$1" 2>/dev/null | head -n 1 | grep -v ' ' || true ;;
        pacman) pacman -Qqo "$1" 2>/dev/null | head -n 1 ;;
    esac
}
# major VERSION: the first number of a package version, after any epoch.
major() { printf '%s' "${1#*:}" | sed -n 's/^\([0-9][0-9]*\).*/\1/p'; }
# offered PACKAGE: the version this system's repositories offer, if any.
offered() {
    case "$family" in
        apt) apt-cache policy "$1" 2>/dev/null | sed -n 's/^ *Candidate: //p' | grep -v '^(none)$' | head -n 1 ;;
        dnf) dnf -q repoquery --latest-limit 1 --qf '%{version}\n' "$1" 2>/dev/null | head -n 1 ;;
        pacman) pacman -Si "$1" 2>/dev/null | sed -n 's/^Version *: //p' | head -n 1 ;;
    esac
}
# repo_listed: the files that name Docker's repository, if any.
repo_listed() {
    case "$family" in
        apt) grep -rls 'download\.docker\.com' /etc/apt/sources.list /etc/apt/sources.list.d 2>/dev/null | tr '\n' ' ' || true ;;
        dnf) grep -ls 'download\.docker\.com' /etc/yum.repos.d/*.repo 2>/dev/null | tr '\n' ' ' || true ;;
    esac
}
# The commands that install and remove packages here, as an administrator
# types them.
case "$family" in
    apt) install_cmd="apt-get install -y" remove_cmd="apt-get remove" ;;
    dnf) install_cmd="dnf install -y" remove_cmd="dnf remove" ;;
    pacman) install_cmd="pacman -S --needed --noconfirm" remove_cmd="pacman -R" ;;
    *) install_cmd="" remove_cmd="" ;;
esac

# --- what is here ---------------------------------------------------------------------------
docker_bin=$(command -v docker 2>/dev/null || true)
docker_from=none docker_owner=""
if [ -n "$docker_bin" ]; then
    docker_owner=$(owner "$docker_bin")
    # A system with /bin in /usr knows the file by its /usr path only.
    case "$docker_owner:$docker_bin" in
        :/bin/* | :/sbin/*) docker_owner=$(owner "/usr$docker_bin") ;;
    esac
    case "$docker_owner" in
        docker-ce-cli) docker_from=docker ;;
        podman-docker) docker_from=podman ;;
        docker.io | docker-cli | docker | moby-engine | moby-cli) docker_from=system ;;
        *) docker_from=unknown ;;
    esac
fi
compose_ok=0 buildx_ok=0
if [ -n "$docker_bin" ]; then
    docker compose version >/dev/null 2>&1 && compose_ok=1
    docker buildx version >/dev/null 2>&1 && buildx_ok=1
fi
docker_pkgs="docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin"
docker_docs="https://docs.docker.com/engine/install/"

# --- what to do -----------------------------------------------------------------------------
# plan: repo (Docker's repository, then its packages), add (only packages
# named in $add), none (Docker and Compose are here).
plan=none add=""
case "$docker_from" in
    none)
        case "$family" in
            other)
                _like=$(field ID_LIKE)
                _how="# Install Docker Engine with its Compose plugin as Docker describes it for this
# system: $docker_docs"
                case " $_like " in
                    *" debian "* | *" ubuntu "* | *" fedora "* | *" rhel "* | *" centos "*) ;;
                    *) _like="" ;;
                esac
                if [ -n "$_like" ]; then
                    _how="$_how
# A derivative of $_like follows the instructions for that system, with the
# release it is made from."
                fi
                stop_ "not installed here, and $pretty is not a system this installs Docker on" "$_how
# Then run maia-setup again."
                ;;
            pacman)
                for _p in docker docker-compose docker-buildx; do
                    if ! installed "$_p"; then add="$add $_p"; fi
                done
                plan=add
                found "not installed here; from Arch's own packages:$add"
                ;;
            *)
                # Docker's instructions name these as conflicting with its own
                # packages: they are never removed from here.
                case "$id" in
                    debian | ubuntu) _conflicts="docker.io docker-compose docker-compose-v2 docker-doc docker-buildx podman-docker containerd runc" ;;
                    fedora) _conflicts="docker docker-client docker-client-latest docker-common docker-latest docker-latest-logrotate docker-logrotate docker-selinux docker-engine-selinux docker-engine" ;;
                    *) _conflicts="docker docker-client docker-client-latest docker-common docker-latest docker-latest-logrotate docker-logrotate docker-engine podman runc" ;;
                esac
                _in_way=""
                for _p in $_conflicts; do
                    if installed "$_p"; then _in_way="$_in_way $_p"; fi
                done
                if [ -n "$_in_way" ]; then
                    stop_ "not installed here; Docker's packages would come from its repository, but these, which they conflict with, are installed:$_in_way" \
                        "# Docker's instructions remove them first ($docker_docs). What
# depends on them goes too: read what the package manager lists before
# saying yes.
$remove_cmd$_in_way
sh $here/host-setup.sh"
                fi
                plan=repo
                if [ "$family" = apt ]; then _kind=apt; else _kind=rpm; fi
                found "not installed here; from Docker's $_kind repository for $pretty (download.docker.com/linux/$repo), with its Compose and Buildx plugins"
                ;;
        esac
        ;;
    docker)
        for _p in $docker_pkgs; do
            if ! installed "$_p"; then add="$add $_p"; fi
        done
        if [ -n "$add" ]; then
            # Docker's packages, without Docker's repository named here (put
            # in by hand): the repository first.
            if [ "$family" = pacman ] || [ "$family" = other ] || [ -n "$(repo_listed)" ]; then
                plan=add
            else
                plan=repo
            fi
            found "from Docker's packages; missing of them:$add"
        fi
        ;;
    system)
        # Compose and Buildx from this system's own packages: Docker's
        # repository is never added beside this system's Docker.
        if [ "$compose_ok" = 0 ]; then
            _compose=""
            case "$family" in
                apt) _candidates="docker-compose-v2 docker-compose" ;;
                *) _candidates="docker-compose" ;;
            esac
            for _p in $_candidates; do
                _v=$(offered "$_p")
                [ -n "$_v" ] || continue
                [ "$(major "$_v")" -ge 2 ] 2>/dev/null || continue
                _compose=$_p
                break
            done
            if [ -z "$_compose" ]; then
                _in_way=""
                for _p in $docker_owner docker-compose docker-compose-v2 docker-doc docker-buildx containerd runc moby-engine moby-cli; do
                    case " $_in_way " in *" $_p "*) continue ;; esac
                    if installed "$_p"; then _in_way="$_in_way $_p"; fi
                done
                stop_ "this system's own Docker ($docker_owner) is here without Compose, and this system offers no Compose 2 package for it" \
                    "# Docker's own packages bring Compose, but replace this system's Docker
# ($docker_docs); images and containers in /var/lib/docker stay. What
# depends on these goes too: read what the package manager lists before
# saying yes.
$remove_cmd$_in_way
sh $here/host-setup.sh"
            fi
            add=" $_compose"
        fi
        if [ "$buildx_ok" = 0 ] && [ -n "$(offered docker-buildx)" ]; then
            add="$add docker-buildx"
        fi
        if [ -n "$add" ]; then
            plan=add
            found "this system's own ($docker_owner); from this system's packages:$add"
        fi
        ;;
    podman)
        stop_ "the docker command here is Podman's (podman-docker), which Docker's packages do not go with" \
            "# Docker's instructions remove Podman's docker command first
# ($docker_docs). What depends on it goes too: read what the package
# manager lists before saying yes.
$remove_cmd podman-docker
sh $here/host-setup.sh"
        ;;
    unknown)
        if [ "$compose_ok" = 0 ]; then
            stop_ "the docker command here ($docker_bin) is from no package this knows, and its Compose plugin is missing" \
                "# Add the Compose plugin to that Docker as Docker describes it:
# https://docs.docker.com/compose/install/linux/"
        fi
        ;;
esac

# The service: on now and at boot, where systemd runs.
service_on=1
if [ -d /run/systemd/system ] && ! { systemctl is-enabled docker >/dev/null 2>&1 && systemctl is-active docker >/dev/null 2>&1; }; then
    service_on=0
fi
if [ "$plan" = none ] && [ -n "$docker_bin" ] && [ "$service_on" = 0 ]; then
    found "here, with Compose; its service is not on"
fi

# --- 1 Docker's repository (debian, ubuntu) -------------------------------------------------
if [ "$plan" = repo ] && [ "$family" = apt ]; then
    if [ "$id" = ubuntu ]; then
        suite=$(field UBUNTU_CODENAME)
        suite=${suite:-$(field VERSION_CODENAME)}
    else
        suite=$(field VERSION_CODENAME)
    fi
    [ -n "$suite" ] || stop_ "$pretty has no release name (VERSION_CODENAME in $os_release), which Docker's repository is sorted by" \
        "# Docker's repository has stable releases only: $docker_docs"
    step "1. Docker's apt repository for $id $suite: its key in /etc/apt/keyrings, the repository in /etc/apt/sources.list.d"
    _listed=$(repo_listed)
    if [ -n "$_listed" ]; then
        done_ "Docker's repository is named in $_listed"
    else
        _tools=""
        for _p in ca-certificates curl; do
            if ! installed "$_p"; then _tools="$_tools $_p"; fi
        done
        if [ -n "$_tools" ]; then
            run "apt-get update"
            run "$install_cmd$_tools"
        fi
        run "install -m 0755 -d /etc/apt/keyrings"
        run "curl -fsSL https://download.docker.com/linux/$id/gpg -o /etc/apt/keyrings/docker.asc"
        run "chmod a+r /etc/apt/keyrings/docker.asc"
        _sources="Types: deb
URIs: https://download.docker.com/linux/$id
Suites: $suite
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc"
        if [ "$show" = 1 ]; then
            printf "cat >/etc/apt/sources.list.d/docker.sources <<'EOF'\n%s\nEOF\n" "$_sources"
        else
            printf '%s\n' "$_sources" >/etc/apt/sources.list.d/docker.sources
            say "Docker's repository is in /etc/apt/sources.list.d/docker.sources"
        fi
    fi
    step "2. Docker's packages"
    run "apt-get update"
    run "$install_cmd $docker_pkgs"
fi

# --- 1 Docker's repository (the rpm systems) ------------------------------------------------
if [ "$plan" = repo ] && [ "$family" = dnf ]; then
    step "1. Docker's rpm repository for $pretty: download.docker.com/linux/$repo"
    _listed=$(repo_listed)
    if [ -n "$_listed" ]; then
        done_ "Docker's repository is named in $_listed"
    else
        # dnf's repository commands are a plugin; dnf5 (Fedora) and dnf 4
        # (the RHEL family) name them differently.
        if command -v dnf5 >/dev/null 2>&1; then
            dnf config-manager --help >/dev/null 2>&1 || run "dnf -y install dnf5-plugins"
            run "dnf config-manager addrepo --from-repofile https://download.docker.com/linux/$repo/docker-ce.repo"
        else
            dnf config-manager --help >/dev/null 2>&1 || run "dnf -y install dnf-plugins-core"
            run "dnf config-manager --add-repo https://download.docker.com/linux/$repo/docker-ce.repo"
        fi
    fi
    step "2. Docker's signing key, which must have the fingerprint Docker publishes: 060A 61C5 1B55 8A7F 742B 77AA C52F EB6B 621E 9F35"
    has_key() { rpm -q gpg-pubkey --qf '%{VERSION}\n' 2>/dev/null | grep -qi '621e9f35$'; }
    if has_key; then
        done_ "the key ending 621E9F35 is imported"
    else
        run "rpm --import https://download.docker.com/linux/$repo/gpg"
        if [ "$show" = 1 ]; then
            echo "rpm -q gpg-pubkey --qf '%{VERSION}\\n' | grep -i '621e9f35\$'    # must print it"
        elif ! has_key; then
            die "the key from download.docker.com/linux/$repo/gpg is not the one Docker publishes (fingerprint ending 621E 9F35). Nothing was installed; look at it with: rpm -qi gpg-pubkey"
        fi
    fi
    step "3. Docker's packages"
    run "$install_cmd $docker_pkgs"
fi

# --- 1 the packages that are missing --------------------------------------------------------
if [ "$plan" = add ]; then
    step "1. The packages that are missing:$add"
    if [ "$show" = 1 ]; then
        run "$install_cmd$add"
    elif ! run "$install_cmd$add"; then
        [ "$family" = pacman ] && die "pacman could not install$add. If its package lists are old, bring the whole system up to date first (pacman -Syu), then run this again."
        die "$install_cmd$add did not finish (above)"
    fi
fi

# --- 2 the service --------------------------------------------------------------------------
step "Docker's service, on now and at boot"
if [ -d /run/systemd/system ]; then
    if [ "$service_on" = 1 ]; then
        done_ "docker is on, now and at boot"
    else
        run "systemctl enable --now docker"
    fi
elif [ "$show" = 1 ]; then
    echo "# No systemd here: start Docker's service (dockerd) the way this system starts services."
else
    say "no systemd here: start Docker's service (dockerd) the way this system starts services"
fi

if [ "$show" = 1 ]; then
    echo
    echo "# Afterwards \"docker compose\" runs Maia's Compose files."
    exit 0
fi
docker compose version >/dev/null 2>&1 || die "docker compose does not answer after all of this; look at the messages above"
say "Docker is here, with $(docker compose version 2>/dev/null | head -n 1)"
