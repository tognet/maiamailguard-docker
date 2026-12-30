#!/bin/sh
# tests/old-host.sh FOLDER KIND
#
# Lays out an old host with Maia Mailguard in FOLDER, for the tests of
# maia-export: configuration, start scripts, crontabs, SpamAssassin's folder,
# Postfix's files and the like, where such hosts had them. With FOLDER / it
# does so on the host it runs on: for the containers of old Debian releases
# (tests/old-hosts.sh), never on a host of yours.
#
#   freebsd-mxscan  FreeBSD, Maia 1.0.4: mail server and filter
#   freebsd-sqlmx   the same, with its domains and routes in a database that
#                   Postfix asks, and its mail filtered by another host
#   debian-all      Debian, Maia 1.0.2: everything, with the database
#   debian-webcron  Linux, Maia 1.05: web interface and maintenance scripts
#   amavis          amavisd-new without Maia, and a web site of someone else's
#
# Beside the files goes FOLDER/ps, what ps would say there (not with /).
set -eu
root=${1:?folder}
kind=${2:?kind}
here=$(cd "$(dirname "$0")" && pwd)
[ "$root" = / ] && root=""
[ -z "$root" ] || { mkdir -p "$root"; root=$(cd "$root" && pwd); }
files=$(mktemp -d "${TMPDIR:-/tmp}/old-host.XXXXXX")
trap 'rm -rf "$files"' 0
# put PATH: its input, as that file
put() { mkdir -p "$(dirname "$root$1")"; cat >"$root$1"; }
# from FIXTURE-FILE PATH
from() { mkdir -p "$(dirname "$root$2")"; cp "$files/$1" "$root$2"; }
maia_scripts() {
    for f in process-quarantine expire-quarantine-cache stats-snapshot send-quarantine-reminders send-quarantine-digests load-sa-rules; do
        printf '#!/usr/bin/perl\n# Maia Mailguard\nmy $cfg = "%s";\n' "$2" | put "$1/$f.pl"
        chmod 755 "$root$1/$f.pl"
    done
}

case "$kind" in
freebsd-mxscan)
    sh "$here/import-fixture.sh" "$files" freebsd-1.0.4
    from maiad.conf /usr/local/etc/maiad.conf
    from maia.conf /usr/local/etc/maia.conf
    from blowfish.key /var/maiad/blowfish.key
    maia_scripts /usr/local/share/maia/scripts /usr/local/etc/maia.conf
    put /usr/local/etc/rc.d/maiad <<'X'
#!/bin/sh
# PROVIDE: maiad
command="/usr/local/sbin/maiad"
required_files="/usr/local/etc/maiad.conf"
command_args="-c /usr/local/etc/maiad.conf"
X
    printf 'hostname="mx2.example.net"\nmaiad_enable="YES"\npostfix_enable="YES"\n' | put /etc/rc.conf
    printf 'use_bayes 1\nscore BAYES_99 4.5\n' | put /usr/local/etc/mail/spamassassin/local.cf
    printf 'loadplugin Mail::SpamAssassin::Plugin::TextCat\n' | put /usr/local/etc/mail/spamassassin/init.pre
    printf 'header SITE_RULE Subject =~ /site/\n' | put /usr/local/etc/mail/spamassassin/rules/site.cf
    printf 'secret\n' | put /usr/local/etc/mail/spamassassin/sa-update-keys/secring.gpg
    put /usr/local/etc/postfix/main.cf <<'X'
config_directory = /usr/local/etc/postfix
myhostname = mx2.example.net
relay_domains = hash:/usr/local/etc/postfix/relay_domains
virtual_alias_maps = proxy:pgsql:/usr/local/etc/postfix/aliases.cf
transport_maps = hash:/usr/local/etc/postfix/transport
smtpd_recipient_restrictions = permit_mynetworks, reject_unauth_destination, reject_rbl_client zen.spamhaus.org, check_recipient_access pcre:/usr/local/etc/postfix/recipients.pcre
smtp_sasl_password_maps = hash:/usr/local/etc/postfix/sasl_passwd
smtpd_tls_key_file = /usr/local/etc/postfix/tls/key.pem
content_filter = smtp-amavis:[127.0.0.1]:10024
message_size_limit = 52428800
X
    put /usr/local/etc/postfix/master.cf <<'X'
