# Several hosts, and a database of your own

One of the pages of [maiamailguard-docker](../README.md).
All of Maia on one host is the simplest layout, and not the only one.

## Running part of it, or on several hosts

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
[`compose.multihost.yaml`](../compose.multihost.yaml) publishes them, on one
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
  [Ports: public and internal](production.md#ports-public-and-internal) has rules that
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

### Adding a host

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
  [`compose.share.yaml`](../compose.share.yaml) to `COMPOSE_FILE`, which gives
  `maia-cron` the other parts' folders to read. Until `--share` has run,
  nothing is published and nothing changes.
- **A database account that may not make tables:** `--share` shows the
  `CREATE TABLE` and `GRANT` to run once as the database's administrator;
  `maia-share sql` in `maia-cron` prints them too.
- **Maia's own database container on that host:** the hosts that join reach
  it there, so `--share` asks for the host's address for the others
  (`MAIA_INTERNAL_ADDRESS`; with `--yes`, given as
  `MAIA_INTERNAL_ADDRESS=10.0.0.1`) and publishes the database's port 3306
  on it, with [`compose.multihost.yaml`](../compose.multihost.yaml), and the
  filter's and mail server's ports where they run there too (those refuse
  all but `MAIA_TRUSTED_HOSTS`). It starts the containers again for that
  (not with `--no-up`). Let only your server subnets through to these ports
  in a firewall ([Ports: public and internal](production.md#ports-public-and-internal)).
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

#### Through a file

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

## A database server of your own

With the database on another server, `maia-setup` asks whether Maia already
uses it, as when you move an existing Maia into these containers or add a
host to one. The answer changes what it says comes next. **In use:** you log
in as before, and the administrators, domains and their filtering are as the
database has them. Check that `maia-mx` can use each domain's Transport (see
[More domains, and where a domain's mail goes](mail.md#more-domains-and-where-a-domains-mail-goes)).
**New:** prepare it with `maia-db-init` (below), then become the
administrator as in [First steps](../README.md#first-steps). Without questions,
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
  ([Filtering from the first message](mail.md#filtering-from-the-first-message)),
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
