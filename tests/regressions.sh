# Regression tests for fixes made to maiad and Maia's scripts, run by
# tests/run.sh once the first mail filter ($scan) is up. Sourced, not run:
# it uses run.sh's helpers (ok, fail, skipped, sql, lmtp, quarantined,
# sink_subject) and variables ($scan, $sink, $admin).
#
# Each part first checks that the Maia source the images were built from has
# the fix it tests, and is skipped otherwise (a failure under
# MAIA_TESTS_STRICT=1). The messages are made by tests/make-mail.py.

# send_made KIND SUBJECT [OPTION...]: a message of that kind from make-mail.py,
# with any more options given to it, handed to the first filter over LMTP;
# prints send-mail.py's answer.
send_made() {
    docker exec "$sink" sh -c 'kind=$1 subject=$2 to=$3 host=$4; shift 4
                               python /make-mail.py --kind "$kind" --subject "$subject" --to "$to" "$@" >/tmp/regression.eml \
                               && python /send-mail.py --host "$host" --to "$to" --raw /tmp/regression.eml' \
        sh "$1" "$2" "$admin" "$scan" "${@:3}" 2>&1 || true
}
# virus_names SUBJECT: the virus names recorded for the message, one per line.
virus_names() {
    echo "SELECT v.virus_name FROM maia_viruses v JOIN maia_viruses_detected d ON d.virus_id = v.id
           JOIN maia_mail m ON m.id = d.mail_id WHERE m.subject = '$1';" | sql
}
# maiad_has TEXT: the maiad in the filter image has that text in it.
maiad_has() { docker exec "$scan" grep -q -F -- "$1" /usr/local/sbin/maiad; }
admin_policy=$(echo "SELECT policy_id FROM users WHERE email = '$admin';" | sql | tr -d '[:space:]')
# set_policy "COLUMN = 'VALUE', ...": changes the administrator's policy.
set_policy() { echo "UPDATE policy SET $1 WHERE id = $admin_policy;" | sql; }

# quarantined_as SUBJECT NAME ANSWER: the message was accepted, is in the virus
# quarantine under that name, and was not delivered.
quarantined_as() {
    local subject=$1 name=$2 answer=$3 names
    names=$(virus_names "$subject" | tr '\n' ' ')
    if ! grep -q '^answer: 2' <<<"$answer"; then
        echo "       the filter answered: ${answer:-nothing}"
        return 1
    fi
    if [ "$(quarantined "$subject" "'V'")" != 1 ]; then
        echo "       not in the virus quarantine; virus names recorded: ${names:-none}"
        return 1
    fi
    if ! grep -q -F "$name" <<<"$names"; then
        echo "       in the virus quarantine as: ${names:-no name}"
        return 1
    fi
    if sink_subject "$subject"; then
        echo "       and it was delivered"
        return 1
    fi
    return 0
}

# --- mail that cannot be unpacked in full --------------------------------------------
# maiad used to stop unpacking a message that went past one of its limits and
# hand it on, the unpacked part unscanned (amavis calls these mail bombs). It
# now reports such a message as Maia.Unscannable.MailBomb, and it goes into
# the virus quarantine. A message of more MIME parts than $MAXFILES was
# refused for now (451) instead, again and again.
note "regressions: mail that cannot be unpacked in full"
if maiad_has 'Maia.Unscannable.MailBomb'; then
    answer=$(send_made nested-zip "Maia regression nested archives")
    if quarantined_as "Maia regression nested archives" Maia.Unscannable.MailBomb "$answer"; then
        ok "archives nested deeper than \$MAXLEVELS go into the virus quarantine as Maia.Unscannable.MailBomb"
    else
        fail "archives nested deeper than \$MAXLEVELS are not quarantined as Maia.Unscannable.MailBomb"
    fi
    answer=$(send_made zip-many-files "Maia regression archive of many files")
    if quarantined_as "Maia regression archive of many files" Maia.Unscannable.MailBomb "$answer"; then
        ok "an archive of more files than \$MAXFILES goes into the virus quarantine as Maia.Unscannable.MailBomb"
    else
        fail "an archive of more files than \$MAXFILES is not quarantined as Maia.Unscannable.MailBomb"
    fi
else
    skipped "this Maia source's maiad does not quarantine mail it cannot unpack in full"
fi
if maiad_has 'sub header_only_entity'; then
    answer=$(send_made many-parts "Maia regression many MIME parts")
    if quarantined_as "Maia regression many MIME parts" Maia.Unscannable.MailBomb "$answer"; then
        ok "a message of more MIME parts than \$MAXFILES is quarantined as Maia.Unscannable.MailBomb, not refused for now"
    else
        fail "a message of more MIME parts than \$MAXFILES is not quarantined as Maia.Unscannable.MailBomb"
    fi
