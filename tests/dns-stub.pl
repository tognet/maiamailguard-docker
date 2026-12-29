#!/usr/bin/perl
# A DNS resolver for the tests, which answers a few names and refuses to know
# any other, and prints every question it is asked, with who asked:
#   query NAME TYPE from ADDRESS
#
#   STUB_MODE=good    the blocklists' test entries come back listed
#   STUB_MODE=refuse  they come back as the blocklists' refusals
#   STUB_ADDRESS      what whoami.maia-test answers, so that a test can tell
#                     which resolver a container asked
#   STUB_PORT         53 unless set
#   STUB_LISTEN       the address to listen on, 0.0.0.0 unless set
#   STUB_TCP          0: take questions over UDP alone, and refuse TCP
#   STUB_TXT          TXT records, one "NAME TEXT" per line. A NAME that
#                     starts with "*." stands for any name under it that has
#                     no line of its own (as sa-update channels are asked
#                     VERSION.CHANNEL and mirrors.CHANNEL).
#   STUB_A            A records, one "NAME ADDRESS" per line, also for names
#                     that have a TXT record
use strict;
use warnings;
use IO::Socket::INET;
use Net::DNS;
use Net::DNS::Nameserver;

$| = 1;
my $mode = $ENV{STUB_MODE} // 'good';
my $whoami = $ENV{STUB_ADDRESS} // '192.0.2.10';
my %answers = (
    good => { '2.0.0.127.zen.spamhaus.org' => '127.0.0.2', '2.0.0.127.multi.uribl.com' => '127.0.0.14' },
    refuse => { '2.0.0.127.zen.spamhaus.org' => '127.255.255.254', '2.0.0.127.multi.uribl.com' => '127.0.0.1' },
);
die "STUB_MODE must be good or refuse\n" unless $answers{$mode};
my %txt;
for my $line (split /\n/, $ENV{STUB_TXT} // '') {
    next unless $line =~ /^\s*(\S+)\s+(.*?)\s*$/;
    $txt{lc $1} = $2;
}

my %a = map { /^\s*(\S+)\s+(\S+)\s*$/ ? (lc $1, $2) : () } split /\n/, $ENV{STUB_A} // '';

# txt_for NAME: the text of NAME's TXT record, or undef
sub txt_for {
    my ($name) = @_;
    return $txt{$name} if exists $txt{$name};
    my @labels = split /\./, $name;
    while (@labels > 1) {
        shift @labels;
        my $wild = join('.', '*', @labels);
        return $txt{$wild} if exists $txt{$wild};
    }
    return undef;
}

sub reply {
    my ($qname, $qclass, $qtype, $peerhost) = @_;
    print "query $qname $qtype from $peerhost\n";
    my $name = lc $qname;
    my $text = txt_for($name);
    if (defined $a{$name} && $qtype eq 'A') {
        return ('NOERROR', [Net::DNS::RR->new("$qname 60 A $a{$name}")], [], [], { aa => 1 });
    }
    if (defined $text) {
        return ('NOERROR', [Net::DNS::RR->new(name => $qname, ttl => 60, type => 'TXT', txtdata => $text)],
                [], [], { aa => 1 }) if $qtype eq 'TXT';
        return ('NOERROR', [], [], [], { aa => 1 });
    }
    my $address = $name eq 'whoami.maia-test' ? $whoami : $answers{$mode}{$name};
    if (defined $address && $qtype eq 'A') {
        return ('NOERROR', [Net::DNS::RR->new("$qname 60 A $address")], [], [], { aa => 1 });
    }
    return ('NOERROR', [], [], [], { aa => 1 }) if defined $address;
    return ('NXDOMAIN', [], [], [], { aa => 1 });
}

# UDP alone: Net::DNS::Nameserver always listens on both.
if (($ENV{STUB_TCP} // 1) eq '0') {
    my $socket = IO::Socket::INET->new(
        LocalAddr => $ENV{STUB_LISTEN} // '0.0.0.0', LocalPort => $ENV{STUB_PORT} // 53, Proto => 'udp')
        or die "the stub resolver could not start: $@\n";
    print "stub resolver ($mode) is listening, on UDP alone\n";
    while (1) {
        my $peer = $socket->recv(my $data, 4096);
        next unless defined $peer;
        my $query = Net::DNS::Packet->new(\$data) or next;
        my ($question) = $query->question or next;
        my ($rcode, $answer) = reply($question->qname, $question->qclass, $question->qtype, $socket->peerhost);
        my $response = $query->reply;
        $response->header->rcode($rcode);
        $response->header->aa(1);
        $response->push(answer => @$answer);
        $socket->send($response->data, 0, $peer);
    }
}

my $server = Net::DNS::Nameserver->new(
    LocalAddr => [$ENV{STUB_LISTEN} // '0.0.0.0'], LocalPort => $ENV{STUB_PORT} // 53,
    ReplyHandler => \&reply, Verbose => 0) or die "the stub resolver could not start\n";
print "stub resolver ($mode) is listening\n";
if ($server->can('start_server')) {
    $server->start_server(3600);
    sleep 3600;
} else {
    $server->main_loop;
}
