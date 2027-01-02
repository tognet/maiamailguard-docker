#!/bin/sh
# tests/import-fixture.sh FOLDER KIND
#
# Writes the configuration files of an earlier Maia installation into FOLDER,
# for the tests of maia-setup --import. They are made up for the tests, in the
# shapes real ones have:
#
#   freebsd-1.0.4  Maia 1.0.4 from FreeBSD's maia package: maiad.conf and
#                  maia.conf as the package laid them out (account vscan,
#                  /var/maiad, syslog), config.php with the PEAR DB string,
#                  PostgreSQL on another server, IMAP logins, mail stored
#                  encrypted (with its key)
#   linux-1.05     Maia 1.05 installed on Linux: the templates' layout, the
#                  database on the same host (localhost), internal logins,
#                  config.php with the PDO string
#   debian-1.0.2   Maia 1.0.2 of about 2008 on one Debian host: amavisd.conf,
#                  MySQL on the same host, a password with quotes in it
#   syntax         what the reader must get right in Perl and PHP
set -eu
dir=${1:?folder}
kind=${2:?kind}
mkdir -p "$dir"

case "$kind" in
freebsd-1.0.4)
    cat >"$dir/maiad.conf" <<'EOF'
use strict;

# Maia Mailguard's maiad.conf, as FreeBSD's maia-1.0.4 package installed it.

$max_servers = 6;            # number of pre-forked children

$daemon_user  = 'vscan';     # (no default;  customary: vscan or amavis)
$daemon_group = 'vscan';     # (no default;  customary: vscan or amavis)

$MYHOME = '/var/maiad';
$TEMPBASE = "$MYHOME/tmp";

$daemon_chroot_dir = undef;

$X_HEADER_TAG = 'X-Virus-Scanned';
$X_HEADER_LINE = "Maia Mailguard 1.0.4";

$mydomain = 'example.net';
$myhostname = 'mx2.example.net';

$inet_socket_bind = '127.0.0.1';
$inet_socket_port = 10024;
@inet_acl = qw( 127.0.0.1  ::1  192.0.2.25 );

$forward_method = 'smtp:[127.0.0.1]:10025';

$log_level = 0;
$DO_SYSLOG = 1;
$SYSLOG_LEVEL = 'mail.debug';
$LOGFILE = "/var/log/maia/maiad.log";

# Mail stored encrypted
$key_file = '/var/maiad/blowfish.key';

@lookup_sql_dsn = ( ['DBI:Pg:dbname=maia;host=sql1.example.net;port=5432', 'maia', 'S3cret!pw'] );

$enable_db = 1;
$enable_global_cache = 1;

$path = '/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:/usr/bin:/bin';
$file        = '/usr/bin/file';
$gzip        = 'gzip';
$uncompress  = ['uncompress', 'gzip -d', 'zcat'];

$MAXLEVELS = 14;
$MAXFILES = 3000;            # this site's
$MIN_EXPANSION_QUOTA =      100*1024;
$MAX_EXPANSION_QUOTA = 300*1024*1024;

$defang_virus  = 1;
$defang_banned = 1;

$sa_spam_subject_tag = '[SPAM] ';
$sa_mail_body_size_limit = 512*1024;
$sa_local_tests_only = 0;
$sa_timeout = 60;
$sa_auto_whitelist = 1;

@local_domains_acl = qw( .example.net .example.org );

read_hash(\%whitelist_sender, '/usr/local/etc/maia/whitelist');

$this_site_only = 1;

$banned_filename_re = new_RE(
  qr'\.[^./]*\.(exe|vbs|pif|scr|bat|cmd|com|cpl|dll)\.?$'i,
  qr'^\.(exe-ms|lnk)$'i,             # this site's own list
);

@av_scanners = (
  ['ClamAV-clamd',
    \&ask_daemon, ["CONTSCAN {}\n", "/var/run/clamav/clamd.sock"],
    qr/\bOK$/m, qr/\bFOUND$/m,
    qr/^.*?: (?!Infected Archive)(.*) FOUND$/m ],
);

