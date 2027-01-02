# Building

One of the pages of [maiamailguard-docker](../README.md).

`docker compose up -d --build` builds all five images. One at a time, with
plain Docker:

```sh
docker build --target maia-database -t maia-database .
docker build --target maia-mx       -t maia-mx       .
docker build --target maia-web      -t maia-web      .
docker build --target maia-cron     -t maia-cron     .
docker build --target maia-scan     -t maia-scan     .
```

Build arguments:

| Argument | Default | Meaning |
|---|---|---|
| `MAIA_REPO` | for now the tognet fork of Maia Mailguard on GitHub | Repository the source is downloaded from |
| `MAIA_REF` | a pinned commit | Commit (or branch) of that repository to build from |
| `PHP_VERSION` | `8.6` | PHP version, from packages.sury.org |
| `PHP_REPO` | `sury` | `debian` uses Debian 13's own PHP 8.4 instead |
| `DEBIAN_TAG` | `trixie-slim` | Debian base image |
| `CLAMAV_VERSION`, `CLAMAV_SHA256` | `1.5.5` and its checksum | Linux only: the ClamAV release built into `maia-scan`, and the SHA-256 of its source archive; see [ClamAV](../ARCHITECTURE.md#clamav) |
| `MAIA_FREEBSD_PKG_MIRROR` | empty: `pkg.FreeBSD.org` | FreeBSD only: the package mirror, as a host name; see [On FreeBSD](freebsd.md) |
| `MAIA_FREEBSD_RELEASE` | `15.1`; `maia-setup` sets the host's | FreeBSD only: the release the images are of, no newer than the host's; see [On FreeBSD](freebsd.md) |
| `MAIA_BUILD_DCC` | `0` | `1` builds DCC into `maia-scan`; see [DCC](#dcc) |
| `MAIA_DCC_SOURCE` | its authors' site | Where DCC's source is downloaded from |
| `MAIA_CLAMAV_RAR` | `1` | `0` leaves ClamAV's RAR support out; see [RAR archives](../ARCHITECTURE.md#rar-archives) |

With Docker Compose, those whose names begin with `MAIA_` are read from `.env`.

What a build of your own can change:

- **[DCC](#dcc)** can be built in. Published images, once there are any, will
  not have it.
- **Another Maia source:**
  [a fork or another commit](#building-from-a-fork-or-another-commit).
- **ClamAV's RAR support** can be left out with `MAIA_CLAMAV_RAR=0`; see
  [RAR archives](../ARCHITECTURE.md#rar-archives).
- **SpamAssassin** on Linux is installed from its own release archive, at the
  release Maia's source names (`files/spamassassin.pin`; without one, this
  repository's copy, in `perl/spamassassin`), which the build fetches from
  Apache's servers. See [SpamAssassin](../ARCHITECTURE.md#spamassassin).
- **ClamAV** on Linux is built from ClamAV's release source, at the release
  named in the `Dockerfile`; that build fetches a Rust compiler from
  `static.rust-lang.org`. See [ClamAV](../ARCHITECTURE.md#clamav).
- **On FreeBSD, the package mirror** with `MAIA_FREEBSD_PKG_MIRROR`; see
  [On FreeBSD](freebsd.md).

## The PEAR modules

Maia's web interface loads a handful of PEAR modules: Log, Pager, Net_SMTP,
Net_Socket, Auth_SASL, Net_POP3, Mail_mimeDecode and `PEAR.php` itself.
PEAR's own installer and pear.php.net are no longer used to get them: PEAR
is discontinued, and its site is an archive that is to close after 2027. The
modules live on as Composer packages, in PEAR's repositories on GitHub, and
the build installs them with [Composer](https://getcomposer.org/), the same
way on Linux and on FreeBSD.

Which modules, and at which versions, is Maia's to say. Its source holds the
list, in `files/composer`, and Maia's own installers use the same files:

- **`composer.json`** names the modules and their versions.
- **`composer.lock`**, made from it, names the exact version and Git commit
  of each module and of what the modules need in turn. The build installs
  exactly that, and stops if the two files do not fit together.
- **Maia's own packages** are in that folder too: `Mail/mimeDecode.php` as
  PHP 8 needs it, and the IMAP client that checks logins with a mail
  server, in place of PEAR's Net_IMAP. The client began in this repository.
  Like PEAR's, it sends the password as it is to a mail server that offers
  no STARTTLS; see
  [Logging in, and the first administrator](web.md#logging-in-and-the-first-administrator).

Composer itself is one release, named in the `Dockerfile` and
`Containerfile.freebsd` with its checksum, the release Maia's installers use
as well. The build fetches the modules from github.com only. Neither
Composer nor a PEAR installer is in the finished image.

To see what an image has:

```sh
docker compose exec maia-web maia-web-modules
```

It prints each module with its version and commit, and each file Maia loads
with where PHP finds it, and says if anything differs from the lock file.
Maia's own check of its installation, the page `admin/configtest.php` of the
web interface, shows the versions too, and where the modules come from.

A version is changed in Maia's source, where `files/composer/README.txt`
says how, and reaches the images when they are
[built from that commit](#building-from-a-fork-or-another-commit).

Maia's pages load the modules themselves: `core.php` loads `autoload.php`
before anything else. Code of your own that needs one without loading
`core.php`, such as a `php -r '...'` in the container, starts with
`require "/var/www/maia/autoload.php";`.

## DCC

DCC, the Distributed Checksum Clearinghouse, recognizes bulk mail much as
Razor and Pyzor do. It is not in these images and will not be in published
ones, because its license does not allow that; neither Debian nor FreeBSD
has a package of it either. Built on your own host it is yours to use within
its license, so read that first: <https://www.dcc-servers.net/dcc/LICENSE>. As
its authors put it on their site, it is free for organizations that filter
mail for their own users, Internet providers included, and not for those who
sell filtering to others.

To have it, add one line to `.env` and build:

```
MAIA_BUILD_DCC=1
```

```sh
docker compose up -d --build
```

On FreeBSD the same line does it, and the command is `podman compose up -d
--build`.

- **While building**, DCC's source is downloaded from its authors' site and
  its client programs are compiled into `maia-scan`. That site offers the
  current release only, so a rebuild may bring a newer one;
  `MAIA_DCC_SOURCE` names another address to download from.
- **While running**, `maia-scan` keeps DCC's daemon `dccifd` going, and
  SpamAssassin asks DCC through it for every message. If `dccifd` stops, it
  is started again, and until then SpamAssassin runs the `dccproc` program
  for each message. `docker compose logs maia-scan | grep dccifd` shows it.
- **Network:** DCC needs to send UDP packets to port 6277 on the Internet and
  to get the answers back.
- **Scores:** the example `local.cf` in `/opt/maia/spamassassin` has the
  lines, commented.

## Building from a fork or another commit

The images are built from Maia Mailguard at one pinned commit, of the
`1.1.0-dev` branch of the tognet fork: Maia 1.0.6 as released, with what has
been added for 1.1.0 since. einheit's repository, where Maia comes from, has
1.0.6. To build from another fork or commit, name both in
`.env`; `.env.example` has the two lines, commented out, with the values used
otherwise:

```sh
MAIA_REPO=https://github.com/example/maia_mailguard
MAIA_REF=0123456789abcdef0123456789abcdef01234567
```

then `docker compose up -d --build`. Docker Compose hands them to the build
only when they are in `.env`; without them nothing changes.

- Give `MAIA_REF` as a full commit ID. A branch name works once, but Docker's
  build cache then keeps that download, and later commits on the branch are
  not picked up.
- The setting belongs to the host: each host builds what its own `.env` says,
  so one host can run a filter built from a fork while the others stay as
  they are.
- Every image records what it was built from:

  ```sh
  docker compose exec maia-scan cat /usr/share/maia/upstream-source
  ```

- With plain `docker build`, pass the same two as `--build-arg`.
- A Maia source from before 16 December 2026 cannot be built. The images
  install the PEAR modules from Maia's own Composer files (`files/composer`
  in its source), and rely on Maia loading them itself (`php/autoload.php`);
  Maia has both since that day. The build stops at its first step and says
  so. See [The PEAR modules](#the-pear-modules).
