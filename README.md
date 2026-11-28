# maiamailguard-docker

Container images for [Maia Mailguard 1.05](https://github.com/einheit/maia_mailguard_1.05),
the actively maintained einheit fork: a spam and virus quarantine with a web
interface that sits beside your mail server.

**Status: work in progress.** The three images build from this repository and
pass its tests; nothing is published to a registry yet, and the mail filter
has not yet carried real mail.

## Images

All images are stages of one `Dockerfile` and share a base layer.

| Image | What it runs | State |
|---|---|---|
| `maia-web` | The web interface: Apache and PHP 8.6 | builds, tested |
| `maia-cron` | Maia's maintenance scripts on a schedule: quarantine expiry, statistics, Bayes learning, digest and reminder mail | builds, tested |
| `maia-scan` | The mail filter `maiad`, with ClamAV (`clamd`, `freshclam`) and SpamAssassin | builds, tested |

The database is not part of any image. Use MariaDB (the `mariadb:11.8` image
is the tested one) or PostgreSQL, in a container or on a server you already run.
Your mail server and DNS resolver also stay outside.

```
                    port 10024 (LMTP)
  your mail server ──────────────────▶ maia-scan ──┐
        ▲   ▲                              │       │
        │   └──────────────────────────────┘       ├──▶ database
        │      filtered mail, to port 10025        │
        │                                          │
        └── digests, rescued mail ── maia-cron, maia-web
```

## Quick start

Everything on one host, with a MariaDB container:

```sh
cd examples/mariadb
cp .env.example .env        # then edit .env
docker compose build
docker compose up -d
docker compose exec maia-web maia-create-admin you@example.org
```

The last command prints the administrator's password. The web interface is
then at `http://localhost:8080/maia/`, reachable from that host only; put a
reverse proxy with TLS in front of it.

[`examples/existing-database`](examples/existing-database) is the same without
a database container, for a MariaDB, MySQL or PostgreSQL server you already
run.

## Building

```sh
docker build --target maia-web  -t maia-web  .
docker build --target maia-cron -t maia-cron .
docker build --target maia-scan -t maia-scan .
```

Build arguments:

| Argument | Default | Meaning |
|---|---|---|
| `MAIA_REF` | a pinned commit | Upstream commit or branch to build from |
| `PHP_VERSION` | `8.6` | PHP version, from packages.sury.org |
| `PHP_REPO` | `sury` | `debian` uses Debian 13's own PHP 8.4 instead |
| `DEBIAN_TAG` | `trixie-slim` | Debian base image |

## Settings

Every setting is an environment variable. All images read the database
settings; the rest belong to the image named.

### Database (all images)

| Variable | Default | Meaning |
|---|---|---|
| `MAIA_DB_TYPE` | `mysql` | `mysql` for MariaDB or MySQL, `pgsql` for PostgreSQL |
| `MAIA_DB_HOST` | (required) | Database server |
| `MAIA_DB_PORT` | `3306` or `5432` | |
| `MAIA_DB_NAME` | `maia` | |
| `MAIA_DB_USER` | `maia` | |
| `MAIA_DB_PASSWORD` | | Or `MAIA_DB_PASSWORD_FILE`, the path of a file holding it |
| `MAIA_DB_SSLMODE` | | PostgreSQL only: `require`, `verify-full`, ... |
| `TZ` | `UTC` | Time zone |

### First-time setup

`maia-db-init`, in the maia-cron image, prepares a new database:

```sh
docker compose run --rm maia-cron maia-db-init
```

- It waits for the database server, up to `MAIA_DB_WAIT` seconds (default 120).
- **Empty database:** it loads upstream's schema, writes the starting values
  below, and loads SpamAssassin's rule names.
- **Maia's tables are already there:** it changes nothing.
- **Only some of them are there:** it stops, says which are missing, and
  changes nothing.

It is safe to run at every start; the MariaDB example does that with a
`maia-init` service.

Starting values are written only when the schema is loaded. They can be
changed later under System Configuration in the web interface.

| Variable | Meaning |
|---|---|
| `MAIA_ADMIN_EMAIL` | Address Maia sends its own mail from |
| `MAIA_BASE_URL` | The login page under it becomes the link in reminder and new-account mail |
| `MAIA_REINJECT_HOST`, `MAIA_REINJECT_PORT` | Your mail server's listener that accepts mail without filtering it again (port 10025 in upstream's Postfix setup). Maia sends its mail and hands back rescued mail through it |

`maia-create-admin`, in the maia-web image, creates the first administrator
and prints the password once:

```sh
docker compose exec maia-web maia-create-admin you@example.org
```

It is for an instance that uses Maia's own passwords (`MAIA_AUTH_METHOD=internal`,
the default); `--path /hostedmail` picks the instance when there are several.
Where people log in through IMAP or POP3 instead, the first account to log in
at `login.php?super=register` becomes the administrator, as upstream describes.