1;  # ensure a defined return
EOF
    cat >"$dir/maia.conf" <<'EOF'
# Maia Mailguard's maia.conf, as FreeBSD's maia-1.0.4 package installed it.
$dsn = 'DBI:Pg:dbname=maia;host=sql1.example.net;port=5432';
$username = 'maia';
$password = 'S3cret!pw';
$script_dir = '/usr/local/share/maia/scripts';
$sa_learn = '/usr/local/bin/sa-learn';
$address_rewriting_type = 4;
$routing_domain = '';
$auth_method = 'imap';
$preserve_case = 0;
$local_cf_dir = undef;
$pid_dir = '/var/run/maia/';
$pq_log_level = 'info';
$log_dir = '/var/log/maia';
$workers = 4;
$key_file = '/var/maiad/blowfish.key';
$default_max_size = 512*1024;
$learning_options = 1;
$autolearn_ham_threshold = -5;
$autolearn_spam_threshold = 10;
$report_options = 0;
$mail_types = 1 + 2 + 4 + 8 + 16;
$base_url = 'https://maia.example.net/maia/';
$template_dir = '/usr/local/etc/maia/templates/';
1;
EOF
    cat >"$dir/config.php" <<'EOF'
<?php
    /*
     * $Id: config.php.dist 1215 2007-11-03 05:02:07Z rjl $
     * Maia Mailguard's config.php, as a 1.0.4 site had it.
     */
    $loglevel = PEAR_LOG_DEBUG;
    $debug_popup = false;
    $default_display_language = "de";
    date_default_timezone_set('America/New_York');
    $default_session_timeout = 30;  // this site's

    $maia_sql_dsn = "pgsql://maia:S3cret%21pw@tcp(sql1.example.net:5432)/maia";

    $chart_font = "/usr/local/share/fonts/site.ttf";

    $address_rewriting_type = 4;
    $routing_domain = "";
    $auth_method = "imap";
    $auth_imap_host = "mail.example.net";
    $auth_imap_port = 993;

    $auth_ldap_server = "hostname";
    $auth_external = "/bin/false";

    $enable_stats_tracking = true;
    if (isset($_SERVER['HTTPS'])) {
        $banner_title = "Example spam filter";
    } else {
        $banner_title = "Example";
    }
    ini_set('memory_limit', '128M');
?>
EOF
    printf '%s\n' 'not a real key, but as long as one: 56 bytes, no zeros..' >"$dir/blowfish.key"
    ;;
linux-1.05)
    cat >"$dir/maiad.conf" <<'EOF'
use strict;
# maiad.conf as Maia 1.05's Linux installer wrote it, with this site's changes.
$max_servers = 3;
$daemon_user  = 'maia';
$daemon_group = 'maia';
$MYHOME = '/var/lib/maia';
$X_HEADER_LINE = "Maia Mailguard 1.05";
$mydomain = 'example.com';
$myhostname = 'filter.example.com';
@lookup_sql_dsn = ( ['DBI:mysql:maia:localhost:3306', 'maia', 'pa55word'] );
$sa_spam_subject_tag = '***SPAM*** ';
$sa_mail_body_size_limit = 2*1024*1024;
$sa_per_user_bayes = 1;
$sa_tag_level_deflt = 3.0;
1;
EOF
    cat >"$dir/maia.conf" <<'EOF'
$dsn = 'DBI:mysql:maia:localhost:3306';
$username = 'maia';
$password = 'pa55word';
$address_rewriting_type = 0;
$auth_method = 'internal';
$base_url = 'http://example.com/';
$sa_per_user_bayes = 1;
1;
EOF
    cat >"$dir/config.php" <<'EOF'
