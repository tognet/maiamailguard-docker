# Moving from an earlier Maia

One of the pages of [maiamailguard-docker](../README.md).
[Coming from an earlier Maia](../README.md#coming-from-an-earlier-maia) there
has the four steps of a move. This page has what happens in them.

## The settings of an earlier installation

Two tools bring them over from a Maia installed without containers, from
1.0.2 on: `maia-export` packs them on the old host, and `maia-setup
--import` reads them on the new one. Neither changes anything on the old host.

### Over ssh

On the new host, name every old host or jail that has a part of Maia, with an
account that you log in with there:

```sh
./maia-setup --import you@web1 you@mx1
```

`ssh://you@web1:2222` has a port, and `ssh://web1` is a name from your
`~/.ssh/config`. Files and folders of `maia-export` can be among them.

A Maia in a FreeBSD jail, which often has no ssh server of its own, is named
behind its host: `you@bsdhost/mailfilter`, or
`ssh://you@bsdhost:2222/mailfilter`. The jail goes by its name, its number or
its host name, as `jls` on that host shows them. `maia-setup` logs in on the
host, becomes root there, and runs `maia-export` inside that jail. No other
jail is looked into. If the jail is not there, is stopped, or has no Maia, it
says so and lists those that run; and a host that has no Maia itself, but
jails, is answered with how to name one.

On each of these hosts:

1. `ssh` logs in, once. It asks for a password, or whether the host's key is
   right, as it always does.
2. `maia-export` is put into a folder of that account's own in `/var/tmp` (for
   a jail, also into one inside it), and run as root. Where the account is not
   root's, `sudo` or `doas` is used, or `su`, whichever works there. They ask
   for the password themselves, on your terminal: `maia-setup` never sees it,
   and keeps none. (Many systems let nobody log in as root over ssh, so name
   your own account.)
3. It says what the host seems to do for Maia, and asks whether that is right.
4. What it packed comes back over the same connection, and that folder is
   removed. Nothing is changed on the old host, and nothing is left there.

If you started `maia-setup` with `sudo` or `doas`, `ssh` runs as you, with your
keys and your `~/.ssh/config`; otherwise as root, with root's. With `--yes`
nobody is asked: that needs a key, a host key that is known, and a way to
become root there without a password.

An old host's ssh server may know only methods that `ssh` does not use by itself
any more, as they are weak; those of Debian 5 and 6 do. `maia-setup` says so,
and asks whether to allow them for this one connection (with `--yes`,
`MAIA_IMPORT_OLD_SSH=1` in the environment does). Some systems allow them for
nobody, such as Rocky Linux 9 and later as they come: use files then.

### With files

`maia-export` is one file, beside `maia-setup`. Old hosts can rarely fetch it
from GitHub themselves, so copy it there, and run it on every old host or
jail that has a part of Maia:

```sh
scp maia-export root@old-host:
ssh -t root@old-host sh maia-export
scp 'root@old-host:maia-export-*.tar.gz' .
```

Where root can log in over ssh, one line does all three. It goes by what it
finds (`--yes`), so have a look first with `--show` in place of
`--yes --stdout`:

```sh
( umask 077; ssh root@old-host "sh -c 'f=\$HOME/maia-export.tmp; cat >\$f && sh \$f --yes --stdout; rm \$f'" \
    <maia-export >old-host.tar.gz )
```

### What is packed

`maia-export` is written for the shells and tools that hosts of about 2008 and
later have, and tested on Debian 5, 6 and 7 and in jails of FreeBSD 15. It
looks at what runs, what starts at boot, Postfix's settings, the web server's
and the crontabs, says which parts of Maia this host seems to have, with the
reason for each, and asks whether that is right. Then it packs what belongs to
them:

