#!/usr/bin/perl
# seed-bayes.pl USER SPAMWORDS HAMWORDS
#
# Teaches the SpamAssassin Bayes database of USER enough for SpamAssassin to
# use it: 210 spam messages made of SPAMWORDS and 210 ham messages made of
# HAMWORDS (both comma-separated). It runs inside a filter container, with
# the container's own SpamAssassin settings. bayes_sql_override_username is
# set aside, as maiad does for a Bayes database of each account, so that
# USER is the database that is taught.
use strict;
use warnings;
use Mail::SpamAssassin;

my ($user, $spam_words, $ham_words) = @ARGV;
die "usage: seed-bayes.pl USER SPAMWORDS HAMWORDS\n" unless defined $ham_words;

my $sa = Mail::SpamAssassin->new({ dont_copy_prefs => 1, local_tests_only => 1 });
$sa->init(0);
$sa->{conf}->{bayes_sql_override_username} = '';
$sa->signal_user_changed({ username => $user });
$sa->init_learner({ caller_will_untie => 1 });
for my $kind (['spam', $spam_words, 1], ['ham', $ham_words, 0]) {
    my ($name, $words, $is_spam) = @$kind;
    my @words = split /,/, $words;
    for my $n (1 .. 210) {
        my @pick = map { $words[($n * 7 + $_ * 3) % @words] } 0 .. 7;
        my $text = "From: seed-$name\@seed.example\nTo: someone\@example.com\n"
            . "Subject: @pick[0..2] $name$n\nMessage-ID: <$user-$name-$n\@seed.example>\n"
            . "Date: Mon, 07 Dec 2026 09:00:00 +0000\n\n"
            . join(' ', @pick, @words) . " serial$name$n\n";
        my $mail = $sa->parse($text);
        my $status = $sa->learn($mail, undef, $is_spam, 0);
        $status->finish;
        $mail->finish;
    }
}
$sa->finish_learner;
$sa->rebuild_learner_caches;
print "taught $user\n";
