# A SpamAssassin plugin of this image's own. It does one thing: when
# SpamAssassin starts, it loads Encode::HanExtra, Perl's decoders for GB18030
# and other Chinese charsets that Perl itself does not have.
#
# SpamAssassin decodes a message's text before its rules look at it
# (normalize_charset, on by default since 4.0), but it never loads this module
# itself: without it, text in GB18030 is read as GBK, which loses the euro
# sign, rarer ideographs and scripts written in four bytes. maiad loads the
# module on demand for the subjects it stores; this makes SpamAssassin see the
# same text, in maiad and in maia-cron's learning alike.
#
# Loaded from maia-encodings.pre in SpamAssassin's folder (/etc/spamassassin
# on Linux, /usr/local/etc/mail/spamassassin on FreeBSD).
package Maia::SpamAssassin::Encodings;

use strict;
use warnings;

use Mail::SpamAssassin::Plugin;
use Mail::SpamAssassin::Logger qw(dbg info);

our @ISA = qw(Mail::SpamAssassin::Plugin);

sub new {
    my ($class, $mailsa) = @_;
    my $self = $class->SUPER::new($mailsa);
    bless $self, $class;
    if (eval { require Encode::HanExtra; 1 }) {
        dbg("maia: Encode::HanExtra loaded: GB18030 and other Chinese charsets are decoded in full");
    } else {
        info("maia: Encode::HanExtra is not installed: text in GB18030 is read as GBK");
    }
    return $self;
}

1;
