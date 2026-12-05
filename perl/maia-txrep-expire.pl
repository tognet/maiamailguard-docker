#!/usr/bin/perl
# maia-txrep-expire.pl DAYS
#
# Removes from SpamAssassin's sender reputation (the "txrep" table in the Maia
# database) every sender that has not been seen for DAYS days. SpamAssassin
# never removes entries from this table itself, so without this it only grows.
#
# maia-cron runs it once a week (MAIA_TXREP_EXPIRE_DAYS, 120 unless set), the
# way upstream's scripts run: as the "maia" user, with the database settings
# from /etc/maia/maia.conf. By hand:
#   docker compose exec maia-cron maia-cron-run maia-txrep-expire.pl 120
use strict;
use warnings;
use DBI;

our ($dsn, $username, $password);

my $days = shift @ARGV;
die "usage: maia-txrep-expire.pl DAYS (a whole number, at least 1)\n"
    unless defined $days && $days =~ /^[0-9]+\z/ && $days >= 1;

my $config_file = '/etc/maia/maia.conf';
unless (my $rv = do $config_file) {
    die "Couldn't parse $config_file: $@\n" if $@;
    die "Couldn't open $config_file\n" if !defined($rv) || !$rv;
}
die "Missing \$dsn, \$username or \$password in $config_file\n"
    unless defined $dsn && defined $username && defined $password;

my $dbh = DBI->connect($dsn, $username, $password, { PrintError => 0, RaiseError => 1 })
    or die "Can't connect to the Maia database: $DBI::errstr\n";

# The same statement SpamAssassin's own notes give (sql/README.txrep), in the
# form each database understands.
my $removed = $dbh->do(
    $dsn =~ /^DBI:Pg/i
        ? "DELETE FROM txrep WHERE last_hit <= (now() - CAST(? AS integer) * INTERVAL '1 day')"
        : "DELETE FROM txrep WHERE last_hit <= (now() - INTERVAL ? DAY)",
    undef, $days);
$removed = 0 if !defined $removed || $removed eq '0E0';
my ($left) = $dbh->selectrow_array('SELECT COUNT(*) FROM txrep');
print "removed $removed sender(s) not seen for $days days; $left remain\n";
$dbh->disconnect;
exit 0;
