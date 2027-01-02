package MaiaMail;
# Outgoing mail for Maia's scripts in the container.
#
# Upstream's scripts open a plain SMTP connection, without encryption or login,
# to the server stored in Maia's System Configuration. That server is normally
# the mail server's listener that skips the filter, and rescued mail must keep
# going there. Mail that Maia writes itself (digests, reminders, new-account
# mail) can instead go through the server set with MAIA_SMTP_*, with STARTTLS
# or SSL and an optional login.
#
# The image changes one line in each such script: where it said
#   Net::SMTP->new($smtp_server, Port => $smtp_port)
# it now says
#   MaiaMail::connect($smtp_server, $smtp_port)
# and where it said (a Maia source whose scripts greet the mail server with
# the host's name)
#   Net::SMTP->new($smtp_server, Port => $smtp_port, Hello => smtp_hello())
# it now says
#   MaiaMail::connect($smtp_server, $smtp_port, smtp_hello())
# With no MAIA_SMTP_HOST, connect() does exactly what the original line did.
#
# The settings arrive as $maia_smtp_* variables in /etc/maia/maia.conf, written
# there by maia-write-conf; the scripts have loaded that file by the time they
# send mail.
use strict;
use warnings;
no warnings 'once';
use Net::SMTP;

# settings(): undef without MAIA_SMTP_HOST, else a hash reference.
sub settings {
    my $host = $main::maia_smtp_host;
    return undef unless defined $host && $host ne '';
    my $security = lc(defined $main::maia_smtp_security ? $main::maia_smtp_security : 'starttls');
    my %default_port = (none => 25, starttls => 587, ssl => 465);
    return {
        host      => $host,
        security  => $security,
        port      => $main::maia_smtp_port || $default_port{$security} || 587,
        user      => defined $main::maia_smtp_user ? $main::maia_smtp_user : '',
        password  => defined $main::maia_smtp_password ? $main::maia_smtp_password : '',
        verify    => defined $main::maia_smtp_tls_verify ? $main::maia_smtp_tls_verify : 1,
        ca_file   => $main::maia_smtp_ca_file,
        peer_name => $main::maia_smtp_tls_peer_name,
        helo      => $main::maia_smtp_helo,
        timeout   => $main::maia_smtp_timeout || 30,
    };
}

# describe(): one line for people, or undef without MAIA_SMTP_HOST.
sub describe {
    my $s = settings() or return undef;
    my %name = (none => 'no encryption', starttls => 'STARTTLS', ssl => 'SSL');
    my $text = "$s->{host} port $s->{port}, " . ($name{ $s->{security} } || "unknown security '$s->{security}'");
    $text .= $s->{user} ne '' ? ", login as $s->{user}" : ', no login';
    $text .= ', certificate not verified' if $s->{security} ne 'none' && !$s->{verify};
    return $text;
}

sub _fail {
    my ($s, $smtp, $what) = @_;
    my $detail = '';
    if ($smtp) {
        my $message = join(' ', map { my $line = $_; $line =~ s/\s+$//; $line } $smtp->message);
        $detail = ': ' . ($smtp->code || '') . " $message" if $message ne '';
        $smtp->quit;
    }
    if ($detail eq '' && defined $IO::Socket::SSL::SSL_ERROR && $IO::Socket::SSL::SSL_ERROR ne '') {
        $detail = ": $IO::Socket::SSL::SSL_ERROR";
    }
    $detail = ": $@" if $detail eq '' && $@;
    warn "maia: outgoing mail through $s->{host} port $s->{port}: $what$detail\n";
    return undef;
}

# connect(SERVER, PORT[, HELLO]): a Net::SMTP connection ready for MAIL FROM,
# or undef. SERVER and PORT are the values from System Configuration; they are
# used only when MAIA_SMTP_HOST is not set. HELLO is the name the script greets
# the mail server with, where it gives one; MAIA_SMTP_HELO comes first.
sub connect {
    my ($config_server, $config_port, $hello) = @_;
    my @hello = defined $hello && $hello ne '' ? (Hello => $hello) : ();
    my $s = settings();
    return Net::SMTP->new($config_server, Port => $config_port, @hello) unless $s;

    if ($s->{security} !~ /^(?:none|starttls|ssl)$/) {
        return _fail($s, undef, "MAIA_SMTP_SECURITY must be none, starttls or ssl, not '$s->{security}'");
    }

    my %tls;
    if ($s->{security} ne 'none') {
        if ($s->{verify}) {
            $tls{SSL_verify_mode}   = 1;    # verify the server's certificate
            $tls{SSL_ca_file}       = $s->{ca_file} if defined $s->{ca_file} && $s->{ca_file} ne '';
            $tls{SSL_verifycn_name} = $s->{peer_name} if defined $s->{peer_name} && $s->{peer_name} ne '';
        } else {
            $tls{SSL_verify_mode} = 0;
        }
    }

    my %options = (Port => $s->{port}, Timeout => $s->{timeout}, @hello);
    $options{Hello} = $s->{helo} if defined $s->{helo} && $s->{helo} ne '';
    %options = (%options, SSL => 1, %tls) if $s->{security} eq 'ssl';

    my $smtp = Net::SMTP->new($s->{host}, %options)
        or return _fail($s, undef, 'cannot connect');

    if ($s->{security} eq 'starttls') {
        $smtp->starttls(%tls)
            or return _fail($s, $smtp, 'STARTTLS failed');
    }
    if ($s->{user} ne '') {
        $smtp->auth($s->{user}, $s->{password})
            or return _fail($s, $smtp, "login as $s->{user} failed");
    }
    return $smtp;
}

1;
