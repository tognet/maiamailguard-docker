# The web interface

One of the pages of [maiamailguard-docker](../README.md).
How it is reached, how people log in, what their accounts are called, and its
themes. The reverse proxy in front of it is on
[Making it production-ready](production.md#a-reverse-proxy-replacing-temporary-port-6141).

## The web interface on port 6141

`maia-web` serves the web interface over HTTPS by itself, and Docker Compose
publishes that as port 6141 of the host. It is there so that a new
installation can be looked at and set up at once, from another machine,
without a reverse proxy.

- **Open or closed.** `MAIA_WEB_HTTPS_LISTEN` in `.env` decides. Open, for
  every machine that can reach this host:

  ```
  MAIA_WEB_HTTPS_LISTEN=0.0.0.0:6141
  ```

  Closed, for this host only:

  ```
  MAIA_WEB_HTTPS_LISTEN=127.0.0.1:6141
  ```

  `maia-setup` and `.env.example` open it for a new installation. An `.env`
  without the line has it closed, so an installation from before this port
  existed gets nothing new facing the Internet by updating. After a change:
  `docker compose up -d`.
- **The certificate** is one the container signs itself, at its first start,
  and keeps in `/opt/maia/web` as `self-signed.pem` and `self-signed.key`. A
  browser warns about it, because nobody it trusts vouches for it; the
  connection is encrypted all the same. `docker compose logs maia-web | grep
  -A2 self-signed` shows its SHA-256 fingerprint, which is what the browser
  shows under the certificate's details, should you want to be sure it is
  yours. It lasts 825 days and is replaced 30 days before it runs out, at a
  start of the container.
- **A certificate of your own:** put `fullchain.pem` and `privkey.pem` (no
  passphrase) into `/opt/maia/web` and `docker compose restart maia-web`.
  Restart it again whenever the files are renewed. If the two do not belong
  together, the log says so and the self-signed one is used.
- **Links in Maia's mail** (digests, reminders) start with `MAIA_BASE_URL`,
  the public name you gave in the setup, without a port. They work once a
  reverse proxy answers at that name. To have them lead to port 6141 until
  then, set `MAIA_BASE_URL=https://your-server:6141/maia` in `.env`, and in
  the web interface under **Admin**, **System Configuration**, the field
  "Maia login URL for e-mail reminders".
- **Before real use,** put a reverse proxy with a real certificate in front
  and close this port; see
  [A reverse proxy, replacing temporary port 6141](production.md#a-reverse-proxy-replacing-temporary-port-6141).

## Logging in, and the first administrator

`MAIA_AUTH_METHOD` says how Maia checks a login:

| Value | A login is checked |
|---|---|
| `imap` | with your mail server, over IMAP: people use their e-mail address and mailbox password. What `maia-setup` proposes and `.env.example` uses |
| `pop3` | with your mail server, over POP3 |
| `internal` | against passwords Maia keeps itself, and mails to each new account |
| others | LDAP, an SQL table: upstream's methods, set up in [`config.local.php`](setup.md#your-own-files) with the settings from upstream's `config.php.dist`. Microsoft Exchange Server: `imap` |

**The login name.** With `imap`, people type their full address, and
`MAIA_ADDRESS_REWRITING_TYPE` says what your mail server is asked for: `4` the
full address, `0` only the part before the @. Use `4` where your mail server
takes it. With `0`, one password is good for the same name in every domain
that Maia filters, and two people called `joe` have one account between them.

A database that an older Maia has used often has accounts named by the part
before the @. A login by the full address finds them all the same; `maia-setup`
offers to rename them: see
[The names of the accounts](#the-names-of-the-accounts), below. (Images that you
[build from another Maia source](building.md#building-from-a-fork-or-another-commit) may
not have that yet: they refuse such a login with `4`, and `maia-setup` then
offers `0`.)

With `internal`, people log in with their account's name or its primary
address, whichever they type. The login page asks for a "Username:", or with
`MAIA_INTERNAL_LOGIN=email` for an "E-mail Address:", which fits accounts named
by their address.

With `imap` and `pop3`, anyone whose login the mail server accepts can log in,
and Maia creates their account at that first login. The first account to log
in at `login.php?super=register` becomes the administrator, as upstream
describes.

Over IMAP, the password goes to the mail server encrypted whenever the server
offers that: with `MAIA_IMAP_HOST=ssl://host` from the first byte, and with a
plain host name through STARTTLS, with the server's certificate checked. A
server that offers no STARTTLS gets the password as it is, as Maia has always
done with PEAR's Net_IMAP. That is meant for a mail server on the same host
or a network of your own. Where the connection crosses a network you do not
control, use `ssl://host`, or set `MAIA_IMAP_ALLOW_PLAINTEXT=0`, which
refuses to log in at a server without STARTTLS: someone in the path could
otherwise hide the server's offer of STARTTLS and read the password.

Where Maia keeps passwords of its own (`MAIA_AUTH_METHOD=internal`),
`maia-create-admin`, in the maia-web image, creates the first administrator
and prints the password once:

```sh
docker compose exec maia-web maia-create-admin you@example.com
```

`--path /hostedmail` picks the instance when there are several.

## The names of the accounts

An older Maia named its accounts by the part before the @: `joe` for
`joe@example.com`. There can be one `joe` only, so people of the same name in
two domains share it. Maia names the accounts that it makes itself by the full
address, and there they are two.

With `MAIA_ADDRESS_REWRITING_TYPE=4`, a login finds an account of either kind by
the address, so nothing has to be renamed. `maia-setup` offers to do it, for
order's sake, and offers installations that still go by `0` to change to `4`
with it. It asks on a host with the web interface and a database on another
server, once it has looked at the database and before anything starts, and
lists

- those that log in with **a different name** afterwards, not only a longer
  one: `bob`, whose address is `robert.jones@example.com`. Tell these people;
- those that **cannot be renamed** and need a person first: an account without
  an address of its own, or one whose address is the name of another account
  already.

The others get their primary address for a name. Nothing else of them changes:
their mail, settings, lists and Bayes data stay. `maia-setup` then sets
`MAIA_ADDRESS_REWRITING_TYPE=4`, and `MAIA_INTERNAL_LOGIN=email` where a path of
the web interface has passwords of Maia's own: whoever logs in there types the
full address from then on. With `--yes`, `--db-accounts rename` does it.

Before you change from `0` to `4`:

- **Your mail server has to take the full address** as the login name, and
  only for the domains whose people it knows. Try both, and enter the password
  of a mailbox when asked:

  ```sh
  curl -u 'joe@example.com' imaps://mail.example.com/      # lists the folders
  curl -u 'joe@nonsense.example' imaps://mail.example.com/ # has to fail
  ```

  If the second one works, that server ignores the domain, and one password
  is good for the same name in each of them with `4` as well.
- **Every other host** with the web interface or maia-cron on this database
  needs `MAIA_ADDRESS_REWRITING_TYPE=4` in its `.env` too, before anyone logs in
  there: with `0`, a login gives the account its short name again.
  `./maia-setup --check` warns of that.
- A `$address_rewriting_type` of your own in `config.local.php` or
  `maia.local.conf` has to go; `maia-setup` renames nothing while there is one.

By hand, with Maia's own database container too, set
`MAIA_ADDRESS_REWRITING_TYPE=4` in `.env` first, then:

```sh
docker compose run --rm --no-deps maia-cron maia-cron-run maiadbtool.pl --check-account-names
docker compose stop maia-web
docker compose run --rm --no-deps maia-cron maia-db-check --rename-accounts
docker compose up -d
```

**The way back.** The old names are kept in the database:
`docker compose run --rm --no-deps maia-cron maia-db-check --restore-accounts`
gives them back. Logins by the full address go on working. An account that got
yet another name since keeps that one.

## Themes, and the pages as they were

The web interface has new pages since January 2027. They come in two themes,
Ocean Surf and Desert Sand, each light or dark, and work on a phone too. Each
account chooses its theme under **Settings**.

The pages as they were before are themes of their own, Ocean Surf Legacy and
Desert Sand Legacy. A new installation has all four to choose from. An
installation from before gets the new pages with the update, and the old ones
once an administrator has turned them on:

1. Under **Admin**, **Themes**, install the legacy theme.
2. Each account can choose it under **Settings** then. To have it on the login
   page and for new accounts, choose it for the domain `@.`: under **Admin**,
   **Domains**, open `@.`, and choose it there.
3. To move every account of a theme to the legacy one, uninstall the theme they
   have, after step 2. It can be installed again afterwards.
