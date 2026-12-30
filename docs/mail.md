# Mail

One of the pages of [maiamailguard-docker](../README.md).
Which mail comes in, what is done with it, and how it goes on.

## More domains, and where a domain's mail goes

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

## Filtering from the first message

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

## Message size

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
[Moving an existing Maia in](moving.md#moving-an-existing-maia-in)). Maia's own check
says the same about the database server:

```sh
docker compose exec -u maia maia-scan /var/lib/maia/scripts/configtest.pl
```

Its Message size limit row says OK, or what to set. While maiad scans a large
message, its process takes many times the message's size in memory, some
225 MB for 16 MB; count that in `MAIA_SCAN_MEMORY` before raising the limits.

## DNS resolvers for the blocklists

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

## Blocklists at the SMTP door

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

## Storing mail encrypted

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
  decrypts to show and release. On [several hosts](several-hosts.md#running-part-of-it-or-on-several-hosts)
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

## Outgoing mail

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