| Part | What goes into the file |
| --- | --- |
| `scan`, the filter | `maiad.conf` (in Maia 1.0, `amavisd.conf`), SpamAssassin's folder |
| `mx`, the mail server | Postfix's `main.cf` and `master.cf`, what `postconf -n` says, and the maps and lists they name. Where Postfix asks MySQL or PostgreSQL for its domains and routes, a list of them |
| `web`, the web interface | `config.php` |
| `cron`, the maintenance scripts | `maia.conf`, the mail templates, SpamAssassin's folder, and the lines of crontabs that run Maia's scripts, those switched off included |
| `database` | How the database server is reached, its version and size; a dump, if you ask for one |

For that list, `maia-export` puts the query of `relay_domains`,
`transport_maps` and the like to that database once, for all domains, with the
account Postfix has for it. It only reads. Other maps that are kept in a
database, such as those of aliases, are not listed: they hold people's
addresses.

With it goes the key of mail stored encrypted, if there is one. Passwords
for other mail servers (`smtp_sasl_password_maps`), those of Postfix's
databases and TLS keys are left out, and named. The file holds the database's
password, so it is written for root only: keep it that way, and delete it once
the new host is set up.

`maia-export` is the same file as in Maia Mailguard's own source, where
`./install --import` reads what it packs on a host without containers.

- `--show` says what it finds and writes nothing. `--yes` goes by what it
  finds without asking.
- `--parts scan,mx` says what the host has. `--maiad-conf FILE`,
  `--maia-conf FILE` and `--web DIR` name what is in an unusual place.
- `--dump` puts a dump of the database into the file, made with the old
  host's own `mysqldump` or `pg_dump`, without locking anything.
  `--no-dump` does not ask. On the host that has the database, it also says
  what would let the new host read from the server itself.

With files, name all of them on the new host, or the folder they are in:

```sh
./maia-setup --import maia-export-*.tar.gz
```

