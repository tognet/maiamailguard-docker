# Tests

One of the pages of [maiamailguard-docker](../README.md).

`tests/run.sh` takes `maia-database`, `mariadb` or `postgres`: the project's own
database container, or a stock server set up with `maia-db-init`. It starts a
fresh database and exercises the images against it:

- a login by a newly created administrator;
- mail sent over STARTTLS and SSL to a test mail server;
- the web interface over HTTPS on its own port, with a certificate it signs
  itself, one of your own, and a key that does not fit;
- a new database's starting policy and first domain, and mail to that domain
  with nothing set by hand;
- three messages straight into the filter: a clean one that must come out the
  other side, the GTUBE spam test and the EICAR virus test, which must end up
  in the quarantine. The filter starts with an empty folder for its own
  settings and a `local.cf` holding one rule, which must fire;
- SpamAssassin's version: on Linux the one Maia's source names, in the
  filter and in `maia-cron`; and a message that is HTML alone, whose text and
  links rules must see;
- SpamAssassin update channels of your own, served by the test itself with
  throwaway keys: a channel's update installed and its rule firing, an
  update signed with another key refused, a channel that cannot be reached
  failing by name without stopping the others or the filter, broken channel
  files named in the log, the channels waiting while SpamAssassin's own
  rules are absent, a file of yours that would hide a channel's named, and
  a channel's rules removed with its file;
- `maia-sa-clean` on a SpamAssassin folder as an older installation leaves
  it: the old host's settings left out, deprecated settings and renamed
  rules changed, a rule file SpamAssassin has itself left out with its
  score carried over, a plugin of the old host's brought along, the lines
  for `.env`, the old files unchanged, and a filter that reads the result
  without a complaint and runs its rule;
- `maia-share`, on the database of each run: what `maia-cron` publishes (not
  the database's settings nor one host's own; nothing of them in clear in
  the row), left alone when nothing changed, fetched in the filter's image
  byte for byte, refused with another passphrase and when one byte of the
  row is changed, another host's publishing refused unless it takes over,
  the same written to a file and read from it with no database at all (and
  refused with another passphrase, once changed, or for another file), the
  list of hosts (the publisher in it, a host that joins put in it, none
  without the passphrase, one taken out, kept through a take-over and a new
  passphrase), nothing done with sharing off, and `maia-cron` publishing at
  its start and from its nightly line as cron runs it;
- `maia-db-check` on a database with SpamAssassin's data under several
  names: its report, what the accounts are named by, those renamed to their
  full address and back, a database that does not answer, a complete backup,
  and the names moved to one, with the counts of shared tokens and senders
  added and an account's own Bayes data untouched. For `mariadb` and
  `postgres`, also the layout of Maia 1.0.2a found and upgraded through it;
- the largest message: a new database's maiad takes 25 MB, and so does
  `maia-mx` unless told otherwise; with MariaDB, `configtest.pl`'s Message
  size limit row finds `max_allowed_packet` above maiad's limit;
- logins with a mailbox's password, over IMAP with STARTTLS and on TLS from
  the start, and over POP3; and a mail server that offers no STARTTLS,
  which logs the mailbox in, and gets no password once the setting
  refuses it;
- the PEAR modules: the image has those of Maia's lock file, at its versions
  and commits, every file Maia loads is found, no PEAR installer is in the
  image, and the configuration test page, run by Apache, finds them in
  Composer's folder and names their versions. The Linux run also installs
  them with packagist.org unreachable;
- your own files, for `maia-database`: a mail template nobody edited replaced
  by a newer one and an edited one kept (`tests/templates-update.sh`), and a
  `main.local.cf`, `master.local.cf` or `maia.local.conf` with a mistake in
  it, which stops its container with the file and the line named;
- the whole path through `maia-mx`: a clean message in on port 25 and out at
  the final mail server, an unknown recipient, a foreign domain, a subdomain
  and an oversized message refused, a domain with its own Transport delivered
  there, and the EICAR test quarantined. The mail server and filter know each
  other by address only, as on two hosts;
- for `maia-database`, a restart, a replacement container on the same volume,
  and a changed password;
- for `maia-database`, also a filter image built with DCC: `dccifd` kept
  running, SpamAssassin asking DCC through it, and running `dccproc` while
  `dccifd` is gone. The ordinary filter image must have no DCC in it.

