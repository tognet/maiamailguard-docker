#!/usr/bin/perl
# tests/old-database.pl KIND LAYOUT
#     Prints the SQL of an old Maia database: its tables and a few rows of each,
#     with what old databases hold: mail that is no text, subjects in more than
#     one encoding, dates of zero, addresses as text. KIND is mysql or pgsql;
#     LAYOUT is 1.0.2a (schema version 9: mail and addresses are text, some
#     columns are missing) or 1.0 (version 15).
# tests/old-database.pl --check KIND LAYOUT
#     Looks whether all of it arrived in the database that MAIA_DB_TYPE,
#     MAIA_DB_HOST and the like name, as maia-db-import should bring it there
#     from one of KIND and LAYOUT: "ok" and "FAIL" lines.
#
# Runs under the Perl of Debian lenny (5.10) as well: without modules, but for
# --check. MAIA_TEST_RULES=no: the new database has none of SpamAssassin's rules.
use strict;
use warnings;
my $check = @ARGV && $ARGV[0] eq '--check' ? shift @ARGV : '';
my ($kind, $layout) = @ARGV;
die "usage: old-database.pl [--check] mysql|pgsql 1.0.2a|1.0\n" unless defined $layout && $kind =~ /^(?:mysql|pgsql)\z/ && $layout =~ /^1\.0(?:\.2a)?\z/;
my $mysql = $kind eq 'mysql';
my $old = $layout eq '1.0.2a';

# --- the messages ---------------------------------------------------------------
# Every byte there is; without the zero where the mail is in a text column.
my $bytes = join '', map { chr } ($old ? 1 : 0) .. 255;
my $first = "From: friend\@example.com\r\nSubject: all bytes\r\n\r\n$bytes\r\nC:\\new\\table 'quoted' \"twice\" \\' \\\\ \\001 \$1\r\n";
my $large = "Subject: many lines\r\n\r\n" . join('', map { "line $_ of a long message, with a \\ and a ' in it\r\n" } 1 .. 45000);
my %mail = (10 => $first, 11 => "Subject: plain\r\n\r\nplain\r\n", 12 => $large);
my %subject = (10 => "Gr\xc3\xbc\xc3\x9fe, \xe4\xb8\x96\xe7\x95\x8c", 11 => "Gr\xfc\xdfe \x80 50", 12 => 'many lines');
my %subject_now = (10 => $subject{10}, 11 => "Gr\xc3\xbc\xc3\x9fe \xe2\x82\xac 50", 12 => 'many lines');
my %sender = (10 => "m\xc3\xbcller\@example.com", 11 => 'friend@example.com', 12 => '');
my @tokens = map { my $n = $_; join '', map { chr(1 + ($n * (7 + 13 * $_) + $_ * 31) % ($_ == 4 ? 30 : 255)) } 0 .. 4 } 1 .. 400;
my $token64 = sub { my ($c) = @_; return $c x 64 };

