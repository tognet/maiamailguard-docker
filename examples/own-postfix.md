# A Postfix of your own in place of maia-mx

`maia-mx` is part of this project: it is what `maia-setup` sets up, what the
tests exercise, and what the [README](../README.md) describes. Nothing stops
you from putting a Postfix of your own in front of the filter instead, as
upstream Maia has always been run. This file has what that takes.

`maia-setup` does not offer this layout. Start from `.env.example`, or from an
`.env` the tool wrote, and edit it yourself.

What follows covers the hand-over to the filter and back. Which domains and
recipients your Postfix accepts is yours to arrange: `maia-mx` looks both up
by itself, in Maia's database and at your mail server, and a Postfix of your
own does neither unless you set it up to.

## On the Maia host

Leave `mx` out of `COMPOSE_PROFILES`, and publish the filter's port with
`compose.multihost.yaml`. In `.env`, with `192.0.2.20` for the address your
Postfix reaches this host at and `192.0.2.10` for your Postfix:

```
COMPOSE_PROFILES=database,scan,web,cron
COMPOSE_FILE=compose.yaml:compose.multihost.yaml
MAIA_INTERNAL_ADDRESS=192.0.2.20
MAIA_TRUSTED_HOSTS=192.0.2.10
MAIA_REINJECT_HOST=192.0.2.10
```

`MAIA_REINJECT_HOST` is where mail released from the quarantine is handed
back; it is read when the database is first set up, and is the "Downstream
SMTP server" in Maia's System Configuration afterwards.

## On your Postfix

It needs upstream's settings, with the addresses changed for a filter that is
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

When Postfix runs on the Docker host itself and connects to `127.0.0.1:10024`,
the filter sees it as the private network's first address (`10.25.25.1`), and
sends filtered mail back there; Postfix has to listen on that address too.

## Three more things

- **Mail for domains Maia does not know.** A database set up by these images
  starts with a default policy that filters
  ([Filtering from the first message](../docs/mail.md#filtering-from-the-first-message)).
  If your Postfix hands the filter mail for domains that are not in Maia,
  that mail falls under the system default and is filtered too.
  `MAIA_START_FILTERING=0`, before the first start, leaves upstream's default
  policy in place, which lets everything through.
- **Maia's own mail.** [Outgoing mail](../docs/mail.md#outgoing-mail) describes two routes:
  one for the mail Maia writes itself, one for mail released from the
  quarantine. Upstream Maia sends both through the second, plain and without
  a login. To keep doing that, point `MAIA_SMTP_HOST` at your Postfix with
  `MAIA_SMTP_SECURITY=none` and `MAIA_SMTP_PORT=10025`.
- **Updates.** This project's tests send mail through `maia-mx`, not through
  a Postfix of yours. After an update, check that mail still passes.