else
    skipped "this Maia source's maiad refuses a message of too many MIME parts for now, again and again"
fi

# --- a MIME structure that can be read in more than one way ---------------------------
# A mail program may show other parts of such a message than the ones maiad
# checked (CVE-2024-28054 in amavis). maiad reports it as
# Maia.Unscannable.AmbiguousMIME when the virus scan finds nothing in it; a
# real virus takes precedence.
note "regressions: an ambiguous MIME structure"
if maiad_has 'Maia.Unscannable.AmbiguousMIME'; then
    answer=$(send_made ambiguous-mime "Maia regression two Content-Types")
    if quarantined_as "Maia regression two Content-Types" Maia.Unscannable.AmbiguousMIME "$answer"; then
        ok "a message with two Content-Type fields goes into the virus quarantine as Maia.Unscannable.AmbiguousMIME"
    else
        fail "a message with two Content-Type fields is not quarantined as Maia.Unscannable.AmbiguousMIME"
    fi
    answer=$(send_made ambiguous-boundary "Maia regression two boundaries")
    if quarantined_as "Maia regression two boundaries" Maia.Unscannable.AmbiguousMIME "$answer"; then
        ok "a multipart message with its boundary given twice goes into the virus quarantine as Maia.Unscannable.AmbiguousMIME"
    else
        fail "a multipart message with its boundary given twice is not quarantined as Maia.Unscannable.AmbiguousMIME"
    fi
    answer=$(send_made ambiguous-mime-virus "Maia regression ambiguous with a virus")
    names=$(virus_names "Maia regression ambiguous with a virus" | tr '\n' ' ')
    if quarantined_as "Maia regression ambiguous with a virus" Maia-Test-Eicar "$answer" \
            && ! grep -q -F Maia.Unscannable <<<"$names"; then
        ok "with a virus in it as well, the message is quarantined under the virus's name ($names)"
    else
        fail "an ambiguous message with a virus in it is not quarantined under the virus's name: ${names:-no name}"
    fi
else
    skipped "this Maia source's maiad does not quarantine mail with an ambiguous MIME structure"
fi

# --- what the recipient's policy changes ----------------------------------------------
# An item that merely could not be scanned stays in the quarantine also for a
# recipient whose policy discards viruses, so that a real archive can still
# be rescued; a real virus is discarded. A recipient who bypasses the virus
# checks gets such a message, as before.
note "regressions: unscannable mail and the recipient's policy"
if maiad_has 'an item which merely could not be scanned is always kept'; then
    set_policy "discard_viruses = 'Y'"
    lmtp --kind virus --subject "Maia regression discarded virus" >/dev/null || true
    answer=$(send_made nested-zip "Maia regression kept mail bomb")
    if [ "$(quarantined 'Maia regression discarded virus' "'V'")" = 0 ] \
            && ! sink_subject "Maia regression discarded virus" \
            && quarantined_as "Maia regression kept mail bomb" Maia.Unscannable.MailBomb "$answer"; then
        ok "with viruses discarded, a real virus is discarded and the message that could not be unpacked is kept"
    else
        fail "with viruses discarded: virus quarantined $(quarantined 'Maia regression discarded virus' "'V'") time(s), mail bomb $(quarantined 'Maia regression kept mail bomb' "'V'") time(s)"
    fi
    set_policy "discard_viruses = 'N', bypass_virus_checks = 'Y'"
    answer=$(send_made nested-zip "Maia regression bypassed mail bomb")
    # (delivered with "***UNCHECKED***" before the subject)
    if grep -q '^answer: 2' <<<"$answer" \
            && docker logs "$sink" 2>/dev/null | grep -q -F 'UNCHECKED*** Maia regression bypassed mail bomb' \
            && [ "$(quarantined 'Maia regression bypassed mail bomb' "'V'")" = 0 ]; then
        ok "a recipient who bypasses the virus checks gets it, marked as not checked"
    else
        fail "a recipient who bypasses the virus checks did not get it: ${answer:-no answer}"
    fi
    set_policy "bypass_virus_checks = 'N'"
else
    skipped "this Maia source's maiad does not keep unscannable mail for a recipient who discards viruses"
fi

