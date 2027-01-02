# On FreeBSD

One of the pages of [maiamailguard-docker](../README.md).

The same five images, built for FreeBSD 15.1 or 15.2 (amd64) from
`Containerfile.freebsd`: FreeBSD's own base image (`freebsd-notoolchain`)
and FreeBSD's packages, from the `latest` branch. Podman runs them, and
Docker Compose works through Podman's API: every `docker compose` command in
these pages is `podman compose` there.

**The images are of the host's own release.** A container runs on the
host's kernel, and FreeBSD runs a base system on a kernel of its own release
or newer, not an older one: images of 15.1 run on a 15.2 host, images of 15.2
do not run on a 15.1 host. `maia-setup` writes the host's release to `.env`
as `MAIA_FREEBSD_RELEASE`, and Compose builds the images of it. On a host
that is not a release (a STABLE or CURRENT kernel, a release candidate), it
sets none, and the images are of 15.1, which runs on any newer kernel;
`MAIA_FREEBSD_RELEASE=15.2` on its command line names another, no newer than
the host. Each container checks at start, and warns in its log when its base
system is newer than the host's kernel.

**Upgrading the host to a new release:** upgrade it first, then run
`./maia-setup` again, which follows the host's release and says so, then
`podman compose up -d --build`, which builds the images of it. 15.1 is
supported until March 31, 2027; after that, these images are built for 15.2
and newer only.

**Set it up as on Linux,** as root:

```sh
git clone https://github.com/tognet/maiamailguard-docker
cd maiamailguard-docker
./maia-setup
```

It sees that it runs on FreeBSD:

- `COMPOSE_FILE` names `compose.freebsd.yaml`, which builds every image from
  `Containerfile.freebsd` and restarts them at boot;
- the commands it offers and prints are `podman compose`;
- its menus are FreeBSD's own: `bsddialog`, from the base system, as in
  `bsdinstall`. `whiptail` is used only where `bsddialog` is missing;
- after its last question, it offers to prepare the host for Podman with
  `freebsd/host-setup.sh`, unless that is done already. It asks
  `host-setup.sh --show` first, which changes nothing, and quotes what that
  finds of pf. You choose:
  - **Prepare it now:** `host-setup.sh` runs once `.env` is written, before
    anything starts.
  - **Show me its commands:** they are printed, each with its reason, and
    nothing on the host is changed. Run them yourself, or `host-setup.sh`,
    then `podman compose up -d --build`.
  - **Skip:** the next steps say how to do it.

  When pf runs or ipfw is loaded, showing the commands is offered first.
  Where `host-setup.sh` would stop at pf (below), preparing is not offered.
  Without questions, `--host-setup` prepares the host and `--no-host-setup`
  leaves it alone, unlooked at; `--yes` alone never changes the host, and its
  next steps say how. Not run as root, `maia-setup` writes `.env` and leaves
  the host alone; its next steps name the commands to run as root. It never
  calls `sudo`.

**Preparing the host,** with `maia-setup` or without it. See first what
`host-setup.sh` would do on this host; nothing is changed:

```sh
sh freebsd/host-setup.sh --show
```

`--show` prints the commands `host-setup.sh` would run here, each step with
its reason, and marks what is already in place. You can run them yourself
instead, or let it run them:

```sh
sh freebsd/host-setup.sh
```

It can be run again; it changes only what is not yet in place. In order:

- **pf, first, as a check that changes nothing.** Podman uses pf for the
  containers' outgoing connections (NAT) and for published ports. A pf
  ruleset of yours is never loaded, reloaded, enabled or edited:

  | On this host | What `host-setup.sh` does |
  |---|---|
  | pf runs, with Podman's lines loaded and in the rules file it loads at boot | carries on, and changes nothing of pf |
  | pf runs without them, or its rules file lacks them | stops before changing anything, and shows the lines to add and the command to reload |
  | pf is off, and `/etc/pf.conf` is yours (or `pf_rules` points elsewhere) | stops before changing anything, and shows what to add and the commands to turn pf on |
  | pf is off, and there is no `/etc/pf.conf` | writes one in step 4 (below) |

  Podman's lines, for a `pf.conf` of yours, in pf.conf's order (translation
  rules before filter rules; `vtnet0` is the interface your default route
  leaves through):

  ```
  table <cni-nat>
  nat on vtnet0 inet from <cni-nat> to any -> (vtnet0)
  rdr-anchor "cni-rdr/*"
  nat-anchor "cni-rdr/*"
  ```

  **ipfw:** when it is loaded, `host-setup.sh` says so, with its default
  rule, and changes nothing of it. The containers' connections, and
  connections to their published ports, pass your ipfw rules as well as pf:
  with a ruleset that denies by default, allow Maia's container network
  (`MAIA_NETWORK_SUBNET` in `.env`, `10.25.25.0/24` unless you chose
  another). pf can run beside ipfw.
- **1. Packages:** `podman-suite`, `cni-dnsname` and `dnsmasq` (Podman's
  names for containers on a network) and `docker-compose`.
- **2. fdescfs** on `/dev/fd`, which Podman needs, now and in `/etc/fstab`.
- **3. Where images are kept:** a ZFS dataset at `/var/db/containers`. One of
  yours mounted there is used; on a ZFS root one is created; on a UFS root,
  create a dataset there on a pool of yours first. Without ZFS, images are
  plain directories (`vfs`), which take far more room, and every build step
  copies the whole tree.
