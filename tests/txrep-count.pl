#!/usr/bin/perl
# Does SpamAssassin count right in TxRep's table, with the settings and the
# modules of the image this runs in? For tests/run.sh, which runs it in
# maia-cron, as Maia's account:
#
#   perl txrep-count.pl FOLDER [as-it-comes]
#
# FOLDER is SpamAssassin's settings folder, with the generated
# 10_maia_txrep.cf. Forty messages of one sender are scanned, signed (DKIM) by
# one domain, by two or by none, and with and without SPF, as real mail is;
# each scores -5. So every record has to average -5: SpamAssassin up to 4.0.3
# writes one record's count into another. "as-it-comes" sets back the two
# settings that avoid that, which leaves it to SpamAssassin's own fix.
#
# It counts under a name of its own, and takes that out again.
use strict;
use warnings;
use DBI;
use File::Temp qw(tempdir);
use Mail::SpamAssassin;

my ($folder, $as_it_comes) = @ARGV;
my $name = 'maia-test-count';
open(my $in, '<', "$folder/10_maia_txrep.cf") or die "$folder/10_maia_txrep.cf: $!\n";
my $settings = join('', <$in>);
close $in;
my %set = $settings =~ /^(user_awl_\w+)\s+(.+?)\s*$/mg;
my $dbh = DBI->connect(@set{qw(user_awl_dsn user_awl_sql_username user_awl_sql_password)},
    { RaiseError => 1, PrintError => 0, AutoCommit => 1 });
my $clear = sub { $dbh->do("DELETE FROM txrep WHERE username = ?", undef, $name) };
$clear->();

# What DKIM and SPF would find, taken from headers.
package TestSigners;
our @ISA = ('Mail::SpamAssassin::Plugin');
sub new { my ($class, $main) = @_; return bless Mail::SpamAssassin::Plugin->new($main), $class }
sub parsed_metadata {
    my ($self, $opts) = @_;
    my $pms = $opts->{permsgstatus};
    my $signers = $pms->get('X-Test-Signers', '');
    $signers =~ s/\s+$//;
    $pms->set_tag('DKIMDOMAIN', $signers) if $signers ne '';
    ($pms->{spf_pass}, $pms->{spf_sender}) = (1, 'news@shop.example') if $pms->get('X-Test-SPF', '') =~ /pass/;
    return 1;
}
package main;

my $etc = tempdir(CLEANUP => 1);
open(my $out, '>', "$etc/test.cf") or die "$etc/test.cf: $!\n";
print $out "loadplugin Mail::SpamAssassin::Plugin::Check\n",
    "loadplugin Mail::SpamAssassin::Plugin::TxRep\n",
    $settings, "user_awl_sql_override_username $name\n",
    ($as_it_comes ? "auto_welcomelist_distinguish_signed 1\ntxrep_spf 1\n" : ''),
    <<'CF';
use_bayes 0
dns_available no
txrep_track_messages 0
header   TXREP   eval:check_senders_reputation()
priority TXREP   1000
tflags   TXREP   userconf noautolearn
header   MINUS5  Subject =~ /minus five/
score    MINUS5  -5
CF
close $out;
my $sa = Mail::SpamAssassin->new({
    rules_filename => '/dev/null', site_rules_filename => $etc, userprefs_filename => '/dev/null',
    userstate_dir => $etc, dont_copy_prefs => 1, local_tests_only => 1, username => 'maia',
});
$sa->init(1);
$sa->{plugins}->register_plugin(TestSigners->new($sa));

my @kinds = (['shop.example', ''], ['shop.example esp.example', 'pass'], ['', 'pass'], ['', ''], ['shop.example esp.example', '']);
for my $i (1 .. 40) {
    my ($signers, $spf) = @{ $kinds[$i % @kinds] };
    my $mail = $sa->parse(join("\n",
        "Received: from mail.shop.example (mail.shop.example [198.51.100.7]) by mx.example.com with ESMTP id x$i; Sat, 26 Dec 2026 10:00:00 +0000",
        'From: Shop <news@shop.example>', 'To: ann@example.com', "Subject: minus five $i",
        "Message-ID: <count$i\@shop.example>", 'Date: Sat, 26 Dec 2026 10:00:00 +0000',
        ($signers ne '' ? "X-Test-Signers: $signers" : ()), ($spf ne '' ? "X-Test-SPF: $spf" : ()),
        '', "Hello, number $i", ''));
    my $status = $sa->check($mail);
    $status->finish;
    $mail->finish;
}
$sa->finish;

my $rows = $dbh->selectall_arrayref(
    "SELECT email, ip, signedby, msgcount, totscore FROM txrep WHERE username = ? ORDER BY email, ip, signedby", undef, $name);
$clear->();
my $by_signer = grep { $_->[2] ne '' } @$rows;
my @wrong = grep { $_->[3] < 1 || abs($_->[4] / $_->[3] + 5) > 0.01 } @$rows;
printf "%d records, %d by signer, %d wrong\n", scalar @$rows, $by_signer, scalar @wrong;
printf "  %s, ip %s, signer '%s': %d messages, total %s\n", @$_ for @wrong;
exit(@$rows && !@wrong ? 0 : 1);
