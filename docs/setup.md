# The setup tool, and your own files

One of the pages of [maiamailguard-docker](../README.md).
`maia-setup` asks what this host is to be and writes the answers to `.env`.
What you add to Maia yourself goes into `/opt/maia`.

## The setup tool

[`maia-setup`](../maia-setup) is a shell script that runs on the host itself,
with nothing but the standard tools every Linux has.

- **What it asks.** On a host with no Maia yet, first how it begins: a new
  Maia; importing an earlier Maia, before 1.0.6 (see
  [Coming from an earlier Maia](../README.md#coming-from-an-earlier-maia)); or joining this
  host to an existing Maia container deployment (see
  [Adding a host](several-hosts.md#adding-a-host)). Then what runs on this host: everything,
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
- **Without questions.** Every answer is one of the [settings](settings.md) and
  can be given on the command line; `--yes` then asks nothing, and names what
  is still missing:

  ```sh
  ./maia-setup --yes --up MAIA_MX_HOSTNAME=mx.example.com \
      MAIA_BASE_URL=https://mailcp.example.com/maia
  ```

- **What it changes.** `.env`, the folders under `/opt/maia`, and, if you say
  yes at the end or give `--up`, it runs `docker compose up -d --build`.
  `--print` shows the `.env` it would write and changes nothing. Run as
  root, it also offers to prepare the host: Docker on Linux (see
  [Docker on Linux](linux.md)), Podman on FreeBSD (see
  [On FreeBSD](freebsd.md)).
- **An earlier installation's configuration.** `--import you@old-host...` logs
  in on each old host and fetches it, or reads the files that `maia-export`
  wrote there. It offers what they say as the answers, and puts the settings
  the site changed into your own files. `--import-db` then copies what its database holds into a new one.
  Nothing is done to the old installation. See
  [The settings of an earlier installation](moving.md#the-settings-of-an-earlier-installation).
- **Hosts that share their settings.** `--share`, on the host that runs
  `maia-cron`, publishes them in the database, encrypted; `--join`, on a new
  host, takes them from there, and `--sync` later takes what changed.
  `--share --to FILE` and `--join --from-file FILE` do the same through a
  file. See [Adding a host](several-hosts.md#adding-a-host).
- **A database on another server.** It asks whether Maia already uses it,
  which decides the next steps it prints. One in use is looked at before
  the start, and an upgrade of its layout or a move of SpamAssassin's data
  to one name may be offered; see
  [Moving an existing Maia in](moving.md#moving-an-existing-maia-in).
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

## Your own files

Settings go into `.env`: every line of it is also handed to the containers, so
any of the [settings](settings.md) can go there.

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
[`examples/compose.override.yaml`](../examples/compose.override.yaml) next to it
and keep what you need.
