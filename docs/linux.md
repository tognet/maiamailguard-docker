# Docker on Linux

One of the pages of [maiamailguard-docker](../README.md).

Maia's images need Docker Engine with its Compose plugin (and Buildx, which
Compose builds with). Run as root, `maia-setup` looks at the host with
`linux/host-setup.sh --show`, which changes nothing, and when something is
missing it asks, after its last question:

- **Prepare it now:** `linux/host-setup.sh` runs once `.env` is written,
  before anything starts.
- **Show me its commands:** they are printed, each with its reason, and
  nothing on the host is changed.
- **Skip:** the next steps say how to do it.

The question quotes what `host-setup.sh` found. Where it would stop (below),
preparing is not offered. Without questions, `--host-setup` installs and
`--no-host-setup` leaves the host alone, unlooked at; `--yes` alone never
changes the host. Not run as root, `maia-setup` says nothing when Docker
with Compose is there, and otherwise names the commands to run as root; it
never calls `sudo`.

**By hand,** as root, the same way: see first what it would do; nothing is
changed, and `--show` needs no root:

```sh
sh linux/host-setup.sh --show
sh linux/host-setup.sh
```

**Where Docker comes from,** by `/etc/os-release`, as Docker's own
instructions have it
([docs.docker.com/engine/install](https://docs.docker.com/engine/install/)):

| System | Source |
|---|---|
| Debian, Ubuntu | Docker's apt repository: its key in `/etc/apt/keyrings/docker.asc`, the repository in `/etc/apt/sources.list.d/docker.sources` (Ubuntu's release by `UBUNTU_CODENAME`) |
| Fedora, RHEL, CentOS Stream, Rocky Linux, AlmaLinux, Oracle Linux | Docker's rpm repository for that system (`download.docker.com/linux/fedora`, `rhel`, `centos`, `rocky`, `alma` or `oracle`), added with `dnf config-manager`; Docker's signing key is imported and must have the fingerprint Docker publishes, `060A 61C5 1B55 8A7F 742B 77AA C52F EB6B 621E 9F35` |
| Arch Linux | Arch's own `docker`, `docker-compose` and `docker-buildx` (`pacman -S --needed`), which follow Docker's releases. It never runs `pacman -Syu`: when the package lists are old, it says to bring the system up to date first |
| any other | nothing is installed: it points to Docker's instructions. A derivative (Mint, Kali, ...) follows its parent's, with the release it is made from |

From Docker's repositories: `docker-ce`, `docker-ce-cli`, `containerd.io`,
`docker-buildx-plugin` and `docker-compose-plugin`.

**What is there already is kept:**

| On this host | What `linux/host-setup.sh` does |
|---|---|
| Docker's packages | adds what is missing of them, from Docker's repository (named first, if it is not) |
| the system's own Docker (`docker.io`, Fedora's `moby-engine`) without Compose | adds the system's own Compose 2 package (Ubuntu's `docker-compose-v2`, or a `docker-compose` of version 2 or later) and Buildx; never Docker's repository beside it |
| the system's own Docker, and no Compose 2 package for it (Debian 12) | stops, and shows what Docker's own packages would need removed |
| Podman's `docker` command (`podman-docker`), or packages Docker's instructions name as conflicting (`podman` and `runc` on the RHEL family, `containerd` and `runc` on Debian and Ubuntu, ...) | stops, and shows them |

A package is never removed. When it stops, it exits with status 3, having
changed nothing: do what it shows, then run it again. Last, where systemd
runs, `systemctl enable --now docker`.