- **4. pf on, now and at boot,** when there was no `/etc/pf.conf`: it writes
  one from Podman's sample (`/usr/local/etc/containers/pf.conf.sample`):
  the NAT and redirect anchors above and nothing else. pf passes what no
  rule blocks, so nothing that passed before is blocked. The file is checked
  with `pfctl -nvf` first, and refused if any rule in it would block. Then
  `pf_enable=YES`, `service pf start`, and `net.pf.filter_local=1`, now and
  in `/etc/sysctl.conf`, so that published ports answer this host's own
  connections too. With a pf of yours, `net.pf.filter_local` is only noted,
  since it applies to your own redirect rules as well.
- **5. Podman's services find `dnsmasq`:** rc.d starts services with a PATH
  without `/usr/local/sbin`; three lines in `/etc/rc.conf.d/podman` and
  `/etc/rc.conf.d/podman_service` add it.
- **6. Services, now and at boot:** `podman_service` (the API socket Docker
  Compose talks to), `podman` (which starts containers marked
  `restart: always` at boot) and `maia_healthchecks` (which runs the
  containers' health checks; nothing else does on FreeBSD).

When it stops at pf, it exits with status 3, having changed nothing: do
what it shows, then run it again.

What is different:

- **The base system:** FreeBSD's image without what no Maia image uses
  (firewalls, ZFS's tools, ssh, telnet, inetd, manual pages, make, vi, and
  the locales other than `C.UTF-8`), 51 MB less in every image;
  `freebsd/base-remove.list` names them and says why the rest stays.
- **The base system's fixes:** FreeBSD's image of a release stays as the
  release came out. The build brings its base system up to the newest patch
  level FreeBSD has published, from FreeBSD's packages of the base system
  (pkgbase); the build's log names it (`maia: base system: 15.2-RELEASE-p…`).
  A build from the cache keeps the patch level it had: build with
  `--no-cache` for the newest (see [Updating](production.md#updating)).
- **The package mirror:** the images' packages, and the base system's
  fixes, come from `pkg.FreeBSD.org`, which picks a mirror by where you are,
  not by how fast it is. In much of the United States that is the New York
  mirror, which is often slow, and a build then takes hours. To see which
  mirror is fastest from your host:

  ```sh
  sh freebsd/pkg-mirrors.sh
  ```

  It tries each of FreeBSD's mirrors for a few seconds, changes nothing, and
  ends with the line for `.env`, such as
  `MAIA_FREEBSD_PKG_MIRROR=pkg0.your.freebsd.org`. Then build again:
  `podman compose up -d --build`. A mirror named this way is reached over
  plain HTTP (its certificate is `pkg.FreeBSD.org`'s); pkg still checks
  every package's signature against FreeBSD's keys in the image. It has no
  other mirror to fall back on: if it is down, the build stops, and leaving
  the setting empty goes back to `pkg.FreeBSD.org`. The images keep the
  mirror in their pkg settings. The FreeBSD CI picks the fastest mirror the
  same way at the start of each run.
- **Health checks:** Podman on FreeBSD does not run an image's health check
  by itself. The `maia_healthchecks` service does, at each image's interval,
  so `podman compose ps` and Compose's `depends_on` see `healthy` as on
  Linux.
- **Resolvers of your own** (`MAIA_DNS_RESOLVERS`): no `compose.dns.yaml`.
  `maia-mx` asks them through dnsmasq in its container, which still finds
  the other containers through Podman (see
  [DNS resolvers for the blocklists](mail.md#dns-resolvers-for-the-blocklists)).
- **PostgreSQL:** FreeBSD's Postfix reads MySQL or PostgreSQL, not both, so
  `maia-mx` is built for the `MAIA_DB_TYPE` in your `.env`. After changing
  it, build `maia-mx` again: `podman compose build maia-mx`. `maia-mx` says
  so at its start when they disagree.
- **Versions:** PHP 8.5, the newest PHP that FreeBSD builds the mcrypt
  extension for (8.6 on Linux), and MariaDB 12.3 in `maia-database`.
- **What the services do not use:** every image leaves out manual pages,
  documentation, headers, static libraries, message translations and
  Python's own tests (`freebsd/maia-trim`); `maia-mx` keeps only the
  library of the database client, which Postfix loads. License texts stay,
  in `/usr/local/share/licenses`.
- **MariaDB's extras:** FreeBSD's MariaDB packages come with more than
  Debian's server: Galera clustering, an embedded server, tests, the
  CONNECT, Spider and Sphinx engines, and `mariadb-backup`. `maia-database`
  leaves them out, as the Linux image does (`freebsd/database/trim.sh`).
  For backups, `mariadb-dump` is there on both.
- **Memory limits** (`MAIA_SCAN_MEMORY` and the like): Podman accepts them,
  but FreeBSD enforces none without resource accounting
  (`kern.racct.enable=1` in `/boot/loader.conf`, then a reboot). That has
  not been tried with Maia yet.
- **Logs:** `podman compose logs`. Postfix writes its log into a named pipe
  whose lines go to the container's log: FreeBSD gives the pipe behind
  `/dev/stdout` no hard link, and Postfix refuses a log file without one.
- **DCC** is built as on Linux, with `MAIA_BUILD_DCC=1` (see [DCC](building.md#dcc)),
  with FreeBSD's compiler image, which stays out of `maia-scan`.
- **Not yet:** arm64.