### Outgoing mail (maia-web and maia-cron)

Maia sends two kinds of mail, and they need different treatment.

- **Rescued mail.** When someone releases a message from quarantine, Maia
  delivers it again with its original sender. It must reach your mail server
  on a listener that does not filter it a second time (port 10025 in
  upstream's Postfix setup). That listener is the "Downstream SMTP server" in
  Maia's System Configuration; `MAIA_REINJECT_HOST` sets it when the database
  is first set up.
- **Mail Maia writes itself.** Digests, reminders and the password mail for a
  new account. Upstream sends these through the same listener, plain and
  without a login. With the settings below they go through a server of your
  choice instead, with encryption and a login.

Leave `MAIA_SMTP_HOST` unset and everything goes through the listener, as in
upstream Maia.

| Variable | Default | Meaning |
|---|---|---|
| `MAIA_SMTP_HOST` | | Server for the mail Maia writes itself |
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
docker compose exec maia-cron maia-mail-check --send you@example.org
docker compose exec maia-web  maia-mail-check --send you@example.org
docker compose exec maia-web  maia-mail-check --send-rescue you@example.org
```

### maia-web

| Variable | Default | Meaning |
|---|---|---|
| `MAIA_URL_PATH` | `/maia` | URL path the interface is served at; `/` for the top level |
| `MAIA_EXTRA_PATHS` | | More paths serving the same code, e.g. `/hostedmail` |
| `MAIA_AUTH_METHOD` | `internal` | `internal`, `imap`, `pop3`, or another method upstream supports |
| `MAIA_ADDRESS_REWRITING_TYPE` | `0` | How a typed e-mail address becomes a mail server login; see upstream's `config.php.dist` |
| `MAIA_ROUTING_DOMAIN` | | Appended by address rewriting types 1 to 3 and 5 |
| `MAIA_IMAP_HOST`, `MAIA_IMAP_PORT` | | `ssl://host` for IMAPS, a plain host for STARTTLS |
| `MAIA_IMAP_CA_FILE`, `MAIA_IMAP_TLS_PEER_NAME`, `MAIA_IMAP_TLS_VERIFY`, `MAIA_IMAP_ALLOW_PLAINTEXT`, `MAIA_IMAP_TIMEOUT` | | Details of the IMAP connection |
| `MAIA_POP3_HOST`, `MAIA_POP3_PORT` | | `ssl://host` for POP3S |
| `MAIA_DEFAULT_LANGUAGE` | `en` | |
| `MAIA_SESSION_TIMEOUT` | upstream's | Minutes |
| `MAIA_ADMIN_TOOLS` | `0` | `1` makes `admin/configtest.php` reachable |

**Several instances from one container.** A request under an extra path reads
`MAIA_INSTANCE_<NAME>_<SETTING>` first and falls back to `MAIA_<SETTING>`. For
example, IMAP logins at `/mail` and Maia's own passwords at `/hostedmail`,
against the same database:

```sh
MAIA_URL_PATH=/mail
MAIA_EXTRA_PATHS=/hostedmail
MAIA_AUTH_METHOD=imap
MAIA_IMAP_HOST=ssl://mail.example.org
MAIA_INSTANCE_HOSTEDMAIL_AUTH_METHOD=internal
```

Files you can mount:

| Path in the container | Purpose |
|---|---|
| `/etc/maia/config.local.php` | PHP settings applied last, for anything without a variable |
| `/etc/maia/templates/` | Your own `digest.tpl`, `newuser.tpl`, `reminder.tpl` |

The container listens on port 80 and expects a reverse proxy in front of it
for TLS.

### maia-cron

| Variable | Default | Meaning |
|---|---|---|
| `MAIA_BASE_URL` | | Public URL of the web interface without a trailing slash, used for links in digest mail |
| `MAIA_BAYES_SQL` | `1` | Keep SpamAssassin's Bayes data in the Maia database |
| `MAIA_BAYES_USER` | `maia` | Name the Bayes data is filed under; every scanner must use the same one |
| `MAIA_PQ_LOG_LEVEL` | `warn` | Log level of `process-quarantine.pl` |
| `MAIA_AUTH_METHOD`, `MAIA_ADDRESS_REWRITING_TYPE`, `MAIA_ROUTING_DOMAIN` | | Same values as maia-web's main instance |
| `MAIA_KEY_FILE` | | Only if the filter stores mail encrypted |

Files you can mount:

| Path in the container | Purpose |
|---|---|
| `/etc/maia/maia.local.conf` | Perl settings appended to the generated `maia.conf` |
| `/etc/maia/spamassassin-local.cf` | Your own SpamAssassin settings; they override the generated Bayes settings |
| `/etc/maia/crontab` | Your own schedule, replacing [`cron/crontab`](cron/crontab) |
| `/etc/maia/templates/` | Your own mail templates |

Run one script by hand:

```sh
docker compose exec maia-cron maia-cron-run stats-snapshot.pl
```


### maia-scan

| Variable | Default | Meaning |
|---|---|---|
| `MAIA_REINJECT_HOST` | (required) | Your mail server's listener that accepts filtered mail without filtering it again |
| `MAIA_REINJECT_PORT` | `10025` | |
| `MAIA_SCAN_ALLOW` | | Addresses or networks that may hand mail to the filter, separated by spaces: your mail server(s). Everything else is refused |
| `MAIA_MAIL_DOMAIN` | | The domain part of your e-mail addresses |
| `MAIA_HOSTNAME` | container name + domain | Full host name the filter gives in mail headers |
| `MAIA_LOCAL_DOMAINS` | | Sets maiad's `@local_domains_acl`, e.g. `.example.org` |
| `MAIA_SCAN_PROCESSES` | `3` | Messages filtered at the same time |
| `MAIA_SCAN_LOG_LEVEL` | `1` | 0 to 5 |
| `MAIA_SCAN_BIND` | `0.0.0.0` | Address inside the container to listen on |
| `MAIA_BAYES_SQL`, `MAIA_BAYES_USER` | `1`, `maia` | As for maia-cron; both must agree |
| `MAIA_SA_LOCAL_TESTS_ONLY` | `0` | `1` switches off SpamAssassin's network tests |
| `MAIA_SA_UPDATE` | `1` | Fetch SpamAssassin rule updates at start and every `MAIA_SA_UPDATE_HOURS` (24) |
| `MAIA_CLAMAV_UPDATE` | `1` | Run `freshclam`; `0` if signatures reach the volume another way |

Files and volumes:

| Path in the container | Purpose |
|---|---|
| `/var/lib/clamav` | Volume: virus signatures |
| `/var/lib/spamassassin` | Volume: SpamAssassin rule updates |
| `/var/lib/maia/.razor` | Volume: the Razor identity |
| `/etc/maia/maiad.local.conf` | Perl settings appended to the generated `maiad.conf`: banned-file rules, anything else upstream's `maiad.conf` can hold |
| `/etc/maia/spamassassin-local.cf` | Your own SpamAssassin settings |

What to know before the first start:

- **A new Maia account lets everything through.** Filtering starts when you
  set a protection level for the system, a domain or a user in the web
  interface.
- **First start.** `freshclam` downloads a few hundred megabytes of
  signatures before `clamd` can start. The container reports healthy once
  `clamd` and `maiad` both answer.
- **Memory.** `clamd` keeps the signatures in memory: about 1 GB with today's
  signatures, and up to twice that for a moment while it reloads after an
  update.
- **DNS.** SpamAssassin's blocklist tests are refused when asked through the
  big public resolvers. Give the container a resolver of your own (`dns:` in
  Compose), or set `MAIA_SA_LOCAL_TESTS_ONLY=1`.
- **When a part fails.** `clamd` is the only virus scanner; there is no slower
  fallback. If `clamd`, `freshclam` or `maiad` stops, the container exits and
  Docker's restart policy starts it again. Meanwhile your mail server keeps
  the mail in its queue.
- **Two of maiad's features are off for good**: its BerkeleyDB statistics
  database and the scan-result cache shared between its processes
  (`$enable_db`, `$enable_global_cache`). With them on, maiad misbehaves.

#### Connecting Postfix

These are upstream's settings with the addresses changed for a filter that is
not on `127.0.0.1`. In `main.cf`, send mail to the filter:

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

When Postfix runs on the Docker host itself, connections to a published port
reach the filter from the Docker network's gateway address, and the filter's
connections reach Postfix from the container's address;
`docker network inspect maia_default` shows the network both belong to.

## Tests

`tests/run.sh mariadb` and `tests/run.sh postgres` start a fresh database, run
the first-time setup, and exercise both images against it, including a login
by a newly created administrator, mail sent over STARTTLS and SSL to a test
mail server, and three messages through the filter: a clean one that must come
out the other side, the GTUBE spam test and the EICAR virus test, which must
end up in the quarantine. `tests/compose.sh` brings up the MariaDB
example as its instructions say. GitHub Actions runs all three on every pull
request.

In those tests the filter is kept off the Internet: `clamd` gets one hand-made
signature and SpamAssassin runs its local tests only. `tests/live-updates.sh`
starts it the way a new installation does, with ClamAV's real signature
download; it runs only when started by hand (Actions, "build", "Run
workflow").

## Planned

- Published images.

## Licence

The files in this repository are under the GNU General Public License v3; see
[LICENSE](LICENSE). Maia Mailguard itself is fetched from upstream at build
time and carries its own licence terms.