# --- every kind of archive reaches the virus scanner -----------------------------------
# The test marker (make-mail.py) sits where only a scanner handed the right
# file sees it; clamd reports it as Maia-Test-Marker. Each message has to end
# up in the virus quarantine under that name, and not be delivered.
note "regressions: archives reach the virus scanner"
# found SUBJECT NAME ANSWER WHAT: the ok or fail line for one of these.
found() {
    if quarantined_as "$1" "$2" "$3"; then ok "$4 is found"; else fail "$4 is not found"; fi
}
# A RAR archive: maiad read only the listing of unrar 3 and 4. With a later
# unrar it found no members, and the archive was dropped from what the
# scanner is given.
if maiad_has 'sub do_unrar_members'; then
    docker exec "$scan" cat /usr/share/maia/selftest/rar-member.rar \
        | docker exec -i "$sink" sh -c 'cat >/tmp/rar-member.rar'
    answer=$(send_made attachment "Maia regression RAR" --attach /tmp/rar-member.rar --filename test.rar)
    found "Maia regression RAR" Maia-Selftest-Rar-Member "$answer" "a file inside a RAR archive"
else
    skipped "this Maia source's maiad does not read the listing of current unrar versions"
fi
# Two ZIP archives joined into one file: Archive::Zip sees the last one only.
# The archive is now handed to the scanner along with what was taken out of it.
if maiad_has 'two archives joined into one file Archive::Zip'; then
    answer=$(send_made joined-zip "Maia regression joined ZIP")
    found "Maia regression joined ZIP" Maia-Test-Marker "$answer" "a file in the first of two joined ZIP archives"
else
    skipped "this Maia source's maiad does not hand a ZIP archive to the scanner with its members"
fi
# TNEF (winmail.dat): an attachment can be carried in the Attachment
# attribute rather than in AttachData, and was left out.
if maiad_has 'for my $attr_name (qw(AttachData Attachment))'; then
    answer=$(send_made tnef "Maia regression TNEF")
    found "Maia regression TNEF" Maia-Test-Marker "$answer" "an attachment carried in a TNEF Attachment attribute"
else
    skipped "this Maia source's maiad does not unpack the Attachment attribute of TNEF"
fi
# The preamble of a multipart message, which no MIME part holds: only the
# message as a whole, handed to the scanner (@keep_decoded_original_maps
# with MAIL), shows it.
if docker exec "$scan" grep -q "^ *qr'\^MAIL\$'" /etc/maia/maiad.conf; then
    answer=$(send_made preamble "Maia regression preamble")
    found "Maia regression preamble" Maia-Test-Marker "$answer" "text in the preamble of a multipart message"
else
    skipped "this Maia source's maiad.conf does not hand the whole message to the virus scanner"
fi
# ARJ: maiad unpacks it with arj. ClamAV opens ARJ itself too, so what is
# checked here is that maiad did not fail at it.
arj_archive=$(mktemp)
docker exec "$sink" python /make-mail.py --kind marker-file --to x \
    | docker exec -i "$scan" sh -c 'd=$(mktemp -d) && cd "$d" && cat >marker.txt && arj a -y -m1 test.arj marker.txt >/dev/null && cat test.arj; rm -rf "$d"' \
    >"$arj_archive" || true
docker exec -i "$sink" sh -c 'cat >/tmp/test.arj' <"$arj_archive"
rm -f "$arj_archive"
scan_log_before=$(docker logs "$scan" 2>&1 | wc -l)
answer=$(send_made attachment "Maia regression ARJ" --attach /tmp/test.arj --filename test.arj)
found "Maia regression ARJ" Maia-Test-Marker "$answer" "a file inside an ARJ archive"
arj_log=$(docker logs "$scan" 2>&1 | tail -n +"$((scan_log_before + 1))")
if grep -q -i -e 'Decoding of .* failed' -e 'do_unarj' <<<"$arj_log"; then
    fail "maiad failed to unpack the ARJ archive: $(grep -i -e 'Decoding of .* failed' -e 'do_unarj' <<<"$arj_log" | head -n 2 | cut -c1-200)"
else
    ok "maiad unpacked the ARJ archive without an error"
fi
# tar and cpio archives whose members are named ../../.. and /tmp/...:
# unpacked, the marker inside is found, and nothing lands outside maiad's
# temporary directory.
for archive_kind in tar cpio; do
    answer=$(send_made "$archive_kind-escape" "Maia regression $archive_kind escape")
    found "Maia regression $archive_kind escape" Maia-Test-Marker "$answer" "a file in a $archive_kind archive with members named ../ and /tmp/"
done
escaped=$(docker exec "$scan" sh -c 'find / -xdev -name "*maia-escape*" ! -path "/var/lib/maia/tmp/*" 2>/dev/null' || true)
if [ -z "$escaped" ]; then
    ok "no member of those archives was written outside maiad's temporary directory"
else
    fail "members were written outside maiad's temporary directory: $(tr '\n' ' ' <<<"$escaped")"
fi