smtp      inet  n       -       n       -       -       smtpd
smtp-amavis unix -      -       n       -       4       smtp
    -o smtp_data_done_timeout=1200
127.0.0.1:10025 inet n  -       n       -       -       smtpd
    -o content_filter=
    -o mynetworks=127.0.0.0/8
X
    printf 'example.net OK\nexample.com OK\n' | put /usr/local/etc/postfix/relay_domains
    printf 'example.net smtp:[mail.example.net]\nexample.com smtp:[10.0.0.20]:2525\n' | put /usr/local/etc/postfix/transport
    printf '/^abuse@/ OK\n' | put /usr/local/etc/postfix/recipients.pcre
    printf 'hosts = sql1\nuser = mail\npassword = swordfish\nquery = SELECT 1\n' | put /usr/local/etc/postfix/aliases.cf
    printf 'relay.example.net user:swordfish\n' | put /usr/local/etc/postfix/sasl_passwd
    printf 'PRIVATE KEY\n' | put /usr/local/etc/postfix/tls/key.pem
    printf '%s\n' '  501  ??  Ss  0:01.00 /usr/local/libexec/postfix/master -w' '  733  ??  Ss  0:12.00 maiad (master) (perl)' '  900  ??  S  0:00.10 sshd: root' | put /ps
    ;;
freebsd-sqlmx)
    sh "$here/old-host.sh" "$root" freebsd-mxscan
    put /usr/local/etc/postfix/main.cf <<'X'
config_directory = /usr/local/etc/postfix
myhostname = mx5.example.net
content_filter = amavis:filter.example.net:10024
relay_domains = pgsql:/usr/local/etc/postfix/relaydomains.cf
transport_maps = proxy:pgsql:/usr/local/etc/postfix/routes.cf
virtual_alias_maps = hash:/usr/local/etc/postfix/virtual, pgsql:/usr/local/etc/postfix/aliases.cf
header_checks = regexp:/usr/local/etc/postfix/header_checks
body_checks = regexp:/usr/local/etc/postfix/body_checks
canonical_maps = hash:/usr/local/etc/postfix/canonical
smtpd_milters = unix:/var/run/no-such.sock
X
    for f in relaydomains:1 routes:transport; do
        printf "hosts = db5.example.net:5433\nuser = postfix\npassword = swordfish 2\ndbname = postfix\nquery = SELECT %s FROM transport WHERE domain = '%%s' AND active\n" "${f#*:}" | put "/usr/local/etc/postfix/${f%:*}.cf"
    done
    printf '# nothing yet\n' | put /usr/local/etc/postfix/virtual
    : | put /usr/local/etc/postfix/body_checks
    printf '/^X-Site:/ IGNORE\n' | put /usr/local/etc/postfix/header_checks
    printf 'x' | put /usr/local/etc/postfix/canonical.db
    ;;
debian-all)
    sh "$here/import-fixture.sh" "$files" debian-1.0.2
    from amavisd.conf /etc/amavisd.conf
    from maia.conf /etc/maia.conf
    from config.php /var/www/maia/config.php
    from blowfish.key /var/amavisd/blowfish.key
    maia_scripts /var/amavisd/maia/scripts /etc/maia.conf
    for f in digest reminder newuser; do printf 'From: [%% admin_email %%]\nSubject: %s of this site\n' "$f" | put "/var/amavisd/maia/templates/$f.tpl"; done
    put /etc/init.d/amavisd <<'X'
#!/bin/sh
# Maia's amavisd
prog=/usr/local/sbin/amavisd-maia
$prog -c /etc/amavisd.conf "$1"
X
    [ -s "$root/etc/debian_version" ] || printf '5.0.10\n' | put /etc/debian_version
    printf 'required_score 5.0\nbayes_sql_dsn DBI:mysql:maia:localhost\n' | put /etc/mail/spamassassin/local.cf
    # The scripts by the user's crontab, one of them switched off, and one by
    # way of a script of the site's own
    put /var/spool/cron/crontabs/amavis <<'X'
