#!/bin/sh
# tests/sa-old-fixture.sh DIR
#
# Writes into DIR a SpamAssassin folder as an older Maia installation can
# leave it, for the tests of maia-scan's maia-sa-clean (tests/run.sh):
#   local.cf         the database and tool settings of the old host, a
#                    resolver, a deprecated setting, an AWL setting the
#                    filter cannot read, a score for a rule that no longer
#                    exists, one for a rule SpamAssassin 4 renamed, a score
#                    inside "ifplugin" for a plugin that is not there, and
#                    a rule of its own, which must fire afterwards
#   dnswl.cf         an old copy of a rule SpamAssassin has itself now, with
#                    a score of its own
#   KAM.cf           a stand-in for a hand-made copy of KAM's rules
#   v310.pre         one of SpamAssassin's own .pre files, loading AWL
#   oldplugin.pre    a plugin of the old host's own, by its old path
#   MaiaOldTest.pm   that plugin
#   local.cf.sample, FuzzyOcr.words, archived/   not read by SpamAssassin
set -eu
dir=${1:?usage: sa-old-fixture.sh DIR}
mkdir -p "$dir/archived"
cat >"$dir/local.cf" <<'CF'
# The old host's own settings.
required_score 4.5
bayes_store_module Mail::SpamAssassin::BayesStore::PgSQL
bayes_sql_dsn DBI:Pg:dbname=maia;host=old-db.example.com
bayes_sql_username maia
bayes_sql_password old-password
bayes_sql_override_username vscan
user_awl_dsn DBI:Pg:dbname=maia;host=old-db.example.com
user_awl_sql_override_username vscan
dcc_path /usr/local/bin/dccproc
pyzor_path /usr/local/bin/pyzor
pyzor_max 1
dns_server 192.0.2.53
auto_whitelist_factor 0.5
score MAIA_OLD_GONE_RULE 2.0
score USER_IN_WHITELIST -6.0
ifplugin Mail::SpamAssassin::Plugin::MaiaNoSuchPlugin
score MAIA_OLD_PLUGIN_RULE 1.0
endif
header   MAIA_OLD_OWN_RULE Subject =~ /Maia old rule test/
describe MAIA_OLD_OWN_RULE A rule from the old host's local.cf
score    MAIA_OLD_OWN_RULE 0.3
CF
cat >"$dir/dnswl.cf" <<'CF'
# An old copy of the DNSWL rules, which SpamAssassin has itself now.
header RCVD_IN_DNSWL_HI eval:check_rbl_sub('dnswl-firsttrusted', '127.0.\d+.3')
describe RCVD_IN_DNSWL_HI Sender listed at https://www.dnswl.org/, high trust
tflags RCVD_IN_DNSWL_HI nice net
score RCVD_IN_DNSWL_HI -42
CF
cat >"$dir/KAM.cf" <<'CF'
# A stand-in for a copy of KAM's rules.
header   KAM_MAIA_TEST Subject =~ /Maia KAM stand-in/
score    KAM_MAIA_TEST 0.1
CF
cat >"$dir/v310.pre" <<'CF'
loadplugin Mail::SpamAssassin::Plugin::AWL
loadplugin Mail::SpamAssassin::Plugin::Pyzor
CF
cat >"$dir/oldplugin.pre" <<'CF'
loadplugin MaiaOldTest /etc/mail/spamassassin/MaiaOldTest.pm
CF
cat >"$dir/MaiaOldTest.pm" <<'PM'
package MaiaOldTest;
# A plugin of the old host's own; it does nothing.
use strict;
use warnings;
use Mail::SpamAssassin::Plugin;
our @ISA = qw(Mail::SpamAssassin::Plugin);
sub new {
    my ($class, $mailsa) = @_;
    my $self = $class->SUPER::new($mailsa);
    bless($self, $class);
    return $self;
}
1;
PM
echo '# the sample' >"$dir/local.cf.sample"
echo 'viagra' >"$dir/FuzzyOcr.words"
echo 'body OLD_ARCHIVED /x/' >"$dir/archived/old.cf"
chmod -R a+rX "$dir"
