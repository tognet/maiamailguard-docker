# maiamailguard-docker

Container images for [Maia Mailguard 1.05](https://github.com/einheit/maia_mailguard_1.05),
the actively maintained einheit fork: a spam and virus quarantine with a web
interface that sits beside your mail server.

**Status: work in progress.** The images build from this repository; nothing is
published to a registry yet.

## Images

All images are stages of one `Dockerfile` and share a base layer.

| Image | What it runs | State |
|---|---|---|
| `maia-web` | The web interface: Apache and PHP 8.6 | builds, tested |
| `maia-cron` | Maia's maintenance scripts on a schedule: quarantine expiry, statistics, Bayes learning, digest and reminder mail | builds, tested |
| `maia-scan` | The mail filter `maiad`, with ClamAV and SpamAssassin | planned |

The database is not part of any image. Use MariaDB (the `mariadb:11.8` image
is the tested one) or PostgreSQL, in a container or on a server you already run.
Your mail server and DNS resolver also stay outside.

## Building

```sh
docker build --target maia-web  -t maia-web  .
docker build --target maia-cron -t maia-cron .
```

Build arguments:

| Argument | Default | Meaning |
|---|---|---|
| `MAIA_REF` | a pinned commit | Upstream commit or branch to build from |
| `PHP_VERSION` | `8.6` | PHP version, from packages.sury.org |
| `PHP_REPO` | `sury` | `debian` uses Debian 13's own PHP 8.4 instead |
| `DEBIAN_TAG` | `trixie-slim` | Debian base image |

## Settings

Every setting is an environment variable. Both images read the database
settings; the rest belong to the image named.

### Database (both images)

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

The database must already hold Maia's schema. The images carry upstream's
schema files in `/usr/share/maia/schema/`; loading one into an empty database
automatically is planned.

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
| `MAIA_BASE_URL` | | Public URL of the web interface, used for links in digest mail |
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

`maia-mail-check` in the same container shows the mail settings stored in the
database and tests the connection to the mail server.

## Tests

`tests/run.sh mariadb` and `tests/run.sh postgres` start a fresh database, load
upstream's schema, and exercise both images against it. GitHub Actions runs
both on every pull request.

## Planned

- Loading the schema into an empty database, and a command to create the first
  administrator.
- Outgoing mail settings (server, port, STARTTLS or SSL, login) as variables.
- The `maia-scan` image.
- Compose examples: everything on one host with MariaDB, and with a database
  you already run.
- Published images.

## Licence

The files in this repository are under the GNU General Public License v3; see
[LICENSE](LICENSE). Maia Mailguard itself is fetched from upstream at build
time and carries its own licence terms.