# DO NOT EDIT THIS FILE - edit the master and reinstall.
MAILTO=postmaster@example.org
# process-quarantine.pl learns what was confirmed
5,35 * * * * /var/amavisd/maia/scripts/process-quarantine.pl --learn --report > /dev/null
0 * * * * /var/amavisd/maia/scripts/stats-snapshot.pl > /dev/null
#30 8 * * 1 /var/amavisd/maia/scripts/send-quarantine-reminders.pl
15 6 * * * /usr/local/bin/maia-nightly
0 3 * * * /usr/local/bin/backup-everything
X
    printf '#!/bin/sh\n# nightly work\n/var/amavisd/maia/scripts/expire-quarantine-cache.pl\n' | put /usr/local/bin/maia-nightly
    printf '#!/bin/sh\ntar cf /dev/null /etc\n' | put /usr/local/bin/backup-everything
    chmod 755 "$root/usr/local/bin/maia-nightly" "$root/usr/local/bin/backup-everything"
    if [ -n "$root" ]; then
        put /etc/apache2/sites-enabled/000-default <<'X'
<VirtualHost *:80>
    DocumentRoot /var/www/
    <Directory /var/www/>
        AllowOverride None
    </Directory>
</VirtualHost>
X
        printf 'myhostname = mail.example.org\nmydestination = localhost\nrelay_domains = example.org\ntransport_maps = hash:/etc/postfix/transport\n' | put /etc/postfix/main.cf
        printf 'smtp      inet  n       -       -       -       -       smtpd\n' | put /etc/postfix/master.cf
        printf '%s\n' ' 1200 ?  Ss  0:01 /usr/lib/postfix/master' ' 1300 ?  Ss  0:09 amavisd (master)' ' 1400 ?  Ss  0:05 /usr/sbin/apache2 -k start' \
            ' 1500 ?  Sl  9:05 /usr/sbin/mysqld --basedir=/usr' | put /ps
    fi
    # (master.cf hands mail to the filter: main.cf does not say so.)
    cat >>"$root/etc/postfix/master.cf" <<'X'
smtp-amavis unix -      -       n       -       4       smtp
    -o smtp_data_done_timeout=1200
26        inet  n       -       -       -       -       smtpd
    -o content_filter=smtp-amavis:[127.0.0.1]:10024
X
    printf 'example.org smtp:[10.0.0.9]\n' | put /etc/postfix/transport
    ;;
debian-webcron)
    sh "$here/import-fixture.sh" "$files" linux-1.05
    sed 's/localhost/10.9.8.7/' "$files/maia.conf" | put /etc/maia/maia.conf
    sed 's/localhost/10.9.8.7/' "$files/config.php" | put /srv/sites/filter/config.php
    from maiad.conf /etc/maia/maiad.conf
    maia_scripts /var/lib/maia/scripts /etc/maia/maia.conf
    printf 'Subject: digest\n' | put /var/lib/maia/templates/digest.tpl
    printf '5 * * * * maia /var/lib/maia/scripts/process-quarantine.pl --learn\n' | put /etc/cron.d/maia
    printf 'server {\n    listen 80;\n    root /srv/sites/filter;\n}\n' | put /etc/nginx/sites-enabled/filter
    printf 'PRETTY_NAME="Debian GNU/Linux 11 (bullseye)"\n' | put /etc/os-release
    printf '%s\n' ' 800 ?  Ss  0:01 nginx: master process /usr/sbin/nginx' ' 801 ?  Ss  0:01 php-fpm: master process' ' 900 ? Ss 0:01 exim4 -bd' | put /ps
    ;;
amavis)
    printf 'use strict;\n$mydomain = "example.com";\n1;\n' | put /etc/amavis/amavisd.conf
    printf '<?php $title = "a shop"; ?>\n' | put /var/www/html/config.php
    printf '%s\n' ' 1300 ?  Ss  0:09 amavisd (master)' ' 1400 ?  Ss  0:05 /usr/sbin/apache2 -k start' | put /ps
    ;;
*) echo "old-host.sh: no such kind: $kind" >&2; exit 2 ;;
esac
