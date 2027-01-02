# maiamailguard-docker

[Maia Mailguard](https://github.com/einheit/maia_mailguard) in containers: a
mail server that filters spam and viruses in front of your own, with a
quarantine and a web interface where people look after their own mail. That
repository has Maia Mailguard 1.0.6, the current release. The images are built
from the `1.1.0-dev` branch of
[tognet/maia_mailguard](https://github.com/tognet/maia_mailguard): 1.0.6 with
what has been added for 1.1.0 since, such as the redesigned web interface and
Bayes data for each account; see
[Building from a fork or another commit](docs/building.md#building-from-a-fork-or-another-commit).

**Status: work in progress.** The five images build from this repository and
pass its tests, on Linux with Docker and on FreeBSD with Podman
([On FreeBSD](docs/freebsd.md)). On Linux they filter a site's real mail. Nothing
is published to a registry yet.

```
                 port 25              LMTP, port 10024
  the Internet ──────────▶ maia-mx ───────────────────▶ maia-scan
                            │  ▲                            │
       your mail server ◀───┘  └────────────────────────────┘
       (the mailboxes)           filtered mail, port 10025

  maia-web ─────────────▶ maia-mx, port 10025    (mail released from quarantine)
  maia-web, maia-cron ──▶ your outgoing server   (digests, reminders, new accounts)
  all of them ──────────▶ maia-database
```

Five containers. `maia-mx` takes mail from the Internet and hands it to the
filter, `maia-scan`; what passes goes on to your mail server, and the rest
waits in the quarantine. `maia-web` is where people look after their own mail,
`maia-cron` runs the chores, and `maia-database` holds it all.
[ARCHITECTURE.md](ARCHITECTURE.md) describes each of them, and what they take
care of by themselves.

## Why Maia

**For the people receiving mail**

- **Many signals, one score.** SpamAssassin, proven over decades, weighs
  every message against its rules, Bayes, each sender's track record at
  your site, what the sender's domain says of its mail (SPF, DKIM, DMARC),
  DNS and URI blocklists, and the Razor and Pyzor networks, with DCC as an
  option. Your own rules drop straight in.
- **Control at every level.** Each user sets their own spam thresholds and
  decides what happens to their mail: tag it, quarantine it or discard it.
  Allow/block lists work per user, per domain and site-wide.
- **One login for all your addresses.** A mailbox and a dozen role aliases
  (sales@, billing@, abuse@) share one quarantine and one allow/block list,
  while each address keeps its own filtering settings.
- **Users train the filter.** Confirming a message as spam or rescuing it as
  legitimate trains the site-wide Bayes database, so everyone benefits. New:
  each account can also build a Bayes database of its own, which takes over
  for that user's mail once it has learned enough.

**For the person running it**

- **Sits in front of the mail server you already have.** Point your MX records
  at it; it filters mail and hands it on. Recipients are checked against your
  mail server, so there is no address list to keep in sync.
- **Accounts create themselves.** Users sign in with the mailbox password they
  already have, over IMAP or POP3, and Maia sets up their account at first
  login. LDAP and other sources work too, or create accounts by hand.
- **Both kinds of login at once.** Run mailbox-authenticated users and
  hand-made accounts side by side, each at its own URL.
- **Grows by adding hosts.** Add more MX and filter hosts against the same
  database for redundancy or capacity.

This page has three parts:

1. **[Quickest working example](#1-quickest-working-example).** From a fresh
   server to filtered mail, everything on one host, in a few minutes of your
   time. If you run Maia already, it can bring over what you have; see
   [Coming from an earlier Maia](#coming-from-an-earlier-maia).
2. **[Making it production-ready](#2-making-it-production-ready).** What to do
   before real mail goes through it, in order.
3. **[All pages](#3-all-pages).** What can be changed, layouts on several hosts,
   and every setting.

## 1. Quickest working example

Mail from the Internet arrives at this host, is filtered, and what passes goes
on to the mail server you already have. Spam and viruses wait in a quarantine
that each person can look through in the web interface.

### What you need

- **A server,** 64-bit x86 (amd64), with `git`, 4 GB of memory or more (the
  virus scanner alone holds about 1 GB), and 10 GB of free disk for the images,
  their build and the virus signatures, with room for the quarantine beside
  that. One of these:
  - **Linux,** with Docker and its Compose plugin, which `maia-setup` offers to
    install, or to show you how: see [Docker on Linux](docs/linux.md);
  - **FreeBSD** 15.1 or 15.2, with Podman, which `maia-setup` offers to set up
    the same way: see [On FreeBSD](docs/freebsd.md).
- **Port 25** of that server reachable from the Internet, and a name for it
  that your MX record will point to, such as `mx.example.com`.
- **Your mail server,** the one that holds the mailboxes. Maia delivers the
  filtered mail to it, checks logins with it over IMAP, so that people use
  their mailbox password, and sends its own mail (digests, reminders) through
  it.

### Install

```sh
git clone https://github.com/tognet/maiamailguard-docker
cd maiamailguard-docker
./maia-setup
```

`maia-setup` asks about twenty short questions, most of them answered with
Enter; in its menus they come together on a few screens. It writes the answers
to `.env`, and offers to build the images and start the containers. Run as root
on a host without Docker, it offers to install that too. The first start takes
several minutes: the images are built, the database sets itself up, and the
mail filter downloads its virus signatures. `docker compose ps` shows when they
are healthy (all but `maia-cron`, which has no health check).

### First steps

1. **Become the administrator.** In a browser, open

   ```
   https://your-server:6141/maia/login.php?super=register
   ```

   with your server's name or address in it; `maia-setup` prints the address
   at the end. The browser warns about the certificate, because Maia signed
   it itself: go on past the warning. Log in with the e-mail address and
   password of a mailbox on your mail server. The first account to log in at
   that address becomes Maia's administrator. (If you chose passwords that
   Maia keeps itself, a command creates the administrator instead; see
   [Logging in, and the first administrator](docs/web.md#logging-in-and-the-first-administrator).)
2. **Look around.** Your mail domain is there already, under **Admin**,
   **Domains**, and mail for it is filtered from the first message: spam and
   viruses go to the quarantine, spam from a score of 5.
   [Filtering from the first message](docs/mail.md#filtering-from-the-first-message) has
   the values and where to change them.
3. **DNS.** The name you gave for this mail server needs an A record (and
   AAAA, if you use IPv6) for this host's public address, if it has none
   yet. Then point your domain's MX record at that name. Mail now comes in
   here, and what passes the filter is delivered to your mail server.

To watch mail arrive: `docker compose logs -f maia-mx maia-scan`.

The example works. It is not yet ready for real mail: the next part makes it
so.

### Coming from an earlier Maia

A Maia installed without containers, 1.0.2 or later, on any system, can move
in with its settings, its accounts and its quarantine. Nothing is changed on
the old hosts, so this can be tried out beside them first.

1. **Set up the new host** with a login of yours on each old host or jail that
   has a part of Maia:

   ```sh
   ./maia-setup --import you@web1 you@mx1
   ```

   A Maia in a FreeBSD jail is named behind its host: `you@bsdhost/JAIL`.

   It logs in there over ssh, finds out what the host does, asks whether that is
   right, and fetches the settings. For this it has to be root there, with
   `sudo`, `doas` or `su`. The questions then come with the old answers
   filled in. Where the new host cannot log in, `maia-export` packs the same
   into files that you
   [copy yourself](docs/moving.md#the-settings-of-an-earlier-installation).

   The question of what runs here decides about the database: go on with the
   old server, or have a new one here, into which the old one is copied. To try
   things out first, take the copy: on the old server, both Maias would work on
   the same data.
2. **Look it over** with `./maia-setup --check --mail=you@example.com`.
3. **Switch over.** Stop the old mail server. For a new database, copy the old
   one into it now, with `./maia-setup --import-db`, also if you did so before
   to try things out. Then point the MX record at the new host, and stop the old
   filter and its cron jobs. Mail sent meanwhile is not lost: the servers that
   send it try again.
4. **Clean up.** Files of `maia-export`, and `/opt/maia/import`, hold passwords:
   delete them once the move is done.

[The settings of an earlier installation](docs/moving.md#the-settings-of-an-earlier-installation)
has what is brought over and how,
[An old database, copied into a new one](docs/moving.md#an-old-database-copied-into-a-new-one)
the copy, and [Moving an existing Maia in](docs/moving.md#moving-an-existing-maia-in) what is
looked at in a database that stays in use.

## 2. Making it production-ready

In this order:

1. **[Get to know it](ARCHITECTURE.md).** What the five containers do, and what
   each looks after by itself: the limits that fence the filter in, the
   watching that restarts it, the database that sets itself up, the chores cron
   runs. Much of it is not what a classic amavisd or Maia installation does, so
   it is worth ten minutes even after years with either. Nothing in it has to
   be set up.
2. **[A reverse proxy, replacing temporary port 6141](docs/production.md#a-reverse-proxy-replacing-temporary-port-6141).**
   A real certificate in front of the web interface.
3. **[The unfiltered port 10025 on your mail server](docs/production.md#the-unfiltered-port-10025-on-your-mail-server).**
   So that Maia's mail is not filtered a second time.
4. **[SpamAssassin: your own rules](docs/spamassassin.md#spamassassin-your-own-rules).** Rule sets
   of your own go into one folder; Bayes and the sender reputation are kept
   in the database already.
5. **[Updating](docs/production.md#updating).** This repository, and what the images are built
   from.
6. **[Logs and health](docs/production.md#logs-and-health).** What to look at now and then.
7. **[Ports: public and internal](docs/production.md#ports-public-and-internal).** Which are
   public, which stay internal, and which come into play with several hosts.
8. **[Backups](docs/production.md#backups).** The database and `/opt/maia`.
9. **[Optional: a certificate for the mail server](docs/production.md#optional-a-certificate-for-the-mail-server).**
   So that sending servers can use STARTTLS. Mail arrives without it too.
10. **[Opening it to your people](docs/production.md#opening-it-to-your-people).** When the rest
    is done.

## 3. All pages

Settings go into `.env`: every line of it is also handed to the containers.
Files of your own go into `/opt/maia`. Neither is touched by an update.

| Page | What it has |
|---|---|
| [The setup tool, and your own files](docs/setup.md) | What `maia-setup` can do besides asking; `/opt/maia` and what goes where |
| [Making it production-ready](docs/production.md) | The steps above in full: reverse proxy, updates, logs, ports and firewalls, backups |
| [Mail](docs/mail.md) | Domains and where their mail goes, message size, DNS resolvers, blocklists, storing mail encrypted, the mail Maia writes itself |
| [SpamAssassin](docs/spamassassin.md) | Rules of your own, KAM and other channels, Bayes for each account |
| [The web interface](docs/web.md) | Its ports, logging in with a mailbox's password or otherwise, the names of the accounts, themes |
| [Several hosts, and a database of your own](docs/several-hosts.md) | Mail servers, filters and the database on hosts of their own; adding one more |
| [Moving from an earlier Maia](docs/moving.md) | What `--import` and `--import-db` bring over, and what is looked at in an old database |
| [Docker on Linux](docs/linux.md) | What `maia-setup` installs, and where |
| [On FreeBSD](docs/freebsd.md) | Podman, pf and jails, and what differs |
| [Building](docs/building.md) | From another commit or fork, with DCC, and what can be changed |
| [Settings by container](docs/settings.md) | Every setting, its default and its meaning |
| [Architecture](ARCHITECTURE.md) | How it works, container by container |
| [With a Postfix of your own](examples/own-postfix.md) | Only the filter from here, behind a mail server you have |
| [Tests](tests/README.md) | For those who change something |

## Planned

- Published images. `maia-setup` and `compose.yaml` will then be delivered
  into `/opt/maia` by an image, so that no checkout of this repository is
  needed.
- Images for arm64.

## License

The files in this repository are under the GNU General Public License v3; see
[LICENSE](LICENSE). Maia Mailguard itself is fetched from upstream at build
time and carries its own license terms. The mail filter image also holds
ClamAV's RAR support, which is under the UnRAR license and not free software;
see [RAR archives](ARCHITECTURE.md#rar-archives).
