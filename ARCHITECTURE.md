# How it is built, and what looks after itself

Maia Mailguard in containers is five containers, each with one job, and a
number of safeguards and chores that a classic amavisd or Maia installation
leaves to you. This file describes them. Nothing in it has to be set up; the
[README](README.md) has the steps.

The containers run under Docker on Linux, and under Podman on FreeBSD 15.1 and
15.2. They do the same things on both. Where the two differ, this file says so in
place, and [On FreeBSD: Podman and the host](#on-freebsd-podman-and-the-host)
describes what only FreeBSD has. Commands are written as `docker compose`;
on FreeBSD that is `podman compose`.

## The five containers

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
| `maia-database` | MariaDB 11.8 (12.3 on FreeBSD), which loads Maia's schema into an empty volume by itself |
| `maia-web` | The web interface: Apache and PHP 8.6 (8.5 on FreeBSD) |
| `maia-cron` | Maia's maintenance scripts on a schedule: quarantine expiry, statistics, Bayes learning, digest and reminder mail |

All five images are stages of one file and share a base layer:

- **on Linux,** the `Dockerfile`, on Debian 13;
- **on FreeBSD,** `Containerfile.freebsd`, on FreeBSD's own base image of the
  host's release (15.1 or 15.2: `MAIA_FREEBSD_RELEASE`).

Both build the same Maia source, pinned to one commit, and both use the same
start-up scripts.

- **What stays yours:** the mail server that holds the mailboxes, a mail
  server Maia can send its own mail through (often the same one), and a DNS
  resolver.
- **They can be spread over several hosts,** and `maia-database` can be left
  out if you run MariaDB, MySQL or PostgreSQL already. See
  [Running part of it, or on several hosts](docs/several-hosts.md#running-part-of-it-or-on-several-hosts).
- **They talk to each other on a private network.** Only port 25 and the web
  interface are published on the host; see
  [Ports: public and internal](docs/production.md#ports-public-and-internal).
- **What is yours is kept apart from the images,** in one folder,
  `/opt/maia`: your answers (`.env`) and your files. Each container puts
  starter files into its own subfolder at its first start, never overwrites
  one you edited, and names in its log every file of yours it uses. Of all
  that, an update changes only the mail templates nobody edited, to Maia's
  current ones (`maia-install-templates`). See [Your own files](docs/setup.md#your-own-files).

## The mail server at the front: maia-mx

Postfix, configured at every start from your settings. It keeps no list of
domains of its own: it looks them up in Maia's database.

- **Which domains.** The one the first setup added (`MAIA_MAIL_DOMAIN`), and
  every domain added on Maia's Domains page (or with
  `maia-cron-run maiadbtool.pl --add-domain example.com` in `maia-cron`), from
  the moment it is added. Only the exact name counts, not its subdomains.
- **Where they go.** To `MAIA_DELIVER_HOST`, unless the domain has a Transport
  of its own, such as `smtp:[mail.example.com]:10025`.
  [More domains, and where a domain's mail goes](docs/mail.md#more-domains-and-where-a-domains-mail-goes)
  has the steps.
- **Which recipients.** Before accepting mail for an address, Postfix asks the
  final mail server whether it exists and remembers the answer (7 days for
  yes, 8 hours for no). Mail for an unknown address is refused during the
  SMTP session, so no bounce is ever sent for it.
- **Everything is filtered.** Mail from port 25 goes to `maia-scan` and comes
  back on port 10025. While the filter is away, mail goes to the next one that
  `MAIA_SCAN_HOST` names, or waits in the queue. That is also so when a
  filter's name does not exist, which is what many DNS resolvers say of a
  container that is stopped: Postfix by itself would return the message to its
  sender, so `maia-mx` has it wait (`maia-not-found` beside its `main.cf`),
  for the filter and for `MAIA_DELIVER_HOST` alike.
- **Inbound only.** Port 25, for mail from the Internet to your domains: no
  submission port, no relaying for your users, and Maia's own digests and
  reminders do not go through it either (see [Outgoing mail](docs/mail.md#outgoing-mail)).
- **One kind of database on FreeBSD.** Debian's Postfix can look the domains
  up in MariaDB, MySQL or PostgreSQL. FreeBSD's Postfix package reads MySQL
  and MariaDB, or PostgreSQL, not both, so there `maia-mx` is built for the
  `MAIA_DB_TYPE` in your `.env`. It says so at its start when the two
  disagree.
- **STARTTLS only with a certificate of yours.** With `fullchain.pem` and
  `privkey.pem` in `/opt/maia/tls`, STARTTLS is offered to sending servers.
  Without them it is not offered, and mail arrives all the same. The server
  never makes up a certificate of its own for mail, because some senders
  refuse those. Mail it sends on is encrypted whenever the receiving server
  offers it. See
  [Optional: a certificate for the mail server](docs/production.md#optional-a-certificate-for-the-mail-server).

## The mail filter: maia-scan

`maiad`, the filter itself, with `clamd`, `freshclam` and SpamAssassin, in one
container.

- **What is filtered** is decided in Maia's database, per address. A database
  set up by these images starts with spam and viruses quarantined; see
  [Filtering from the first message](docs/mail.md#filtering-from-the-first-message). A
  database from an earlier installation keeps the policies it has.
- **First start.** `freshclam` downloads a few hundred megabytes of
  signatures before `clamd` can start. The container reports healthy once
  `clamd` answers and `maiad` gets through the check described below.
- **Signatures and rules keep themselves current.** `freshclam` looks for new
  virus signatures twelve times a day, and SpamAssassin's rule updates are
  fetched at every start and every 24 hours: SpamAssassin's own, and those
  of any update channel you add, such as KAM's.
  [Update channels: KAM and others](docs/spamassassin.md#update-channels-kam-and-others)
- **Chinese text in GB18030 is decoded in full.** SpamAssassin decodes a
  message's text to UTF-8 before its rules look at it (`normalize_charset`,
  on by default since 4.0). For GB18030 Perl needs `Encode::HanExtra`, which
  SpamAssassin never loads itself; without it a GB18030 text is read as GBK,
  and one character GBK lacks, such as a rarer ideograph, turns the whole
  part into Latin gibberish for the rules. The image installs the module and
  loads it when SpamAssassin starts, in the filter and in `maia-cron`, and
  maiad uses it for the subjects it stores. Emoji in GB18030 are beyond the
  module: a part that has one is still read as Windows-1252.
- **Memory.** The filter is the container that holds ClamAV's signatures
  and unpacks whatever the Internet sends, so it is the one that is fenced
  in, three ways:
  - *The container has a ceiling*, `MAIA_SCAN_MEMORY`. At the ceiling the
    kernel stops a process inside this container, a maiad process before
    `clamd`, and the rest of the host is left alone. That is Linux. On
    FreeBSD the ceiling is not enforced as things stand: Podman accepts it,
    but the kernel applies it only with resource accounting turned on
    (`kern.racct.enable=1` in `/boot/loader.conf`), and that has not been
    tried with Maia yet. The two limits below hold on both.
  - *Each maiad process has a limit*, `MAIA_SCAN_TASK_MEMORY`. A message that
    blows up while being unpacked or scanned fails by itself; Postfix keeps it
    and tries again.
  - *`clamd` holds one copy of the signatures*, not two while it reloads after
    an update. Scans wait the few seconds a reload takes.
- **How many at once.** `maia-setup` proposes the ceiling as 70% of the host's
  memory, and `MAIA_SCAN_PROCESSES` from the ceiling: 1500M set aside for
  ClamAV and the filter at rest, then one process for every 300M, at least 2
  and at most 15. 4G gives 8. Fewer processes delay mail when much arrives
  together; they do not lose it. Run again on a host whose memory changed, it
  offers the new ceiling where the one in `.env` is in the form it proposes
  itself, such as `2000M`; one typed otherwise, such as `4G`, stays in the
  field. A new ceiling brings its own number of processes. With `--yes` the
  ceiling in `.env` stays, and a new one given there moves the number only
  when the old number came from the old ceiling.
- **Where maiad is.** maiad is started as root and gives up root's rights
  only once it runs, as the `maia` user. So it is `/usr/local/sbin/maiad`,
  where only root can change or replace it, and not in `/var/lib/maia`, the
  `maia` user's home, where upstream's Linux installers used to put it. The
  image has nothing at that old path. The build and the tests check that
  maiad and every directory above it are root's and not writable by anyone
  else.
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
    message: greeting, `LHLO`, `MAIL FROM`, `RCPT TO`. At `RCPT TO` maiad
    looks the recipient up in the database.

  If that restart does not help, it is not repeated for an hour, and the log
  says so. `docker ps` (`podman ps` on FreeBSD) shows the filter as unhealthy
  while either is the case. Mail that was in flight is retried by Postfix.

  Not when the database is away. When maiad fails at `RCPT TO`, the check
  also tries the database's port, and if that does not accept connections,
  maiad is left running: starting it again would not bring the database
  back, and would cut off the messages being checked. maiad refuses mail for
  now meanwhile, and Postfix keeps it. The filter shows as unhealthy, its
  health status names the database, and the log says so once when the
  database goes and once when it answers again. Messages that fail while
  the database is away do not count towards the three.
- **When a part fails.** `clamd` is the only virus scanner; there is no slower
  fallback. If `clamd`, `freshclam` or `maiad` stops, the container exits and
  its restart policy starts it again: Docker's on Linux, Podman's on
  FreeBSD. Meanwhile the mail server keeps the mail in its queue.
- **Two of maiad's settings are off for good**: its BerkeleyDB statistics
  database, which nothing in the image reads, and the scan-result cache
  shared between its processes (`$enable_db`, `$enable_global_cache`). The
  pinned Maia source has no result cache at all, as in amavis since 2.7.0,
  and there `$enable_global_cache` does nothing. In older Maia sources the
  shared cache makes maiad misbehave.
- **DNS.** SpamAssassin's blocklist tests are refused when asked through the
  big public resolvers. Name resolvers of your own in `MAIA_DNS_RESOLVERS`:
  SpamAssassin asks them itself (`dns_server`), and on Linux `maia-setup`
  gives them to the whole container (`dns:` in `compose.dns.yaml`). On
  FreeBSD there is no `compose.dns.yaml`: under Podman, a container given
  `dns:` no longer finds the others by name. SpamAssassin asks your
  resolvers as on Linux, and `maia-mx` asks them through dnsmasq of its own.
  At its start the container asks the test entries of Spamhaus and URIBL and
  says in its log whether they answer. See
  [DNS resolvers for the blocklists](docs/mail.md#dns-resolvers-for-the-blocklists),
  or set `MAIA_SA_LOCAL_TESTS_ONLY=1`.
- **SpamAssassin:** your own rule files, Bayes, sender reputation, Razor,
  Pyzor and DCC are described under
  [SpamAssassin: your own rules](docs/spamassassin.md#spamassassin-your-own-rules).

### SpamAssassin

On Linux, SpamAssassin comes from its own release archive, not from Debian:
Debian 13 stays on 4.0.1, without the security fixes of 4.0.3. FreeBSD's
package is current, and `Containerfile.freebsd` uses it. The filter and
`maia-cron` have the same one, from the stage both are built on.

- **Which release** is Maia's to say: `files/spamassassin.pin` in its source
  names the version, the rules released with it, the SHA-256 of both archives
  and where to download them. Maia's own installers read the same file, so a
  new release is one change there, and reaches the images with the next
  `MAIA_REF`. A Maia source without that file, as einheit's master is for now,
  gets the release in this repository's copy, in
  `perl/spamassassin`; CI checks that it is the same as in the pinned source.
  The build stops if a download has another checksum. The images keep the file
  they were built from in `/usr/share/doc/spamassassin`.
- **Fixes that the release does not have yet.** The same file can name a patch
  beside it: changes of SpamAssassin's own, made since the release. The build
  adds it, and stops if it does not fit. For 4.0.3 it has fourteen, listed at
  its top, for Bayes and TxRep in a database: records of a sender counted
  wrong, points taken from the record of the wrong relay when mail is
  corrected from spam to ham, learned words lost, the links of HTML mail not
  learned right after a scan, deadlocks in PostgreSQL between a scan and
  learning, and a lock left behind by a scan that ran into its time limit. On
  FreeBSD the patch goes into the package's modules, while the package is that
  same release and does not have the fixes itself. The version says that they
  are there: `4.0.3-maia20261229` is 4.0.3 with the fixes of that date, in
  `spamassassin -V` and in the `X-Spam-Checker-Version` header. SpamAssassin's
  own number, which rules and `sa-update` go by, is 4.0.3's.
- **TxRep's settings.** `auto_welcomelist_distinguish_signed 0` and
  `txrep_spf 0`, in the generated `10_maia_txrep.cf`, avoid the same mistake
  without the fix: there are no records by signer that could be mixed up. All
  hosts that share the table have to agree on them, and Maia's installers
  write them too. Records by signer from before are not read any more, and go
  after 120 days without mail.
- **Where it goes.** Where Debian's package puts it: programs in `/usr/bin`,
  settings in `/etc/spamassassin`, rules in `/usr/share/spamassassin`, rule
  updates in `/var/lib/spamassassin`. The Perl modules it needs are Debian's.
- **What is left out.** `spamd` and `spamc`, as `maiad` runs SpamAssassin
  itself, and `sa-compile`. So is `65_debian.cf`, a file of Debian's own:
  among its rules, one took 5 points off any message with the headers of a
  cron job's mail, which anyone can write. A copy of it in
  `/opt/maia/spamassassin` is used like any rule file of yours.
- **After a change of version** the filter scores with the rules in the image
  until its first rule update, minutes after the start: updates are kept in a
  folder per version, in the rules volume. The rules of
  [your channels](docs/spamassassin.md#update-channels-kam-and-others) follow in the same
  update. Bayes and sender reputation are in the database and stay.
- **Attachments and ARC.** 4.0.3 also looks at the text and links in scripts,
  SVG pictures and calendar invitations, and checks ARC signatures, as its
  `v403.pre` has it. Reading pictures (OCR), PDF files and archives is off
  there: it needs programs the image does not have.

### ClamAV

On Linux the mail filter's ClamAV is built from ClamAV's own release source,
not taken from Debian: Debian's package trails ClamAV's releases by weeks to
months, security fixes included, and Debian 13 stays on 1.4 while 1.5 is
current. FreeBSD's package is current, and `Containerfile.freebsd` uses it.

- **Which release.** `CLAMAV_VERSION` and `CLAMAV_SHA256` at the top of the
  `Dockerfile`: the release, and the SHA-256 of its source archive on
  ClamAV's GitHub releases page. The build stops if the download has another
  checksum. A new ClamAV release is a change of those two lines.
- **Where it goes.** Where Debian's packages put it: `clamd` in `/usr/sbin`,
  `freshclam`, `clamscan`, `clamdscan`, `sigtool` and `clamconf` in
  `/usr/bin`, the libraries in `/usr/lib/x86_64-linux-gnu` (or the
  machine's), settings in `/etc/clamav`, signatures in `/var/lib/clamav`.
- **Debian's libraries.** It is linked to Debian's OpenSSL, curl, libxml2,
  PCRE2, json-c, zlib and bzip2, so their security updates reach it with a
  rebuild of the image, as for any other package. The build installs those
  libraries' packages by what the programs load.
- **Building it.** Its Rust code needs a newer Rust than Debian 13 has, so
  the build stage installs one (`CLAMAV_RUST_VERSION`) with Debian's
  `rustup`, from `static.rust-lang.org`. None of it reaches the image. A
  first build of `maia-scan` takes some minutes longer for it; later builds
  take it from Docker's build cache.
- **The account.** The image makes the `clamav` account that Debian's
  packages used to. It may have another number than the earlier images'
  account had, so at its start the filter hands what is in the signature
  volume to the account it has now.

### RAR archives

ClamAV does not look inside RAR archives by itself: the part of it that does,
`libclamunrar`, is built from RARLAB's UnRAR source, which is not free
software. ClamAV's source carries it, and the mail filter's ClamAV is built
with it, because a virus inside a RAR attachment would otherwise not be found
by its contents. The points below describe the Linux image; the last one says
what is different on FreeBSD, whose ClamAV package has the RAR support built
in too.

- **License.** UnRAR may be used and passed on, as long as its license text
  and copyright notices stay with it, and it may not be used to build a RAR
  compressor. The image carries the text, beside ClamAV's own license texts
  in `/usr/share/doc/clamav`; read it with:

  ```sh
  docker compose exec maia-scan cat /usr/share/doc/clamav/COPYING/COPYING.unrar
  ```

  The build stops if that file is missing. If you pass the image on, pass it
  on with that file in it.
- **Only this image.** Debian's non-free section, which has the unrar
  program below, is switched on in `maia-scan` and nowhere else.
- **The unrar program too, when it can be used.** `unrar`, from the same
  source and under the same license, takes the place of `unrar-free` so that
  the filter itself can unpack RAR archives, but only in an image built from
  a Maia source whose `maiad` reads what current unrar versions print. The
  pinned source does. With an older one the image keeps `unrar-free`, and
  RAR archives reach ClamAV packed. The build log says which it was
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

  then `docker compose up -d --build`. ClamAV is then built without
  `libclamunrar`, and treats a RAR attachment as one opaque file.
- **On FreeBSD** (`Containerfile.freebsd`). FreeBSD's ClamAV package has the
  RAR support built in, and the same setting takes it out. That package
  carries only ClamAV's own license text, so the image keeps a copy of
  UnRAR's, taken from FreeBSD's unrar package, whichever `maiad` it has:

  ```sh
  podman compose exec maia-scan sh -c 'cat /usr/local/share/licenses/clamav-unrar/*'
  ```

  The build stops if that text is missing. The unrar program itself stays
  only with a `maiad` that can use it, as on Debian; its own copy of the
  license is then in `/usr/local/share/licenses/unrar-*/`.

### 7z, xz, lzma, zst and ISO files

The mail filter image has 7-Zip in it. A `maiad` with the 7-Zip decoder uses
it to unpack 7z, xz, lzma, zst and ISO attachments, which it otherwise hands
to ClamAV unopened, so that banned file names and the limits on the number
and size of files apply to what is inside them too. ClamAV opens 7z and xz
files by itself, but not lzma or zst; a virus in one of those is only found
when the filter unpacks it first. With the decoder, ZIP archives go to 7-Zip
first as well.

- **Only with a Maia source that has the decoder.** The pinned source has
  it. With an older one the program sits unused and nothing changes.
  The build log says which it was ("... are unpacked with 7-Zip"), and this
  prints 1 for a `maiad` with the decoder and 0 for one without:

  ```sh
  docker compose exec maia-scan grep -c '^sub do_7zip' /usr/local/sbin/maiad
  ```

- **Turning it off.** In `maiad.local.conf` in `/opt/maia/scan`:

  ```perl
  $sevenzip = undef;
  ```

  Only where `maiad` has the decoder: one without it does not know this
  setting and does not start with a configuration that mentions it.

- **RAR is not its job here.** `maiad` gives RAR archives to unrar, as
  described above, whatever the image's 7-Zip can do. Debian's 7-Zip lists
  RAR archives but does not decompress them; FreeBSD's package is built
  with 7-Zip's RAR code.

## The database: maia-database

MariaDB, on the same base as the other images: 11.8 from Debian 13 on Linux,
12.3 from FreeBSD's packages on FreeBSD. At every start, before it accepts
connections from other containers, it:

1. creates a MariaDB data directory if the volume is empty;
2. makes sure the database and the account exist, with the password from
   `MAIA_DB_PASSWORD`;
3. runs `maia-db-init` on its own database, as described under
   [A database server of your own](docs/several-hosts.md#a-database-server-of-your-own).

It reports healthy once the schema is in place; in `compose.yaml` the other
containers wait for that. If the database holds only part of Maia's tables,
the container says which are missing and stops.

- **A new database filters from the first message:** it starts with a policy
  that quarantines spam and viruses, and with your mail domain. See
  [Filtering from the first message](docs/mail.md#filtering-from-the-first-message).
- **A database that holds Maia's tables already is used as it is.** The one
  thing added, if it is missing, is the table for SpamAssassin's sender
  reputation.
- **There is no root password.** MariaDB's root account works only from inside
  the container.
- **SpamAssassin's rule names** are not loaded by this container; the mail
  filter puts them into the database each time it starts.

## Chores on a schedule: maia-cron

Maia's maintenance scripts, run by cron inside this container (times in the
container's `TZ`):

| When | Job | What it does |
|---|---|---|
| Every 10 minutes | `process-quarantine.pl --learn` | Teaches SpamAssassin from the mail people confirmed as spam or not spam |
| Every 5 minutes | `send-quarantine-digests.pl` | Sends the quarantine digests that are due |
| Every hour | `stats-snapshot.pl` | Records the statistics the web interface charts |
| 05:10 every night | `expire-quarantine-cache.pl` | Removes old mail from the quarantine |
| 05:22 every night | `maiadbtool.pl --expire-bayes` | Removes old Bayes data, from each account's own database too, and the databases of deleted accounts |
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

**A database from before, looked at first.** The image also carries
`maia-db-check`, which `maia-setup` runs in a container of its own before
Maia starts on a database an earlier installation used: it reads whether
the layout is the current one and which names SpamAssassin's data is filed
under, and on request backs the database up, upgrades the layout
(`maiadbtool.pl --upgrade-layout`) or moves that data to one name. The
filter's image has it too, for a host without this container. See
[Moving an existing Maia in](docs/moving.md#moving-an-existing-maia-in).

**An old database, copied into a new one.** `maia-db-import`, in the same two
images, reads an old Maia's database of either kind, from its server or from a
dump, and writes its rows into the one these containers use, for
`maia-setup --import-db`. It does not go by way of the old layout: the current
one is the old one with a few columns more, and with mail and addresses as
bytes where they were text, so each value is converted as it passes, by the
same rules as `maiadbtool.pl --upgrade-layout`. That is also why it works from
MySQL to PostgreSQL and back, and from servers that today's dump programs
refuse. See
[An old database, copied into a new one](docs/moving.md#an-old-database-copied-into-a-new-one).

## Looking it over: maia-setup --check

`./maia-setup --check` says what is right and what is not on a host, and
changes nothing. It has two halves:

- **What the host knows** (`setup/check.sh`): `.env`, your folder, the
  containers and their images, the disks.
- **What takes a container's own tools** is asked of the containers.
  `maia-mx-check` has Postfix read your files as they are now, in a copy;
  `maia-scan-check` has SpamAssassin do so, and Perl; `maia-cron-check` and
  `maia-web-check` look at the maintenance jobs and the web interface, and
  `maia-db-check --check` at the database. A container goes by what it read
  at its start, which they compare with your files as they are now: an edit
  that waits for a restart shows.

Some of it is the same on every Maia: whether clamd answers maiad, whether
the maintenance jobs ran, trouble in maiad's log, and the three messages of
`--mail`. Maia's own `./install --check` has a program for that
(`upgrade/check.pl` in its source). The images carry it, as
`/usr/local/lib/maia/maia-check.pl`, and the checks here ask it.

The programs print lines of a word (`ok`, `warn`, `bad`, `note`, or `do` for
what helps) and a text; the host's half puts them together. An image without
its program is an older one, and is named as that.
[Logs and health](docs/production.md#logs-and-health)

## The web interface: maia-web

Apache and PHP (8.6 on Linux, 8.5 on FreeBSD), with two doors to the same
site:

- **Port 8080, plain HTTP, on `127.0.0.1` only:** for a reverse proxy that
  holds a real certificate.
  [A reverse proxy, replacing temporary port 6141](docs/production.md#a-reverse-proxy-replacing-temporary-port-6141)
- **Port 6141, HTTPS, straight from the container:** with a certificate it
  signs itself at its first start and keeps in `/opt/maia/web`, or with yours
  if you put one there. Open on a new installation, for a first look; closed
  on one that was running before the port existed.
  [The web interface on port 6141](docs/web.md#the-web-interface-on-port-6141)

Three more things that differ from what one might expect:

- **Logins are checked with your mail server,** over IMAP, unless you chose
  otherwise in the setup. Maia then keeps no passwords, and an account is
  made at a person's first login.
  [Logging in, and the first administrator](docs/web.md#logging-in-and-the-first-administrator)
- **Mail that Maia writes itself** (digests, reminders) does not go through
  `maia-mx`, which only receives. It goes through the outgoing mail server you
  name. Mail released from the quarantine does go back through `maia-mx`.
  [Outgoing mail](docs/mail.md#outgoing-mail)
- **The PEAR modules Maia loads are installed by Composer,** from the lock
  file in Maia's own source, which names each one's version and Git commit,
  and not by PEAR's installer, which is discontinued. Both systems' images
  get the same files, and the same ones as a host Maia's installers set up.
  [The PEAR modules](docs/building.md#the-pear-modules)

## On FreeBSD: Podman and the host

The same five containers run on FreeBSD 15.1 and 15.2 (amd64; arm64 not yet). The
images are built from `Containerfile.freebsd` and run by Podman. Docker
Compose is the same program as on Linux: it talks to Podman instead of
Docker, and `compose.freebsd.yaml` holds what changes for it.

On Linux, Docker does a number of things by itself that on FreeBSD are the
host's to do. `freebsd/host-setup.sh` sets them up, and `maia-setup` offers
to run it. This section says what each one is for;
[On FreeBSD](docs/freebsd.md) has the steps.

### The images

- **The base** is FreeBSD's own image of the release
  (`freebsd-notoolchain`), with two changes:
  - *What no Maia image uses is taken out:* firewalls, ZFS's tools, ssh,
    manual pages and more, 51 MB less in every image.
    `freebsd/base-remove.list` names them and says why the rest stays.
  - *The base system's fixes are put in.* FreeBSD's image of a release stays
    as the release came out, so the build brings it up to the newest patch
    level FreeBSD has published. A build from the cache keeps the patch
    level it had; `--no-cache` brings in the newest.
- **Everything else is FreeBSD's packages,** from the `latest` branch. They
  come from `pkg.FreeBSD.org`, which picks a mirror by where the build runs,
  or from the mirror named in `MAIA_FREEBSD_PKG_MIRROR`;
  `freebsd/pkg-mirrors.sh` finds the fastest. Each
  image leaves out what its services do not use at run time: manual pages,
  documentation, headers, static libraries and message translations
  (`freebsd/maia-trim`). License texts stay, in `/usr/local/share/licenses`.
- **Versions follow FreeBSD's packages:**
  - PHP 8.5, the newest PHP that FreeBSD builds the mcrypt extension for.
    The web interface needs it to read mail that maiad stored encrypted;
  - MariaDB 12.3 in `maia-database`, without the extras FreeBSD's package
    adds (Galera, the embedded server, further storage engines), as the
    Linux image has none of them either.
- **Perl's `DBD::mysql` is built in the image build.** FreeBSD's package of
  it is built against MySQL's client library, which cannot be installed
  next to MariaDB's. So the build compiles `DBD::mysql` against MariaDB's
  client library, as Debian's package is. The compiler stays in a build
  stage of its own, and only the module reaches the images.
- **`maia-mx` is built for one kind of database,** as said under
  [maia-mx](#the-mail-server-at-the-front-maia-mx).

### The host

- **Podman's API socket** (`podman_service`). Docker Compose talks to it,
  which is why every command is `podman compose`.
- **Starting at boot** (`podman`). Podman's rc.d service starts again, at
  boot, only the containers marked `restart: always`. `compose.yaml` says
  `unless-stopped`, which would leave Maia down after a reboot, so
  `compose.freebsd.yaml` marks all five `always`.
- **Health checks** (`maia_healthchecks`). On Linux, Podman has systemd
  timers run each image's health check. FreeBSD has no systemd, and without
  this service a container stays "starting" for ever, and so does whatever
  waits for it to be healthy. The service, installed by `host-setup.sh`,
  runs each check at its image's interval, so `podman compose ps` and
  Compose's `depends_on` see `healthy` as on Linux.
- **pf.** Podman uses pf for the containers' outgoing connections (NAT) and
  for published ports. `host-setup.sh` never loads, reloads or edits a pf
  ruleset of yours: it shows the lines to add and stops. It writes
  `/etc/pf.conf` only when there is none, with Podman's anchors and nothing
  else.
- **Names between containers.** The containers find each other by name
  through Podman's network plugin for names (`cni-dnsname`) and dnsmasq on
  the host.
- **Where images are kept.** A ZFS dataset at `/var/db/containers`. Without
  ZFS, Podman keeps every image layer as a plain directory, which takes far
  more room, and every build step copies the whole tree.
- **`fdescfs` on `/dev/fd`,** which Podman needs.

### What does not work as on Linux

- **The filter's memory ceiling** (`MAIA_SCAN_MEMORY`) is not enforced, as
  said under [Memory](#the-mail-filter-maia-scan). maiad's limit for each of
  its processes and `clamd`'s single copy of the signatures still apply.
- **Resolvers of your own** reach the containers through `.env`, not through
  `compose.dns.yaml`, as said under DNS above.
- **PostgreSQL or MariaDB for `maia-mx`** is decided when the image is
  built: after changing `MAIA_DB_TYPE`, build `maia-mx` again.