if (!$check) {
    binmode(STDOUT);
    my $dir = $0; $dir =~ s{[^/]*\z}{};
    open(my $in, '<', "${dir}old-schema/maia-1.0-$kind.sql") or die "$dir: $!\n";
    my $schema = do { local $/; <$in> };
    if ($old) {
        # Back to the layout of 1.0.2a
        $schema =~ s/^\s*(?:routing_domain|transport|signedby|lastupdate|autolearn_status)\s[^\n]*\n//mg;
        $schema =~ s/^CREATE INDEX maia_(?:domains_idx_routing_domain|mail_idx_(?:sender_email|subject|score))\b[^\n]*\n//mg;
        $schema =~ s/(\n[^\n]*),(\s*\n\)(?: ENGINE[^\n]*)?;)/$1$2/g;    # a comma that is the last one now
        $schema =~ s/, signedby//g;
        $schema =~ s/\(domain, routing_domain\) VALUES \('\@\.', '\*'\)/(domain) VALUES ('\@.')/;
        $schema =~ s/\(id, domain, routing_domain\) VALUES \(DEFAULT, '\@\.', '\*'\)/(id, domain) VALUES (DEFAULT, '\@.')/;
        $schema =~ s/INSERT INTO schema_info VALUES\(15\)/INSERT INTO schema_info VALUES(9)/;
        if ($mysql) {
            $schema =~ s/varbinary\(255\)/varchar(255)/g;
            $schema =~ s/longblob/longtext/g;
            $schema =~ s/\bblob\b/text/ig;
            $schema =~ s/binary\(5\)/char(5)/g;
            $schema =~ s/totscore(\s+)float NOT NULL default '0'/totscore$1float default '0'/;
        } else {
            $schema =~ s/CREATE FUNCTION awl_stamp.*?LANGUAGE plpgsql;\n//s;
            $schema =~ s/CREATE TRIGGER awl_stamp.*?;\n//s;
            # (bayes_token had bytes already)
            my ($before, $token, $after) = $schema =~ /\A(.*)(CREATE TABLE bayes_token.*?;\n)(.*)\z/s;
            s/\bBYTEA\b/TEXT/g for $before, $after;
            $schema = $before . $token . $after;
        }
    }
    $schema =~ s/ COLLATE utf8_unicode_ci//g;
    # PostgreSQL 8.3 has no plpgsql until it is asked for; 9 has it.
    $schema =~ s/^CREATE OR REPLACE FUNCTION put_tokens.*?LANGUAGE 'plpgsql';\n//ms if !$mysql;
    print $mysql ? "SET NAMES latin1;\n" : "SET client_encoding = 'LATIN1';\n";
    print $schema;

    # A text as SQL, in latin1: one character for each byte. The server makes of
    # it what it made of what maiad sent.
    my $text = sub {
        my ($s) = @_;
        return 'NULL' unless defined $s;
        if ($mysql) { $s =~ s/([\\'])/\\$1/g; $s =~ s/\n/\\n/g; $s =~ s/\r/\\r/g; $s =~ s/\0/\\0/g; return "'$s'"; }
        $s =~ s/\\/\\\\/g; $s =~ s/'/''/g; $s =~ s/\r/\\r/g;
        return "E'$s'";
    };
    my $raw = sub {
        my ($s) = @_;
        return '0x' . unpack('H*', $s) if $mysql && length $s;
        return "''" if $mysql;
        return "decode('" . unpack('H*', $s) . "', 'hex')";
    };
    my $data = $old ? $text : $raw;
    my $tok = $old && $mysql ? $text : $raw;
    my $address = $old ? $text : $raw;
    print "INSERT INTO maia_domains (id, domain) VALUES (2, '\@example.org'), (3, '\@example.net');\n";
    print "UPDATE maia_domains SET routing_domain = 'example.org', transport = 'smtp:[10.0.0.9]' WHERE id = 2;\n" unless $old;
    print "INSERT INTO policy (id, policy_name, virus_lover, spam_lover, spam_kill_level) VALUES (2, '\@example.org', 'N', 'N', 6.5), (3, 'alice', 'N', 'N', 5.25), (4, 'bob', 'N', 'Y', NULL);\n";
    print "INSERT INTO users (id, priority, policy_id, email, maia_user_id, maia_domain_id) VALUES (2, 2, 2, " . $address->('@example.org') . ", 2, 2), "
        . "(3, 7, 3, " . $address->('alice@example.org') . ", 3, 2), (4, 7, 4, " . $address->('bob@example.org') . ", 4, 2), (5, 7, 3, " . $address->('alias@example.net') . ", 3, 3);\n";
    print "INSERT INTO maia_users (id, user_name, user_level, primary_email_id, theme_id, password, language) VALUES (2, '\@example.org', 'U', 2, 1, NULL, 'en'), "
        . "(3, 'alice', 'S', 3, 3, NULL, 'de'), (4, 'bob\@example.org', 'U', 4, 2, '5f4dcc3b5aa765d61d8327deb882cf99', 'en');\n";
    print "INSERT INTO maia_themes VALUES (3, 'Gone', 'gone_for_good');\n";
    print "INSERT INTO maia_domain_admins VALUES (2, 3);\n";
    print "INSERT INTO mailaddr (id, priority, email) VALUES (1, 7, " . $address->('friend@example.com') . "), (2, 5, " . $address->('@spam.example') . ");\n";
    print "INSERT INTO wblist (rid, sid, wb) VALUES (3, 1, 'W'), (4, 2, 'B');\n";
    for my $id (sort keys %mail) {
        print "INSERT INTO maia_mail (id, received_date, size, sender_email, envelope_to, subject, contents, score) VALUES ($id, '2010-03-28 02:30:0" . ($id - 10) . "', "
            . length($mail{$id}) . ', ' . $data->($sender{$id}) . ', ' . $data->('<alice@example.org>') . ', ' . $text->($subject{$id}) . ', ' . $data->($mail{$id}) . ", 7.25);\n";
    }
    print "INSERT INTO maia_mail_recipients (mail_id, recipient_id, type, token) VALUES (10, 3, 'S', '" . $token64->('a') . "'), (11, 4, 'V', '" . $token64->('b') . "'), (12, 3, 'H', '" . $token64->('c') . "');\n";
    print "INSERT INTO maia_sa_rules (id, rule_name, rule_description, rule_score_3, rule_count) VALUES (7, 'BAYES_99', 'as it was', 3.5, 12), (8, 'SITE_RULE', " . $text->("our own r\xc3\xbcle") . ", 2, 3);\n";
    print "INSERT INTO maia_sa_rules_triggered VALUES (10, 7, 3.5), (10, 8, 2);\n";
    print "INSERT INTO maia_viruses (id, virus_name, count) VALUES (1, 'Eicar-Test', 5);\nINSERT INTO maia_virus_aliases VALUES (1, 'EICAR');\nINSERT INTO maia_viruses_detected VALUES (11, 1);\n";
    print "INSERT INTO maia_banned_attachments_found VALUES (12, " . $text->("caf\xe9.exe") . ", 'exe');\n";
    print "INSERT INTO maia_stats (user_id, oldest_ham_date, total_ham_items, total_ham_size, lowest_ham_score) VALUES (3, '2009-01-02 03:04:05', 1234, 9876543210, -2.5), (4, NULL, 0, 0, 0);\n";
    print "INSERT INTO maia_stats_history (id, user_id, taken_at, total_spam_items) VALUES (1, 3, '2010-01-01 00:00:00', 7), (2, 3, '2010-01-01 01:00:00', 8);\n";
    print "INSERT INTO maia_tokens (id, token_system, token, data, expires) VALUES (5, 'digest', '" . $token64->('d') . "', " . $data->('a:1:{s:1:"x";i:1;}') . ', ' . ($mysql ? "'0000-00-00 00:00:00'" : "'2010-02-03 04:05:06.789'") . ");\n";
    print "INSERT INTO bayes_vars (id, username, spam_count, ham_count, token_count) VALUES (1, 'vscan', 500, 400, 400);\n";
    print "INSERT INTO bayes_token (id, token, spam_count, ham_count, atime) VALUES " . join(', ', map { '(1, ' . $tok->($_) . ', 2, 1, 1262304000)' } @tokens) . ";\n";
    print "INSERT INTO bayes_seen (id, msgid, flag) VALUES (1, 'one\@sa_generated', 's');\n";
    print "INSERT INTO awl (username, email, ip, count, totscore) VALUES ('vscan', " . $data->('friend@example.com') . ", '10.1', 5, -3.25), ('vscan', " . $data->('odd@example.com') . ", 'none', 1, " . ($old && $mysql ? 'NULL' : 0) . ");\n";
    print "UPDATE maia_config SET admin_email = 'postmaster\@example.org', banner_title = " . $text->("Filter f\xfcr alle") . ", reminder_template_file = 'old-reminder.tpl', smtp_server = 'old.example.org', size_limit = " . ($old ? 1000000 : 5000000) . ", key_file = '/old/key';\n";
    print "CREATE TABLE site_notes (id INT, note VARCHAR(20));\nINSERT INTO site_notes VALUES (1, 'not of Maia''s');\n";
    print "COMMIT;\n" if $mysql;
    exit 0;
}

# --- did it arrive? -----------------------------------------------------------------
require DBI;
my $to_mysql = ($ENV{MAIA_DB_TYPE} || 'mysql') eq 'mysql';
my ($dsn) = $to_mysql ? "DBI:mysql:database=$ENV{MAIA_DB_NAME};host=$ENV{MAIA_DB_HOST};port=" . ($ENV{MAIA_DB_PORT} || 3306)
                      : "DBI:Pg:dbname=$ENV{MAIA_DB_NAME};host=$ENV{MAIA_DB_HOST};port=" . ($ENV{MAIA_DB_PORT} || 5432);
my $dbh = DBI->connect($dsn, $ENV{MAIA_DB_USER}, $ENV{MAIA_DB_PASSWORD}, { RaiseError => 1, PrintError => 0 });
if ($to_mysql) { $dbh->do('SET NAMES utf8mb4'); } else { $dbh->{pg_enable_utf8} = 0; $dbh->do("SET client_encoding = 'UTF8'"); }
my ($failures, $rules_too) = (0);
sub is {
    my ($what, $got, $want) = @_;
    $_ = defined $_ ? $_ : 'NULL' for $got, $want;
    if ($got eq $want) { print "ok   - $what\n"; return; }
    $failures++;
    my $at = 0;
    $at++ while $at < length($got) && $at < length($want) && substr($got, $at, 1) eq substr($want, $at, 1);
    my $show = sub { my $s = substr($_[0], $at > 20 ? $at - 20 : 0, 60); $s =~ s/([^ -~])/sprintf '\\x%02x', ord $1/ge; $s };
    printf "FAIL - %s: %d bytes for %d, different at %d: %s for %s\n", $what, length $got, length $want, $at, $show->($got), $show->($want);
}
# (PostgreSQL writes a number's zeros out: 6.500)
sub plain { my ($v) = @_; return 'NULL' unless defined $v; $v =~ s/\A(-?\d+\.\d*?)0+\z/$1/; $v =~ s/\A(-?\d+)\.\z/$1/; return $v; }
sub one { my ($sql) = @_; return join '|', map { plain($_) } map { @$_ } @{ $dbh->selectall_arrayref($sql) }; }
for my $id (sort keys %mail) {
    my ($contents, $sender, $subject, $date) = $dbh->selectrow_array("SELECT contents, sender_email, subject, received_date FROM maia_mail WHERE id = $id");
    is("message $id has every byte (" . length($mail{$id}) . ')', $contents, $mail{$id});
    is("its sender, subject and date", "$sender|$subject|$date", "$sender{$id}|" . $subject_now{$id} . '|2010-03-28 02:30:0' . ($id - 10));
}
is('domains, with the routing domain and the route', one("SELECT id, domain, routing_domain, transport FROM maia_domains ORDER BY id"),
    '1|@.|*|:|2|@example.org|example.org|' . ($old ? ':' : 'smtp:[10.0.0.9]') . '|3|@example.net|' . ($old ? 'example.net' : '') . '|:');
is('addresses', one('SELECT id, email, policy_id, maia_user_id FROM users ORDER BY id'), '1|@.|1|1|2|@example.org|2|2|3|alice@example.org|3|3|4|bob@example.org|4|4|5|alias@example.net|3|3');
is('accounts, with a theme that is here', one('SELECT u.id, user_name, user_level, password, u.theme_id, path FROM maia_users u JOIN maia_themes t ON t.id = u.theme_id ORDER BY u.id'), '1|@.|U|NULL|1|ocean_surf|2|@example.org|U|NULL|1|ocean_surf|3|alice|S|NULL|1|ocean_surf|4|bob@example.org|U|5f4dcc3b5aa765d61d8327deb882cf99|2|desert_sand');
is('policies', one('SELECT policy_name, spam_lover, spam_kill_level FROM policy WHERE id > 1 ORDER BY id'), '@example.org|N|6.5|alice|N|5.25|bob|Y|NULL');
is('lists and administrators', one("SELECT rid, email, wb FROM wblist w JOIN mailaddr m ON m.id = w.sid ORDER BY rid") . one('SELECT * FROM maia_domain_admins'), '3|friend@example.com|W|4|@spam.example|B2|3');
is('the quarantine', one('SELECT mail_id, recipient_id, type FROM maia_mail_recipients ORDER BY mail_id'), '10|3|S|11|4|V|12|3|H');
my $met = one('SELECT rule_name, t.rule_score, rule_count, rule_description FROM maia_sa_rules_triggered t JOIN maia_sa_rules r ON r.id = t.rule_id ORDER BY rule_name DESC');
$rules_too = ($ENV{MAIA_TEST_RULES} || '') ne 'no';
$met =~ s/(BAYES_99\|3\.50*\|12\|)(?!as it was).*/$1current/ if $rules_too;
$met =~ s/as it was\z/current/ unless $rules_too;
is('the rules a message met, under their names', $met, "SITE_RULE|2|3|our own r\xc3\xbcle|BAYES_99|3.5|12|current");
is("and today's rules are there", one("SELECT COUNT(*) FROM maia_sa_rules") > 500 ? "yes" : "no", "yes") if $rules_too;
is('viruses and attachments', one('SELECT virus_name, count, virus_alias, mail_id FROM maia_viruses v JOIN maia_virus_aliases a ON a.virus_id = v.id JOIN maia_viruses_detected d ON d.virus_id = v.id')
    . one('SELECT file_name FROM maia_banned_attachments_found'), "Eicar-Test|5|EICAR|11caf\xc3\xa9.exe");
is('statistics', one('SELECT user_id, oldest_ham_date, total_ham_size, lowest_ham_score FROM maia_stats ORDER BY user_id') . one('SELECT COUNT(*) FROM maia_stats_history'),
    '3|2009-01-02 03:04:05|9876543210|-2.5|4|NULL|0|02');
is("SpamAssassin's data", one('SELECT username, token_count FROM bayes_vars') . one('SELECT COUNT(*), SUM(spam_count) FROM bayes_token') . one('SELECT msgid FROM bayes_seen'), 'vscan|400400|800one@sa_generated');
is('every token of it', join('', sort map { $_->[0] } @{ $dbh->selectall_arrayref('SELECT token FROM bayes_token') }), join('', sort @tokens));
is('senders', one('SELECT username, email, ip, count, totscore, signedby FROM awl ORDER BY email'), 'vscan|friend@example.com|10.1|5|-3.25||vscan|odd@example.com|none|1|0|');
is('a date of zero', one('SELECT expires FROM maia_tokens'), $mysql ? '1970-01-01 00:00:01' : '2010-02-03 04:05:06');
my $config = one('SELECT admin_email, banner_title, size_limit, key_file, reminder_template_file, smtp_server FROM maia_config');
# (1 MB was the limit that every old Maia had: the new one's own takes its place)
my $limit = 5000000;
if ($old) {
    my ($default) = one("SELECT column_default FROM information_schema.columns WHERE LOWER(table_name) = 'maia_config' AND LOWER(column_name) = 'size_limit'"
        . ($to_mysql ? ' AND table_schema = DATABASE()' : '')) =~ /(\d+)/;
    $limit = $default;
}
is('settings: those of the site', $config =~ /^(.*?\|.*?\|.*?)\|/ ? $1 : $config, "postmaster\@example.org|Filter f\xc3\xbcr alle|$limit");
is('and not those of the old host', $config =~ m{/old/key|old-reminder|old\.example\.org\z} ? $config : 'not there', 'not there');
is('the schema version', one('SELECT MAX(version) FROM schema_info'), 15);
# The next rows get numbers of their own.
$dbh->do("INSERT INTO maia_viruses (virus_name) VALUES ('Next')");
is('new rows come after the old ones', one("SELECT id FROM maia_viruses WHERE virus_name = 'Next'") > 1 ? 'yes' : 'no', 'yes');
$dbh->do("DELETE FROM maia_viruses WHERE virus_name = 'Next'");
exit($failures ? 1 : 0);
