# maiamailguard-docker

[Maia Mailguard 1.05](https://github.com/einheit/maia_mailguard_1.05) in
containers: a mail server that filters spam and viruses in front of your own,
with a quarantine and a web interface where people look after their own mail.
The source is the actively maintained einheit fork.

**Status: work in progress.** The five images build from this repository and
pass its tests; nothing is published to a registry yet, and the mail server
and filter have not yet carried real mail.

## Why Maia

**For the people receiving mail**

- **Many signals, one score.** SpamAssassin, proven over decades, weighs
  every message against its rules, Bayes, each sender's track record at
  your site, DNS and URI blocklists, and the Razor and Pyzor networks, with
  DCC as an option. Your own rules drop straight in.
- **Control at every level.** Each user sets their own spam thresholds and
  decides what happens to their mail: tag it, quarantine it or discard it.
  Allow/block lists work per user, per domain and site-wide.
- **One login for all your addresses.** A mailbox and a dozen role aliases
  (sales@, billing@, abuse@) share one quarantine and one allow/block list,
  while each address keeps its own filtering settings.
- **Users train the filter.** Confirming a message as spam or rescuing it as
  legitimate trains the site-wide Bayes database, so everyone benefits.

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
   time.
2. **[How it is built, and what looks after itself](#2-how-it-is-built-and-what-looks-after-itself).**
   The five containers, and the safeguards and chores they take care of by
   themselves. Worth reading even after years with amavisd or Maia: much of
   it is not what a classic installation does.
3. **[Making it production-ready](#3-making-it-production-ready).** What to do
   before real mail depends on it.
4. **[Customizing](#4-customizing).** Every part can be changed, replaced or
   left out, and every setting is listed.

## 1. Quickest working example

Mail from the Internet arrives at this host, is filtered, and what passes goes
on to the mail server you already have. Spam and viruses wait in a quarantine
that each person can look through in the web interface.

### What you need

- **A Linux server** with Docker, its Compose plugin and `git`, and 4 GB of
  memory or more: the virus scanner alone holds about 1 GB.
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

`maia-setup` asks about fifteen short questions, most of them answered with
Enter, writes the answers to `.env`, and offers to build the images and start
the containers. The first start takes several minutes: the images are built,
the database sets itself up, and the mail filter downloads its virus
signatures. `docker compose ps` shows when all five containers are healthy.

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
3. **Point your domain's MX record** at this server. Mail now comes in here,
   and what passes the filter is delivered to your mail server.
4. **Tell your people.** Everyone logs in at the same address, without the
   `?super=register`, with their own e-mail address and mailbox password.
   Maia makes their account at that first login, and from then on their
   quarantine is their own. What was quarantined for them before that is kept
   under the domain: **Admin**, **Domains**, click the domain.

To watch mail arrive: `docker compose logs -f maia-mx maia-scan`.

### Before production

The example works. What is left before real mail depends on it, each with its
section further down:

- **A reverse proxy** with a real certificate in front of the web interface,
  and port 6141 closed again.
  [A reverse proxy, and closing port 6141](#a-reverse-proxy-and-closing-port-6141)
- **A port on your mail server that takes Maia's mail without filtering it
  again.**
  [The unfiltered port 10025 on your mail server](#the-unfiltered-port-10025-on-your-mail-server)
- **SpamAssassin as you like it.** Rule sets of your own are copied into one
  folder; Bayes and the sender reputation are kept in the database already.
  [SpamAssassin: your own rules](#spamassassin-your-own-rules)
- **Updates,** of this repository and of what the images are built from.
  [Updating](#updating)
- **A look at the logs and the health checks** now and then.
  [Logs and health](#logs-and-health)
- **Ports.** Which are public, which stay internal, and which come into play
  with several hosts. [Ports: public and internal](#ports-public-and-internal)
- **Backups** of the database, `.env` and `/opt/maia`. [Backups](#backups)
- **Optional: a certificate for the mail server,** so that sending servers can
  use STARTTLS. Mail arrives without it too.
  [Optional: a certificate for the mail server](#optional-a-certificate-for-the-mail-server)

How the pieces work together, and what they take care of without you, is the
next part.

## 2. How it is built, and what looks after itself

Five containers, each with one job, and a number of safeguards and chores that
a classic amavisd or Maia installation leaves to you. This part describes
them. Nothing in it has to be set up.

### The five containers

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

| Container | What it runs |
|---|---|
| `maia-mx` | The mail server your MX records point to: Postfix, which accepts mail for the domains added in Maia |
| `maia-scan` | The mail filter `maiad`, with ClamAV (`clamd`, `freshclam`) and SpamAssassin |
| `maia-database` | MariaDB 11.8, which loads Maia's schema into an empty volume by itself |
| `maia-web` | The web interface: Apache and PHP 8.6 |
| `maia-cron` | Maia's maintenance scripts on a schedule: quarantine expiry, statistics, Bayes learning, digest and reminder mail |

All five images are stages of one `Dockerfile` and share a base layer, Debian
13.

- **What stays yours:** the mail server that holds the mailboxes, a mail
  server Maia can send its own mail through (often the same one), and a DNS
  resolver.
- **Any of the five can be left out,** or put on a host of its own:
  `maia-database` if you run MariaDB, MySQL or PostgreSQL already, `maia-mx`
  if you have a Postfix of your own to put in front of the filter. See
  [Running part of it, or on several hosts](#running-part-of-it-or-on-several-hosts).
- **They talk to each other on a private network.** Only port 25 and the web
  interface are published on the host; see
  [Ports: public and internal](#ports-public-and-internal).
- **What is yours is kept apart from the images,** in one folder,
  `/opt/maia`: your answers (`.env`) and your files. Each container puts
  starter files into its own subfolder at its first start, never overwrites
  one that exists, and names in its log every file of yours it uses. An
  update touches none of it. See [Your own files](#your-own-files).

### The mail server at the front: maia-mx

Postfix, configured at every start from your settings. It keeps no list of
domains of its own: it looks them up in Maia's database.

- **Which domains.** The one the first setup added (`MAIA_MAIL_DOMAIN`), and
  every domain added on Maia's Domains page (or with
  `maia-cron-run maiadbtool.pl --add-domain example.com` in `maia-cron`), from
  the moment it is added. Only the exact name counts, not its subdomains.
- **Where they go.** To `MAIA_DELIVER_HOST`, unless the domain has a Transport
  of its own, such as `smtp:[mail.example.com]:10025`.
  [More domains, and where a domain's mail goes](#more-domains-and-where-a-domains-mail-goes)
  has the steps.
- **Which recipients.** Before accepting mail for an address, Postfix asks the
  final mail server whether it exists and remembers the answer (7 days for
  yes, 8 hours for no). Mail for an unknown address is refused during the
  SMTP session, so no bounce is ever sent for it.
- **Everything is filtered.** Mail from port 25 goes to `maia-scan` and comes
  back on port 10025. While the filter is away, mail waits in the queue.
- **Inbound only.** Port 25, for mail from the Internet to your domains: no
  submission port, no relaying for your users, and Maia's own digests and
  reminders do not go through it either (see [Outgoing mail](#outgoing-mail)).
- **STARTTLS only with a certificate of yours.** With `fullchain.pem` and
  `privkey.pem` in `/opt/maia/tls`, STARTTLS is offered to sending servers.
  Without them it is not offered, and mail arrives all the same. The server
  never makes up a certificate of its own for mail, because some senders
  refuse those. Mail it sends on is encrypted whenever the receiving server
  offers it. See
  [Optional: a certificate for the mail server](#optional-a-certificate-for-the-mail-server).

### The mail filter: maia-scan

`maiad`, the filter itself, with `clamd`, `freshclam` and SpamAssassin, in one
container.

- **What is filtered** is decided in Maia's database, per address. A database
  set up by these images starts with spam and viruses quarantined; see
  [Filtering from the first message](#filtering-from-the-first-message). A
  database from an earlier installation keeps the policies it has.
- **First start.** `freshclam` downloads a few hundred megabytes of
  signatures before `clamd` can start. The container reports healthy once
  `clamd` answers and `maiad` gets through the check described below.
- **Signatures and rules keep themselves current.** `freshclam` looks for new
  virus signatures twelve times a day, and SpamAssassin's rule updates are
  fetched at every start and every 24 hours.
- **Memory.** The filter is the container that holds ClamAV's signatures
  and unpacks whatever the Internet sends, so it is the one that is fenced
  in, three ways:
  - *The container has a ceiling*, `MAIA_SCAN_MEMORY`. At the ceiling the
    kernel stops a process inside this container, a maiad process before
    `clamd`, and the rest of the host is left alone.
  - *Each maiad process has a limit*, `MAIA_SCAN_TASK_MEMORY`. A message that
    blows up while being unpacked or scanned fails by itself; Postfix keeps it
    and tries again.
  - *`clamd` holds one copy of the signatures*, not two while it reloads after
    an update. Scans wait the few seconds a reload takes.
- **How many at once.** `maia-setup` proposes the ceiling as 70% of the host's
  memory, and `MAIA_SCAN_PROCESSES` from the ceiling: 1500M set aside for
  ClamAV and the filter at rest, then one process for every 300M, at least 2
  and at most 15. 4G gives 8. Fewer processes delay mail when much arrives
  together; they do not lose it.
- **Watching maiad.** maiad is started again every night, at a minute between
  02:00 and 05:00 that each container picks for itself, so that several
  filters do not all restart together. Besides that it is started again in
  place, with `clamd` left running:
  - when it fails three messages in a row. Its log is read as it passes: each
    `TROUBLE` line about a message counts, each `Passed` or `Blocked` sets the
    count back to zero. No time window is involved, so a quiet server is
    judged like a busy one;
  - when it does not answer three checks in a row. Once a minute a mail
    dialogue is started on port 10024 and carried as far as it goes without a
    message: greeting, `LHLO`, `MAIL FROM`, `RCPT TO`.

  If that restart does not help, it is not repeated for an hour, and the log
  says so. `docker ps` shows the filter as unhealthy while either is the
  case. Mail that was in flight is retried by Postfix.
- **When a part fails.** `clamd` is the only virus scanner; there is no slower
  fallback. If `clamd`, `freshclam` or `maiad` stops, the container exits and
  Docker's restart policy starts it again. Meanwhile the mail server keeps
  the mail in its queue.
- **Two of maiad's features are off for good**: its BerkeleyDB statistics
  database and the scan-result cache shared between its processes
  (`$enable_db`, `$enable_global_cache`). With them on, maiad misbehaves.
- **DNS.** SpamAssassin's blocklist tests are refused when asked through the
  big public resolvers. Give the container a resolver of your own (`dns:` in
  Compose, as in [`examples/compose.override.yaml`](examples/compose.override.yaml)),
  or set `MAIA_SA_LOCAL_TESTS_ONLY=1`.
- **SpamAssassin:** your own rule files, Bayes, sender reputation, Razor,
  Pyzor and DCC are described under
  [SpamAssassin: your own rules](#spamassassin-your-own-rules).

### The database: maia-database

MariaDB 11.8 from Debian 13, on the same base as the other images. At every
start, before it accepts connections from other containers, it:

1. creates a MariaDB data directory if the volume is empty;
2. makes sure the database and the account exist, with the password from
   `MAIA_DB_PASSWORD`;
3. runs `maia-db-init` on its own database, as described under
   [A database server of your own](#a-database-server-of-your-own).

It reports healthy once the schema is in place; in `compose.yaml` the other
containers wait for that. If the database holds only part of Maia's tables,
the container says which are missing and stops.

- **A new database filters from the first message:** it starts with a policy
  that quarantines spam and viruses, and with your mail domain. See
  [Filtering from the first message](#filtering-from-the-first-message).
- **A database that holds Maia's tables already is used as it is.** The one
  thing added, if it is missing, is the table for SpamAssassin's sender
  reputation.
- **There is no root password.** MariaDB's root account works only from inside
  the container.
- **SpamAssassin's rule names** are not loaded by this container; the mail
  filter puts them into the database each time it starts.

### Chores on a schedule: maia-cron

Maia's maintenance scripts, run by cron inside this container (times in the
container's `TZ`):

| When | Job | What it does |
|---|---|---|
| Every 10 minutes | `process-quarantine.pl --learn` | Teaches SpamAssassin from the mail people confirmed as spam or not spam |
| Every 5 minutes | `send-quarantine-digests.pl` | Sends the quarantine digests that are due |
| Every hour | `stats-snapshot.pl` | Records the statistics the web interface charts |
| 05:10 every night | `expire-quarantine-cache.pl` | Removes old mail from the quarantine |
| 05:22 every night | `maiadbtool.pl --expire-bayes` | Removes old Bayes data |
| Tuesdays and Fridays, 08:30 | `send-quarantine-reminders.pl` | Reminds people of mail waiting in their quarantine |
| Sundays, 04:37 | `maia-txrep-expire.pl` | Removes senders not seen for 120 days from SpamAssassin's reputation table |

**Expiry is done here, on purpose, and not by the filter.** Left alone,
SpamAssassin clears out old Bayes data whenever it decides the time has come,
which is in the middle of scanning somebody's message, and that message waits.
Its sender reputation (TxRep) it never clears out at all, so that table only
grows. In these images the filter is told to leave Bayes expiry alone
(`bayes_auto_expire 0`), and both clean-ups run from this schedule, at night.

All jobs but the last are in the schedule you can edit
(`/opt/maia/cron/crontab`). The reputation clean-up is installed beside it, so
that it runs whatever that file holds; `MAIA_TXREP_EXPIRE_DAYS` changes or
stops it.

### The web interface: maia-web

Apache and PHP, with two doors to the same site:

- **Port 8080, plain HTTP, on `127.0.0.1` only:** for a reverse proxy that
  holds a real certificate.
  [A reverse proxy, and closing port 6141](#a-reverse-proxy-and-closing-port-6141)
- **Port 6141, HTTPS, straight from the container:** with a certificate it
  signs itself at its first start and keeps in `/opt/maia/web`, or with yours
  if you put one there. Open on a new installation, for a first look; closed
  on one that was running before the port existed.
  [The web interface on port 6141](#the-web-interface-on-port-6141)

Two more things that differ from what one might expect:

- **Logins are checked with your mail server,** over IMAP, unless you chose
  otherwise in the setup. Maia then keeps no passwords, and an account is
  made at a person's first login.
  [Logging in, and the first administrator](#logging-in-and-the-first-administrator)
- **Mail that Maia writes itself** (digests, reminders) does not go through
  `maia-mx`, which only receives. It goes through the outgoing mail server you
  name. Mail released from the quarantine does go back through `maia-mx`.
  [Outgoing mail](#outgoing-mail)

## 3. Making it production-ready

### A reverse proxy, and closing port 6141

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

4. In the proxy, the destination is **`http://maia-web:80`**. Set
   `MAIA_BASE_URL` in `.env` to the public address, for example
   `https://mailcp.example.com/maia`.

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
  written for you and are not in `local.cf`. Old entries are removed by
  `maia-cron`; see
  [Chores on a schedule: maia-cron](#chores-on-a-schedule-maia-cron).
- **Razor and Pyzor** are in the image and asked about every message. The
  example `local.cf` shows how to score them or leave one out. A third
  network of that kind, [DCC](#dcc), can be built in on your own host.
- **A DNS resolver of your own.** SpamAssassin's blocklist tests are refused
  when asked through the big public resolvers, and then quietly add nothing.
  [`examples/compose.override.yaml`](examples/compose.override.yaml) shows
  where to name your resolver.

### Updating

```sh
git pull
docker compose up -d --build
```

The second command rebuilds the images from the new checkout and restarts
what changed; without `--build` the old images would keep running. `.env` and
your files in `/opt/maia` stay as they are. Run `./maia-setup` again only to
change an answer.

**Security updates.** The images are built from Debian's packages, and
`git pull` brings no new ones. Rebuild from scratch now and then, once a
month for example, to pick up Debian's security updates:

```sh
docker compose build --pull --no-cache
docker compose up -d
```

Virus signatures and SpamAssassin's rules need none of this: the filter
fetches both by itself, every day.

### Logs and health

`docker compose ps` shows each container's state. All five should say
"healthy". The filter says "unhealthy" while its mail filter fails or does not
answer, and restarts that part by itself; see "Watching maiad" under
[The mail filter: maia-scan](#the-mail-filter-maia-scan).

Each container writes its log to Docker, and `docker compose logs` shows it:

```sh
docker compose logs --tail 100 maia-scan
docker compose logs -f maia-mx
```

Docker keeps these logs in files, which `compose.yaml` limits to three files
of 100 MB for each container, 1.5 GB for all five at the most; the oldest
lines go first. To keep more or less, or to send a container's log somewhere
else, say so in a `compose.override.yaml` beside `compose.yaml`:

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
the internal three are published as well, each on an address of your choosing,
so that the parts on different hosts can reach each other. If you open them,
firewall them: they are meant for your own hosts only. None of the three is
encrypted, and the filter and port 10025 let a client in by its address alone.

One thing to know when you do: Docker's published ports go around a host
firewall such as ufw. Publish them on an address the Internet cannot reach, or
filter in front of the host, or in Docker's own `DOCKER-USER` chain.

Outgoing, the containers need: DNS; HTTP and HTTPS, for virus signatures and
rule updates; your mail server's ports for delivery, IMAP logins and Maia's own
mail; and for the bulk-mail networks TCP 2703 (Razor), UDP 24441 (Pyzor) and,
if you built it in, UDP 6277 (DCC).

### Backups

Two things hold everything that is yours:

| What | Where | How |
|---|---|---|
| The database: accounts, policies, the quarantine, Bayes, statistics | the `maia-database` container's volume | a dump, below |
| Your answers and the database password (`.env`), your own files, your certificates | `/opt/maia` | copy the folder |

On an installation from before `.env` was kept in `/opt/maia`, it is a file in
the checkout, and a third thing to copy;
[Your own files](#your-own-files) has how to move it.

```sh
docker compose exec -T maia-database mariadb-dump --single-transaction maia | gzip > maia-$(date +%F).sql.gz
```

The quarantine is in the database, so a dump can be large. To put one back
into a running `maia-database`:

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

## 4. Customizing

Settings go into `.env`: every line of it is also handed to the containers.
Files of your own go into `/opt/maia`. Neither is touched by an update.

### The setup tool

[`maia-setup`](maia-setup) is a shell script that runs on the host itself,
with nothing but the standard tools every Linux has.

- **What it asks.** First what runs on this host: everything, or the filter
  and web interface beside a database and a Postfix you already have, or a
  choice of parts for one host of several. Then only what that layout needs.
  It makes up the database password itself.
- **Menus or plain text.** With `whiptail` installed (it is on Debian and
  Ubuntu) the questions come as menus; otherwise, or with `--plain`, as plain
  text, and the tool names the package that would bring the menus. Every
  answer is checked the way the containers check it at start.
- **Short answers.** The web interface is asked for as a host name
  (`mailcp.example.com`) and becomes `https://mailcp.example.com/maia`; an
  address of another shape can be typed out in full. The time zone is the
  host's own unless you pick another, in the menus from a list of regions and
  cities.
- **Run it again** to change an answer. Your current answers are offered, the
  previous `.env` is kept beside the new one as a backup, and settings you
  added to `.env` yourself stay.
- **Without questions.** Every answer is a setting from this README and can be
  given on the command line; `--yes` then asks nothing, and names what is
  still missing:

  ```sh
  ./maia-setup --yes --up MAIA_MX_HOSTNAME=mx.example.com \
      MAIA_BASE_URL=https://mailcp.example.com/maia
  ```

- **What it changes.** `.env`, the folders under `/opt/maia`, and, if you say
  yes at the end or give `--up`, it runs `docker compose up -d --build`.
  `--print` shows the `.env` it would write and changes nothing.
- **Where `.env` goes.** Into `/opt/maia`, with a link to it in the checkout;
  see [Your own files](#your-own-files). The file holds the database
  password, so it is written for its owner only. If the tool finds one that
  other accounts on the host can read, it closes it and says so.

**Without the tool:** copy `.env.example` to `.env`, edit it, and start. Docker
Compose does nothing, not even build, before `.env` exists.

```sh
install -m 600 .env.example .env
docker compose up -d --build
```

`install -m 600` and not `cp`, because the file will hold the database
password.

### Your own files

Settings go into `.env`: every line of it is also handed to the containers, so
any setting in this README can go there.

Files go into one folder on the host, `/opt/maia`, and `.env` is kept there
too. Each container is given its own part of the folder:

```
/opt/maia/
├── .env                     your answers and the database password
├── templates/               maia-web and maia-cron
│   ├── digest.tpl             the quarantine digest mail
│   ├── reminder.tpl           the reminder mail
│   └── newuser.tpl            the mail a new account receives
├── spamassassin/            maia-scan and maia-cron
│   ├── local.cf               SpamAssassin settings of your own, with examples
│   └── *.cf, *.pre, *.pm      rule sets and plugins of your own, if you have any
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
└── tls/                     maia-mx
    ├── fullchain.pem          certificate and key for STARTTLS: copy both
    └── privkey.pem            here (real files, not links)
```

- **Filled at the first start.** Docker creates the folders, and each
  container puts into its own whatever file is missing. The templates and the
  schedule are the stock ones, ready to edit. Every other file is a starter
  that holds only comments and examples, and changes nothing until you edit
  it. `tls` stays empty until you put a certificate there.
- **Never overwritten.** A file that is there is left as it is, by every
  start and by every later version of the images. To get a stock file back,
  delete yours and restart.
- **Applied at the start of a container.** After changing a file, restart the
  containers named beside its folder, for example
  `docker compose restart maia-web maia-cron`. The log then names each file
  of yours that is in use.
- **Checked where a mistake would do harm.** A `config.local.php`, `php.ini`
  or `crontab` that cannot be read as what it is stops its container at the
  start, with a message that names the file.
- **On a host that runs only some of the containers**, only their folders
  appear.

`MAIA_DIR` in `.env` puts the folder somewhere else. A template you never
edited is still your copy: when a later image brings a changed stock template,
yours stays, and the log says it differs.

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

A network shared with a reverse proxy and a DNS resolver of your own are
additions to `compose.yaml` itself; for those, copy
[`examples/compose.override.yaml`](examples/compose.override.yaml) next to it
and keep what you need.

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
  [A reverse proxy, and closing port 6141](#a-reverse-proxy-and-closing-port-6141).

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
  Worth a thought with a Postfix of your own that hands the filter mail for
  domains Maia does not know: such mail falls under the system default, which
  filters too once it holds these values.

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

Steps 3 to 5 can be skipped for domains that all go to one server: a domain
without a Transport is delivered to `MAIA_DELIVER_HOST` and `MAIA_DELIVER_PORT`
from `.env`.

From the command line, `maiadbtool.pl` adds domains as the Domains page does:

```sh
docker compose exec maia-cron maia-cron-run maiadbtool.pl --add-domain example.org
```

A new domain starts with the default policy; see
[Filtering from the first message](#filtering-from-the-first-message).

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
  that come through the big public resolvers, and some answer them with a
  code that Postfix takes for "listed": every server is then refused, and no
  mail arrives. Name your resolver for `maia-mx` first, as
  [`examples/compose.override.yaml`](examples/compose.override.yaml) shows.
- **Read each list's terms.** Some are free only below a certain volume of
  mail.

Unset, as it is after `maia-setup`, no blocklist is asked at the door.

### Logging in, and the first administrator

`MAIA_AUTH_METHOD` says how Maia checks a login:

| Value | A login is checked |
|---|---|
| `imap` | with your mail server, over IMAP: people use their e-mail address and mailbox password. What `maia-setup` proposes and `.env.example` uses |
| `pop3` | with your mail server, over POP3 |
| `internal` | against passwords Maia keeps itself, and mails to each new account |
| others | LDAP, an SQL table, Exchange: upstream's methods, set up in [`config.local.php`](#your-own-files) with the settings from upstream's `config.php.dist` |

With `imap` and `pop3`, anyone whose login the mail server accepts can log in,
and Maia creates their account at that first login. The first account to log
in at `login.php?super=register` becomes the administrator, as upstream
describes.

Where Maia keeps passwords of its own (`MAIA_AUTH_METHOD=internal`),
`maia-create-admin`, in the maia-web image, creates the first administrator
and prints the password once:

```sh
docker compose exec maia-web maia-create-admin you@example.com
```

`--path /hostedmail` picks the instance when there are several.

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

Upstream Maia sends both kinds through the second route, plain and without a
login. To keep doing that with a Postfix of your own, point `MAIA_SMTP_HOST`
at it with `MAIA_SMTP_SECURITY=none` and `MAIA_SMTP_PORT=10025`.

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
| `MAIA_SMTP_HELO` | | Name Maia introduces itself with |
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
| `scan,web,cron` | Filter, web interface and maintenance scripts, with a database server and a Postfix you already have |
| `database,web,cron` | One host of several: database, web interface, maintenance scripts |
| `mx,scan` | One host of several: a mail server and a filter. Use it on as many hosts as you have MX records |

Hosts reach each other through three ports that are otherwise not published.
[`compose.multihost.yaml`](compose.multihost.yaml) publishes them, on one
address of the host:

```
COMPOSE_FILE=compose.yaml:compose.multihost.yaml
MAIA_INTERNAL_ADDRESS=10.0.0.2          # this host, on the network between your hosts
MAIA_TRUSTED_HOSTS=10.0.0.1 10.0.0.3    # the other Maia hosts
```

| Port | Service | Who connects |
|---|---|---|
| 3306 | `maia-database` | every other Maia container |
| 10024 | `maia-scan` | the mail servers |
| 10025 | `maia-mx` | the filters (filtered mail) and the web interface (mail released from quarantine) |

Rules for several hosts:

- **A private network between them.** None of these connections is encrypted.
  Docker's published ports are not held back by a host firewall such as ufw,
  so `MAIA_INTERNAL_ADDRESS` should be an address the Internet cannot reach.
- **Ports 10024 and 10025 trust by address.** They accept the host's own
  containers and the hosts in `MAIA_TRUSTED_HOSTS`, and nobody else. Port
  10025 delivers whatever it is given, so list only Maia hosts.
- **Containers on the same host use each other's names**, never the published
  ports.
- **Filtered mail goes back to the mail server it came from**, so any mail
  server can use any filter. To share filters, point `MAIA_SCAN_HOST` at one
  name that resolves to all of them. `MAIA_SCAN_REINJECT_HOST` pins a filter
  to one mail server instead.
- **One `maia-cron`, one database.** Two `maia-cron` containers would send
  every digest twice. `maia-web` and `maia-mx` plus `maia-scan` can run on as
  many hosts as you like.

### A database server of your own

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

### A Postfix of your own in place of maia-mx

Leave `mx` out of `COMPOSE_PROFILES` and publish the filter's port with
`compose.multihost.yaml`; `maia-setup` does both when told that you have a
Postfix already.
Your Postfix then needs upstream's settings, with the addresses changed for a
filter that is not on `127.0.0.1`. In `main.cf`, send mail to the filter:

```
content_filter = maia:[192.0.2.20]:10024
always_add_missing_headers = yes
```

In `master.cf`, the transport that talks to the filter, and the listener that
takes the filtered mail back. `192.0.2.20` stands for the address the filter
is reached at, `192.0.2.10` for the address of this mail server that the
filter (and `maia-web`, `maia-cron`) can reach, and `192.0.2.0/24` for where
their connections come from:

```
maia    unix    -       -       n       -       2       lmtp
    -o lmtp_data_done_timeout=1200
    -o lmtp_send_xforward_command=yes

192.0.2.10:10025 inet n -       n       -       -       smtpd
    -o content_filter=
    -o smtpd_delay_reject=no
    -o smtpd_client_restrictions=permit_mynetworks,reject
    -o smtpd_helo_restrictions=
    -o smtpd_sender_restrictions=
    -o smtpd_recipient_restrictions=permit_mynetworks,reject
    -o smtpd_data_restrictions=reject_unauth_pipelining
    -o smtpd_end_of_data_restrictions=
    -o smtpd_restriction_classes=
    -o mynetworks=127.0.0.0/8,192.0.2.0/24
    -o smtpd_error_sleep_time=0
    -o smtpd_soft_error_limit=1001
    -o smtpd_hard_error_limit=1000
    -o smtpd_client_connection_count_limit=0
    -o smtpd_client_connection_rate_limit=0
    -o receive_override_options=no_header_body_checks,no_unknown_recipient_checks,no_milters,no_address_mappings
    -o local_header_rewrite_clients=
    -o smtpd_milters=
    -o local_recipient_maps=
    -o relay_recipient_maps=
```

The `2` in the `maia` line is how many messages Postfix hands over at once;
keep it at or below `MAIA_SCAN_PROCESSES`. The listener on port 10025 accepts
anything from `mynetworks` and delivers it unfiltered, so keep that list to
the Maia containers and keep the port away from everyone else. For the same
reason `MAIA_SCAN_ALLOW` should name only your mail server.

When Postfix runs on the Docker host itself and connects to `127.0.0.1:10024`,
the filter sees it as the private network's first address (`10.25.25.1`), and
sends filtered mail back there; Postfix has to listen on that address too.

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
| `MAIA_REPO` | upstream Maia Mailguard on GitHub | Repository the source is downloaded from |
| `MAIA_REF` | a pinned commit | Commit (or branch) of that repository to build from |
| `PHP_VERSION` | `8.6` | PHP version, from packages.sury.org |
| `PHP_REPO` | `sury` | `debian` uses Debian 13's own PHP 8.4 instead |
| `DEBIAN_TAG` | `trixie-slim` | Debian base image |

#### Building from a fork or another commit

The images are built from upstream Maia Mailguard at one pinned commit. To
build from a fork, or from another commit, name both in `.env`; `.env.example`
has the two lines, commented out, with the values used otherwise:

```sh
MAIA_REPO=https://github.com/example/maia_mailguard_1.05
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

#### DCC

DCC, the Distributed Checksum Clearinghouse, recognizes bulk mail much as
Razor and Pyzor do. It is not in these images and will not be in published
ones, because its license does not allow that; Debian has no package of it
either. Built on your own host it is yours to use within its license, so
read that first: <https://www.dcc-servers.net/dcc/LICENSE>. As its authors
put it on their site, it is free for organizations that filter mail for
their own users, Internet providers included, and not for those who sell
filtering to others.

To have it, add one line to `.env` and build:

```
MAIA_BUILD_DCC=1
```

```sh
docker compose up -d --build
```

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

#### RAR archives

ClamAV does not look inside RAR archives by itself: the part of it that does
is built from RARLAB's UnRAR source, which is not free software, so Debian
ships it as a separate package, `libclamunrar`, in its "non-free" section.
The mail filter image includes that package, because a virus inside a RAR
attachment would otherwise not be found by its contents.

- **License.** UnRAR may be used and passed on, as long as its license text
  and copyright notices stay with it, and it may not be used to build a RAR
  compressor. The image carries the text; read it with:

  ```sh
  docker compose exec maia-scan sh -c 'cat /usr/share/doc/libclamunrar*/copyright'
  ```

  The build stops if that file is missing. If you pass the image on, pass it
  on with that file in it.
- **Only this image.** Debian's non-free section is switched on in
  `maia-scan` and nowhere else.
- **The unrar program too, when it can be used.** `unrar`, from the same
  source and under the same license, takes the place of `unrar-free` so that
  the filter itself can unpack RAR archives, but only in an image built from
  a Maia source whose `maiad` reads what current unrar versions print. The
  pinned upstream source does not yet: with it the image keeps `unrar-free`,
  and RAR archives reach ClamAV packed. The build log says which it was
  ("RAR archives are unpacked with unrar"), and so does:

  ```sh
  docker compose exec maia-scan sh -c 'ls -l /etc/alternatives/unrar'
  ```

  Its license text is at `/usr/share/doc/unrar/copyright`.
- **Checked while building.** The build has ClamAV scan a small RAR archive
  that holds one harmless text file, and stops if ClamAV does not find the
  text. The same check on a running filter:

  ```sh
  docker compose exec maia-scan clamscan --no-summary \
      -d /usr/share/maia/selftest/rar-member.hdb /usr/share/maia/selftest/rar-member.rar
  ```

  It answers `Maia-Selftest-Rar-Member.UNOFFICIAL FOUND` when RAR archives
  are read, and `OK` when they are not.
- **Leaving it out.** In `.env`:

  ```sh
  MAIA_CLAMAV_RAR=0
  ```

  then `docker compose up -d --build`. ClamAV then treats a RAR attachment as
  one opaque file.

#### 7z, xz, lzma, zst and ISO files

The mail filter image has 7-Zip in it. A `maiad` with the 7-Zip decoder uses
it to unpack 7z, xz, lzma, zst and ISO attachments, which it otherwise hands
to ClamAV unopened, so that banned file names and the limits on the number
and size of files apply to what is inside them too. ClamAV opens 7z and xz
files by itself, but not lzma or zst; a virus in one of those is only found
when the filter unpacks it first. With the decoder, ZIP archives go to 7-Zip
first as well.

- **Only with a Maia source that has the decoder.** The pinned upstream
  source does not yet: with it the program sits unused and nothing changes.
  The build log says which it was ("... are unpacked with 7-Zip"), and this
  prints 1 for a `maiad` with the decoder and 0 for one without:

  ```sh
  docker compose exec maia-scan grep -c '^sub do_7zip' /var/lib/maia/maiad
  ```

- **Turning it off.** In `maiad.local.conf` in `/opt/maia/scan`:

  ```perl
  $sevenzip = undef;
  ```

  Only where `maiad` has the decoder: one without it does not know this
  setting and does not start with a configuration that mentions it.

- **RAR is not its job here.** Debian's 7-Zip lists RAR archives but does not
  decompress them; RAR is covered as described above.

### Settings by container

Every setting is an environment variable. All images read the database
settings; the rest belong to the image named.

In `compose.yaml` the ones with a default there are noted; everything else
is read from `.env` as it is.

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
| `TZ` | `UTC` | Time zone |

#### maia-database

What it does at every start is described under
[The database: maia-database](#the-database-maia-database).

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
[The mail server at the front: maia-mx](#the-mail-server-at-the-front-maia-mx).

| Variable | Default | Meaning |
|---|---|---|
| `MAIA_MX_HOSTNAME` | | The name your MX record points to |
| `MAIA_MAIL_DOMAIN` | from the host name | The domain part of your e-mail addresses |
| `MAIA_DELIVER_HOST`, `MAIA_DELIVER_PORT` | none, `25` | The mail server that holds the mailboxes |
| `MAIA_MESSAGE_SIZE_LIMIT` | `50M` | Largest message accepted: bytes, or a number with `K`, `M` or `G` |
| `MAIA_MX_RBLS` | | DNS blocklists Postfix asks about every connecting server, separated by spaces; see [Blocklists at the SMTP door](#blocklists-at-the-smtp-door) |
| `MAIA_MX_VERIFY_RECIPIENTS` | `1` | `0` accepts every address in a known domain without asking |
| `MAIA_SCAN_HOST`, `MAIA_SCAN_PORT` | `maia-scan`, `10024` | The mail filter |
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

#### maia-web

| Variable | Default | Meaning |
|---|---|---|
| `MAIA_URL_PATH` | `/maia` | URL path the interface is served at; `/` for the top level |
| `MAIA_EXTRA_PATHS` | | More paths serving the same code, e.g. `/hostedmail` |
| `MAIA_AUTH_METHOD` | `internal` (`imap` in `.env.example`) | `internal`, `imap`, `pop3`, or another method upstream supports |
| `MAIA_ADDRESS_REWRITING_TYPE` | `0` (`4` in `.env.example`) | What is sent to the mail server as the login name for `joe@example.com`: `4` the full address, `0` only `joe`; upstream's `config.php.dist` has 1 to 3 and 5. It also decides Maia's user names, so an existing database keeps the type it has been using |
| `MAIA_ROUTING_DOMAIN` | | Appended by address rewriting types 1 to 3 and 5 |
| `MAIA_IMAP_HOST`, `MAIA_IMAP_PORT` | | `ssl://host` for IMAPS, a plain host for STARTTLS |
| `MAIA_IMAP_CA_FILE`, `MAIA_IMAP_TLS_PEER_NAME`, `MAIA_IMAP_TLS_VERIFY`, `MAIA_IMAP_ALLOW_PLAINTEXT`, `MAIA_IMAP_TIMEOUT` | | Details of the IMAP connection |
| `MAIA_POP3_HOST`, `MAIA_POP3_PORT` | | `ssl://host` for POP3S |
| `MAIA_DEFAULT_LANGUAGE` | `en` | |
| `MAIA_SESSION_TIMEOUT` | upstream's | Minutes |
| `MAIA_ADMIN_TOOLS` | `0` | `1` makes `admin/configtest.php` reachable |
| `MAIA_WEB_LISTEN` | `127.0.0.1:8080` | Read by Docker Compose: where the plain HTTP port is published on the host |
| `MAIA_WEB_HTTPS_LISTEN` | `127.0.0.1:6141` (`0.0.0.0:6141` in `.env.example`) | Read by Docker Compose: where the HTTPS port is published on the host |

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
| `/etc/maia/templates/` | `digest.tpl`, `newuser.tpl`, `reminder.tpl` |

The container listens on two ports: 80, plain HTTP, for a reverse proxy; and
443, HTTPS, which `compose.yaml` publishes as port 6141. See
[The web interface on port 6141](#the-web-interface-on-port-6141) and
[A reverse proxy, and closing port 6141](#a-reverse-proxy-and-closing-port-6141).

#### maia-cron

| Variable | Default | Meaning |
|---|---|---|
| `MAIA_BASE_URL` | | Public URL of the web interface without a trailing slash, used for links in digest mail |
| `MAIA_BAYES_SQL` | `1` | Keep SpamAssassin's Bayes data in the Maia database |
| `MAIA_BAYES_USER` | `maia` | Name the Bayes data and the sender reputation are filed under; every scanner must use the same one |
| `MAIA_TXREP_SQL` | `1` | Keep SpamAssassin's sender reputation (TxRep) in the Maia database; `0` switches TxRep off |
| `MAIA_TXREP_EXPIRE_DAYS` | `120` | Senders not seen for this many days are removed from the reputation table, once a week; `0` for never |
| `MAIA_PQ_LOG_LEVEL` | `warn` | Log level of `process-quarantine.pl` |
| `MAIA_AUTH_METHOD`, `MAIA_ADDRESS_REWRITING_TYPE`, `MAIA_ROUTING_DOMAIN` | | Same values as maia-web's main instance |
| `MAIA_KEY_FILE` | | Only if the filter stores mail encrypted |

Your own files (`/opt/maia/cron`, `/opt/maia/templates` and
`/opt/maia/spamassassin` on the host):

| Path in the container | Purpose |
|---|---|
| `/etc/maia/cron/maia.local.conf` | Perl settings appended to the generated `maia.conf` |
| `/etc/maia/cron/crontab` | The schedule in use; it starts as [`opt-maia/cron/crontab`](opt-maia/cron/crontab) |
| `/etc/maia/spamassassin/` | Your own SpamAssassin files: every `.cf`, `.pre` and `.pm`; see [SpamAssassin: your own rules](#spamassassin-your-own-rules) |
| `/etc/maia/templates/` | The mail templates |

The schedule, and why expiry of Bayes and the sender reputation runs here, are
under [Chores on a schedule: maia-cron](#chores-on-a-schedule-maia-cron).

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
| `MAIA_BAYES_SQL`, `MAIA_BAYES_USER`, `MAIA_TXREP_SQL` | `1`, `maia`, `1` | As for maia-cron; both must agree |
| `MAIA_SA_LINT` | `1` | After installing your own SpamAssassin files, ask SpamAssassin what it makes of them and log its complaints; `0` skips that |
| `MAIA_SA_LOCAL_TESTS_ONLY` | `0` | `1` switches off SpamAssassin's network tests |
| `MAIA_SA_UPDATE` | `1` | Fetch SpamAssassin rule updates at start and every `MAIA_SA_UPDATE_HOURS` (24) |
| `MAIA_CLAMAV_UPDATE` | `1` | Run `freshclam`; `0` if signatures reach the volume another way |
| `MAIA_CLAMAV_CONCURRENT_RELOAD` | `0` | `1` lets `clamd` scan on while it loads new signatures, at the price of holding two copies in memory meanwhile |

Files and volumes:

| Path in the container | Purpose |
|---|---|
| `/var/lib/clamav` | Volume: virus signatures |
| `/var/lib/spamassassin` | Volume: SpamAssassin rule updates |
| `/var/lib/maia/.razor` | Volume: the Razor identity |
| `/etc/maia/scan/maiad.local.conf` | Perl settings appended to the generated `maiad.conf`: banned-file rules, anything else upstream's `maiad.conf` can hold; `/opt/maia/scan` on the host |
| `/etc/maia/spamassassin/` | Your own SpamAssassin files; `/opt/maia/spamassassin` on the host, shared with `maia-cron` |

How the filter is fenced in and watched is described under
[The mail filter: maia-scan](#the-mail-filter-maia-scan).

## Tests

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
- the whole path through `maia-mx`: a clean message in on port 25 and out at
  the final mail server, an unknown recipient, a foreign domain, a subdomain
  and an oversized message refused, a domain with its own Transport delivered
  there, and the EICAR test quarantined. The mail server and filter know each
  other by address only, as on two hosts;
- for `maia-database`, a restart, a replacement container on the same volume,
  and a changed password.

`tests/setup.sh` runs `maia-setup` without Docker, under dash, bash and
BusyBox: what it writes for each layout, what it refuses, what it keeps when
run again, and its plain-text questions answered through a pipe.
`tests/setup-menus.py` then works the menus through a pseudo-terminal, screen
by screen: a first setup, a second run, and leaving with Esc.

`tests/compose.sh` checks that Docker Compose accepts what `maia-setup`
writes for each layout, brings up `compose.yaml` on one host as its
instructions say, and then runs two Compose projects, both set up by
`maia-setup`, that stand in for two hosts and reach each other through
published ports. On the one host it also follows the folder for your own files: filled
at the first start, edited, restarted, and each edit found in effect. GitHub
Actions runs all of it on every pull request.

In those tests the filter is kept off the Internet: `clamd` gets one hand-made
signature and SpamAssassin runs its local tests only. `tests/live-updates.sh`
starts all five containers the way a new installation does, with ClamAV's real
signature download, and sends the EICAR test to port 25; it runs only when
started by hand (Actions, "build", "Run
workflow").

## Planned

- Published images. `maia-setup` and `compose.yaml` will then be delivered
  into `/opt/maia` by an image, so that no checkout of this repository is
  needed.

## License

The files in this repository are under the GNU General Public License v3; see
[LICENSE](LICENSE). Maia Mailguard itself is fetched from upstream at build
time and carries its own license terms. The mail filter image also holds
ClamAV's RAR support, which is under the UnRAR license and not free software;
see [RAR archives](#rar-archives).
