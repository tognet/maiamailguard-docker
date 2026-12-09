#!/usr/bin/perl
# A stand-in for clamd, for the regression tests (tests/regressions.sh): it
# answers "CONTSCAN directory" on /tmp/maia-test-daemon.sock as clamd does
# when it could not read some of the files: an ERROR line for each of those,
# and then "directory: OK" all the same. Here that is every file holding the
# text MAIA-TEST-ERROR; without one, the answer is just "directory: OK".
use strict;
use warnings;
use IO::Socket::UNIX;
use File::Find;

my $path = '/tmp/maia-test-daemon.sock';
unlink $path;
my $server = IO::Socket::UNIX->new(Local => $path, Listen => 5) or die "$path: $!\n";
chmod 0777, $path;
while (my $client = $server->accept) {
    my $request = <$client> // '';
    my ($dir) = $request =~ /^n?CONTSCAN (.+?)\r?\n?\z/;
    my @errors;
    if (defined $dir && -d $dir) {
        find({ no_chdir => 1, wanted => sub {
            return unless -f $_;
            open(my $fh, '<', $_) or return;
            local $/; my $text = <$fh>;
            push @errors, $_ if defined $text && index($text, 'MAIA-TEST-ERROR') >= 0;
        } }, $dir);
    }
    print $client "$_: Can't open file or directory ERROR\n" for @errors;
    print $client(($dir // '?') . ": OK\n");
    close $client;
}
