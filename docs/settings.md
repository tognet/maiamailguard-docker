# Settings by container

One of the pages of [maiamailguard-docker](../README.md).

Every setting is an environment variable. All images read the database
settings; the rest belong to the image named.

In `compose.yaml` the ones with a default there are noted; everything else
is read from `.env` as it is.

## The host: Docker Compose and maia-setup

These say what runs on a host, where its ports are, and where its files are.

| Variable | Default | Meaning |
|---|---|---|
| `COMPOSE_PROFILES` | (required) | What runs on this host: any of `database`, `mx`, `scan`, `web` and `cron`, separated by commas; see [Running part of it, or on several hosts](several-hosts.md#running-part-of-it-or-on-several-hosts) |
| `COMPOSE_FILE` | `compose.yaml`, and `compose.override.yaml` if there is one | The Compose files in use, separated by colons. Once it is set, a `compose.override.yaml` has to be named in it too |
| `MAIA_DIR` | `/opt/maia` | The folder for [your own files](setup.md#your-own-files) |
| `MAIA_MX_TLS_DIR` | `tls` in `MAIA_DIR` | The folder with the mail server's certificate |
| `MAIA_MX_LISTEN` | `0.0.0.0:25` | Where port 25 is published |
| `MAIA_WEB_LISTEN` | `127.0.0.1:8080` | Where the web interface's plain HTTP port is published |
| `MAIA_WEB_HTTPS_LISTEN` | `127.0.0.1:6141` (`0.0.0.0:6141` in `.env.example`) | Where its HTTPS port is published; see [The web interface on port 6141](web.md#the-web-interface-on-port-6141) |
| `MAIA_INTERNAL_ADDRESS` | | This host's address for the other Maia hosts, for `compose.multihost.yaml` |
| `MAIA_TRUSTED_HOSTS` | | The addresses of the other Maia hosts, separated by spaces: they may use ports 10024 and 10025 |
| `MAIA_SCAN_REINJECT_HOST` | `*` | `maia-scan`'s `MAIA_REINJECT_HOST` (below) |
| `MAIA_NETWORK_SUBNET` | `10.25.25.0/24` | The containers' private network |

What a build takes from `.env` is under [Building](building.md).

## Database (maia-mx, maia-scan, maia-web, maia-cron)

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

## maia-database

What it does at every start is described under
[The database: maia-database](../ARCHITECTURE.md#the-database-maia-database).

| Variable | Default | Meaning |
|---|---|---|
| `MAIA_DB_PASSWORD` | (required) | Password of the Maia account; or `MAIA_DB_PASSWORD_FILE`. Changing it and restarting changes the account's password |
| `MAIA_DB_NAME`, `MAIA_DB_USER` | `maia`, `maia` | |
| `MAIA_DB_MAX_PACKET` | `64M` | MariaDB's `max_allowed_packet`: the largest message Maia can keep in quarantine |
| `MAIA_ADMIN_EMAIL`, `MAIA_BASE_URL`, `MAIA_REINJECT_HOST`, `MAIA_REINJECT_PORT` | | Starting values; see [A database server of your own](several-hosts.md#a-database-server-of-your-own) |
| `MAIA_MAIL_DOMAIN` | | Added as the first domain when the database is set up |
| `MAIA_START_FILTERING` | `1` | `0`: a new database starts as upstream's does, with no domain and nothing filtered; see [Filtering from the first message](mail.md#filtering-from-the-first-message) |

- **Data** lives in the volume at `/var/lib/mysql`.
- **Administration.** There is no root password: MariaDB's root account works
  only from inside the container. `docker compose exec maia-database mariadb`
  opens a session. [Backups](production.md#backups) has the command for a dump.
- **More settings** go into a file mounted into `/etc/mysql/mariadb.conf.d/`,
  or after the image name as `mariadbd` options.

## maia-mx

Which mail it accepts, for whom, and where it sends it, is described under
[The mail server at the front: maia-mx](../ARCHITECTURE.md#the-mail-server-at-the-front-maia-mx).

| Variable | Default | Meaning |
|---|---|---|
| `MAIA_MX_HOSTNAME` | | The name your MX record points to |
| `MAIA_MAIL_DOMAIN` | from the host name | The domain part of your e-mail addresses |
| `MAIA_DELIVER_HOST`, `MAIA_DELIVER_PORT` | none, `25` | The mail server that holds the mailboxes |
| `MAIA_MESSAGE_SIZE_LIMIT` | `25M` | Largest message accepted: bytes, or a number with `K`, `M` or `G`. Keep it at maiad's own limit, "Mail size limit" in Maia's System Configuration (25 MB in a new database); see [Message size](mail.md#message-size) |
| `MAIA_MX_RBLS` | | DNS blocklists Postfix asks about every connecting server, separated by spaces, each a name or `name=answers`; see [Blocklists at the SMTP door](mail.md#blocklists-at-the-smtp-door) |
| `MAIA_DNS_RESOLVERS` | | On Linux read by `maia-setup`, not by this image: it names these resolvers for the container in `compose.dns.yaml`. On FreeBSD the image asks them through dnsmasq of its own. See [DNS resolvers for the blocklists](mail.md#dns-resolvers-for-the-blocklists) |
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
  [`examples/own-postfix.md`](../examples/own-postfix.md) has what such a
  Postfix needs.

## maia-web

| Variable | Default | Meaning |
|---|---|---|
| `MAIA_URL_PATH` | `/maia` | URL path the interface is served at; `/` for the top level. Without one, `maia-setup` writes the path of `MAIA_BASE_URL` here, as a reverse proxy passes the path on unchanged |
| `MAIA_EXTRA_PATHS` | | More paths serving the same code, e.g. `/hostedmail` |
| `MAIA_AUTH_METHOD` | `internal` (`imap` in `.env.example`) | `internal`, `imap`, `pop3`, or another method upstream supports |
| `MAIA_ADDRESS_REWRITING_TYPE` | `0` (`4` in `.env.example`) | What is sent to the mail server as the login name for `joe@example.com`: `4` the full address, `0` only `joe`; upstream's `config.php.dist` has 1 to 3 and 5. `4` is the better one where your mail server takes it; see [The names of the accounts](web.md#the-names-of-the-accounts) |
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
| `MAIA_PER_USER_BAYES` | `0` | `1` shows users how far their own Bayes database has learned; see [A Bayes database for each account](spamassassin.md#a-bayes-database-for-each-account) |
| `MAIA_KEY_FILE` | | The key for mail stored encrypted, as a path in the container: `/etc/maia/keys/blowfish.key`; see [Storing mail encrypted](mail.md#storing-mail-encrypted) |
| `MAIA_SMTP_HOST` and the like | (required) | The mail server for the mail Maia writes itself; see [Outgoing mail](mail.md#outgoing-mail) |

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
[The web interface on port 6141](web.md#the-web-interface-on-port-6141) and
[A reverse proxy, replacing temporary port 6141](production.md#a-reverse-proxy-replacing-temporary-port-6141).

## maia-cron

| Variable | Default | Meaning |
|---|---|---|
| `MAIA_BASE_URL` | | Public URL of the web interface without a trailing slash, used for links in digest mail |
| `MAIA_BAYES_SQL` | `1` | Keep SpamAssassin's Bayes data in the Maia database |
| `MAIA_BAYES_USER` | `maia` | Name the Bayes data and the sender reputation are filed under; every scanner must use the same one. See [Moving an existing Maia in](moving.md#moving-an-existing-maia-in) |
| `MAIA_TXREP_USER` | `MAIA_BAYES_USER`'s | Name the sender reputation is filed under, where an older installation keeps it under a name of its own |
| `MAIA_TXREP_SQL` | `1` | Keep SpamAssassin's sender reputation (TxRep) in the Maia database; `0` switches TxRep off |
| `MAIA_TXREP_EXPIRE_DAYS` | `120` | Senders not seen for this many days are removed from the reputation table, once a week; `0` for never |
| `MAIA_PER_USER_BAYES` | `0` | `1` teaches confirmed mail to each account's own Bayes database too; see [A Bayes database for each account](spamassassin.md#a-bayes-database-for-each-account) |
| `MAIA_PQ_LOG_LEVEL` | `warn` | Log level of `process-quarantine.pl` |
| `MAIA_AUTH_METHOD`, `MAIA_ADDRESS_REWRITING_TYPE`, `MAIA_ROUTING_DOMAIN` | | Same values as maia-web's main instance |
| `MAIA_SMTP_HOST` and the like | (required) | The mail server for the mail Maia writes itself; see [Outgoing mail](mail.md#outgoing-mail) |
| `MAIA_KEY_FILE` | | The key for mail stored encrypted, as a path in the container: `/etc/maia/keys/blowfish.key`; see [Storing mail encrypted](mail.md#storing-mail-encrypted) |

Your own files (`/opt/maia/cron`, `/opt/maia/templates` and
`/opt/maia/spamassassin` on the host):

| Path in the container | Purpose |
|---|---|
| `/etc/maia/cron/maia.local.conf` | Perl settings appended to the generated `maia.conf` |
| `/etc/maia/cron/crontab` | The schedule in use; it starts as [`opt-maia/cron/crontab`](../opt-maia/cron/crontab) |
| `/etc/maia/spamassassin/` | Your own SpamAssassin files: every `.cf`, `.pre` and `.pm`; see [SpamAssassin: your own rules](spamassassin.md#spamassassin-your-own-rules) |
| `/etc/maia/templates/` | The mail templates |
| `/etc/maia/keys/` | The key for mail stored encrypted (`MAIA_KEY_FILE`), read-only; `/opt/maia/keys` on the host, shared with the others |

The schedule, and why expiry of Bayes and the sender reputation runs here, are
under [Chores on a schedule: maia-cron](../ARCHITECTURE.md#chores-on-a-schedule-maia-cron).

Run one script by hand:

```sh
docker compose exec maia-cron maia-cron-run stats-snapshot.pl
```

## maia-scan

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
| `MAIA_PER_USER_BAYES` | `0` | `1` gives each account a Bayes database of its own; set it alike for maia-cron and maia-web. See [A Bayes database for each account](spamassassin.md#a-bayes-database-for-each-account) |
| `MAIA_KEY_FILE` | | The key to store mail encrypted with, as a path in the container: `/etc/maia/keys/blowfish.key`; set it alike for maia-cron and maia-web. See [Storing mail encrypted](mail.md#storing-mail-encrypted) |
| `MAIA_SA_LINT` | `1` | After installing your own SpamAssassin files, ask SpamAssassin what it makes of them and log its complaints; `0` skips that |
| `MAIA_SA_LOCAL_TESTS_ONLY` | `0` | `1` switches off SpamAssassin's network tests, and the check of the DNS blocklists at the start |
| `MAIA_DNS_RESOLVERS` | | DNS resolvers SpamAssassin asks itself, by IP address, separated by spaces; empty: the container's own. On Linux `maia-setup` also names them for the whole container; see [DNS resolvers for the blocklists](mail.md#dns-resolvers-for-the-blocklists) |
| `MAIA_SA_UPDATE` | `1` | Fetch SpamAssassin rule updates at start and every `MAIA_SA_UPDATE_HOURS` (24): SpamAssassin's own channel and [those in `channel.d`](spamassassin.md#update-channels-kam-and-others) |
| `MAIA_CLAMAV_UPDATE` | `1` | Run `freshclam`; `0` if signatures reach the volume another way |
| `MAIA_CLAMAV_CONCURRENT_RELOAD` | `0` | `1` lets `clamd` scan on while it loads new signatures, at the price of holding two copies in memory meanwhile |

Files and volumes:

| Path in the container | Purpose |
|---|---|
| `/var/lib/clamav` | Volume: virus signatures |
| `/var/lib/spamassassin` | Volume: SpamAssassin rule updates, SpamAssassin's own and your channels' |
| `/var/lib/maia/.razor` | Volume: the Razor identity |
| `/etc/maia/scan/maiad.local.conf` | Perl settings appended to the generated `maiad.conf`: banned-file rules, anything else upstream's `maiad.conf` can hold; `/opt/maia/scan` on the host |
| `/etc/maia/spamassassin/` | Your own SpamAssassin files; `/opt/maia/spamassassin` on the host, shared with `maia-cron`. Update channels in `channel.d`; see [Update channels: KAM and others](spamassassin.md#update-channels-kam-and-others) |
| `/etc/maia/keys/` | The key for mail stored encrypted (`MAIA_KEY_FILE`), read-only; `/opt/maia/keys` on the host, shared with the others |

How the filter is fenced in and watched is described under
[The mail filter: maia-scan](../ARCHITECTURE.md#the-mail-filter-maia-scan).
