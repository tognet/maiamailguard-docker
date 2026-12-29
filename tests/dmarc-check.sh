#!/bin/sh
# Run as root inside maia-scan by tests/run.sh, which puts dns-stub.pl beside
# it first: SpamAssassin, as maiad has it there, scans three forged messages
# and one that is from its domain, and the DMARC rule each should get is
# looked for. SpamAssassin loads its DMARC plugin in any case, and without
# Perl's Mail::DMARC it checks nothing, which "spamassassin --lint" does not
# show. The domains' records come from dns-stub.pl on 127.0.0.1; nothing is
# asked of the Internet, and nothing is learned.
#
# The first two are scanned once more with rules named and scored as KAM's
# are, in a KAM.cf in SpamAssassin's folder: the scores that count have to be
# those of the image's kam_maia_scores.cf.
#
# It prints one line for each message, "DOMAIN RULE" (or "DOMAIN none"), and
# leaves what SpamAssassin's DMARC plugin said of each in dmarc.log.
set -u
here=$(dirname "$0")
port=10053
records='_dmarc.example.com v=DMARC1; p=reject
example.com v=spf1 -all
_dmarc.example.net v=DMARC1; p=quarantine
example.net v=spf1 -all
_dmarc.example.edu v=DMARC1; p=none
example.edu v=spf1 -all
_dmarc.example.org v=DMARC1; p=reject
example.org v=spf1 ip4:203.0.113.5 -all'
# (the domains exist: Mail::DMARC looks at that first)
addresses='example.com 203.0.113.80
example.net 203.0.113.80
example.edu 203.0.113.80
example.org 203.0.113.80'
# (over UDP alone it is one process, which ends with this script)
STUB_TCP=0 STUB_LISTEN=127.0.0.1 STUB_PORT=$port STUB_TXT=$records STUB_A=$addresses perl "$here/dns-stub.pl" >"$here/dns-stub.log" 2>&1 &
stub=$!
trap 'kill $stub 2>/dev/null' EXIT
n=0
until perl -MNet::DNS -e 'exit !Net::DNS::Resolver->new(nameservers => ["127.0.0.1"], port => shift, udp_timeout => 1, retry => 1)->send("_dmarc.example.com", "TXT")' "$port" 2>/dev/null; do
    n=$((n + 1))
    [ "$n" -lt 20 ] || { echo "the stub resolver does not answer: $(head -n 2 "$here/dns-stub.log")"; exit 1; }
    sleep 1
done
# shellcheck source=common/maia-platform.sh
. /usr/local/lib/maia/platform.sh
kam=$MAIA_SPAMASSASSIN_ETC/KAM.cf
[ ! -e "$kam" ] || { echo "there is a KAM.cf already"; exit 1; }
trap 'kill $stub 2>/dev/null; rm -f "$kam"' EXIT
for domain in example.com example.net example.edu example.org kam example.com example.net; do
    if [ "$domain" = kam ]; then
        cat >"$kam" <<'KAM'
header KAM_DMARC_REJECT eval:check_dmarc_reject()
tflags KAM_DMARC_REJECT net
score  KAM_DMARC_REJECT 7.0
header KAM_DMARC_QUARANTINE eval:check_dmarc_quarantine()
tflags KAM_DMARC_QUARANTINE net
score  KAM_DMARC_QUARANTINE 4.0
KAM
        chmod 644 "$kam"
        continue
    fi
    now=$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')
    printf '%s\n' "Return-Path: <billing@$domain>" \
        "Received: from mail.$domain (mail.$domain [203.0.113.5]) by mx.maia-test (Postfix) with ESMTP id 4DmarcTest for <someone@maia-test>; $now" \
        "From: Billing <billing@$domain>" "To: someone@maia-test" "Subject: Your invoice" \
        "Date: $now" "Message-ID: <dmarc-test@$domain>" "" "The invoice for this month is in your account." \
        | maia-as-maia spamassassin -D DMARC -t --cf='clear_dns_servers' --cf="dns_server 127.0.0.1:$port" --cf='dns_available yes' \
            --cf='use_bayes 0' --cf='use_txrep 0' --cf='use_razor2 0' --cf='use_pyzor 0' \
            --cf='add_header all Rules _TESTSSCORES(,)_' >"$here/scan.out" 2>"$here/scan.err"
    grep DMARC: "$here/scan.err" | sed "s/^.* DMARC: /$domain: /" >>"$here/dmarc.log"
    rules=$(awk '/^X-Spam-Rules:/ { on = 1; print; next } on && /^[ \t]/ { print; next } { on = 0 }' "$here/scan.out" \
        | tr -d ' \t\n' | sed 's/^X-Spam-Rules://' | tr ',' '\n' \
        | sed -n -e 's/^\(DMARC_[A-Z]*\)=.*/\1/p' -e '/^KAM_DMARC_/p' | tr '\n' ' ' | sed 's/ $//')
    echo "$domain ${rules:-none}"
done
