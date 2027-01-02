# Making it production-ready

One of the pages of [maiamailguard-docker](../README.md).
The steps of [its second part](../README.md#2-making-it-production-ready), one
by one, for an installation that works and is to take real mail.

## A reverse proxy, replacing temporary port 6141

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

## The unfiltered port 10025 on your mail server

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
port there; see [More domains, and where a domain's mail goes](mail.md#more-domains-and-where-a-domains-mail-goes).

## Updating

```sh
git pull
docker compose up -d --build
```

The second command rebuilds the images from the new checkout and restarts
what changed; without `--build` the old images would keep running. `.env` and
your files in `/opt/maia` stay as they are. Run `./maia-setup` again only to
change an answer. With several hosts, update each of them.

An installation from before January 2027 gets the redesigned web interface this
way. The pages as they were can be had as well: see
[Themes, and the pages as they were](web.md#themes-and-the-pages-as-they-were).
The quarantine digest has a new look too, and lists held mail before delivered
mail. A `digest.tpl` that you edited stays as it is: see
[Mail templates of your own](setup.md#your-own-files).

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
[On FreeBSD](freebsd.md)).

Virus signatures and SpamAssassin's rules need none of this: the filter
fetches both by itself, every day.

## Logs and health

`docker compose ps` shows each container's state. All but `maia-cron`, which
has no health check, should say "healthy". `maia-scan` says "unhealthy" while
its mail filter fails or does not answer, and restarts that part by itself. It
also says "unhealthy" while it cannot reach the database, and names it; a
restart would not help there, so none is made. See "Watching maiad" under
[The mail filter: maia-scan](../ARCHITECTURE.md#the-mail-filter-maia-scan).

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
  [`maia-sa-clean`](spamassassin.md#files-from-an-earlier-installation) finds them); the DNS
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

## Ports: public and internal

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
([Running part of it, or on several hosts](several-hosts.md#running-part-of-it-or-on-several-hosts))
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

## Backups

Two things hold everything that is yours:

| What | Where | How |
|---|---|---|
| The database: accounts, policies, the quarantine, Bayes, statistics | the `maia-database` container's volume | a dump, below |
| Your answers and the database password (`.env`), your own files, your certificates, the key of mail stored encrypted | `/opt/maia` | copy the folder, and keep the copy as private as the original |

On an installation from before `.env` was kept in `/opt/maia`, it is a file in
the checkout, and a third thing to copy;
[Your own files](setup.md#your-own-files) has how to move it.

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

## Optional: a certificate for the mail server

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

## Opening it to your people

Once the web interface answers at its public address with a real certificate,
it is ready for the people whose mail it filters.

Everyone logs in at that address with their own e-mail address and mailbox
password. Maia makes their account at that first login, and from then on
their quarantine is their own. What was quarantined for them before that is
kept under the domain: **Admin**, **Domains**, click the domain.

Links in the mail Maia sends them, digests and reminders, lead to the public
address as well.