### What becomes of it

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
  `MAIA_KEY_FILE` names it (see [Storing mail encrypted](mail.md#storing-mail-encrypted)).
  A key that `maiad` would not start with, one that is not 56 bytes long or has
  a zero byte in it, is not taken, and the list says so.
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
  `/opt/maia/mx/imported`. Where the filter was on another host, the list names
  every host behind that name, with the `MAIA_SCAN_HOST` that does the same
  here. It also says what became of the rest: networks and
  logins that sent mail out through the old host, for one, belong on your own
  mail server.
- **Domains and routes.** `maia-mx` reads the domains it takes mail for, and
  each one's route, from Maia's database, where the old Postfix had
  `relay_domains` and `transport_maps`, in files or in a database of their
  own. `maia-setup` compares the two when it
  starts Maia (`maia-db-check --domains`), and offers to add the domains Maia
  lacks and the routes that are missing or cannot be used. A route that works
  is never changed. A database in use is compared before the start, and with
  `--yes` only changed with `--db-domains add`; a new one gets them once it is
  up. A domain that had no route on the old host went to whatever its MX record
  names, where `maia-mx` would send it to `MAIA_DELIVER_HOST`. So it is offered
  the Domain Transport `smtp:DOMAIN`, which asks for the MX record as before,
  and the list names these domains. If such a record names the new host itself,
  give the domain a real route instead. By hand:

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
  [Files from an earlier installation](spamassassin.md#files-from-an-earlier-installation)),
  and used if `/opt/maia/spamassassin` has nothing of yours yet.

A crontab or template of yours that is there already stays as it is, with the
old one beside it as `.imported`. With a database in use, what is in it is
looked at as described [below](#moving-an-existing-maia-in).

## An old database, copied into a new one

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
- **Over ssh,** where the server does not let this host in, as many listen for
  their own host alone: `--dump-from you@old-host` (or `you@old-host/JAIL`)
  logs in on an old host that
  reaches the database, has a dump made there, fetches it, copies from it, and
  removes it. If `--import` had a login, the menus offer that by themselves.
- **Meanwhile** this host's containers are stopped, but for the database. The
  copy is one transaction: it is made completely, or this database stays as it
  was.
- **Kept from the new database:** where things are here (template files, the
  web interface's address, the mail server that rescued mail goes through, the
  key file), the languages and the themes, and today's SpamAssassin rules. The
  old size limit is taken unless it is 1 MB, which every Maia before 1.0.6 had
  without anyone choosing it. Settings that stay are listed, with what the old
  database has.
- **Routes:** where domains here have one already (Domain Transport), from the
  old mail server's own maps or by hand, `maia-setup` asks whether they keep it,
  and offers that. With `--yes`, `--keep-routes` does; without it, the old
  database's take their place. Domains that only the new database had go, and
  are named.
- **Digests and reminders** of the quarantine wait on this host, as the old
  hosts go on sending them, and people would get each of them twice. Their lines
  in `/opt/maia/cron/crontab` have `#held: ` in front until you say that this
  host takes over: `maia-setup` asks, and `--take-over` says so with `--yes`.
  What the old hosts did not send stays off. Where `maia-cron` runs on another
  host, put `#held: ` in front of these lines there yourself, and restart it.
- **Then** what the copy holds is looked at like any database in use: the
  names SpamAssassin's data is filed under, the accounts' names, the largest
  message, and the old mail server's domains and routes. After that Maia
  starts.

What the old Maia does after the copy is not in it. So copy when this host is
about to take over: stop the old mail server, copy, and point the MX record
here. A copy made earlier, to try things out, can be made again then; it takes
the place of the first (`--replace` with `--yes`), after a backup in
`/opt/maia/backups`. Say then that this host takes over, and stop the old
`maiad` and its cron jobs too. Until that is done, `maia-setup --check` says
that digests and reminders wait.

Two things are refused before anything is touched: a copy of the database onto
itself, whatever name leads to it; and, on a MySQL or MariaDB server of your
own, a new database with tables that have no transactions (MyISAM), as a copy
that stops halfway could not put those back. `ALTER TABLE name ENGINE=InnoDB`
changes one.

By hand, the tool is `maia-db-import` in `maia-cron`; its `--report` only looks:

```sh
docker compose run --rm --no-deps -T maia-cron maia-db-import --report \
    </opt/maia/import/old-host/database
```

## Moving an existing Maia in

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
    [A Bayes database for each account](spamassassin.md#a-bayes-database-for-each-account))
    is never touched.
- **The names of the accounts,** where they are the part before the @, and the
  login name that goes with them; see
  [The names of the accounts](web.md#the-names-of-the-accounts).
- **A server that is too old:** Maia needs MySQL 5.5.3, any MariaDB of today,
  or PostgreSQL 9.4. On an older one nothing is started; `--import-db`
  [copies the database](#an-old-database-copied-into-a-new-one) to a newer one.
- **The old host's own settings:** the mail server that rescued mail goes back
  through, where it is `localhost` or the old host, and mail templates by paths
  that are not here. Both stay as they are, for the old Maia may still use
  them; the next steps say what to set in System Configuration, and to what.
- **The largest message,** where this host runs the mail server: maiad's
  limit in the database against `MAIA_MESSAGE_SIZE_LIMIT`; see
  [Message size](mail.md#message-size).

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
[Files from an earlier installation](spamassassin.md#files-from-an-earlier-installation)).

The same by hand:

```sh
docker compose run --rm --no-deps maia-cron maia-db-check     # what is there
docker compose stop
docker compose run --rm --no-deps -v /opt/maia/backups:/backup \
    maia-cron maia-db-check --backup /backup
docker compose run --rm --no-deps maia-cron maia-db-check --migrate-names vscan --to maia
docker compose up -d
```

To put such a backup back, give it to `mariadb` or `psql`
(`gunzip -c FILE | psql ...`). The image's `pg_dump` is newer than many servers:
on PostgreSQL 16 and older, `psql` reports one error, that it does not know
`transaction_timeout`, and goes on. All is there; only do not have it stop at the
first error (`ON_ERROR_STOP`) or load it as one transaction (`-1`).

`--migrate-names` takes several names, separated by commas. Without
`--migrate-names`, keeping the old names is two lines in `.env`:
`MAIA_BAYES_USER=vscan`, and `MAIA_TXREP_USER=...` where the sender
reputation has a name of its own.

## A database of an older Maia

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
