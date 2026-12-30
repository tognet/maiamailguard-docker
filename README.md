# maiamailguard-docker

[Maia Mailguard](https://github.com/einheit/maia_mailguard) in containers: a
mail server that filters spam and viruses in front of your own, with a
quarantine and a web interface where people look after their own mail. The
source is the actively maintained einheit fork, at what is to be its release
1.0.6. For now the images are built from a branch of
[tognet/maia_mailguard](https://github.com/tognet/maia_mailguard) that carries
fixes on their way into it; see
[Building from a fork or another commit](#building-from-a-fork-or-another-commit).

**Status: work in progress.** The five images build from this repository and
pass its tests, on Linux with Docker and on FreeBSD with Podman
([On FreeBSD](#on-freebsd)). On Linux they filter a site's real mail. Nothing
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

This README has four parts:

1. **[Quickest working example](#1-quickest-working-example).** From a fresh
   server to filtered mail, everything on one host, in a few minutes of your
   time. If you run Maia already, it can bring over what you have; see
   [Coming from an earlier Maia](#coming-from-an-earlier-maia).
2. **[Making it production-ready](#2-making-it-production-ready).** What to do
   before real mail depends on it, in order.
3. **[Customizing](#3-customizing).** How to change what it does: setup, mail,
   the web interface, the layout over several hosts, FreeBSD, building.
4. **[Reference](#4-reference).** Every setting, container by container.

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
    install, or to show you how: see [Docker on Linux](#docker-on-linux);
  - **FreeBSD** 15.1 or 15.2, with Podman, which `maia-setup` offers to set up
    the same way: see [On FreeBSD](#on-freebsd).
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
   [Logging in, and the first administrator](#logging-in-and-the-first-administrator).)
2. **Look around.** Your mail domain is there already, under **Admin**,
   **Domains**, and mail for it is filtered from the first message: spam and
   viruses go to the quarantine, spam from a score of 5.
   [Filtering from the first message](#filtering-from-the-first-message) has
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

1. **Pack up the old hosts.** Copy `maia-export` from this checkout to each host
   or jail that has a part of Maia, and run it there as root. It finds out what
   the host does, asks whether that is right, and packs that into one file:

   ```sh
   scp maia-export root@old-host:
   ssh -t root@old-host sh maia-export
   scp 'root@old-host:maia-export-*.tar.gz' .
   ```

2. **Set up the new host** with all of these files. The questions then come with
   the old answers filled in:

   ```sh
   ./maia-setup --import maia-export-*.tar.gz
   ```

   The question of what runs here decides about the database: go on with the
   old server, or have a new one here, into which the old one is copied. To try
   things out first, take the copy: on the old server, both Maias would work on
   the same data.
3. **Look it over** with `./maia-setup --check --mail=you@example.com`.
4. **Switch over.** Stop the old mail server. For a new database, copy the old
   one into it now, with `./maia-setup --import-db`, also if you did so before
   to try things out. Then point the MX record at the new host, and stop the old
   filter and its cron jobs. Mail sent meanwhile is not lost: the servers that
   send it try again.
5. **Clean up.** The packed files, and `/opt/maia/import`, hold passwords: delete
   them once the move is done.

[The settings of an earlier installation](#the-settings-of-an-earlier-installation)
has what is brought over and how,
[An old database, copied into a new one](#an-old-database-copied-into-a-new-one)
the copy, and [Moving an existing Maia in](#moving-an-existing-maia-in) what is
looked at in a database that stays in use.

## 2. Making it production-ready

In this order:

1. **[Get to know it](#get-to-know-it).** What the five containers do, and
   what they look after by themselves.
2. **[A reverse proxy, replacing temporary port 6141](#a-reverse-proxy-replacing-temporary-port-6141).**
   A real certificate in front of the web interface.
3. **[The unfiltered port 10025 on your mail server](#the-unfiltered-port-10025-on-your-mail-server).**
   So that Maia's mail is not filtered a second time.
4. **[SpamAssassin: your own rules](#spamassassin-your-own-rules).** Rule sets
   of your own go into one folder; Bayes and the sender reputation are kept
   in the database already.
5. **[Updating](#updating).** This repository, and what the images are built
   from.
6. **[Logs and health](#logs-and-health).** What to look at now and then.
7. **[Ports: public and internal](#ports-public-and-internal).** Which are
   public, which stay internal, and which come into play with several hosts.
8. **[Backups](#backups).** The database and `/opt/maia`.
9. **[Optional: a certificate for the mail server](#optional-a-certificate-for-the-mail-server).**
   So that sending servers can use STARTTLS. Mail arrives without it too.
10. **[Opening it to your people](#opening-it-to-your-people).** When the rest
    is done.

### Get to know it

[ARCHITECTURE.md](ARCHITECTURE.md) describes the five containers and what each
looks after by itself: the limits that fence the filter in, the watching that
restarts it, the database that sets itself up, the chores cron runs. Much of
it is not what a classic amavisd or Maia installation does, so it is worth ten
minutes even after years with either. Nothing in it has to be set up.

### A reverse proxy, replacing temporary port 6141

For daily use the web interface belongs behind a reverse proxy that holds a
real certificate and renews it by itself (Caddy, Traefik, Nginx Proxy Manager,
nginx with an ACME client). The proxy talks plain HTTP to `maia-web`.

A proxy on the host itself can use `http://127.0.0.1:8080`. A proxy in a
container cannot: `localhost` there is the proxy's own container. Give the two
a small network of their own:

1. Create the network, once:

   ```sh
   docker network create proxy
   ```

2. Join the proxy to it. For a proxy that is already running:

   ```sh
   docker ps --format '{{.Names}}\t{{.Image}}'      # find its container's name
   docker network connect proxy nginxproxymanager-app-1
   ```

   To make that survive the proxy being re-created, add the network to the
   proxy's own Compose file as well:

   ```yaml
   services:
     app:
       networks:
         - default
         - proxy

   networks:
     proxy:
       external: true
   ```

3. Join `maia-web` to it, in a `compose.override.yaml` next to `compose.yaml`:

   ```yaml
   services:
     maia-web:
       networks:
         - default
         - proxy

   networks:
     proxy:
       external: true
   ```

   then `docker compose up -d maia-web`. Keep `default` in that list: it is
   how `maia-web` reaches the database.

   **If `.env` has a `COMPOSE_FILE` line,** Docker Compose reads the files named
   there and no other, and leaves yours out without a word. Run `./maia-setup`
   once more, which adds it to the line, or do so yourself. There is such a line
   on FreeBSD, with several hosts, and with DNS resolvers of your own.

4. In the proxy, the destination is **`http://maia-web:80`**. Set
   `MAIA_BASE_URL` in `.env` to the public address, for example
   `https://mailcp.example.com/maia`. Its path is the one `maia-web` serves
   (`MAIA_URL_PATH`): `maia-setup` sets that from the address, and says so if
   the two differ.

`maia-web` recognizes the proxy's `X-Forwarded-Proto: https` header, so its
links and redirects come out as https.

Do not attach the proxy to Maia's own network (`maia_default`) instead.
Everything on that network is trusted by the mail filter and by port 10025 of
the mail server.

**Then close port 6141.** Once the web interface answers at its public
address, the direct door has done its work. Run `./maia-setup` again and
answer "Closed" at the question about port 6141, or change the line in
`.env`:

```
MAIA_WEB_HTTPS_LISTEN=127.0.0.1:6141
```

and `docker compose up -d`.

### The unfiltered port 10025 on your mail server

Mail that leaves `maia-mx` has already been filtered. Delivered to port 25 of
your mail server it works, and is treated there like mail from a stranger:
checked, perhaps filtered or greylisted a second time. Better is a port on
your mail server that takes mail from Maia only and does not filter it again.
Port 10025 is the usual choice. In that server's `master.cf`, with `192.0.2.20`
standing for its own address and `192.0.2.0/24` for where `maia-mx` connects
from:

```
192.0.2.20:10025 inet n - n - - smtpd
    -o content_filter=
    -o relay_recipient_maps=
    -o smtpd_restriction_classes=
    -o smtpd_delay_reject=no
    -o smtpd_client_restrictions=permit_mynetworks,reject
    -o smtpd_helo_restrictions=
    -o smtpd_sender_restrictions=permit_mynetworks,reject
    -o smtpd_recipient_restrictions=permit_mynetworks,reject
    -o mynetworks=192.0.2.0/24
    -o strict_rfc821_envelopes=yes
    -o smtpd_error_sleep_time=0
    -o smtpd_soft_error_limit=1001
    -o smtpd_hard_error_limit=1000
    -o smtpd_client_connection_count_limit=0
    -o smtpd_client_connection_rate_limit=0
```

**Unknown recipients and that port.** Before accepting mail for an address,
`maia-mx` asks the server the mail will be delivered to whether the address
exists, on the same host and port. The listener above answers honestly for
the mailboxes that server holds, because it leaves `local_recipient_maps`
alone: an unknown user is refused there, and so `maia-mx` refuses the mail
during the SMTP session. Do not add `-o local_recipient_maps=` to it. With
that line the listener accepts every address, and `maia-mx` would accept mail
for people who do not exist.

Then tell Maia to deliver there. Run `./maia-setup` again and give 10025 at
"Port on that server", or set it in `.env`:

```
MAIA_DELIVER_PORT=10025
```

and `docker compose up -d`. A domain with a Transport of its own names its
port there; see [More domains, and where a domain's mail goes](#more-domains-and-where-a-domains-mail-goes).

### SpamAssassin: your own rules

`/opt/maia/spamassassin` on the host is SpamAssassin's site configuration, for
the filter (`maia-scan`) and for the scripts that learn from confirmed mail
(`maia-cron`) alike. After a change:

```sh
docker compose restart maia-scan maia-cron
```

- **`local.cf`** is put there at the first start. It holds only comments and
  examples: scores for the URI blocklists, Razor and Pyzor, Bayes learning
  thresholds, `trusted_networks`, `ok_locales`. Remove a `#` to use a line.
- **Your own SpamAssassin files.** Every `.cf`, `.pre` and `.pm` in
  `/opt/maia/spamassassin` is installed for SpamAssassin at the start of
  `maia-scan` and `maia-cron`, so rule sets from another installation can be
  copied in as they are.
  - A file of yours replaces the image's file of the same name (`init.pre`,
    `v310.pre` and so on); the log names each one. Take yours away and the
    image's comes back.
  - Paths inside your files have to be Debian's. A plugin of your own in the
    folder is loaded as `/etc/spamassassin/NAME.pm`.
  - After installing them the container runs `spamassassin --lint` and logs
    what SpamAssassin objects to. It starts all the same.
  - The names `10_maia_*.cf` and `maia.pre` are the image's own.
- **Bayes and sender reputation, in the database.** Bayes and TxRep are both
  on and both kept in the Maia database, so that the filter and the scripts
  that learn from confirmed mail share them. Their database settings are
  written for you and are not in `local.cf`. With them TxRep knows a sender
  by address and network, not by who signed a message: SpamAssassin up to
  4.0.3 can count signed mail wrong. Every host that uses the database needs
  the same two settings (`auto_welcomelist_distinguish_signed 0` and
  `txrep_spf 0`), also one that runs Maia without these images. Old entries
  are removed by `maia-cron`; see
  [Chores on a schedule: maia-cron](ARCHITECTURE.md#chores-on-a-schedule-maia-cron).
- **Razor and Pyzor** are in the image and asked about every message. The
  example `local.cf` shows how to score them or leave one out. A third
  network of that kind, [DCC](#dcc), can be built in on your own host.
- **A DNS resolver of your own.** SpamAssassin's blocklist tests are refused
  when asked through the big public resolvers, and then quietly add nothing.
  `maia-setup` asks for one; see
  [DNS resolvers for the blocklists](#dns-resolvers-for-the-blocklists).
- **More rule updates,** such as KAM's, from update channels besides
  SpamAssassin's own; see
  [Update channels: KAM and others](#update-channels-kam-and-others).
- **Files from an earlier installation** are made ready by `maia-sa-clean`;
  see [Files from an earlier installation](#files-from-an-earlier-installation).

#### Files from an earlier installation

SpamAssassin files from an older installation can rarely be copied in as
they are: they name the old host's database and tool paths, load
SpamAssassin's own `.pre` files in old versions, and score rules that no
longer exist. `maia-sa-clean`, in the `maia-scan` image, makes copies ready
for these images. Put the old files in a folder of their own on the host,
then:

```sh
docker compose run --rm --no-deps -v /root/old-spamassassin:/old \
    maia-scan maia-sa-clean /old
```

It writes cleaned copies to `/root/old-spamassassin/cleaned`, with
`REPORT.txt`, which says line by line what it changed or left out and why.
It changes nothing in the old folder, and never writes to
`/opt/maia/spamassassin`: look the copies over, then put the ones you want
there and restart `maia-scan` and `maia-cron`. (`maia-setup --import` runs it
on the files that `maia-export` packed, and offers to put them there.)

- **Left out:** where Bayes data and sender reputation were kept (the
  images keep both in the Maia database), the paths of DCC, Pyzor and
  Razor, and SpamAssassin's own `.pre` files (`init.pre`, `v310.pre` and so
  on; the image has their current versions). Plugins those loaded that the
  filter does not are named.
- **Turned into settings for `.env`:** the names the data was kept under
  (`MAIA_BAYES_USER`, `MAIA_TXREP_USER`) and `dns_server` lines
  (`MAIA_DNS_RESOLVERS`).
- **A rule file SpamAssassin has itself now,** such as an old copy of the
  Mailspike or DNSWL rules, is left out. Scores of yours in it that differ
  from SpamAssassin's go to `local.cf`. A copy of KAM's rules comes with
  advice to use KAM's channel instead.
- **Changed:** settings SpamAssassin calls deprecated that keep their value
  under the new name (`pyzor_max` to `pyzor_count_min`), and rules
  SpamAssassin 4 renamed (`USER_IN_WHITELIST` to `USER_IN_WELCOMELIST`).
  Other deprecations are listed, for you to change.
- **Left out after a lint with the filter's own plugins:** lines SpamAssassin
  cannot read, and scores and descriptions of rules that do not exist,
  except inside `if` and `ifplugin`.
- A plugin of your own (`.pm`) comes along, with its path in `loadplugin`
  made the image's.

It ends with 0 when SpamAssassin reads the result without a complaint, and
2 when it still has some; the report lists them.

#### Update channels: KAM and others

`maia-scan` fetches SpamAssassin's rule updates at its start and every
`MAIA_SA_UPDATE_HOURS` (24). Besides SpamAssassin's own channel it fetches
every channel with a file in `/opt/maia/spamassassin/channel.d`. Rule
publishers give these files out for Red Hat's `channel.d`; each names the
channel and holds the key its updates are signed with. A new channel takes
effect at the next start (`docker compose restart maia-scan`) or update check.

**KAM's channel** is there already, switched off:
`channel.d/KAM_channel.conf.example` is the file KAM publishes at
<https://mcgrail.com/downloads/KAM_channel.conf>, unchanged. To turn it on,
take `.example` off its name:

```sh
mv /opt/maia/spamassassin/channel.d/KAM_channel.conf.example \
   /opt/maia/spamassassin/channel.d/KAM_channel.conf
docker compose restart maia-scan
docker compose logs maia-scan | grep -i 'channel'
```

The log says `new rules from channel kam.sa-channels.mcgrail.com`. Its key
is the one KAM publishes on
<https://mcgrail.com/template/kam.cf_channel>, fingerprint
`21D9 7142 272C 9066 FCAA 792B 4A15 6DA5 24C0 63D8`; the image's build
checks that.

KAM's rules score a failed DMARC check high: 7 points where the sender's
domain wants such mail rejected, 4 where it wants it quarantined. A mailing
list, or a server that forwards mail, can make good mail fail, so the images
lower the two to 2.0 and 1.5. For other scores, put lines such as
`score KAM_DMARC_REJECT 7.0` in `/opt/maia/spamassassin/local.cf` and restart
`maia-scan`.

If you copied `KAM.cf` into `/opt/maia/spamassassin` by hand before, take it
out. Your files there are read after the channel's, so an old copy would
win over the current rules wherever both define one. The log warns about
any file of yours with the name of one a channel brings.

**Another channel:** put its file in `channel.d`, under a name ending in
`.conf`. To see what a file holds before turning it on:

```sh
docker compose exec maia-scan maia-sa-update --check /etc/maia/spamassassin/channel.d/NAME.conf
```

How the channels are handled:

- **The file is read, never run.** Only `CHANNELURL=`, `KEYID=` and the key
  block are taken from it. The key must be the one `KEYID` names; it goes
  into a keyring of the channel's own, and only that key may sign the
  channel's updates. Nothing is downloaded to get it.
- **Each channel is fetched separately.** One that fails stops neither the
  others nor the filter; the log names it and says why, and its rules stay
  as they were. `sa-update` checks every update's signature, and has
  SpamAssassin read it, before installing it.
- **They wait for SpamAssassin's own rules.** Once
  `/var/lib/spamassassin/VERSION` exists, SpamAssassin reads its rules from
  there and nowhere else. So the channels are fetched only after
  SpamAssassin's own update has arrived there; otherwise a channel's rules
  would replace all of SpamAssassin's.
- **Taking a channel's file away removes its rules** at the next check.
- **When rules change**, maiad starts again to load them, as it does for
  SpamAssassin's own updates.
- **`MAIA_SA_UPDATE=0` turns off every update,** the channels' included.

To run the updates now, without waiting for the next check:

```sh
docker compose exec maia-scan maia-sa-update
```

maiad loads rules that arrive this way at its next start
(`docker compose restart maia-scan`).

### Updating

```sh
git pull
docker compose up -d --build
```

The second command rebuilds the images from the new checkout and restarts
what changed; without `--build` the old images would keep running. `.env` and
your files in `/opt/maia` stay as they are. Run `./maia-setup` again only to
change an answer. With several hosts, update each of them.

Give the containers a minute or two, and then see that all is well, with an
address of yours for the test messages:

```sh
./maia-setup --check --mail=you@example.com
```

**Security updates.** The images are built from Debian's packages, and
`git pull` brings no new ones. Rebuild from scratch now and then, once a
month for example, to pick up Debian's security updates:

```sh
docker compose build --pull --no-cache
docker compose up -d
```

On FreeBSD the same two commands, as `podman compose`, pick up FreeBSD's
package updates and the fixes for its base system (see
[On FreeBSD](#on-freebsd)).

Virus signatures and SpamAssassin's rules need none of this: the filter
fetches both by itself, every day.

### Logs and health

`docker compose ps` shows each container's state. All but `maia-cron`, which
has no health check, should say "healthy". `maia-scan` says "unhealthy" while
its mail filter fails or does not answer, and restarts that part by itself. It
also says "unhealthy" while it cannot reach the database, and names it; a
restart would not help there, so none is made. See "Watching maiad" under
[The mail filter: maia-scan](ARCHITECTURE.md#the-mail-filter-maia-scan).

**Looking over the whole.** On each host, as root:

```sh
./maia-setup --check
```

It changes nothing. It says what is right, what is not, and what helps:

```
==> The containers
  ok        maia-mx runs and is healthy
  warning   built before the last change to this checkout (a git pull, say):
            maia-mx, maia-scan. What differs: maia-common.sh
            -> docker compose up -d --build

==> The mail server, maia-mx
  problem   maia-mx would stop at its next start with your files as they are
            now: /opt/maia/mx/main.local.cf, line 5: missing '=' after
            attribute name: "biff yes"
            -> correct that; maia-mx keeps running with what it started with
               until then
```

What it looks at:

- **`.env`:** settings that nothing reads, misspelled as a rule; a `MAIA_REF`
  of your own left from earlier; the filter's memory ceiling against the
  memory this host has now; who can read the file.
- **The containers:** whether they run and are healthy; started before `.env`
  was changed, or built before the last `git pull`; system packages that are
  weeks old; processes stopped at the memory ceiling.
- **Your files in `/opt/maia`:** a mistake that would stop a container at its
  next start; changes that wait for a restart; settings that Maia, maiad or
  Postfix does not have, or that `.env` sets as well; settings of an earlier
  installation that wait to be merged.
- **The mail server:** settings of yours that let mail past the filter, or
  let anyone send through this host; its certificate; whether the filter and
  the mail server behind it answer; mail that waits for the filter.
- **The filter:** rules and `.pre` files of an older SpamAssassin, KAM's rules
  copied by hand, and lines SpamAssassin cannot read (as
  [`maia-sa-clean`](#files-from-an-earlier-installation) finds them); the DNS
  blocklists; whether clamd answers maiad, and how old its signatures are;
  and what maiad logged of trouble in the last day.
- **The database:** its layout, the names of the accounts against the login
  name, the largest message, and averages in the reputation of senders that
  no mail can have given.
- **The maintenance jobs:** a schedule that lacks one; whether they ran, by
  what they leave in the database; the way out for Maia's own mail; and
  thresholds for learning by itself that SpamAssassin's Bayes tests reach
  alone, so that Bayes would learn from its own opinion.
- **The web interface:** the login page of each path, mail templates of
  yours, and a certificate of your own.

It ends with 0 when all is well, 1 with a warning, 2 with a problem, and 3
when there was nothing to check, which is what Nagios and its kind go by.

**The way of a message.** With an address of a domain that Maia filters, one
where the message may arrive, it sends three through the mail server on this
host, as from outside, and says what became of each:

```sh
./maia-setup --check --mail=you@example.com
```

```
==> Three messages to you@example.com
  ok        the clean message was scanned in 2.3 seconds, with a score of 0.1,
            and delivered (mail.example.com[192.0.2.25]:25: 250 2.0.0 Ok)
  ok        the sample of spam (GTUBE) was found in 1.9 seconds, with a score of
            1000.0, and is in the quarantine
  ok        the sample of a virus (EICAR) was found in 0.4 seconds
            (Eicar-Signature), and is in the quarantine
```

It takes up to two minutes, and needs `maia-mx`, and `maia-cron` or
`maia-scan`, on the host. The two samples stay in that address's quarantine
until somebody deletes them or they are old enough.

Each container writes its log to Docker, and `docker compose logs` shows it:

```sh
docker compose logs --tail 100 maia-scan
docker compose logs -f maia-mx
```

Docker keeps these logs in files, which `compose.yaml` limits to three files
of 100 MB for each container, 1.5 GB for all five at the most; the oldest
lines go first. To keep more or less, or to send a container's log somewhere
else, say so in a `compose.override.yaml` beside `compose.yaml` (and in
`COMPOSE_FILE`, if `.env` has that line):

```yaml
services:
  maia-mx:
    logging: !override
      driver: journald
```

`!override` replaces the whole setting; without it Docker Compose would mix
the size limits above into yours, and a driver that does not know them
refuses to start the container.

More to look at:

```sh
docker compose exec maia-mx postqueue -p                              # mail waiting in the queue
docker compose exec maia-cron maia-mail-check --send you@example.com  # can Maia send its own mail?
```

### Ports: public and internal

Most of Maia's ports never leave the host. The containers talk to each other
on a private Docker network, and only what the outside needs is published.

Published on the host, with everything on one host:

| Port | On | For |
|---|---|---|
| 25 | every address | mail from the Internet |
| 6141 | every address on a new installation; `127.0.0.1` otherwise | the web interface over HTTPS with a self-signed certificate, until your reverse proxy is in place |
| 8080 | `127.0.0.1` | the web interface, for a reverse proxy on this host |

Internal, between the containers:

| Port | In | For |
|---|---|---|
| 3306 | `maia-database` | the database |
| 10024 | `maia-scan` | mail handed to the filter |
| 10025 | `maia-mx` | filtered mail coming back from the filter, and mail released from the quarantine |

**With several hosts**
([Running part of it, or on several hosts](#running-part-of-it-or-on-several-hosts))
the internal three are published as well, on one address of each host
(`MAIA_INTERNAL_ADDRESS`), so that the parts on different hosts can reach each
other. That address may be the host's public one: a second, private network
interface is not needed. None of the three is encrypted, which is fine between
servers on a network you run yourself.

What guards them:

- **Ports 10024 and 10025** accept only the host's own containers and the
  addresses in `MAIA_TRUSTED_HOSTS`.
- **Port 3306** is guarded by the `maia` account's password, which
  `maia-setup` makes up: 32 random letters and digits. The database's root
  account logs in only through a socket inside its container, so over the
  network there is no root to try.

That is the baseline. Much better is to also let only your server subnets
through to these ports in a firewall. Docker's published ports go around a
host firewall such as ufw, so ufw rules alone do nothing for them. Rules in
Docker's own `DOCKER-USER` chain do work. With your values in the first two
lines, run this as root on each host that publishes ports:

<!-- firewall-example: tests/compose.sh runs this block -->
```sh
address=203.0.113.10        # this host's MAIA_INTERNAL_ADDRESS
subnets="203.0.113.0/24"    # your server subnets, separated by spaces
for port in 3306 10024 10025; do
    match="-p tcp -m conntrack --ctdir ORIGINAL --ctorigdst $address --ctorigdstport $port"
    iptables -I DOCKER-USER $match -j DROP
    for subnet in $subnets; do
        iptables -I DOCKER-USER $match -s "$subnet" -j RETURN
    done
done
```

- **What it does:** connections from your subnets to those ports on that
  address go on as before, and all others are dropped. A port this host does
  not publish is simply never matched.
- **It leaves the containers alone.** It matches the address the connection
  was made to, so the containers of one host, which reach each other by name,
  are not affected.
- **To see the rules:** `iptables -S DOCKER-USER`.
- **They do not survive a reboot.** Save them the way your distribution does,
  for example `netfilter-persistent save` on Debian and Ubuntu with
  `iptables-persistent` installed, or run the lines from a unit that starts
  after Docker. Check with `iptables -S DOCKER-USER` after a reboot and after
  a Docker upgrade.
- **IPv4 only,** as `MAIA_INTERNAL_ADDRESS` is. If you switched Docker to its
  newer nftables firewall backend, its documentation has a page on replacing
  `DOCKER-USER` with a table of your own.
- **Or filter in front of the host,** on your router or your provider's
  firewall, if you have one there.

Outgoing, the containers need: DNS; HTTP and HTTPS, for virus signatures and
rule updates; your mail server's ports for delivery, IMAP logins and Maia's own
mail; and for the bulk-mail networks TCP 2703 (Razor), UDP 24441 (Pyzor) and,
if you built it in, UDP 6277 (DCC).

### Backups

Two things hold everything that is yours:

| What | Where | How |
|---|---|---|
| The database: accounts, policies, the quarantine, Bayes, statistics | the `maia-database` container's volume | a dump, below |
| Your answers and the database password (`.env`), your own files, your certificates, the key of mail stored encrypted | `/opt/maia` | copy the folder, and keep the copy as private as the original |

On an installation from before `.env` was kept in `/opt/maia`, it is a file in
the checkout, and a third thing to copy;
[Your own files](#your-own-files) has how to move it.

```sh
docker compose exec -T maia-database mariadb-dump --single-transaction maia | gzip > maia-$(date +%F).sql.gz
```

The quarantine is in the database, so a dump can be large. (A database on a
server of your own is backed up there, like the others you have.) To put a dump
back into a running `maia-database`:

```sh
gunzip -c maia-2026-12-05.sql.gz | docker compose exec -T maia-database mariadb maia
```

That replaces every table the dump holds. On a new host: put `/opt/maia`
back, check out this repository and run `./maia-setup`, which finds your
`.env` there and offers your answers again. Answer No to starting, start the
database alone with `docker compose up -d maia-database`, load the dump, then
`docker compose up -d` for the rest.

Not worth backing up: virus signatures and SpamAssassin's rule updates, which
are downloaded again, and the mail queue, which holds mail only while it
passes through.

### Optional: a certificate for the mail server

This one is optional, and many mail servers do without. Without a certificate
`maia-mx` does not offer STARTTLS, and mail arrives all the same, unencrypted
on its way here. Nearly every sender delivers either way. The exception is
the few with a policy of their own that demands encryption, some banks and
healthcare senders among them, who hold their mail back.

`maia-mx` never makes up a certificate of its own for mail, because some
sending servers refuse those.

If you want it, put a certificate for the name your MX record points to, and
its private key, into `/opt/maia/tls` as `fullchain.pem` and `privkey.pem`,
then restart the mail server:

```sh
docker compose restart maia-mx
```

- **Real files, not links.** Let's Encrypt's `live` folder holds links, which
  lead nowhere inside the container. Copy the files (`cp -L` follows links).
- **After every renewal** the files have to be copied and `maia-mx` restarted
  again. Mail in the queue is kept across a restart.

How the certificate gets there is yours to arrange. One way, where another
host of yours already obtains it: a small script on the Maia host, run from
cron, that fetches both files and restarts the mail server only when the
certificate changed.

```sh
#!/bin/sh
# /usr/local/sbin/maia-mx-certificate
set -e
from=certs.example.com:/etc/letsencrypt/live/mx.example.com
to=/opt/maia/tls
new=$(mktemp -d)
trap 'rm -rf "$new"' EXIT
scp -q "$from/fullchain.pem" "$from/privkey.pem" "$new/"
if ! cmp -s "$new/fullchain.pem" "$to/fullchain.pem"; then
    install -m 0644 "$new/fullchain.pem" "$to/fullchain.pem"
    install -m 0600 "$new/privkey.pem" "$to/privkey.pem"
    cd /root/maiamailguard-docker && docker compose restart maia-mx    # your checkout
fi
```

```
# /etc/cron.d/maia-mx-certificate
17 3 * * * root /usr/local/sbin/maia-mx-certificate
```

`scp` copies what a link points to, so Let's Encrypt's `live` folder is fine as
the source. The web interface needs no certificate from you: your reverse
proxy holds that one.

### Opening it to your people

Once the web interface answers at its public address with a real certificate,
it is ready for the people whose mail it filters.

Everyone logs in at that address with their own e-mail address and mailbox
password. Maia makes their account at that first login, and from then on
their quarantine is their own. What was quarantined for them before that is
kept under the domain: **Admin**, **Domains**, click the domain.

Links in the mail Maia sends them, digests and reminders, lead to the public
address as well.

## 3. Customizing

Settings go into `.env`: every line of it is also handed to the containers.
Files of your own go into `/opt/maia`. Neither is touched by an update.

- **Setup:** [The setup tool](#the-setup-tool) ·
  [Your own files](#your-own-files)
- **Mail:**
  [More domains, and where a domain's mail goes](#more-domains-and-where-a-domains-mail-goes) ·
  [Filtering from the first message](#filtering-from-the-first-message) ·
  [Message size](#message-size) ·
  [DNS resolvers for the blocklists](#dns-resolvers-for-the-blocklists) ·
  [Blocklists at the SMTP door](#blocklists-at-the-smtp-door) ·
  [A Bayes database for each account](#a-bayes-database-for-each-account) ·
  [Storing mail encrypted](#storing-mail-encrypted) ·
  [Outgoing mail](#outgoing-mail)
- **Web interface:**
  [The web interface on port 6141](#the-web-interface-on-port-6141) ·
  [Logging in, and the first administrator](#logging-in-and-the-first-administrator) ·
  [The names of the accounts](#the-names-of-the-accounts)
- **Layout:**
  [Running part of it, or on several hosts](#running-part-of-it-or-on-several-hosts) ·
  [Adding a host](#adding-a-host) ·
  [A database server of your own](#a-database-server-of-your-own)
- **From an earlier Maia:**
  [The settings of an earlier installation](#the-settings-of-an-earlier-installation) ·
  [An old database, copied into a new one](#an-old-database-copied-into-a-new-one) ·
  [Moving an existing Maia in](#moving-an-existing-maia-in) ·
  [A database of an older Maia](#a-database-of-an-older-maia)
- **The host:** [Docker on Linux](#docker-on-linux) · [On FreeBSD](#on-freebsd)
- **Building:** [Building](#building) · [The PEAR modules](#the-pear-modules) ·
  [DCC](#dcc) ·
  [Building from a fork or another commit](#building-from-a-fork-or-another-commit)

**Setup**

### The setup tool

[`maia-setup`](maia-setup) is a shell script that runs on the host itself,
with nothing but the standard tools every Linux has.

- **What it asks.** On a host with no Maia yet, first how it begins: a new
  Maia; importing an earlier Maia, before 1.0.6 (see
  [Coming from an earlier Maia](#coming-from-an-earlier-maia)); or joining this
  host to an existing Maia container deployment (see
  [Adding a host](#adding-a-host)). Then what runs on this host: everything,
  or everything but the database beside a database server you already have,
  or a choice of parts for one host of several. Then only what that layout
  needs. It makes up the database password itself.
- **Menus or plain text.** With `whiptail` installed (it is on Debian and
  Ubuntu) the questions come as menus; otherwise, or with `--plain`, as plain
  text, and the tool names the package that would bring the menus. On
  FreeBSD the menus are drawn by `bsddialog`, from the base system. Every
  answer is checked the way the containers check it at start.
- **A few screens.** In the menus, the answers that belong together come on
  one screen, filled in as far as they can be: Enter takes them all, and
  choosing a line brings its question, with what there is to know about it.
  What follows from an answer changes along, and *Back* leads to the screen
  before. As plain text, there is one question after the other.
- **Short answers.** The web interface is asked for as a host name
  (`mailcp.example.com`) and becomes `https://mailcp.example.com/maia`; an
  address of another shape can be typed out in full. The time zone is the
  host's own unless you pick another, in the menus from a list of regions and
  cities.
- **Run it again** to change an answer. Your current answers are offered, and
  the previous `.env` is kept beside the new one as a backup. What you wrote
  into `.env` yourself stays: settings, Compose files and profiles of your
  own, and notes. A setting that nothing on the host reads any more, because
  its part now runs elsewhere, is left out, and the tool says which.
- **Without questions.** Every answer is a setting from this README and can be
  given on the command line; `--yes` then asks nothing, and names what is
  still missing:

  ```sh
  ./maia-setup --yes --up MAIA_MX_HOSTNAME=mx.example.com \
      MAIA_BASE_URL=https://mailcp.example.com/maia
  ```

- **What it changes.** `.env`, the folders under `/opt/maia`, and, if you say
  yes at the end or give `--up`, it runs `docker compose up -d --build`.
  `--print` shows the `.env` it would write and changes nothing. Run as
  root, it also offers to prepare the host: Docker on Linux (see
  [Docker on Linux](#docker-on-linux)), Podman on FreeBSD (see
  [On FreeBSD](#on-freebsd)).
- **An earlier installation's configuration.** `maia-export`, run on each old
  host, packs it into one file; `--import FILE...` reads these, offers what
  they say as the answers, and puts the settings the site changed into your
  own files. `--import-db` then copies what its database holds into a new one.
  Nothing is done to the old installation. See
  [The settings of an earlier installation](#the-settings-of-an-earlier-installation).
- **Hosts that share their settings.** `--share`, on the host that runs
  `maia-cron`, publishes them in the database, encrypted; `--join`, on a new
  host, takes them from there, and `--sync` later takes what changed.
  `--share --to FILE` and `--join --from-file FILE` do the same through a
  file. See [Adding a host](#adding-a-host).
- **A database on another server.** It asks whether Maia already uses it,
  which decides the next steps it prints. One in use is looked at before
  the start, and an upgrade of its layout or a move of SpamAssassin's data
  to one name may be offered; see
  [Moving an existing Maia in](#moving-an-existing-maia-in).
- **Where `.env` goes.** Into `/opt/maia`, with a link to it in the checkout;
  see [Your own files](#your-own-files). The file holds the database
  password, so it is written for its owner only. If the tool finds one that
  other accounts on the host can read, it closes it and says so.
- **A check at the end.** After it has started the containers, it offers to
  wait until they are ready and to look everything over:

  ```sh
  ./maia-setup --check --mail=you@example.com
  ```

  Run that again after every change of the configuration and after every
  upgrade, once the containers have had a minute to start. It changes
  nothing. With `--mail` it sends three messages through the mail server and
  follows them: a clean one, and samples of spam and of a virus.
- **Help.** `./maia-setup --help` has the commands on one screen, and
  `./maia-setup --help TOPIC` the details of one of them.

**Without the tool:** copy `.env.example` to `.env`, edit it, and start. Docker
Compose does nothing, not even build, before `.env` exists.

```sh
install -m 600 .env.example .env
docker compose up -d --build
```

`install -m 600` and not `cp`, because the file will hold the database
password. Put a password of your own in `MAIA_DB_PASSWORD` before you start:
the containers refuse the example's `change-this-password`. One way to make
one is `tr -dc 'A-Za-z0-9' </dev/urandom | head -c 32; echo`.

### Your own files

Settings go into `.env`: every line of it is also handed to the containers, so
any setting in this README can go there.

Files go into one folder on the host, `/opt/maia`, and `.env` is kept there
too. Each container is given its own part of the folder:

```
/opt/maia/
├── .env                     your answers and the database password
├── templates/               maia-web and maia-cron
│   ├── digest.tpl             the quarantine digest mail: headers and HTML part
│   ├── digest-text.tpl        its plain-text part
│   ├── reminder.tpl           the reminder mail
│   └── newuser.tpl            the mail a new account receives
├── spamassassin/            maia-scan and maia-cron
│   ├── local.cf               SpamAssassin settings of your own, with examples
│   ├── *.cf, *.pre, *.pm      rule sets and plugins of your own, if you have any
│   └── channel.d/             SpamAssassin update channels besides its own;
│       └── KAM_channel.conf.example   KAM's, switched off
├── keys/                    maia-scan, maia-cron and maia-web, read-only
│   └── blowfish.key           the key for mail stored encrypted, if you want that
├── web/                     maia-web
│   ├── config.local.php       Maia settings that have no line in .env (LDAP, ...)
│   ├── php.ini                PHP settings
│   ├── fullchain.pem          a certificate of your own for port 6141, if you
│   ├── privkey.pem            want one there
│   └── self-signed.pem, .key  the certificate maia-web signs itself otherwise
├── cron/                    maia-cron
│   ├── maia.local.conf        settings for the maintenance scripts
│   └── crontab                when the maintenance scripts run
├── scan/                    maia-scan
│   └── maiad.local.conf       settings for the mail filter
├── mx/                      maia-mx
│   ├── main.local.cf          Postfix main.cf settings
│   └── master.local.cf        Postfix master.cf entries
├── tls/                     maia-mx
│   ├── fullchain.pem          certificate and key for STARTTLS: copy both
│   └── privkey.pem            here (real files, not links)
├── compose.dns.yaml         written by maia-setup, for MAIA_DNS_RESOLVERS
├── backups/                 of the database and of files, before maia-setup
│                              changes them
├── import/                  what maia-export packed on the old hosts, with
│                              passwords: delete it once the move is done
└── import-report.txt        what was taken from it, and what was left out
```

The last four are there only when `maia-setup` had reason to make them.

- **Filled at the first start.** Docker creates the folders, and each
  container puts into its own whatever file is missing. The templates and the
  schedule are the stock ones, ready to edit. Every other file is a starter
  that holds only comments and examples, and changes nothing until you edit
  it. `tls` stays empty until you put a certificate there, and `keys` until
  you make a key.
- **Never overwritten.** A file that is there is left as it is, by every
  start and by every later version of the images. To get a stock file back,
  delete yours and restart. The one exception is a mail template you never
  edited: when a later image brings a new one, it takes the old one's place,
  and the log says so.
- **Applied at the start of a container.** After changing a file, restart the
  containers named beside its folder, for example
  `docker compose restart maia-web maia-cron`. The log then names each file
  of yours that is in use.
- **Checked where a mistake would do harm.** A `config.local.php`, `php.ini`,
  `crontab`, `maia.local.conf`, `main.local.cf` or `master.local.cf` that
  cannot be read as what it is stops its container at the start, with a
  message that names the file. A setting in `main.local.cf` that Postfix does
  not know, misspelled as a rule, is named in the log.
- **On a host that runs only some of the containers**, only their folders
  appear.

`MAIA_DIR` in `.env` puts the folder somewhere else.

**Mail templates of your own.** One you edited stays when a later image brings
a new one, and the log says that yours differs. To see what is different, and
take over what you want:

```sh
docker compose exec maia-cron diff /usr/share/maia/templates/digest.tpl /etc/maia/templates/digest.tpl
```

**`.env` and its link.** Docker Compose looks for `.env` beside `compose.yaml`
and nowhere else. So the file is `/opt/maia/.env`, and `.env` in the checkout
is a link to it. Every `docker compose` command works as if the file were
there, and one folder holds everything that is yours.

- **No container sees it.** Each is given only its own subfolder.
- **For its owner only.** `maia-setup` writes it with mode 600, and closes one
  that other accounts on the host could read.
- **A new checkout on a host that was set up before:** run `./maia-setup`. It
  finds `/opt/maia/.env`, offers your answers again and makes the link.
- **An installation from before this** has `.env` as a file in the checkout,
  and it stays one. `maia-setup`, run with its questions, offers to move it.
  By hand:

  ```sh
  mv .env /opt/maia/.env
  ln -s /opt/maia/.env .env
  ```

- **If the link gets replaced by a file** (`sed -i` does that; editors as a
  rule write through the link), Docker Compose goes on reading the file in
  the checkout. `maia-setup` then finds two files that differ and asks which one
  to keep; the other becomes a backup.

A network shared with a reverse proxy is an addition to `compose.yaml`
itself; for that, copy
[`examples/compose.override.yaml`](examples/compose.override.yaml) next to it
and keep what you need.

**Mail**

### More domains, and where a domain's mail goes

`maia-mx` accepts mail only for domains that exist in Maia. The first start
added your mail domain (`MAIA_MAIL_DOMAIN`); every further one is added here.

1. Open **Admin**, then **Domains**.
2. Under **Add Domain**, enter the domain (`example.com`) and press
   **Add Domain**. From this moment the mail server accepts mail for it.
3. Click the new domain in the list. You are now acting as that domain.
4. Open **Settings** and go to the **Domain Transport** tab.
5. Enter where this domain's mail is to be delivered and press **Set SMTP
   Transport**. A working entry looks like this:

   ```
   smtp:[mail.example.com]:10025
   ```

   The square brackets mean "this host itself", without looking up its MX
   record. Without a port, 25 is used.

   `maia-mx` reads the Transport as Postfix's `TRANSPORT:NEXTHOP`. A value it
   cannot use, such as a host name by itself, leaves the domain's mail
   undeliverable, and its recipients are refused with "mail transport
   unavailable". An older Maia database can hold such values unnoticed, when
   its mail server had transport maps of its own. `maia-mx` checks every
   Transport when it starts and names any it cannot use in its log; to check
   again after a change:

   ```sh
   docker compose exec maia-mx maia-mx-transports
   ```

Steps 3 to 5 can be skipped for domains that all go to one server: a domain
without a Transport is delivered to `MAIA_DELIVER_HOST` and `MAIA_DELIVER_PORT`
from `.env`.

From the command line, `maiadbtool.pl` adds domains as the Domains page does:

```sh
docker compose exec maia-cron maia-cron-run maiadbtool.pl --add-domain example.org
```

A new domain starts with the default policy; see
[Filtering from the first message](#filtering-from-the-first-message).

### Filtering from the first message

Upstream's Maia starts with a default policy that lets everything through,
and with no domain. A database set up by these images starts differently, so
that a new installation filters without a visit to the settings:

| | Starting value |
|---|---|
| Virus scanning | on; viruses go to the quarantine |
| Spam filtering | on; spam goes to the quarantine |
| X-Spam headers added | from a score of 1 |
| Mail counts as spam, and is quarantined | from a score of 5 |
| Attachment type filtering | off |
| Bad header filtering | off |

- **Who gets them.** They are written to Maia's default policy. A domain
  starts as a copy of the default policy, and an account as a copy of its
  domain's policy; that is upstream's own rule. So your first domain, every
  domain you add, and everyone in them start with these values.
- **To change them** for one domain: **Admin**, **Domains**, click the domain,
  then **Settings** and its **Thresholds** tab. For every domain added from
  now on: the same for **System Default** in that list. For one account: its
  own **Settings**. A change to a domain or to the system default does not
  reach the domains and accounts that exist already.
- **Only once.** All this happens when the schema is loaded into an empty
  database. A database that exists already is not touched, by this or by any
  later update.
- **To start as upstream does,** with no domain and nothing filtered until you
  say so, put `MAIA_START_FILTERING=0` into `.env` before the first start.

### Message size

Three limits decide the largest message Maia takes, and they should agree:

- **The mail server**, `maia-mx`: `MAIA_MESSAGE_SIZE_LIMIT` in `.env`,
  `25M` unless set. It refuses a larger message at the door.
- **maiad**: "Mail size limit" in Maia's System Configuration
  (`maia_config.size_limit`), 25 MB in a new database. A database from an
  earlier installation keeps its own value. "Oversized items should be...",
  on the same page, says what becomes of a larger message: bounced, or passed
  on unscanned.
- **MariaDB or MySQL**: maiad keeps a quarantined message whole, in one row,
  and takes none larger than the server's `max_allowed_packet` less 1024
  bytes. `maia-database` has it at 64 MB (`MAIA_DB_MAX_PACKET`); MariaDB's
  own default is 16 MB. On a server of your own, set it under `[mysqld]`:

  ```ini
  [mysqld]
  max_allowed_packet = 64M
  ```

  PostgreSQL has no such limit.

On a database Maia uses already, `maia-setup` compares them before it starts
Maia: a mail server whose limit was left at its default takes what maiad
takes, one you set is kept with the difference named, and a
`max_allowed_packet` below maiad's limit is named in the next steps (see
[Moving an existing Maia in](#moving-an-existing-maia-in)). Maia's own check
says the same about the database server:

```sh
docker compose exec -u maia maia-scan /var/lib/maia/scripts/configtest.pl
```

Its Message size limit row says OK, or what to set. While maiad scans a large
message, its process takes many times the message's size in memory, some
225 MB for 16 MB; count that in `MAIA_SCAN_MEMORY` before raising the limits.

### DNS resolvers for the blocklists

The mail filter's SpamAssassin, and the mail server when `MAIA_MX_RBLS` is
set, look things up in DNS blocklists such as Spamhaus and URIBL. Those
refuse questions that come through the big public resolvers (Google,
Cloudflare, Quad9 and the like). SpamAssassin's tests then quietly add
nothing, and at the SMTP door a list blocks nothing.

Left alone, the containers ask Docker's resolver, which asks whatever the host
uses. That is fine when the host uses a resolver of your own, but not when it
uses the provider's or a public one. `MAIA_DNS_RESOLVERS` names resolvers
that the filter and the mail server ask instead, whatever the host uses:

```
MAIA_DNS_RESOLVERS=192.0.2.53 192.0.2.54
```

- **`maia-setup` asks for it** on a host that runs the filter or the mail
  server. It shows what the host uses now, and says so when that is a public
  resolver.
- **How it is used:**
  - `maia-setup` writes `compose.dns.yaml` into your folder, with a `dns:`
    list for `maia-scan` and `maia-mx`, and adds the file to `COMPOSE_FILE`.
    Docker's resolver then sends every name outside Maia's own network to
    these resolvers and leaves the host's out.
  - The filter's SpamAssassin also asks them itself, without going through
    Docker (its `dns_server` setting).
  - Maia's container names, `maia-database` among them, still resolve as
    before.
- **Change it in `.env` and run `./maia-setup` again,** which rewrites
  `compose.dns.yaml`, or takes it out when the setting is empty. Then
  `docker compose up -d`. Without `maia-setup`, write such a file yourself:

  ```yaml
  services:
    maia-scan:
      dns: ["192.0.2.53"]
    maia-mx:
      dns: ["192.0.2.53"]
  ```
- **A resolver on the Docker host itself** that listens on `127.0.0.1` only
  works when the setting is left empty; Docker then forwards to it. It cannot
  be named here, because inside a container `127.0.0.1` is the container. To
  name it, have it listen on an address the containers can reach, such as the
  host's own address, and let the containers' network (`10.25.25.0/24`, or
  `MAIA_NETWORK_SUBNET`) ask it.
- **On FreeBSD** there is no `compose.dns.yaml`: under Podman, a container
  given `dns:` no longer finds the others by name. The containers read
  `MAIA_DNS_RESOLVERS` from `.env` instead:
  - the filter's SpamAssassin asks them itself, as on Linux;
  - `maia-mx` runs dnsmasq of its own on `127.0.0.1`, which asks Podman for
    the other containers' names and your resolvers for everything else. Its
    log says so at the start (`maia: DNS:`).

  After changing the setting, `podman compose up -d` is enough.
- **The filter checks at its start.** It asks the test entries of Spamhaus
  and URIBL through the resolvers it uses and says in its log whether they
  answer as they should. If a resolver does not answer, or a list refuses it,
  the log says which one. That goes for an empty setting too:
  `docker compose logs maia-scan | grep 'maia: DNS'`.

### Blocklists at the SMTP door

`MAIA_MX_RBLS` names DNS blocklists for Postfix to ask about every server that
connects to port 25:

```
MAIA_MX_RBLS=zen.spamhaus.org bl.spamcop.net
```

- **This is the front door, not the filter.** A server that is listed is
  refused before it can hand over a message. Nothing reaches the filter,
  nothing is scored, and nothing goes to the quarantine, so nobody can rescue
  such a message either: the sender gets it back from their own server.
  SpamAssassin, inside the filter, asks blocklists of its own and only adds
  to a message's score; that is separate and needs no setting here.
- **It saves the filter work,** which is the reason to use it on a busy
  server. Each list becomes a `reject_rbl_client` in Postfix's
  `smtpd_client_restrictions`, in the order given.
- **It needs a DNS resolver of your own.** Most blocklists refuse questions
  that come through the big public resolvers. Name yours first, in
  [`MAIA_DNS_RESOLVERS`](#dns-resolvers-for-the-blocklists).
- **Which answers count.** A list answers with an address such as
  `127.0.0.2`, and Postfix takes any answer for "listed" unless told which
  ones count. Some lists also answer with error codes: Spamhaus says
  `127.255.255.254` to a public resolver, and taken for a listing that would
  refuse every server and all mail. To name the answers that count, in
  Postfix's own notation:

  ```
  MAIA_MX_RBLS=zen.spamhaus.org=127.0.0.[2..11] dnsbl.example.org=127.0.0.2
  ```

  For Spamhaus's lists (`zen`, `sbl`, `xbl`, `pbl`, `sbl-xbl` under
  `spamhaus.org`) that is done for you when you give the name alone: they
  are asked with `=127.0.0.[2..11]`, so a wrong resolver means the list
  blocks nothing, not everything. At its start `maia-mx` also asks such a
  list about its test address, and says so in the log if the answer is an
  error code. Other lists are asked exactly as you write them; their own
  pages say which answers they give.
- **Read each list's terms.** Some are free only below a certain volume of
  mail.

Unset, as `maia-setup` leaves it for a new Maia, no blocklist is asked at the
door.

### A Bayes database for each account

Bayes learns which words and phrases mark a site's spam. Out of the box there
is one Bayes database for the whole site. With

```
MAIA_PER_USER_BAYES=1
```

each account also builds one of its own, so the filter learns what one person
considers spam, not only what the site as a whole does.

- **The site-wide database is used until an account's own has learned
  enough:** 200 legitimate and 200 spam messages, SpamAssassin's own
  minimums. From then on that account's mail is scored with its own
  database. The filter's log names the database used for each recipient.
- **Both keep learning.** What SpamAssassin learns from a message by itself,
  and what a user confirms as spam or rescues as legitimate, is taught to the
  site-wide database and to that account's own.
- **Users can see how far theirs has got.** Their statistics page has a line
  "Personal spam filter: learning", with the counts so far, or "active".
  Administrators see it on each account's page.
- **Looked after with the rest.** The nightly Bayes expiry covers every
  account's database. Deleting an account deletes its database. Merging one
  account into another moves the database over, if the other account has
  none of its own yet; otherwise it is discarded.
- **What it costs.** A message for several accounts is scanned once for each
  Bayes database it is scored with, instead of once. Each account's database
  can grow as large as the site-wide one; all of them are kept in the Maia
  database.
- **It needs Bayes kept in the database,** as it is by default. With
  `MAIA_BAYES_SQL=0` the setting is ignored, and the log says so.
- **Every host the same.** On [several hosts](#running-part-of-it-or-on-several-hosts),
  set it alike in each host's `.env`: the filter scores with it, `maia-cron`
  teaches with it, and the web interface shows the statistics line with it.
- **Switching it off** later leaves the accounts' databases in place, unused;
  switched on again, they carry on where they stopped.
- If you changed SpamAssassin's `bayes_min_ham_num` or `bayes_min_spam_num`
  in your own `local.cf`, put the same numbers in
  `/opt/maia/web/config.local.php` as `$bayes_min_ham_num` and
  `$bayes_min_spam_num`, so the statistics page counts towards them.

### Storing mail encrypted

The filter can store the mail it keeps (the quarantine and the cache of
legitimate mail) encrypted, with a key that only Maia's containers hold.
Someone who gets hold of the database, or a backup of it, cannot read the mail
in it. Users notice nothing: the web interface decrypts what it shows and what
it releases.

Make a key, once, and keep it to root:

```
docker compose run --rm -T --no-deps --entrypoint /var/lib/maia/scripts/generate-key.pl \
    maia-cron >/opt/maia/keys/blowfish.key
chmod 600 /opt/maia/keys/blowfish.key
```

Then add to `.env`, and restart with `docker compose up -d`:

```
MAIA_KEY_FILE=/etc/maia/keys/blowfish.key
```

- **New mail only.** Mail stored before stays as it is, and the two are read
  side by side.
- **Keep a copy of the key somewhere safe.** Without it, nobody can read the
  mail stored with it, you included. A new key does not read mail stored with
  the old one.
- **Every host the same.** The filter encrypts with the key, `maia-cron`
  decrypts the mail users confirm to learn from it, and the web interface
  decrypts to show and release. On [several hosts](#running-part-of-it-or-on-several-hosts)
  put the same file in each host's `keys` folder and the same line in each
  `.env`. `maia-cron` points the web interface's key file setting (System
  Configuration) at the containers' copy of the key.
- **Checked at the start.** A key file a container cannot read stops it, and
  a file that is not a key `generate-key.pl` makes stops the filter and
  `maia-cron`, each with a message that says so. The web interface shows a
  notice in place of a message it cannot decrypt, and never releases one
  encrypted.
- **Switching it off** (removing the line) stores new mail as it is again.
  The web interface can then no longer show what was stored encrypted, so
  keep the key until that mail has left the quarantine and the cache.
- The key protects the database. Whoever can read the files on Maia's hosts
  can read the key as well.
- The web interface decrypts with PHP's mcrypt extension, which the image
  has.

### Outgoing mail

Maia sends two kinds of mail, by two different routes.

- **Mail Maia writes itself:** digests, reminders and the password mail for a
  new account. It goes through the mail server named by `MAIA_SMTP_HOST`,
  which is **required**: neither container starts without it. `maia-mx` is
  not used for this. It takes mail in from the Internet and sends nothing out
  on anyone's behalf.
- **Mail released from the quarantine.** When someone rescues a message, Maia
  delivers it again with its original sender. That is inbound mail finishing
  its journey, so it goes back to the inbound mail server, on the port that
  does not filter it a second time (10025). That port is the "Downstream SMTP
  server" in Maia's System Configuration; `MAIA_REINJECT_HOST` sets it when
  the database is first set up.

| Variable | Default | Meaning |
|---|---|---|
| `MAIA_SMTP_HOST` | (required) | Server for the mail Maia writes itself |
| `MAIA_SMTP_SECURITY` | `starttls` | `starttls`, `ssl` (TLS from the first byte) or `none` |
| `MAIA_SMTP_PORT` | `587`, `465` or `25` | Follows `MAIA_SMTP_SECURITY` |
| `MAIA_SMTP_USER` | | Login name; no login when unset |
| `MAIA_SMTP_PASSWORD` | | Or `MAIA_SMTP_PASSWORD_FILE` |
| `MAIA_SMTP_TLS_VERIFY` | `1` | `0` accepts any certificate |
| `MAIA_SMTP_CA_FILE` | | Certificate authority file, for a private one |
| `MAIA_SMTP_TLS_PEER_NAME` | | Name expected in the certificate, if not the host name |
| `MAIA_SMTP_HELO` | the container's host name | Name Maia introduces itself with (`localhost.localdomain` with a Maia source older than 1.0.6, or where the host name has no domain) |
| `MAIA_SMTP_TIMEOUT` | `30` | Seconds |

With `starttls`, mail is never sent unencrypted: if the server does not offer
STARTTLS, sending fails. The sender address is always the administrator's
e-mail address in System Configuration.

`maia-mail-check` exists in both containers. It shows where each kind of mail
goes, checks the settings, and with `--send` delivers a test message the same
way the real mail is sent:

```sh
docker compose exec maia-cron maia-mail-check --send you@example.com
docker compose exec maia-web  maia-mail-check --send you@example.com
docker compose exec maia-web  maia-mail-check --send-rescue you@example.com
```

**Web interface**

### The web interface on port 6141

`maia-web` serves the web interface over HTTPS by itself, and Docker Compose
publishes that as port 6141 of the host. It is there so that a new
installation can be looked at and set up at once, from another machine,
without a reverse proxy.

- **Open or closed.** `MAIA_WEB_HTTPS_LISTEN` in `.env` decides. Open, for
  every machine that can reach this host:

  ```
  MAIA_WEB_HTTPS_LISTEN=0.0.0.0:6141
  ```

  Closed, for this host only:

  ```
  MAIA_WEB_HTTPS_LISTEN=127.0.0.1:6141
  ```

  `maia-setup` and `.env.example` open it for a new installation. An `.env`
  without the line has it closed, so an installation from before this port
  existed gets nothing new facing the Internet by updating. After a change:
  `docker compose up -d`.
- **The certificate** is one the container signs itself, at its first start,
  and keeps in `/opt/maia/web` as `self-signed.pem` and `self-signed.key`. A
  browser warns about it, because nobody it trusts vouches for it; the
  connection is encrypted all the same. `docker compose logs maia-web | grep
  -A2 self-signed` shows its SHA-256 fingerprint, which is what the browser
  shows under the certificate's details, should you want to be sure it is
  yours. It lasts 825 days and is replaced 30 days before it runs out, at a
  start of the container.
- **A certificate of your own:** put `fullchain.pem` and `privkey.pem` (no
  passphrase) into `/opt/maia/web` and `docker compose restart maia-web`.
  Restart it again whenever the files are renewed. If the two do not belong
  together, the log says so and the self-signed one is used.
- **Links in Maia's mail** (digests, reminders) start with `MAIA_BASE_URL`,
  the public name you gave in the setup, without a port. They work once a
  reverse proxy answers at that name. To have them lead to port 6141 until
  then, set `MAIA_BASE_URL=https://your-server:6141/maia` in `.env`, and in
  the web interface under **Admin**, **System Configuration**, the field
  "Maia login URL for e-mail reminders".
- **Before real use,** put a reverse proxy with a real certificate in front
  and close this port; see
  [A reverse proxy, replacing temporary port 6141](#a-reverse-proxy-replacing-temporary-port-6141).

### Logging in, and the first administrator

`MAIA_AUTH_METHOD` says how Maia checks a login:

| Value | A login is checked |
|---|---|
| `imap` | with your mail server, over IMAP: people use their e-mail address and mailbox password. What `maia-setup` proposes and `.env.example` uses |
| `pop3` | with your mail server, over POP3 |
| `internal` | against passwords Maia keeps itself, and mails to each new account |
| others | LDAP, an SQL table: upstream's methods, set up in [`config.local.php`](#your-own-files) with the settings from upstream's `config.php.dist`. Microsoft Exchange Server: `imap` |

**The login name.** With `imap`, people type their full address, and
`MAIA_ADDRESS_REWRITING_TYPE` says what your mail server is asked for: `4` the
full address, `0` only the part before the @. Use `4` where your mail server
takes it. With `0`, one password is good for the same name in every domain
that Maia filters, and two people called `joe` have one account between them.

A database that an older Maia has used often has accounts named by the part
before the @. A login by the full address finds them all the same; `maia-setup`
offers to rename them: see
[The names of the accounts](#the-names-of-the-accounts), below. (Images that you
[build from another Maia source](#building-from-a-fork-or-another-commit) may
not have that yet: they refuse such a login with `4`, and `maia-setup` then
offers `0`.)

With `internal`, people log in with their account's name or its primary
address, whichever they type. The login page asks for a "Username:", or with
`MAIA_INTERNAL_LOGIN=email` for an "E-mail Address:", which fits accounts named
by their address.

With `imap` and `pop3`, anyone whose login the mail server accepts can log in,
and Maia creates their account at that first login. The first account to log
in at `login.php?super=register` becomes the administrator, as upstream
describes.

Over IMAP, the password goes to the mail server encrypted whenever the server
offers that: with `MAIA_IMAP_HOST=ssl://host` from the first byte, and with a
plain host name through STARTTLS, with the server's certificate checked. A
server that offers no STARTTLS gets the password as it is, as Maia has always
done with PEAR's Net_IMAP. That is meant for a mail server on the same host
or a network of your own. Where the connection crosses a network you do not
control, use `ssl://host`, or set `MAIA_IMAP_ALLOW_PLAINTEXT=0`, which
refuses to log in at a server without STARTTLS: someone in the path could
otherwise hide the server's offer of STARTTLS and read the password.

Where Maia keeps passwords of its own (`MAIA_AUTH_METHOD=internal`),
`maia-create-admin`, in the maia-web image, creates the first administrator
and prints the password once:

```sh
docker compose exec maia-web maia-create-admin you@example.com
```

`--path /hostedmail` picks the instance when there are several.

### The names of the accounts

An older Maia named its accounts by the part before the @: `joe` for
`joe@example.com`. There can be one `joe` only, so people of the same name in
two domains share it. Maia names the accounts that it makes itself by the full
address, and there they are two.

With `MAIA_ADDRESS_REWRITING_TYPE=4`, a login finds an account of either kind by
the address, so nothing has to be renamed. `maia-setup` offers to do it, for
order's sake, and offers installations that still go by `0` to change to `4`
with it. It asks on a host with the web interface and a database on another
server, once it has looked at the database and before anything starts, and
lists

- those that log in with **a different name** afterwards, not only a longer
  one: `bob`, whose address is `robert.jones@example.com`. Tell these people;
- those that **cannot be renamed** and need a person first: an account without
  an address of its own, or one whose address is the name of another account
  already.

The others get their primary address for a name. Nothing else of them changes:
their mail, settings, lists and Bayes data stay. `maia-setup` then sets
`MAIA_ADDRESS_REWRITING_TYPE=4`, and `MAIA_INTERNAL_LOGIN=email` where a path of
the web interface has passwords of Maia's own: whoever logs in there types the
full address from then on. With `--yes`, `--db-accounts rename` does it.

Before you change from `0` to `4`:

- **Your mail server has to take the full address** as the login name, and
  only for the domains whose people it knows. Try both, and enter the password
  of a mailbox when asked:

  ```sh
  curl -u 'joe@example.com' imaps://mail.example.com/      # lists the folders
  curl -u 'joe@nonsense.example' imaps://mail.example.com/ # has to fail
  ```

  If the second one works, that server ignores the domain, and one password
  is good for the same name in each of them with `4` as well.
- **Every other host** with the web interface or maia-cron on this database
  needs `MAIA_ADDRESS_REWRITING_TYPE=4` in its `.env` too, before anyone logs in
  there: with `0`, a login gives the account its short name again.
  `./maia-setup --check` warns of that.
- A `$address_rewriting_type` of your own in `config.local.php` or
  `maia.local.conf` has to go; `maia-setup` renames nothing while there is one.

By hand, with Maia's own database container too, set
`MAIA_ADDRESS_REWRITING_TYPE=4` in `.env` first, then:

```sh
docker compose run --rm --no-deps maia-cron maia-cron-run maiadbtool.pl --check-account-names
docker compose stop maia-web
docker compose run --rm --no-deps maia-cron maia-db-check --rename-accounts
docker compose up -d
```

**The way back.** The old names are kept in the database:
`docker compose run --rm --no-deps maia-cron maia-db-check --restore-accounts`
gives them back. Logins by the full address go on working. An account that got
yet another name since keeps that one.

**Layout**

### Running part of it, or on several hosts

`COMPOSE_PROFILES` in `.env` lists what runs on a host:

```
COMPOSE_PROFILES=database,mx,scan,web,cron
```

Remove names to run less there. What you leave out has to exist somewhere
else, and `.env` says where (`MAIA_DB_HOST`, `MAIA_SCAN_HOST`, ...).
`maia-setup` writes all of this from its first question, on each host in
turn. Common layouts:

| On the host | Layout |
|---|---|
| `mx,scan,web,cron` | Everything but the database, with a database server you already have |
| `database,web,cron` | One host of several: database, web interface, maintenance scripts |
| `mx,scan` | One host of several: a mail server and a filter. Use it on as many hosts as you have MX records |

Hosts reach each other through three ports that are otherwise not published.
[`compose.multihost.yaml`](compose.multihost.yaml) publishes them, on one
address of the host:

```
COMPOSE_FILE=compose.yaml:compose.multihost.yaml
MAIA_INTERNAL_ADDRESS=10.0.0.2          # this host's address for the other hosts
MAIA_TRUSTED_HOSTS=10.0.0.1 10.0.0.3    # the other Maia hosts
```

`maia-setup` writes these lines where the parts on a host call for them. For a
host that has all it needs itself, and is to be used by others as well, ask
for them:

```sh
./maia-setup MAIA_INTERNAL_ADDRESS=10.0.0.2 'MAIA_TRUSTED_HOSTS=10.0.0.1 10.0.0.3'
```

| Port | Service | Who connects |
|---|---|---|
| 3306 | `maia-database` | every other Maia container |
| 10024 | `maia-scan` | the mail servers |
| 10025 | `maia-mx` | the filters (filtered mail) and the web interface (mail released from quarantine) |

Rules for several hosts:

- **A network you run yourself between them.** None of these connections is
  encrypted. `MAIA_INTERNAL_ADDRESS` may be a host's public address; a
  private interface is not needed.
- **Ports 10024 and 10025 trust by address.** They accept the host's own
  containers and the hosts in `MAIA_TRUSTED_HOSTS`, and nobody else. Port
  10025 delivers whatever it is given, so list only Maia hosts. The database
  is not covered by that list; its password guards it. The setting matters
  only on a host that runs `maia-scan` or `maia-mx`, and `maia-setup` asks
  for it only there.
- **A firewall on top, limited to your server subnets,** is much preferred.
  Docker's published ports go around ufw;
  [Ports: public and internal](#ports-public-and-internal) has rules that
  work.
- **Containers on the same host use each other's names**, never the published
  ports.
- **Filtered mail goes back to the mail server it came from**, so any mail
  server can use any filter. `MAIA_SCAN_REINJECT_HOST` pins a filter to one
  mail server instead.
- **More than one filter for a mail server.** `MAIA_SCAN_HOST` can name
  several, in the order they are tried. When the first cannot take a message,
  because its container is stopped or its host is away, the next one does:

  ```
  MAIA_SCAN_HOST=maia-scan mx2.example.com mx3.example.com
  ```

  `maia-scan` is the one on the same host. The others let this host in
  (`MAIA_TRUSTED_HOSTS` there), and this host lets them in, as they hand the
  mail back to it (`MAIA_TRUSTED_HOSTS` here). A `maiad` that does not run in
  a container will do as well, if it uses the same database and its
  `@inet_acl` has this host in it. `./maia-setup --check` asks each of them.
  With none left, mail waits in the queue.
- **One `maia-cron`, one database.** Two `maia-cron` containers would send
  every digest twice. `maia-web` and `maia-mx` plus `maia-scan` can run on as
  many hosts as you like.

#### Adding a host

A Maia that runs already can take on more hosts: one more mail server and
filter for a second MX record, a filter for mail servers elsewhere, or a web
interface. A new host takes the settings and your own files from the others,
through Maia's database, so that it filters as they do. Or, without the
database, from a file (see [Through a file](#through-a-file) below).

**On the host that runs `maia-cron`,** switch it on once:

```sh
./maia-setup --share
```

- **A passphrase.** It makes one up (24 letters and digits, in groups of
  four), or takes one of yours of 12 characters or more. It shows it once,
  and keeps it for root only in `/opt/maia/keys/maia-share.conf`. Run again,
  `--share` keeps it or sets a new one.
- **What is shared:** `.env`'s settings, but not the database connection
  (each host is asked for it) nor what belongs to one host (its name and
  addresses, listening ports, the filter its mail server uses, memory and
  process count, `MAIA_DIR`); and your files in `/opt/maia`: `spamassassin/`,
  `templates/`, `scan/`, `web/`, `mx/`, and the key of mail stored encrypted
  (`MAIA_KEY_FILE`). Not `cron/` (one host runs `maia-cron`), nor the TLS
  certificate in `tls/`.
- **Where:** in the table `maia_docker_shared` of Maia's database, a row (and
  one for the list of hosts), encrypted under the passphrase (AES-256-GCM,
  with a key PBKDF2 makes from it). Maia itself never reads that table. A row
  changed by anyone without the passphrase does not open. Anyone with both the
  database and the passphrase can read it, the mail key with it.
- **Kept current by `maia-cron`,** which publishes what changed at its start
  and each night at 03:17. `--share` adds
  [`compose.share.yaml`](compose.share.yaml) to `COMPOSE_FILE`, which gives
  `maia-cron` the other parts' folders to read. Until `--share` has run,
  nothing is published and nothing changes.
- **A database account that may not make tables:** `--share` shows the
  `CREATE TABLE` and `GRANT` to run once as the database's administrator;
  `maia-share sql` in `maia-cron` prints them too.
- **Maia's own database container on that host:** the hosts that join reach
  it there, so `--share` asks for the host's address for the others
  (`MAIA_INTERNAL_ADDRESS`; with `--yes`, given as
  `MAIA_INTERNAL_ADDRESS=10.0.0.1`) and publishes the database's port 3306
  on it, with [`compose.multihost.yaml`](compose.multihost.yaml), and the
  filter's and mail server's ports where they run there too (those refuse
  all but `MAIA_TRUSTED_HOSTS`). It starts the containers again for that
  (not with `--no-up`). Let only your server subnets through to these ports
  in a firewall ([Ports: public and internal](#ports-public-and-internal)).
  Left empty, nothing is published, and `--share` says how to do it later.
- **The list of hosts** comes last: each host, what it is (shares, joined,
  shared before), its parts and address, and when it was last heard from.
  It is kept beside what is shared, under the same passphrase. A new
  passphrase keeps it.

**On the new host,** run `./maia-setup` and choose "Join this host to an
existing Maia container deployment", or `./maia-setup --join`:

- **What runs there:** a mail server and filter (the default), a filter, a
  mail server, a web interface, or a choice of these. Never the database or
  the maintenance scripts: those stay where they are.
- **The database:** its kind, server, name, account and password, as the
  other hosts reach it; and the **passphrase**. To fetch what is shared, it
  builds the image of the filter (or of `maia-cron`, for a host without a
  filter) and runs `maia-share` in it; a wrong passphrase is asked again.
  With nothing shared yet, it says to run `--share` first.
- **The answers** then start from what is shared, and the settings it does
  not ask about go into `.env` as they are. Only this host's own are new:
  its mail server's name, its address for the other hosts, and the like.
- **Nothing shared in the database?** Look again once `--share` has run, or
  read a file of `--share --to` instead ([Through a file](#through-a-file)).
- **Your files** for the parts that run there go into `/opt/maia`. A file of
  yours that is there already and differs stays; the shared one goes beside
  it, as `.shared`. The passphrase is kept in
  `/opt/maia/keys/maia-share.conf`, for root only.
- **The other hosts' addresses,** from the list of hosts, are offered as
  `MAIA_TRUSTED_HOSTS` (where a filter or mail server runs on the new host),
  and the new host goes into the list.
- **The next steps** name what the others need of the new host: the database
  server letting it in, its address in `MAIA_TRUSTED_HOSTS` on the other
  hosts (named) whose filter or mail server works with it, an MX record, and
  the mail server mail goes on to taking mail from it.

`--passphrase-file FILE` gives the passphrase without asking, for `--yes`:

```sh
./maia-setup --yes --join --passphrase-file /root/maia-passphrase \
    MAIA_DB_HOST=db.example.com MAIA_DB_PASSWORD=... \
    MAIA_MX_HOSTNAME=mx2.example.com MAIA_INTERNAL_ADDRESS=10.0.0.3
```

**Later, on a host that joined,** take what changed on the host that shares:

```sh
./maia-setup --sync
```

It fetches what is shared again, with the passphrase the host keeps, and
shows how it differs from this host: each setting (passwords not shown) and
each file (as `diff -u`; the mail key only by name), the files only this
host has (left as they are), and the list of hosts. Then take all of it,
choose one by one (the settings together, each file apart), or change
nothing. What it replaces goes first into
`/opt/maia/backups/sync-DATE/` (for root only), and the containers
concerned start again: `up -d` for settings, a restart of the filter, web
interface or mail server for their files. `--sync --print` only shows the
differences; `--sync --yes` takes all of it. When the passphrase no longer
opens it (a new one was set with `--share`), it asks for the new one and
keeps it (`--passphrase-file FILE` with `--yes`).

To stop sharing, remove `/opt/maia/keys/maia-share.conf` on the host that
runs `maia-cron`, and the rows (`DELETE FROM maia_docker_shared`) if you
like. `maia-share hosts` in a container there shows the list of hosts, and
`maia-share forget NAME` takes a host out of it.

##### Through a file

The same can go from host to host as a file instead, for a site that would
rather not keep it in the database, or whose database account may not make
the table. On the host that runs `maia-cron`:

```sh
./maia-setup --share --to /root/site.maia
```

It writes what `--share` would publish to that file (for root only), sealed
the same way, and changes nothing else: sharing through the database stays
as it was. With sharing on, it uses the passphrase kept; otherwise it makes
one up (or takes one of yours, or `--passphrase-file`), shows it, and does
not keep it. The file holds the mail key: keep it as you keep the key, and
delete it once the host has joined.

Copy the file to the new host, and there:

```sh
./maia-setup --join --from-file site.maia
```

It asks for the database and the passphrase as above, but reads what is
shared from the file. There is no list of hosts then. Later, a newer file
from `--share --to` is taken with `./maia-setup --sync --from-file FILE`.
Maia's own database container is reached by other hosts only once its port
is published, which `--share` does.

### A database server of your own

With the database on another server, `maia-setup` asks whether Maia already
uses it, as when you move an existing Maia into these containers or add a
host to one. The answer changes what it says comes next. **In use:** you log
in as before, and the administrators, domains and their filtering are as the
database has them. Check that `maia-mx` can use each domain's Transport (see
[More domains, and where a domain's mail goes](#more-domains-and-where-a-domains-mail-goes)).
**New:** prepare it with `maia-db-init` (below), then become the
administrator as in [First steps](#first-steps). Without questions,
`--database-in-use` and `--database-new` give the answer; with `--yes`
alone, the database is taken to be in use.

`maia-db-init`, in the maia-cron image, prepares a database on a server you
run yourself (MariaDB, MySQL or PostgreSQL). `maia-database` runs the same
tool on itself.

```sh
docker compose run --rm maia-cron maia-db-init
```

- It waits for the database server, up to `MAIA_DB_WAIT` seconds (default 120).
- **Empty database:** it loads upstream's schema, writes the starting values
  below, sets the default policy and adds your domain
  ([Filtering from the first message](#filtering-from-the-first-message)),
  and loads SpamAssassin's rule names.
- **Maia's tables are already there:** it changes nothing.
- **Only some of them are there:** it stops, says which are missing, and
  changes nothing.

Starting values are written only when the schema is loaded. They can be
changed later under System Configuration in the web interface.

| Variable | Meaning |
|---|---|
| `MAIA_ADMIN_EMAIL` | Address Maia sends its own mail from |
| `MAIA_BASE_URL` | The login page under it becomes the link in reminder and new-account mail |
| `MAIA_REINJECT_HOST`, `MAIA_REINJECT_PORT` | Your mail server's listener that accepts mail without filtering it again (port 10025 in upstream's Postfix setup; `maia-mx` in `compose.yaml`). Mail released from the quarantine is handed back through it |
| `MAIA_MAIL_DOMAIN` | Added as the first domain. Without it no domain is added |
| `MAIA_START_FILTERING` | `0` adds no domain and leaves upstream's default policy, which lets everything through |

#### The settings of an earlier installation

Two tools bring them over from a Maia installed without containers, from
1.0.2 on: `maia-export` packs them on the old host, and `maia-setup
--import` reads them on the new one. Neither changes anything on the old host.

`maia-export` is one file, beside `maia-setup`. Old hosts can rarely fetch it
from GitHub themselves, so copy it there, and run it on every old host or
jail that has a part of Maia:

```sh
scp maia-export root@old-host:
ssh -t root@old-host sh maia-export
scp 'root@old-host:maia-export-*.tar.gz' .
```

It is written for the shells and tools that hosts of about 2008 and later
have, and tested on Debian 5, 6 and 7. It looks at what runs, what starts at
boot, Postfix's settings, the web server's and the crontabs, says which parts
of Maia this host seems to have, with the reason for each, and asks whether
that is right. Then it packs what belongs to them:

| Part | What goes into the file |
| --- | --- |
| `scan`, the filter | `maiad.conf` (in Maia 1.0, `amavisd.conf`), SpamAssassin's folder |
| `mx`, the mail server | Postfix's `main.cf` and `master.cf`, what `postconf -n` says, and the maps and lists they name |
| `web`, the web interface | `config.php` |
| `cron`, the maintenance scripts | `maia.conf`, the mail templates, SpamAssassin's folder, and the lines of crontabs that run Maia's scripts, those switched off included |
| `database` | How the database server is reached, its version and size; a dump, if you ask for one |

With it goes the key of mail stored encrypted, if there is one. Passwords
for other mail servers (`smtp_sasl_password_maps`) and TLS keys are left out,
and named. The file holds the database's password, so it is written for root
only: keep it that way, and delete it once the new host is set up.

- `--show` says what it finds and writes nothing. `--yes` goes by what it
  finds without asking.
- `--parts scan,mx` says what the host has. `--maiad-conf FILE`,
  `--maia-conf FILE` and `--web DIR` name what is in an unusual place.
- `--dump` puts a dump of the database into the file, made with the old
  host's own `mysqldump` or `pg_dump`, without locking anything.
  `--no-dump` does not ask. On the host that has the database, it also says
  what would let the new host read from the server itself.

Then, on the new host, with the files of all the old ones, or the folder
they are in:

```sh
./maia-setup --import maia-export-*.tar.gz
```

Several old hosts can have the same part, such as three mail servers with a
filter each. Where their files differ, one host's count: `maia-setup` asks
which, and without questions (`--yes`) it is the one named first. What the
others have otherwise is listed at the end. The unpacked files stay in
`/opt/maia/import`, for root only, one folder for each host; delete them once
the move is done.

A folder with copies of `maiad.conf` (or `amavisd.conf`), `maia.conf`,
`config.php` and the key does as well, without `maia-export`; whatever of
these it has is enough. The files are read as text, on this host, before
anything else; nothing in them is run, and they are not changed.

- **Answers.** The database (any of the three files' ways of naming it, the
  PEAR DB string of Maia before 1.05 too), the mail domain and the mail
  server's name, the filter's process count, the web interface's address,
  how people log in and the IMAP server, the login name and the time zone
  become the answers offered, ahead of those of a current `.env`. The command
  line still comes first. A database the old host reached as `localhost` is
  offered under that host's name, from a file of `maia-export`'s, and asked
  for otherwise, as a mail server is; so are values left as Maia's templates
  had them, such as `yourdomain.tld`.
- **Lines for `.env`.** Settings of the old files that these images take
  from `.env` without asking are added to it, for the parts on this host:
  `MAIA_LOCAL_DOMAINS`, `MAIA_PER_USER_BAYES`, `MAIA_DEFAULT_LANGUAGE`,
  `MAIA_SESSION_TIMEOUT`, `MAIA_ROUTING_DOMAIN`, the POP3 server. With the
  key in the folder, it is copied to `/opt/maia/keys`, for root only, and
  `MAIA_KEY_FILE` names it (see [Storing mail encrypted](#storing-mail-encrypted)).
- **Your own files.** What the site changed from Maia's own values goes into
  your files for the parts on this host: `scan/maiad.local.conf`,
  `cron/maia.local.conf` and `web/config.local.php`, after the comments of
  the starter file, as the old file had it. A file of yours that already sets
  something is not changed: the old settings go beside it, as
  `maiad.local.conf.imported` and the like, to copy over by hand.
- **Left out,** each with its reason: values that are Maia's own, in any
  version's templates (`setup/maia-defaults.txt` lists them), so that the
  new version's defaults apply; what the images set themselves (the old
  host's paths and account, logging, the virus scanner, where `maiad`
  listened and sent mail on); settings the new `maiad` does not know, which
  would stop it, as `maiad.conf` runs under `use strict`; settings the new
  web interface does not read; and anything that is code rather than a
  setting, such as an `if`, or a `read_hash()` of a file on the old host.

At the end it shows what it took, from which file, and what it left out,
and keeps the list, line by line, as `/opt/maia/import-report.txt`.
Passwords are in neither. `--print` shows the `.env` and the settings for
your files that it would write, and the list, and writes nothing.

Run it on each new host with the same files: each takes what its parts
need, and the list names the settings meant for the others.

From a file of `maia-export`'s, more comes along:

- **The mail server.** Postfix's `main.cf` and `master.cf` are not copied:
  `maia-mx` writes current ones, for a server that takes mail from the
  Internet for Maia's domains. From the old ones come the answers that do the
  same: the server's name, where the mail goes, `MAIA_MESSAGE_SIZE_LIMIT`, and
  `MAIA_MX_RBLS`, without the blocklists that have closed since (some of those
  answer that every server is listed, and would refuse all mail). Settings
  that `maia-mx` can have too, such as `header_checks` or access lists, go to
  `/opt/maia/mx/main.local.cf.imported`, each switched off, with their maps in
  `/opt/maia/mx/imported`. The list says what became of the rest: networks and
  logins that sent mail out through the old host, for one, belong on your own
  mail server.
- **Domains and routes.** `maia-mx` reads the domains it takes mail for, and
  each one's route, from Maia's database, where the old Postfix had
  `relay_domains` and `transport_maps`. `maia-setup` compares the two when it
  starts Maia (`maia-db-check --domains`), and offers to add the domains Maia
  lacks and the routes that are missing or cannot be used. A route that works
  is never changed. A database in use is compared before the start, and with
  `--yes` only changed with `--db-domains add`; a new one gets them once it is
  up. By hand:

  ```sh
  docker compose exec -T maia-cron maia-db-check --domains - --write \
      </opt/maia/import/domains
  ```

- **The maintenance scripts.** Mail that people get stays as it was:
  reminders go out when they did, and reminders and digests only if the old
  host sent them. The upkeep runs at `maia-cron`'s own times. Where that makes
  a difference, it is in `/opt/maia/cron/crontab`.
- **Mail templates** that the site had changed go to `/opt/maia/templates` and
  are used. One that nobody had edited is left out, as the images have its
  current version. A digest made from an older one of Maia's, without what
  today's links need or without the guard against HTML in a message's subject,
  goes beside, as `digest.tpl.imported`.
- **SpamAssassin's files** are made ready by `maia-sa-clean` once the images
  are built (see
  [Files from an earlier installation](#files-from-an-earlier-installation)),
  and used if `/opt/maia/spamassassin` has nothing of yours yet.

A crontab or template of yours that is there already stays as it is, with the
old one beside it as `.imported`. With a database in use, what is in it is
looked at as described [below](#moving-an-existing-maia-in).

#### An old database, copied into a new one

An old Maia's database can stay in use where it is. To leave the old server
behind, have the parts here include the database, and copy what the old one
holds into it, once this Maia runs:

```sh
./maia-setup --import-db
```

It copies the accounts, addresses, domains, filter settings, lists,
statistics, the mail in quarantine, and what SpamAssassin has learned. The old
server can be MySQL 5.0 or later or PostgreSQL 8.1 or later, with the layout of
Maia 1.0.2a (schema version 9) or later, and is only read from. The new
database is the one that these containers use, of either kind: MySQL to
PostgreSQL and back works too. Rows are copied, not a dump loaded, as today's
`mariadb-dump` and `pg_dump` refuse servers that old.

- **How to reach it** comes from `maia-export`'s file. The menus offer it, and
  anything can be changed; with `--yes`, `MAIA_OLD_DB_HOST=...` and the like
  on the command line do. The old server has to let this host in:
  `maia-export`, run on the host that has it, says the exact lines for that,
  and `maia-setup` shows them again when it does not answer.
- **From a dump** that `maia-export --dump` put into the file, it works
  without the server.
- **Meanwhile** this host's containers are stopped, but for the database. The
  copy is one transaction: it is made completely, or this database stays as it
  was.
- **Kept from the new database:** where things are here (template files, the
  web interface's address, the mail server that rescued mail goes through, the
  key file), the languages and the themes, and today's SpamAssassin rules.
- **Then** what the copy holds is looked at like any database in use: the
  names SpamAssassin's data is filed under, the accounts' names, the largest
  message, and the old mail server's domains and routes. After that Maia
  starts.

What the old Maia does after the copy is not in it. So copy when this host is
about to take over: stop the old mail server, copy, and point the MX record
here. A copy made earlier, to try things out, can be made again then; it takes
the place of the first (`--replace` with `--yes`), after a backup in
`/opt/maia/backups`.

By hand, the tool is `maia-db-import` in `maia-cron`; its `--report` only looks:

```sh
docker compose run --rm --no-deps -T maia-cron maia-db-import --report \
    </opt/maia/import/old-host/database
```

#### Moving an existing Maia in

A database in use is looked at before anything starts, on a host that runs
the filter or `maia-cron`. When `maia-setup` builds and starts Maia, it
builds the images first, then runs `maia-db-check` in `maia-cron` (or
`maia-scan`), which reads the database and changes nothing. What it finds
can lead to a few questions:

- **An older layout:** upgrade it now, after a backup, or leave it; see
  [A database of an older Maia](#a-database-of-an-older-maia).
- **SpamAssassin's data under other names.** An earlier installation may
  have filed its Bayes data and sender reputation under another name than
  `maia`, these images' own: `vscan` on FreeBSD installations, for instance,
  or one name for each.
  - **Keep the names:** they go to `.env` as `MAIA_BAYES_USER` and
    `MAIA_TXREP_USER`, and the database is not changed.
  - **Move it to `maia`:** after a backup, everything under the other names
    is filed under `maia`, in one transaction; where two names hold the same
    token or sender, their counts are added. Do this only once every old
    filter is stopped or set to `maia`: one that still runs goes on filing
    under its old name. Run again later, `maia-setup` offers it again.
  - An account's own Bayes data (`maia-user-N`, see
    [A Bayes database for each account](#a-bayes-database-for-each-account))
    is never touched.
- **The names of the accounts,** where they are the part before the @, and the
  login name that goes with them; see
  [The names of the accounts](#the-names-of-the-accounts).
- **The largest message,** where this host runs the mail server: maiad's
  limit in the database against `MAIA_MESSAGE_SIZE_LIMIT`; see
  [Message size](#message-size).

Before a change, this host's containers are stopped, and the database is
written to `/opt/maia/backups`, compressed, for root only. If no backup can
be made from here (the image's `pg_dump` refuses a PostgreSQL server newer
than itself), it says why, and offers to go on with a backup of your own or
to leave the database as it is. With `--yes` nothing in the database changes
unless `--db-layout upgrade`, `--db-names migrate` or `--db-accounts rename`
says so;
`--db-own-backup` goes on where no backup can be made from here, and
`--no-db-check` skips the check. The next steps it prints then say how to
replace the old installation: stop its `maiad` and its cron jobs once
this host takes the mail, give `MAIA_KEY_FILE` the key of mail it stored
encrypted (`--import` does, when the key is in its folder), and bring its
SpamAssassin files over with `maia-sa-clean` (see
[Files from an earlier installation](#files-from-an-earlier-installation)).

The same by hand:

```sh
docker compose run --rm --no-deps maia-cron maia-db-check     # what is there
docker compose stop
docker compose run --rm --no-deps -v /opt/maia/backups:/backup \
    maia-cron maia-db-check --backup /backup
docker compose run --rm --no-deps maia-cron maia-db-check --migrate-names vscan --to maia
docker compose up -d
```

`--migrate-names` takes several names, separated by commas. Without
`--migrate-names`, keeping the old names is two lines in `.env`:
`MAIA_BAYES_USER=vscan`, and `MAIA_TXREP_USER=...` where the sender
reputation has a name of its own.

### A database of an older Maia

A database made from an older Maia schema, back to Maia 1.0.2a, PostgreSQL
or MySQL/MariaDB, can lack columns, keys and functions the current one has,
or keep the mail and the addresses as text where the current schema has
binary columns. There, mail with raw 8-bit text is garbled in the viewer and
when released, and mail stored encrypted cannot be read. That goes as well for
a database that the web upgrader of older Maia versions left part-way.
`maia-setup` offers the upgrade itself, after a backup, when it starts Maia
on such a database (see [Moving an existing Maia in](#moving-an-existing-maia-in)).
By hand, `maiadbtool.pl` tells you what upgrading it takes, and changes
nothing:

```sh
docker compose exec maia-cron maia-cron-run maiadbtool.pl --check-layout
```

It ends with 0 when the database has the current layout, 2 when it can be
upgraded, and 1 when something is in the way. It also upgrades the
database:

1. Make a backup of the database, and deal with any problems the check
   lists.
2. Stop what uses the database: `docker compose stop maia-scan maia-web
   maia-cron` on each host. A filter left running would go on storing mail
   the old way.
3. Upgrade:

   ```sh
   docker compose run --rm maia-cron maia-cron-run maiadbtool.pl --upgrade-layout
   ```

   On PostgreSQL it makes every change in one transaction: if anything
   fails, nothing is changed, and it says why. On MySQL and MariaDB each
   change is kept as it is made: if one fails, it stops there and says why,
   and once the cause is dealt with, running it again goes on from there.
4. Start them again: `docker compose start maia-cron maia-web maia-scan`.

Mail with raw 8-bit text stored before the upgrade reads back as it was
sent afterwards. Mail stored encrypted before it was cut short when it was
stored, and stays unreadable. `docs/database-layout.txt` in the Maia source
has the details.

**The host**

### Docker on Linux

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

### On FreeBSD

The same five images, built for FreeBSD 15.1 or 15.2 (amd64) from
`Containerfile.freebsd`: FreeBSD's own base image (`freebsd-notoolchain`)
and FreeBSD's packages, from the `latest` branch. Podman runs them, and
Docker Compose works through Podman's API: every `docker compose` command in
this README is `podman compose` there.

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
  `--no-cache` for the newest (see [Updating](#updating)).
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
  [DNS resolvers for the blocklists](#dns-resolvers-for-the-blocklists)).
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
- **DCC** is built as on Linux, with `MAIA_BUILD_DCC=1` (see [DCC](#dcc)),
  with FreeBSD's compiler image, which stays out of `maia-scan`.
- **Not yet:** arm64.

**Building**

### Building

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
| `CLAMAV_VERSION`, `CLAMAV_SHA256` | `1.5.5` and its checksum | Linux only: the ClamAV release built into `maia-scan`, and the SHA-256 of its source archive; see [ClamAV](ARCHITECTURE.md#clamav) |
| `MAIA_FREEBSD_PKG_MIRROR` | empty: `pkg.FreeBSD.org` | FreeBSD only: the package mirror, as a host name; see [On FreeBSD](#on-freebsd) |
| `MAIA_FREEBSD_RELEASE` | `15.1`; `maia-setup` sets the host's | FreeBSD only: the release the images are of, no newer than the host's; see [On FreeBSD](#on-freebsd) |
| `MAIA_BUILD_DCC` | `0` | `1` builds DCC into `maia-scan`; see [DCC](#dcc) |
| `MAIA_DCC_SOURCE` | its authors' site | Where DCC's source is downloaded from |
| `MAIA_CLAMAV_RAR` | `1` | `0` leaves ClamAV's RAR support out; see [RAR archives](ARCHITECTURE.md#rar-archives) |

With Docker Compose, those whose names begin with `MAIA_` are read from `.env`.

What a build of your own can change:

- **[DCC](#dcc)** can be built in. Published images, once there are any, will
  not have it.
- **Another Maia source:**
  [a fork or another commit](#building-from-a-fork-or-another-commit).
- **ClamAV's RAR support** can be left out with `MAIA_CLAMAV_RAR=0`; see
  [RAR archives](ARCHITECTURE.md#rar-archives).
- **SpamAssassin** on Linux is installed from its own release archive, at the
  release Maia's source names (`files/spamassassin.pin`; without one, this
  repository's copy, in `perl/spamassassin`), which the build fetches from
  Apache's servers. See [SpamAssassin](ARCHITECTURE.md#spamassassin).
- **ClamAV** on Linux is built from ClamAV's release source, at the release
  named in the `Dockerfile`; that build fetches a Rust compiler from
  `static.rust-lang.org`. See [ClamAV](ARCHITECTURE.md#clamav).
- **On FreeBSD, the package mirror** with `MAIA_FREEBSD_PKG_MIRROR`; see
  [On FreeBSD](#on-freebsd).

#### The PEAR modules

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
  [Logging in, and the first administrator](#logging-in-and-the-first-administrator).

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

#### DCC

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

#### Building from a fork or another commit

The images are built from Maia Mailguard at one pinned commit: for now the
`maiad-hardening` branch of the tognet fork, until its fixes are all in
einheit's repository. To build from another fork or commit, name both in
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

## 4. Reference

### Settings by container

Every setting is an environment variable. All images read the database
settings; the rest belong to the image named.

In `compose.yaml` the ones with a default there are noted; everything else
is read from `.env` as it is.

#### The host: Docker Compose and maia-setup

These say what runs on a host, where its ports are, and where its files are.

| Variable | Default | Meaning |
|---|---|---|
| `COMPOSE_PROFILES` | (required) | What runs on this host: any of `database`, `mx`, `scan`, `web` and `cron`, separated by commas; see [Running part of it, or on several hosts](#running-part-of-it-or-on-several-hosts) |
| `COMPOSE_FILE` | `compose.yaml`, and `compose.override.yaml` if there is one | The Compose files in use, separated by colons. Once it is set, a `compose.override.yaml` has to be named in it too |
| `MAIA_DIR` | `/opt/maia` | The folder for [your own files](#your-own-files) |
| `MAIA_MX_TLS_DIR` | `tls` in `MAIA_DIR` | The folder with the mail server's certificate |
| `MAIA_MX_LISTEN` | `0.0.0.0:25` | Where port 25 is published |
| `MAIA_WEB_LISTEN` | `127.0.0.1:8080` | Where the web interface's plain HTTP port is published |
| `MAIA_WEB_HTTPS_LISTEN` | `127.0.0.1:6141` (`0.0.0.0:6141` in `.env.example`) | Where its HTTPS port is published; see [The web interface on port 6141](#the-web-interface-on-port-6141) |
| `MAIA_INTERNAL_ADDRESS` | | This host's address for the other Maia hosts, for `compose.multihost.yaml` |
| `MAIA_TRUSTED_HOSTS` | | The addresses of the other Maia hosts, separated by spaces: they may use ports 10024 and 10025 |
| `MAIA_SCAN_REINJECT_HOST` | `*` | `maia-scan`'s `MAIA_REINJECT_HOST` (below) |
| `MAIA_NETWORK_SUBNET` | `10.25.25.0/24` | The containers' private network |

What a build takes from `.env` is under [Building](#building).

#### Database (maia-mx, maia-scan, maia-web, maia-cron)

| Variable | Default | Meaning |
|---|---|---|
| `MAIA_DB_TYPE` | `mysql` | `mysql` for MariaDB or MySQL, `pgsql` for PostgreSQL |
| `MAIA_DB_HOST` | (required; `maia-database` in `compose.yaml`) | Database server |
| `MAIA_DB_PORT` | `3306` or `5432` | |
| `MAIA_DB_NAME` | `maia` | |
| `MAIA_DB_USER` | `maia` | |
| `MAIA_DB_PASSWORD` | | Or `MAIA_DB_PASSWORD_FILE`, the path of a file holding it |
| `MAIA_DB_SSLMODE` | | PostgreSQL only: `require`, `verify-full`, ... |
| `MAIA_DB_WAIT` | `120` for `maia-db-init` | Seconds the database tools wait for the server to answer |
| `TZ` | `UTC` | Time zone |

#### maia-database

What it does at every start is described under
[The database: maia-database](ARCHITECTURE.md#the-database-maia-database).

| Variable | Default | Meaning |
|---|---|---|
| `MAIA_DB_PASSWORD` | (required) | Password of the Maia account; or `MAIA_DB_PASSWORD_FILE`. Changing it and restarting changes the account's password |
| `MAIA_DB_NAME`, `MAIA_DB_USER` | `maia`, `maia` | |
| `MAIA_DB_MAX_PACKET` | `64M` | MariaDB's `max_allowed_packet`: the largest message Maia can keep in quarantine |
| `MAIA_ADMIN_EMAIL`, `MAIA_BASE_URL`, `MAIA_REINJECT_HOST`, `MAIA_REINJECT_PORT` | | Starting values; see [A database server of your own](#a-database-server-of-your-own) |
| `MAIA_MAIL_DOMAIN` | | Added as the first domain when the database is set up |
| `MAIA_START_FILTERING` | `1` | `0`: a new database starts as upstream's does, with no domain and nothing filtered; see [Filtering from the first message](#filtering-from-the-first-message) |

- **Data** lives in the volume at `/var/lib/mysql`.
- **Administration.** There is no root password: MariaDB's root account works
  only from inside the container. `docker compose exec maia-database mariadb`
  opens a session. [Backups](#backups) has the command for a dump.
- **More settings** go into a file mounted into `/etc/mysql/mariadb.conf.d/`,
  or after the image name as `mariadbd` options.

#### maia-mx

Which mail it accepts, for whom, and where it sends it, is described under
[The mail server at the front: maia-mx](ARCHITECTURE.md#the-mail-server-at-the-front-maia-mx).

| Variable | Default | Meaning |
|---|---|---|
| `MAIA_MX_HOSTNAME` | | The name your MX record points to |
| `MAIA_MAIL_DOMAIN` | from the host name | The domain part of your e-mail addresses |
| `MAIA_DELIVER_HOST`, `MAIA_DELIVER_PORT` | none, `25` | The mail server that holds the mailboxes |
| `MAIA_MESSAGE_SIZE_LIMIT` | `25M` | Largest message accepted: bytes, or a number with `K`, `M` or `G`. Keep it at maiad's own limit, "Mail size limit" in Maia's System Configuration (25 MB in a new database); see [Message size](#message-size) |
| `MAIA_MX_RBLS` | | DNS blocklists Postfix asks about every connecting server, separated by spaces, each a name or `name=answers`; see [Blocklists at the SMTP door](#blocklists-at-the-smtp-door) |
| `MAIA_DNS_RESOLVERS` | | On Linux read by `maia-setup`, not by this image: it names these resolvers for the container in `compose.dns.yaml`. On FreeBSD the image asks them through dnsmasq of its own. See [DNS resolvers for the blocklists](#dns-resolvers-for-the-blocklists) |
| `MAIA_MX_VERIFY_RECIPIENTS` | `1` | `0` accepts every address in a known domain without asking |
| `MAIA_SCAN_HOST`, `MAIA_SCAN_PORT` | `maia-scan`, `10024` | The mail filter. Several names, separated by spaces, are tried in that order; the port is the same for all |
| `MAIA_SCAN_PROCESSES` | `8` | The filter's process count; Postfix hands it one message fewer at a time. The same number as on the filter's host |
| `MAIA_MX_TRUSTED` | (the private network and `MAIA_TRUSTED_HOSTS` in `compose.yaml`) | Addresses or networks that may use port 10025 |
| `MAIA_POSTMASTER` | `postmaster@` your domain | Where mail for postmaster at this host goes |
| `MAIA_MX_TLS_CERT`, `MAIA_MX_TLS_KEY` | `/etc/maia/tls/fullchain.pem`, `privkey.pem` | Certificate and key for STARTTLS; without them it is not offered |
| `MAIA_MX_INET_PROTOCOLS` | detected | `all`, `ipv4` or `ipv6` |

Files and volumes:

| Path in the container | Purpose |
|---|---|
| `/var/spool/postfix` | Volume: the mail queue |
| `/var/lib/postfix` | Volume: the recipient cache |
| `/etc/maia/tls/` | `fullchain.pem` and `privkey.pem`; `/opt/maia/tls` on the host unless `MAIA_MX_TLS_DIR` says otherwise. They must be real files: Let's Encrypt's `live` folder holds links that do not work inside the container |
| `/etc/maia/mx/main.local.cf` | Your own `main.cf` settings, applied last; `/opt/maia/mx` on the host |
| `/etc/maia/mx/master.local.cf` | Your own `master.cf` entries, appended |

Also:

- **IPv6.** Docker publishes port 25 on IPv4 by default. Published on IPv6
  without an IPv6 Docker network, every IPv6 client would appear to come from
  Docker's own address, which spoils the filter's sender checks.
- **Look inside:** `docker compose exec maia-mx postqueue -p` shows the queue,
  `docker compose exec maia-mx postconf -n` the configuration in use.
- **Without `maia-mx`:** a Postfix of your own can take its place. That is
  not something `maia-setup` offers;
  [`examples/own-postfix.md`](examples/own-postfix.md) has what such a
  Postfix needs.

#### maia-web

| Variable | Default | Meaning |
|---|---|---|
| `MAIA_URL_PATH` | `/maia` | URL path the interface is served at; `/` for the top level. Without one, `maia-setup` writes the path of `MAIA_BASE_URL` here, as a reverse proxy passes the path on unchanged |
| `MAIA_EXTRA_PATHS` | | More paths serving the same code, e.g. `/hostedmail` |
| `MAIA_AUTH_METHOD` | `internal` (`imap` in `.env.example`) | `internal`, `imap`, `pop3`, or another method upstream supports |
| `MAIA_ADDRESS_REWRITING_TYPE` | `0` (`4` in `.env.example`) | What is sent to the mail server as the login name for `joe@example.com`: `4` the full address, `0` only `joe`; upstream's `config.php.dist` has 1 to 3 and 5. `4` is the better one where your mail server takes it; see [The names of the accounts](#the-names-of-the-accounts) |
| `MAIA_INTERNAL_LOGIN` | `username` | What the login page asks for with `MAIA_AUTH_METHOD=internal`: `username` ("Username:") or `email` ("E-mail Address:"). Either is accepted, whatever it says |
| `MAIA_ROUTING_DOMAIN` | | Appended by address rewriting types 1 to 3 and 5 |
| `MAIA_IMAP_HOST`, `MAIA_IMAP_PORT` | | `ssl://host` for IMAPS, a plain host for STARTTLS |
| `MAIA_IMAP_TLS_VERIFY` | `1` | `0` accepts any certificate from the mail server. Otherwise it is checked, with its host name |
| `MAIA_IMAP_ALLOW_PLAINTEXT` | `1` | A mail server that offers no STARTTLS gets the password unencrypted. `0` refuses such a login, and sends no password |
| `MAIA_IMAP_CA_FILE`, `MAIA_IMAP_TLS_PEER_NAME`, `MAIA_IMAP_TIMEOUT` | | The CA to trust, the name expected in the certificate if it differs from the host, and how long to wait (30 seconds) |
| `MAIA_POP3_HOST`, `MAIA_POP3_PORT` | | `ssl://host` for POP3S |
| `MAIA_DEFAULT_LANGUAGE` | `en` | |
| `MAIA_SESSION_TIMEOUT` | upstream's | Minutes |
| `MAIA_ADMIN_TOOLS` | `0` | `1` makes `admin/configtest.php` reachable |
| `MAIA_PER_USER_BAYES` | `0` | `1` shows users how far their own Bayes database has learned; see [A Bayes database for each account](#a-bayes-database-for-each-account) |
| `MAIA_KEY_FILE` | | The key for mail stored encrypted, as a path in the container: `/etc/maia/keys/blowfish.key`; see [Storing mail encrypted](#storing-mail-encrypted) |
| `MAIA_SMTP_HOST` and the like | (required) | The mail server for the mail Maia writes itself; see [Outgoing mail](#outgoing-mail) |

**Several instances from one container.** A request under an extra path reads
`MAIA_INSTANCE_<NAME>_<SETTING>` first and falls back to `MAIA_<SETTING>`. For
example, IMAP logins at `/mail` and Maia's own passwords at `/hostedmail`,
against the same database:

```sh
MAIA_URL_PATH=/mail
MAIA_EXTRA_PATHS=/hostedmail
MAIA_AUTH_METHOD=imap
MAIA_IMAP_HOST=ssl://mail.example.com
MAIA_INSTANCE_HOSTEDMAIL_AUTH_METHOD=internal
```

Your own files (`/opt/maia/web` and `/opt/maia/templates` on the host):

| Path in the container | Purpose |
|---|---|
| `/etc/maia/web/config.local.php` | Maia settings applied last, for anything without a variable |
| `/etc/maia/web/php.ini` | PHP settings, read after the image's own |
| `/etc/maia/web/fullchain.pem`, `privkey.pem` | Your certificate for HTTPS on port 443, if you have one |
| `/etc/maia/web/self-signed.pem`, `self-signed.key` | The certificate the container signs itself when you have none |
| `/etc/maia/templates/` | `digest.tpl`, `digest-text.tpl`, `newuser.tpl`, `reminder.tpl` |
| `/etc/maia/keys/` | The key for mail stored encrypted (`MAIA_KEY_FILE`), read-only; `/opt/maia/keys` on the host, shared with the others |

The container listens on two ports: 80, plain HTTP, for a reverse proxy; and
443, HTTPS, which `compose.yaml` publishes as port 6141. See
[The web interface on port 6141](#the-web-interface-on-port-6141) and
[A reverse proxy, replacing temporary port 6141](#a-reverse-proxy-replacing-temporary-port-6141).

#### maia-cron

| Variable | Default | Meaning |
|---|---|---|
| `MAIA_BASE_URL` | | Public URL of the web interface without a trailing slash, used for links in digest mail |
| `MAIA_BAYES_SQL` | `1` | Keep SpamAssassin's Bayes data in the Maia database |
| `MAIA_BAYES_USER` | `maia` | Name the Bayes data and the sender reputation are filed under; every scanner must use the same one. See [Moving an existing Maia in](#moving-an-existing-maia-in) |
| `MAIA_TXREP_USER` | `MAIA_BAYES_USER`'s | Name the sender reputation is filed under, where an older installation keeps it under a name of its own |
| `MAIA_TXREP_SQL` | `1` | Keep SpamAssassin's sender reputation (TxRep) in the Maia database; `0` switches TxRep off |
| `MAIA_TXREP_EXPIRE_DAYS` | `120` | Senders not seen for this many days are removed from the reputation table, once a week; `0` for never |
| `MAIA_PER_USER_BAYES` | `0` | `1` teaches confirmed mail to each account's own Bayes database too; see [A Bayes database for each account](#a-bayes-database-for-each-account) |
| `MAIA_PQ_LOG_LEVEL` | `warn` | Log level of `process-quarantine.pl` |
| `MAIA_AUTH_METHOD`, `MAIA_ADDRESS_REWRITING_TYPE`, `MAIA_ROUTING_DOMAIN` | | Same values as maia-web's main instance |
| `MAIA_SMTP_HOST` and the like | (required) | The mail server for the mail Maia writes itself; see [Outgoing mail](#outgoing-mail) |
| `MAIA_KEY_FILE` | | The key for mail stored encrypted, as a path in the container: `/etc/maia/keys/blowfish.key`; see [Storing mail encrypted](#storing-mail-encrypted) |

Your own files (`/opt/maia/cron`, `/opt/maia/templates` and
`/opt/maia/spamassassin` on the host):

| Path in the container | Purpose |
|---|---|
| `/etc/maia/cron/maia.local.conf` | Perl settings appended to the generated `maia.conf` |
| `/etc/maia/cron/crontab` | The schedule in use; it starts as [`opt-maia/cron/crontab`](opt-maia/cron/crontab) |
| `/etc/maia/spamassassin/` | Your own SpamAssassin files: every `.cf`, `.pre` and `.pm`; see [SpamAssassin: your own rules](#spamassassin-your-own-rules) |
| `/etc/maia/templates/` | The mail templates |
| `/etc/maia/keys/` | The key for mail stored encrypted (`MAIA_KEY_FILE`), read-only; `/opt/maia/keys` on the host, shared with the others |

The schedule, and why expiry of Bayes and the sender reputation runs here, are
under [Chores on a schedule: maia-cron](ARCHITECTURE.md#chores-on-a-schedule-maia-cron).

Run one script by hand:

```sh
docker compose exec maia-cron maia-cron-run stats-snapshot.pl
```

#### maia-scan

| Variable | Default | Meaning |
|---|---|---|
| `MAIA_REINJECT_HOST` | `*` | Where filtered mail goes. `*`: back to the mail server it came from. A name or address: always to that server. (`MAIA_SCAN_REINJECT_HOST` in `compose.yaml`) |
| `MAIA_REINJECT_PORT` | `10025` | The port there that takes mail without filtering it again |
| `MAIA_SCAN_ALLOW` | (the private network and `MAIA_TRUSTED_HOSTS` in `compose.yaml`) | Addresses or networks that may hand mail to the filter, separated by spaces: your mail server(s). Everything else is refused |
| `MAIA_MAIL_DOMAIN` | | The domain part of your e-mail addresses |
| `MAIA_HOSTNAME` | container name + domain | Full host name the filter gives in mail headers |
| `MAIA_LOCAL_DOMAINS` | | Sets maiad's `@local_domains_acl`, e.g. `.example.com` |
| `MAIA_SCAN_PROCESSES` | `8` | Messages filtered at the same time (maiad's `$max_servers`) |
| `MAIA_SCAN_MEMORY` | `4G` (in `compose.yaml`) | The most memory the container may use, swap included; `0` for no ceiling |
| `MAIA_SCAN_TASK_MEMORY` | `1G` | The most memory one maiad process, with the unpackers it runs, may address; `0` for no limit, `512M` at least |
| `MAIA_SCAN_RESTART_AT` | a random minute between 02:00 and 05:00 | When maiad is started again each night, as `HH:MM`; `off` for never |
| `MAIA_SCAN_LOG_LEVEL` | `1` | 0 to 5 |
| `MAIA_SCAN_BIND` | `0.0.0.0` | Address inside the container to listen on |
| `MAIA_BAYES_SQL`, `MAIA_BAYES_USER`, `MAIA_TXREP_SQL`, `MAIA_TXREP_USER` | `1`, `maia`, `1`, `MAIA_BAYES_USER`'s | As for maia-cron; both must agree |
| `MAIA_PER_USER_BAYES` | `0` | `1` gives each account a Bayes database of its own; set it alike for maia-cron and maia-web. See [A Bayes database for each account](#a-bayes-database-for-each-account) |
| `MAIA_KEY_FILE` | | The key to store mail encrypted with, as a path in the container: `/etc/maia/keys/blowfish.key`; set it alike for maia-cron and maia-web. See [Storing mail encrypted](#storing-mail-encrypted) |
| `MAIA_SA_LINT` | `1` | After installing your own SpamAssassin files, ask SpamAssassin what it makes of them and log its complaints; `0` skips that |
| `MAIA_SA_LOCAL_TESTS_ONLY` | `0` | `1` switches off SpamAssassin's network tests, and the check of the DNS blocklists at the start |
| `MAIA_DNS_RESOLVERS` | | DNS resolvers SpamAssassin asks itself, by IP address, separated by spaces; empty: the container's own. On Linux `maia-setup` also names them for the whole container; see [DNS resolvers for the blocklists](#dns-resolvers-for-the-blocklists) |
| `MAIA_SA_UPDATE` | `1` | Fetch SpamAssassin rule updates at start and every `MAIA_SA_UPDATE_HOURS` (24): SpamAssassin's own channel and [those in `channel.d`](#update-channels-kam-and-others) |
| `MAIA_CLAMAV_UPDATE` | `1` | Run `freshclam`; `0` if signatures reach the volume another way |
| `MAIA_CLAMAV_CONCURRENT_RELOAD` | `0` | `1` lets `clamd` scan on while it loads new signatures, at the price of holding two copies in memory meanwhile |

Files and volumes:

| Path in the container | Purpose |
|---|---|
| `/var/lib/clamav` | Volume: virus signatures |
| `/var/lib/spamassassin` | Volume: SpamAssassin rule updates, SpamAssassin's own and your channels' |
| `/var/lib/maia/.razor` | Volume: the Razor identity |
| `/etc/maia/scan/maiad.local.conf` | Perl settings appended to the generated `maiad.conf`: banned-file rules, anything else upstream's `maiad.conf` can hold; `/opt/maia/scan` on the host |
| `/etc/maia/spamassassin/` | Your own SpamAssassin files; `/opt/maia/spamassassin` on the host, shared with `maia-cron`. Update channels in `channel.d`; see [Update channels: KAM and others](#update-channels-kam-and-others) |
| `/etc/maia/keys/` | The key for mail stored encrypted (`MAIA_KEY_FILE`), read-only; `/opt/maia/keys` on the host, shared with the others |

How the filter is fenced in and watched is described under
[The mail filter: maia-scan](ARCHITECTURE.md#the-mail-filter-maia-scan).

### Tests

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

`tests/db-import.sh` has the images copy old databases of both kinds and
layouts, made up by `tests/old-database.pl` with the awkward things that old
ones hold: every byte there is in a message, subjects in more than one
encoding, dates of zero, themes that are gone. Every row is looked at
afterwards. It also stops a copy half-way and refuses half a dump, after which
nothing may have changed.

`tests/docs.py` compares this README, ARCHITECTURE.md, `.env.example` and the
help texts with the code: every setting and option named in them exists, every
option has its place in `--help`, every setting has one in part 4 or
`.env.example`, and links and the sections that messages point to are there.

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

### Planned

- Published images. `maia-setup` and `compose.yaml` will then be delivered
  into `/opt/maia` by an image, so that no checkout of this repository is
  needed.
- Images for arm64.

### License

The files in this repository are under the GNU General Public License v3; see
[LICENSE](LICENSE). Maia Mailguard itself is fetched from upstream at build
time and carries its own license terms. The mail filter image also holds
ClamAV's RAR support, which is under the UnRAR license and not free software;
see [RAR archives](ARCHITECTURE.md#rar-archives).
