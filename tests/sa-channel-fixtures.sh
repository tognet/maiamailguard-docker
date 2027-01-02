#!/bin/bash
# tests/sa-channel-fixtures.sh OUT IP PORT
#
# Test channels for maia-sa-update (tests/run.sh, "SpamAssassin update channels
# of your own"). Run in the maia-scan image, which has gpg, Perl's
# Archive::Tar and SpamAssassin's rules. Makes two throwaway signing keys, A
# and B, and:
#
#   OUT/srv/good/      what a channel's mirror holds (MIRRORED.BY, 100.tar.gz
#                      and its signature): one rule, MAIA_TEST_CHANNEL, signed
#                      with key A. The web server at IP:PORT serves OUT/srv.
#   OUT/srv/forged/    the same with another rule, signed with key B
#   OUT/channel.d/     five channel files, all with key A:
#                        10_broken.conf       no CHANNELURL
#                        20_forged.conf       forged.channel.maia-test
#                        30_unreachable.conf  unreachable.channel.maia-test
#                        40_wrongid.conf      KEYID DEADBEEF, not key A's
#                        50_good.conf         good.channel.maia-test
#   OUT/default/       SpamAssassin's own rules, as the image has them, signed
#                      with key A: what its own channel would have installed
#                      (sa-update --install, with key A trusted)
#   OUT/a.pub, OUT/fpr-a   key A and its fingerprint
set -eu
out=$1 ip=$2 port=$3
mkdir -p "$out/srv" "$out/channel.d" "$out/default"
export GNUPGHOME
for k in a b; do
    GNUPGHOME=$out/gnupg-$k
    mkdir -p "$GNUPGHOME" && chmod 0700 "$GNUPGHOME"
    gpg --batch --quiet --pinentry-mode loopback --passphrase '' \
        --quick-gen-key "Maia test channel $k <$k@channel.maia-test>" ed25519 sign never 2>/dev/null
    gpg --batch --with-colons --fingerprint | awk -F: '$1=="fpr"{print $10; exit}' >"$out/fpr-$k"
    gpg --batch --armor --export >"$out/$k.pub"
done
# archive DIR FILE VERSION KEY: DIR/VERSION.tar.gz holding FILE, signed by KEY
archive() {
    local dir=$1 file=$2 version=$3 key=$4
    (cd "$dir" && perl -MArchive::Tar -e 'Archive::Tar->create_archive($ARGV[0], COMPRESS_GZIP, $ARGV[1]) or die' "$version.tar.gz" "$file")
    rm -f "$dir/$file"
    GNUPGHOME=$out/gnupg-$key gpg --batch --quiet --pinentry-mode loopback --passphrase '' --yes \
        --armor --detach-sign -u "$(cat "$out/fpr-$key")" --output "$dir/$version.tar.gz.asc" "$dir/$version.tar.gz"
}
# channel_file FILE CHANNEL KEYID KEY
channel_file() {
    { echo "CHANNELURL=$2"; echo "KEYID=$3"; echo "# Ignore everything below."; echo "return 0"; echo; cat "$out/$4.pub"; } >"$out/channel.d/$1"
}
fpr_a=$(cat "$out/fpr-a")
for ch in good forged; do
    mkdir -p "$out/srv/$ch"
    printf 'http://%s:%s/%s/ weight=5\n' "$ip" "$port" "$ch" >"$out/srv/$ch/MIRRORED.BY"
done
cat >"$out/srv/good/72_maia_test_channel.cf" <<'CF'
# A rule from the test channel good.channel.maia-test
body     MAIA_TEST_CHANNEL /MAIA-CHANNEL-RULE-4b8e/
describe MAIA_TEST_CHANNEL Test rule from an update channel
score    MAIA_TEST_CHANNEL 1.5
CF
archive "$out/srv/good" 72_maia_test_channel.cf 100 a
cat >"$out/srv/forged/72_maia_forged.cf" <<'CF'
body     MAIA_TEST_FORGED /MAIA-CHANNEL-FORGED-4b8e/
score    MAIA_TEST_FORGED 1.5
CF
archive "$out/srv/forged" 72_maia_forged.cf 100 b
# SpamAssassin's own rules, as this image has them, signed with key A: what
# its own channel would have installed. (Debian's package has them in
# /usr/share/spamassassin; FreeBSD's image has them from sa-update.)
rules=""
for dir in /var/lib/spamassassin/*/updates_spamassassin_org /var/db/spamassassin/*/updates_spamassassin_org /usr/share/spamassassin; do
    if ls "$dir"/*.cf >/dev/null 2>&1; then rules=$dir; break; fi
done
[ -n "$rules" ] || { echo "no SpamAssassin rules in this image" >&2; exit 1; }
(cd "$rules" && find . -maxdepth 1 -type f ! -name MIRRORED.BY ! -name '*.tar.gz*' | sed 's|^\./||') >"$out/default.list"
(cd "$rules" && perl -MArchive::Tar -e '
    chomp(my @files = <STDIN>);
    Archive::Tar->create_archive($ARGV[0], COMPRESS_GZIP, @files) or die' "$out/default/100.tar.gz" <"$out/default.list")
GNUPGHOME=$out/gnupg-a gpg --batch --quiet --pinentry-mode loopback --passphrase '' --yes \
    --armor --detach-sign -u "$(cat "$out/fpr-a")" --output "$out/default/100.tar.gz.asc" "$out/default/100.tar.gz"
channel_file 10_broken.conf "" "${fpr_a: -8}" a
sed -i.bak '/^CHANNELURL=/d' "$out/channel.d/10_broken.conf" && rm -f "$out/channel.d/10_broken.conf.bak"
channel_file 20_forged.conf forged.channel.maia-test "${fpr_a: -8}" a
channel_file 30_unreachable.conf unreachable.channel.maia-test "${fpr_a: -8}" a
channel_file 40_wrongid.conf wrongid.channel.maia-test DEADBEEF a
channel_file 50_good.conf good.channel.maia-test "${fpr_a: -8}" a
for k in a b; do gpgconf --homedir "$out/gnupg-$k" --kill all >/dev/null 2>&1 || true; done
chmod -R a+rX "$out"