`tests/export.sh` runs `maia-export` under dash, bash and BusyBox on old
hosts laid out in folders (`tests/old-host.sh`): a FreeBSD one with the mail
server and the filter, a Debian one with everything, one with the web
interface and the scripts, and one with an amavisd-new that is not Maia's. It
checks what it finds, what it packs and leaves out, that nothing on the host
changes and that no password is shown, then what `maia-setup --import` makes
of the files, one or several, Postfix's settings, the schedule, the templates
and SpamAssassin's files among them, and that it refuses files that are not
`maia-export`'s. `tests/old-hosts.sh RELEASE` does it on Debian lenny, squeeze
and wheezy themselves (2009, 2011 and 2013), in containers, with the Postfix,
MySQL and PostgreSQL of that time and a dump of each database, and then
copies each into a MariaDB of today with `maia-db-import`, from the server and
from the dump (`.github/workflows/old-hosts.yml`).

`tests/import-login.sh` is about `--import you@old-host` and `--dump-from`: it
starts an ssh server of its own, with accounts that become root with `sudo` and
`su`, and types the passwords on a terminal (`tests/on-terminal.py`). As it makes
accounts and sets root's password, it only runs on a machine that is thrown away
afterwards.

`maia-export` and `setup/import-ssh.sh` are Maia's own files, which its
`./install` uses as well. `tests/same-export.sh` sees to it that they are those of
the source that `MAIA_REF` names: a change to them goes there first.

`tests/db-import.sh` has the images copy old databases of both kinds and
layouts, made up by `tests/old-database.pl` with the awkward things that old
ones hold: every byte there is in a message, subjects in more than one
encoding, dates of zero, themes that are gone. Every row is looked at
afterwards. It also stops a copy half-way and refuses half a dump, after which
nothing may have changed.

`tests/docs.py` compares the README, ARCHITECTURE.md, the pages in `docs/`,
`.env.example` and the help texts with the code: every setting and option named
in them exists, every option has its place in `--help`, every setting has one in
`docs/settings.md` or on another page, the README lists every page, and links
and the sections that messages point to are there.

`tests/setup.sh` runs `maia-setup` without Docker, under dash, bash and
BusyBox: what it writes for each layout, what it refuses, what it keeps when
run again, and its plain-text questions answered through a pipe. With a
stand-in for `host-setup.sh`, it also checks the offer to prepare the host,
Docker on Linux and Podman on FreeBSD: when it is asked and with which
choice first, what each choice does and in which order, and that `--yes`
alone, `--no-host-setup` and a run that is not root's leave the host alone.
For `--import` of a folder, it reads made-up configuration files of a Maia
1.0.4 from FreeBSD's package and of a Maia 1.05 on Linux
(`tests/import-fixture.sh`): the answers, the `.env` lines, your own
files and the key, what the command line, a current `.env`, a file of yours
with settings and Maia's own database change, and that no password is shown.
The reader is run under every awk on the machine (gawk, mawk, BusyBox's,
the one-true-awk that FreeBSD has), which must read the same, on Perl and
PHP made to be awkward. `tests/run.sh` checks `setup/maia-defaults.txt`
against the Maia source of the images, and starts a filter with the
`maiad.local.conf` it writes. With a stand-in for `maia-share`, it checks
`--share` (the passphrase made up, kept and shown once, `COMPOSE_FILE`, the
SQL for an account that may not make the table, the database's port
published on the address given and the containers started again, the old
passphrase handed on to keep the list of hosts), `--share --to` (the file
written for root only and nothing else changed, the passphrase made up and
not kept, or the one kept), `--join` (the shared answers offered, the lines
of yours, the files placed for the parts that run there and beside one of
yours, the passphrase kept and never shown, `MAIA_TRUSTED_HOSTS` from the
list of hosts, the host put in it, the refusals, nothing shared yet, and
from a file, with the database sharing nothing) and `--sync` (the
differences shown, all, one by one or nothing taken, the backups, the
containers started again, a new passphrase asked for, a newer file), and
the first question of a new host as plain text and in the menus. With a
stand-in for `maia-db-check`'s report, it checks what happens to a database in
use before the start: the questions about an older layout and
SpamAssassin's names, what `--yes` and the `--db-...` options decide, the
backup before a change and what follows when it fails, and a database that
does not answer or is empty, and the mail server's size limit against
maiad's. It runs `tests/setup-check.sh` as well, for `maia-setup --check`:
the host's part of the report and the exit status, with a stand-in for
Docker. `tests/setup-menus.py` then works the
menus through a pseudo-terminal, screen by screen: a first setup, a second
run, leaving with Esc, and the FreeBSD host's question. The stand-ins for
what `maia-setup` runs on a host (Docker, Podman, `pfctl`, `kldstat`,
`freebsd/host-setup.sh`) are in `tests/stand-ins.sh`.

