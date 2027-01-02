# SpamAssassin

One of the pages of [maiamailguard-docker](../README.md).
Rules and scores of your own, files from an earlier installation, rules of
other publishers, and Bayes for each account. DCC is on
[Building](building.md#dcc), as only an image you build yourself can have it.

## SpamAssassin: your own rules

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
  written for you and are not in `local.cf`. With them TxRep knows a sender
  by address and network, not by who signed a message: SpamAssassin up to
  4.0.3 can count signed mail wrong. Every host that uses the database needs
  the same two settings (`auto_welcomelist_distinguish_signed 0` and
  `txrep_spf 0`), also one that runs Maia without these images. Old entries
  are removed by `maia-cron`; see
  [Chores on a schedule: maia-cron](../ARCHITECTURE.md#chores-on-a-schedule-maia-cron).
- **Razor and Pyzor** are in the image and asked about every message. The
  example `local.cf` shows how to score them or leave one out. A third
  network of that kind, [DCC](building.md#dcc), can be built in on your own host.
- **A DNS resolver of your own.** SpamAssassin's blocklist tests are refused
  when asked through the big public resolvers, and then quietly add nothing.
  `maia-setup` asks for one; see
  [DNS resolvers for the blocklists](mail.md#dns-resolvers-for-the-blocklists).
- **More rule updates,** such as KAM's, from update channels besides
  SpamAssassin's own; see
  [Update channels: KAM and others](#update-channels-kam-and-others).
- **Files from an earlier installation** are made ready by `maia-sa-clean`;
  see [Files from an earlier installation](#files-from-an-earlier-installation).

### Files from an earlier installation

SpamAssassin files from an older installation can rarely be copied in as
they are: they name the old host's database and tool paths, load
SpamAssassin's own `.pre` files in old versions, and score rules that no
longer exist. `maia-sa-clean`, in the `maia-scan` image, makes copies ready
for these images. Put the old files in a folder of their own on the host,
then:

```sh
docker compose run --rm --no-deps -v /root/old-spamassassin:/old \
    maia-scan maia-sa-clean /old
```

It writes cleaned copies to `/root/old-spamassassin/cleaned`, with
`REPORT.txt`, which says line by line what it changed or left out and why.
It changes nothing in the old folder, and never writes to
`/opt/maia/spamassassin`: look the copies over, then put the ones you want
there and restart `maia-scan` and `maia-cron`. (`maia-setup --import` runs it
on the files that `maia-export` packed, and offers to put them there.)

- **Left out:** where Bayes data and sender reputation were kept (the
  images keep both in the Maia database), the paths of DCC, Pyzor and
  Razor, and SpamAssassin's own `.pre` files (`init.pre`, `v310.pre` and so
  on; the image has their current versions). Plugins those loaded that the
  filter does not are named.
- **Turned into settings for `.env`:** the names the data was kept under
  (`MAIA_BAYES_USER`, `MAIA_TXREP_USER`) and `dns_server` lines
  (`MAIA_DNS_RESOLVERS`).
- **A rule file SpamAssassin has itself now,** such as an old copy of the
  Mailspike or DNSWL rules, is left out. Scores of yours in it that differ
  from SpamAssassin's go to `local.cf`. A copy of KAM's rules comes with
  advice to use KAM's channel instead.
- **Changed:** settings SpamAssassin calls deprecated that keep their value
  under the new name (`pyzor_max` to `pyzor_count_min`), and rules
  SpamAssassin 4 renamed (`USER_IN_WHITELIST` to `USER_IN_WELCOMELIST`).
  Other deprecations are listed, for you to change.
- **Left out after a lint with the filter's own plugins:** lines SpamAssassin
  cannot read, and scores and descriptions of rules that do not exist,
  except inside `if` and `ifplugin`.
- A plugin of your own (`.pm`) comes along, with its path in `loadplugin`
  made the image's.

It ends with 0 when SpamAssassin reads the result without a complaint, and
2 when it still has some; the report lists them.

### Update channels: KAM and others

`maia-scan` fetches SpamAssassin's rule updates at its start and every
`MAIA_SA_UPDATE_HOURS` (24). Besides SpamAssassin's own channel it fetches
every channel with a file in `/opt/maia/spamassassin/channel.d`. Rule
publishers give these files out for Red Hat's `channel.d`; each names the
channel and holds the key its updates are signed with. A new channel takes
effect at the next start (`docker compose restart maia-scan`) or update check.

**KAM's channel** is there already, switched off:
`channel.d/KAM_channel.conf.example` is the file KAM publishes at
<https://mcgrail.com/downloads/KAM_channel.conf>, unchanged. To turn it on,
take `.example` off its name:

```sh
mv /opt/maia/spamassassin/channel.d/KAM_channel.conf.example \
   /opt/maia/spamassassin/channel.d/KAM_channel.conf
docker compose restart maia-scan
docker compose logs maia-scan | grep -i 'channel'
```

The log says `new rules from channel kam.sa-channels.mcgrail.com`. Its key
is the one KAM publishes on
<https://mcgrail.com/template/kam.cf_channel>, fingerprint
`21D9 7142 272C 9066 FCAA 792B 4A15 6DA5 24C0 63D8`; the image's build
checks that.

KAM's rules score a failed DMARC check high: 7 points where the sender's
domain wants such mail rejected, 4 where it wants it quarantined. A mailing
list, or a server that forwards mail, can make good mail fail, so the images
lower the two to 2.0 and 1.5. For other scores, put lines such as
`score KAM_DMARC_REJECT 7.0` in `/opt/maia/spamassassin/local.cf` and restart
`maia-scan`.

If you copied `KAM.cf` into `/opt/maia/spamassassin` by hand before, take it
out. Your files there are read after the channel's, so an old copy would
win over the current rules wherever both define one. The log warns about
any file of yours with the name of one a channel brings.

**Another channel:** put its file in `channel.d`, under a name ending in
`.conf`. To see what a file holds before turning it on:

```sh
docker compose exec maia-scan maia-sa-update --check /etc/maia/spamassassin/channel.d/NAME.conf
```

How the channels are handled:

- **The file is read, never run.** Only `CHANNELURL=`, `KEYID=` and the key
  block are taken from it. The key must be the one `KEYID` names; it goes
  into a keyring of the channel's own, and only that key may sign the
  channel's updates. Nothing is downloaded to get it.
- **Each channel is fetched separately.** One that fails stops neither the
  others nor the filter; the log names it and says why, and its rules stay
  as they were. `sa-update` checks every update's signature, and has
  SpamAssassin read it, before installing it.
- **They wait for SpamAssassin's own rules.** Once
  `/var/lib/spamassassin/VERSION` exists, SpamAssassin reads its rules from
  there and nowhere else. So the channels are fetched only after
  SpamAssassin's own update has arrived there; otherwise a channel's rules
  would replace all of SpamAssassin's.
- **Taking a channel's file away removes its rules** at the next check.
- **When rules change**, maiad starts again to load them, as it does for
  SpamAssassin's own updates.
- **`MAIA_SA_UPDATE=0` turns off every update,** the channels' included.

To run the updates now, without waiting for the next check:

```sh
docker compose exec maia-scan maia-sa-update
```

maiad loads rules that arrive this way at its next start
(`docker compose restart maia-scan`).

## A Bayes database for each account

Bayes learns which words and phrases mark a site's spam. Out of the box there
is one Bayes database for the whole site. With

```
MAIA_PER_USER_BAYES=1
```

each account also builds one of its own, so the filter learns what one person
considers spam, not only what the site as a whole does.

- **The site-wide database is used until an account's own has learned
  enough:** 200 legitimate and 200 spam messages, SpamAssassin's own
  minimums. From then on that account's mail is scored with its own
  database. The filter's log names the database used for each recipient.
- **Both keep learning.** What SpamAssassin learns from a message by itself,
  and what a user confirms as spam or rescues as legitimate, is taught to the
  site-wide database and to that account's own.
- **Users can see how far theirs has got.** Their statistics page has a line
  "Personal spam filter: learning", with the counts so far, or "active".
  Administrators see it on each account's page.
- **Looked after with the rest.** The nightly Bayes expiry covers every
  account's database. Deleting an account deletes its database. Merging one
  account into another moves the database over, if the other account has
  none of its own yet; otherwise it is discarded.
- **What it costs.** A message for several accounts is scanned once for each
  Bayes database it is scored with, instead of once. Each account's database
  can grow as large as the site-wide one; all of them are kept in the Maia
  database.
- **It needs Bayes kept in the database,** as it is by default. With
  `MAIA_BAYES_SQL=0` the setting is ignored, and the log says so.
- **Every host the same.** On [several hosts](several-hosts.md#running-part-of-it-or-on-several-hosts),
  set it alike in each host's `.env`: the filter scores with it, `maia-cron`
  teaches with it, and the web interface shows the statistics line with it.
- **Switching it off** later leaves the accounts' databases in place, unused;
  switched on again, they carry on where they stopped.
- If you changed SpamAssassin's `bayes_min_ham_num` or `bayes_min_spam_num`
  in your own `local.cf`, put the same numbers in
  `/opt/maia/web/config.local.php` as `$bayes_min_ham_num` and
  `$bayes_min_spam_num`, so the statistics page counts towards them.