<?php
    $default_display_language = "en";
    date_default_timezone_set("America/Los_Angeles");
    $maia_sql_dsn = 'mysql:host=localhost;dbname=maia;charset=utf8mb4';
    $maia_dbuser = 'maia';
    $maia_dbuser_pass = 'pa55word';
    $auth_method = "internal";
    $sa_per_user_bayes = true;
    $bayes_min_spam_num = 100;
EOF
    ;;
debian-1.0.2)
    # Everything on one host of about 2008, by the instructions of that time.
    cat >"$dir/amavisd.conf" <<'EOF'
use strict;
# amavisd.conf for Maia Mailguard 1.0.2
$MYHOME = '/var/amavisd';
$mydomain = 'example.org';
$myhostname = 'mail.example.org';
$daemon_user  = 'amavis';
$daemon_group = 'amavis';
$max_servers = 4;
$inet_socket_port = 10024;
$forward_method = 'smtp:127.0.0.1:10025';
@lookup_sql_dsn = ( ['DBI:mysql:maia:localhost', 'amavis', 'it\'s "old"'] );
$X_HEADER_LINE = "Maia Mailguard 1.0.2";
$key_file = "$MYHOME/blowfish.key";
$sa_kill_level_deflt = 7.5;
1;
EOF
    cat >"$dir/maia.conf" <<'EOF'
# maia.conf for Maia Mailguard 1.0.2
$dsn = "DBI:mysql:maia:localhost";
$username = "amavis";
$password = "it's \"old\"";
$script_dir = "/var/amavisd/maia/scripts";
$template_dir = "/var/amavisd/maia/templates/";
$base_url = "http://mail.example.org/maia/";
$key_file = "/var/amavisd/blowfish.key";
1;
EOF
    cat >"$dir/config.php" <<'EOF'
<?php
    // Maia Mailguard 1.0.2
    $default_display_language = "en";
    $maia_sql_dsn = "mysql://amavis:it%27s%20%22old%22@localhost/maia";
    $address_rewriting_type = 0;
    $auth_method = "imap";
    $auth_imap_host = "mail.example.org";
    $auth_imap_port = 143;
?>
EOF
    printf '%s\n' 'not a real key either, and as long as the others are too' >"$dir/blowfish.key"
    ;;
syntax)
    # What the reader has to get right: strings and comments holding ; and #,
    # POD, here-documents, lists over several lines, $#, blocks with else,
    # __END__, and PHP's comments, here-documents, ?> and text around it.
    cat >"$dir/maiad.conf" <<'EOF'
use strict;
$sa_spam_subject_tag = 'a;b # not a comment';   # a comment; with ; in it
=pod

$sa_timeout = 1;   (inside POD: not read)

=cut
@viruses_that_fake_sender_maps = (new_RE(
  [ qr'\bEICAR\b'i => 0 ],   # one; two
  [ qr/.*;x/ => 1 ],
));
$notify_virus_admin_templ = <<'EOT';
Line one; still the text
$not_a_variable = 2;
EOT
$MAXFILES = 2000; $MAXLEVELS = 20;
@local_domains_acl = qw(
   .a.example .b.example
);
$x_count = $#av_scanners;
if ($MAXFILES > 10) { $MAXLEVELS = 21; } else { $MAXLEVELS = 22; }
$sa_kill_level_deflt = 6.31;
1;
__END__
$sa_timeout = 99;
EOF
    cat >"$dir/config.php" <<'EOF'
<?php
/* a comment; with $chart_font = 'x'; in it */
$chart_font = "a//b # c";  // comment; with ;
$auth_ldap_query = <<<EOT
(mail=%%USER%%);
EOT;
if ($a) {
  $x = 1;
} elseif ($b) {
  $x = 2;
} else {
  $x = 3;
}
$auth_ldap_version = 3
?>
<p>outside PHP; $auth_ldap_server = 'no';</p>
<?php $auth_ldap_server = 'ldap.example'; ?>
EOF
    ;;
*)
    echo "import-fixture.sh: no such kind: $kind" >&2
    exit 2
    ;;
esac