`tests/linux/host-setup.sh` runs `linux/host-setup.sh` for real, in a
container of each system it installs Docker on, from Docker's repositories as
they are that day (the `linux-host` workflow): Debian 12 and 13, Ubuntu 22.04
and 24.04, Fedora, Rocky Linux 9, AlmaLinux 10, Oracle Linux 9, CentOS Stream
10 and Arch. `--show` must change nothing; a run must leave `docker compose`
and `docker buildx` working; afterwards `--show` must have nothing left and a
second run must change nothing. Also Ubuntu 24.04 and Debian 13 with their
own `docker.io`, which get their own Compose, and where it must stop: Debian
12 with `docker.io`, Rocky Linux with Podman, and openSUSE.

`tests/compose.sh` checks that Docker Compose accepts what `maia-setup`
writes for each layout, brings up `compose.yaml` on one host as its
instructions say, and then runs two Compose projects, both set up by
`maia-setup`, that stand in for two hosts and reach each other through
published ports. On the one host it also follows the folder for your own files: filled
at the first start, edited, restarted, and each edit found in effect.
`maia-setup --check` is run there on the containers as they are, between an
edit and the restart, and with mistakes planted. GitHub
Actions runs all of it on every pull request.

A merge into `main` starts no tests: the pull request's run has just passed on
the same files. Instead the `daily` workflow tests `main` once a day, when it
has changed since the last run that passed, with everything: Linux and
FreeBSD, each with `maia-database`, a MariaDB server and a PostgreSQL server.
On pull requests the last two are left out on FreeBSD, where a run takes an
hour or more of several machines. `daily` can be started by hand too.

`tests/freebsd/` does the same on FreeBSD, in a FreeBSD virtual machine on
GitHub Actions (the `freebsd` workflow), with Podman, on FreeBSD 15.2 with
images of 15.2. 15.1 has the same packages and ports, and is tested by a run
started by hand (release: 15.1). `groundwork.sh` checks
`freebsd/host-setup.sh --show` and `maia-setup --yes` on the fresh machine,
which must change nothing, prepares it with `maia-setup --host-setup`,
checks that a pf of your own is never turned on or changed, and checks
Podman, Compose, the health checks and a start at boot. It also checks that
`maia-setup` writes the machine's release, and the start-up warning: none for
an image of the machine's release or an older one, and, on a 15.1 machine, one
for a newer one; and that `maia-setup --import` reads an earlier installation's
files with FreeBSD's own `sh` and `awk`. `menus.sh` runs `tests/setup-menus.py`
with `bsddialog`, and the plain-text questions through a pipe, with what they
propose from the machine. Then each image is built from
`Containerfile.freebsd` and tested, as its Linux tests do: `database.sh`,
`cron.sh`, `web.sh`, `scan.sh` and `mx.sh`, the last one the whole path in
through `maia-mx` and `maia-scan`. After them:

- `libraries.sh` checks that every program in the five images finds the
  libraries it loads, since the base system leaves some of FreeBSD's
  packages out;
- `pgsql.sh` runs them all against a PostgreSQL server on the machine,
  outside Podman, with `maia-mx` built for it;
- `setup.sh` runs `maia-setup` and starts all of Maia with `podman compose`,
  with resolvers of its own for the mail server, and sends mail through it.

The suite of the Linux images runs there as well (`suite.sh`), in a machine of
its own for each kind of database. When it has printed nothing for six
minutes, `watch.sh` puts into the log what the machine is doing (the last
commands, the processes, the containers, the database's sessions and locks),
looks again a minute later, and then ends the suite as failed.

In those tests the filter is kept off the Internet: `clamd` gets one hand-made
signature and SpamAssassin runs its local tests only. `tests/live-updates.sh`
starts all five containers the way a new installation does, with ClamAV's real
signature download, and sends the EICAR test to port 25; it runs only when
started by hand (Actions, "build", "Run workflow").

Some tests check a fix or a feature that an older Maia source does not have.
On such a source they are left out with a note, and listed again at the end
of the run, so that any Maia commit can be tested by hand (Actions, "build",
"Run workflow", with a Maia commit). For the pinned source, which has
everything, a test left out counts as a failure (`MAIA_TESTS_STRICT=1`).

The Maia fork runs the same build and tests on its own pull requests into
`maiad-hardening`, and once a day on that branch, by calling this repository's
workflow with its commit. Strictly, too: a Maia change that loses something a
test looks for fails there.
