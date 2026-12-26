# Regression tests for fixes made to maiad and Maia's scripts, run by
# tests/run.sh once the first mail filter ($scan) is up. Sourced, not run:
# it uses run.sh's helpers (ok, fail, skipped, sql, lmtp, quarantined,
# sink_subject) and variables ($scan, $sink, $admin).
#
# Each part first checks that the Maia source the images were built from has
# the fix it tests, and is skipped otherwise (a failure under
# MAIA_TESTS_STRICT=1). The messages are made by tests/make-mail.py.

# send_made KIND SUBJECT [OPTION...]: a message of that kind from make-mail.py,
# with any more options given to it, handed over LMTP to the filter named in
# $regression_filter (the first filter unless set); prints send-mail.py's
# answer.
# The sender is $regression_sender.
regression_filter=$scan
regression_sender=sender@example.net
send_made() {
    docker exec "$sink" sh -c 'kind=$1 subject=$2 to=$3 host=$4 from=$5; shift 5
                               python /make-mail.py --kind "$kind" --subject "$subject" --to "$to" --from "$from" "$@" \
                                   >/tmp/regression.eml \
                               && python /send-mail.py --host "$host" --to "$to" --from "$from" --raw /tmp/regression.eml' \
        sh "$1" "$2" "$admin" "$regression_filter" "$regression_sender" "${@:3}" 2>&1 || true
}
# sink_header SUBJECT: the header of the message with that subject as the
# test mail server received it, one line each (folded lines as they came).
sink_header() {
    docker logs "$sink" 2>/dev/null | docker exec -i "$sink" python -c '
import json, sys
for line in sys.stdin:
    try:
        record = json.loads(line)
    except ValueError:
        continue
    if record.get("subject") == sys.argv[1]:
        import base64
        print(base64.b64decode(record.get("header_b64", "")).decode("utf-8", "replace"))' "$1"
}
admin_user_id=$(echo "SELECT maia_user_id FROM users WHERE email = '$admin';" | sql | tr -d '[:space:]')
# wblist_add PATTERN W|B: adds a white- or blacklist entry for the administrator.
wblist_add() {
    sql <<SQL
INSERT INTO mailaddr (email) VALUES ('$1');
INSERT INTO wblist (rid, sid, wb) SELECT $admin_user_id, id, '$2' FROM mailaddr WHERE email = '$1';
SQL
}
# wblist_remove PATTERN: takes it away again.
wblist_remove() {
    sql <<SQL
DELETE FROM wblist WHERE rid = $admin_user_id AND sid IN (SELECT id FROM mailaddr WHERE email = '$1');
DELETE FROM mailaddr WHERE email = '$1';
SQL
}
# virus_names SUBJECT: the virus names recorded for the message, one per line.
virus_names() {
    echo "SELECT v.virus_name FROM maia_viruses v JOIN maia_viruses_detected d ON d.virus_id = v.id
           JOIN maia_mail m ON m.id = d.mail_id WHERE m.subject = '$1';" | sql
}
# maiad_has TEXT...: the maiad in the filter image has each text in it.
maiad_has() {
    local text
    for text in "$@"; do docker exec "$scan" grep -q -F -- "$text" /usr/local/sbin/maiad || return 1; done
}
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

# --- virus scanners that fail, hang or take many files ----------------------------------
# A filter of its own, with settings of its own (maiad.local.conf), and
# stand-ins for the scanners and for file(1) from tests/regression-filter:
#
#   a command-line scanner, the primary one, which is given the file names
#   as many as fit on one command line, and never answers for MAIA-TEST-HANG
#   or fails on MAIA-TEST-ERROR;
#   a daemon like clamd, the backup, which answers ERROR for the files it
#   could not read and then "OK" for the directory all the same;
#   file(1), exiting with status 1.
#
# maiad does not depend on the database for any of this: once is enough.
if [ "$kind" = maia-database ]; then
    note "regressions: virus scanners that fail, hang or take many files"
    reg_dir=$(mktemp -d)
    mkdir "$reg_dir/scan"
    cat >"$reg_dir/scan/maiad.local.conf" <<'CONF'
# The regression tests' own settings (tests/regressions.sh).
@av_scanners = (
  ['Maia test scanner', '/opt/maia-test/scanner', '{}/*', [0], [1], qr/^INFECTED (\S+)/m],
);
@av_scanners_backup = (
  ['Maia test daemon', \&ask_daemon, ["CONTSCAN {}\n", "/tmp/maia-test-daemon.sock"],
   qr/\bOK$/m, qr/\bFOUND$/m, qr/^.*?: (?!Infected Archive)(.*) FOUND$/m],
);
$child_timeout = 20;
$file = '/opt/maia-test/file-exit-1';
# Asks for the result cache, which maiad no longer has: each message is
# checked on its own all the same.
$enable_global_cache = 1;
# A cpio program in place of pax is not used to unpack anything.
$pax = 'cpio';
# Without rar and unrar, the ARJ decoder still works.
$unrar = undef;
# SpamAssassin's report in an X-Spam-Report header field.
$sa_spam_report_header = 1;
CONF
    # No 7-Zip: the image's 7-Zip would take ZIP, ARJ, tar and cpio archives
    # over from the decoders these tests are about. (Only for a maiad that
    # knows the setting: one that does not, such as einheit's, would not
    # start with it, and has no 7-Zip decoder to turn off.)
    if maiad_has '$sevenzip'; then
        printf '%s\n' '$sevenzip = undef;' >>"$reg_dir/scan/maiad.local.conf"
    fi
    # A rule whose description has letters beyond ASCII: SpamAssassin's
    # report quotes it.
    mkdir "$reg_dir/spamassassin"
    cat >"$reg_dir/spamassassin/local.cf" <<'CF'
header   MAIA_TEST_8BIT_REPORT Subject =~ /Maia regression 8-bit report/
describe MAIA_TEST_8BIT_REPORT Größe, Ärger und Übermut: eine Beschreibung mit Umlauten
score    MAIA_TEST_8BIT_REPORT 20
CF
    chmod 0755 "$reg_dir/spamassassin"
    chmod 0644 "$reg_dir/spamassassin/local.cf"
    chmod 0755 "$reg_dir" "$reg_dir/scan"
    chmod 0644 "$reg_dir/scan/maiad.local.conf"
    docker rm -f -v "$scan_reg" >/dev/null 2>&1 || true
    docker run -d --name "$scan_reg" --network "$net" "${scan_env[@]}" \
        -e MAIA_REINJECT_HOST=smtp.test -e MAIA_REINJECT_PORT=2525 -e MAIA_SCAN_ALLOW="$test_subnet" \
        -v "$reg_dir/scan:/etc/maia/scan" -v "$reg_dir/spamassassin:/etc/maia/spamassassin" \
        -v "$root/tests/regression-filter:/opt/maia-test:ro" \
        "$SCAN_IMAGE" >/dev/null
    if wait_for_scan "$scan_reg"; then
        docker exec -d -u maia "$scan_reg" perl /opt/maia-test/daemon.pl
        regression_filter=$scan_reg
        # reg_log_since LINE: the filter's log from that line on.
        reg_log_lines() { docker logs "$scan_reg" 2>&1 | wc -l; }
        reg_log_since() { docker logs "$scan_reg" 2>&1 | tail -n +"$(($1 + 1))"; }
        scanner_runs() { docker exec "$scan_reg" sh -c 'cat /tmp/maia-test-scanner.log 2>/dev/null' || true; }

        # file(1) exits with status 1 when it has trouble with one of the
        # files it is given; that no longer defers the message.
        if maiad_has "'file' utility (\$file) reported a problem"; then
            answer=$(send_made plain-attachment "Maia regression file exit 1")
            if grep -q '^answer: 2' <<<"$answer" && sink_subject "Maia regression file exit 1"; then
                ok "a file(1) that exits with status 1 no longer keeps a message from being delivered"
            else
                fail "with a file(1) that exits with status 1: ${answer:-no answer}"
            fi
        else
            skipped "this Maia source's maiad defers every message when file(1) exits with status 1"
        fi

        # The result cache is gone: the same message twice is scanned twice,
        # though maiad.local.conf asks for the cache.
        if maiad_has 'every message is checked on its own.'; then
            runs_before=$(scanner_runs | wc -l)
            send_made plain-attachment "Maia regression same message" >/dev/null
            send_made plain-attachment "Maia regression same message" >/dev/null
            runs=$(( $(scanner_runs | wc -l) - runs_before ))
            if [ "$runs" -ge 2 ]; then
                ok "the same message, sent twice, is scanned twice (the scanner ran $runs times)"
            else
                fail "the same message, sent twice, was scanned $runs time(s)"
            fi
        else
            skipped "this Maia source's maiad reuses the results of earlier checks"
        fi

        # A command-line scanner is given the file names in batches that fit
        # on a command line, and a virus in the last batch counts.
        if maiad_has 'POSIX requires 4 kB as a minimum buffer size for program args'; then
            runs_before=$(scanner_runs | wc -l)
            answer=$(send_made parts-marker "Maia regression scanner batches")
            runs=$(( $(scanner_runs | wc -l) - runs_before ))
            if [ "$runs" -ge 2 ] && quarantined_as "Maia regression scanner batches" Maia-Test-Marker "$answer"; then
                ok "the 300 files of a message reach a command-line scanner in $runs batches, and a virus in the last is found"
            else
                fail "a message of 300 files: the scanner ran $runs time(s) for it"
            fi
        else
            skipped "this Maia source's maiad gives a command-line scanner every file name at once"
        fi

        # A scanner reply with ERROR lines is not clean, though it ends in
        # "OK" (clamd answers like that when it could not read some files).
        # Here the primary scanner fails on the file, and the backup answers
        # so: no scanner did its job, and the message is refused for now.
        failures_from=$(reg_log_lines)
        if maiad_has 'A reply which holds an error report is not a clean result'; then
            log_from=$(reg_log_lines)
            answer=$(send_made scanner-error "Maia regression scanner error")
            if grep -q '^answer: 4' <<<"$answer" && ! sink_subject "Maia regression scanner error" \
                    && grep -q 'scanner reported an error' <<<"$(reg_log_since "$log_from")"; then
                ok "a scanner answer with ERROR lines and an OK is not taken as clean: the message is refused for now"
            else
                fail "a scanner answer with ERROR lines and an OK: ${answer:-no answer}$(sink_subject "Maia regression scanner error" && echo ', and it was delivered')"
            fi
        else
            skipped "this Maia source's maiad takes a scanner answer with ERROR lines and an OK as clean"
        fi

        # A scanner that never answers: the time limit for a message
        # ($child_timeout, 20 seconds here) now runs during the virus scan,
        # the message is refused for now, and the scanner is stopped.
        if maiad_has 'a hung unpacker or virus scanner can not'; then
            started=$(date +%s)
            # (send-mail.py gives up after 180 seconds without an answer)
            answer=$(send_made scanner-hang "Maia regression scanner hang")
            took=$(( $(date +%s) - started ))
            sleep 3
            hanging=$(docker exec "$scan_reg" sh -c "$command_lines" | grep -c '^sleep 600' || true)
            if grep -q '^answer: 4' <<<"$answer" && [ "$took" -ge 15 ] && [ "$took" -lt 120 ] && [ "$hanging" = 0 ]; then
                ok "a scanner that never answers is stopped at the time limit, and the message refused for now (after ${took}s)"
            else
                fail "a scanner that never answers: after ${took}s, ${answer:-no answer}; scanners still waiting: $hanging"
            fi
        else
            skipped "this Maia source's maiad waits for a virus scanner without a time limit"
        fi

        # Neither message that failed had its files kept "as evidence", in
        # a directory of their own that nothing removes.
        if maiad_has '$allow_preserving_evidence'; then
            kept=$(reg_log_since "$failures_from" | grep 'PRESERVING EVIDENCE' || true)
            if [ -z "$kept" ]; then
                ok "the messages that failed did not have their files kept as evidence"
            else
                fail "the files of messages that failed were kept as evidence: $(head -n 2 <<<"$kept" | sed 's/.*PRESERVING/PRESERVING/' | tr '\n' ' ')"
            fi
        else
            skipped "this Maia source's maiad keeps the files of every message that failed"
        fi

        # $pax set to a cpio program: cpio is not used, the archive is handed
        # to the scanner packed, and nothing is written outside maiad's
        # temporary directory.
        if maiad_has 'not unpacking with $archiver_name'; then
            log_from=$(reg_log_lines)
            send_made tar-escape "Maia regression tar without pax" >/dev/null
            answer=$(send_made cpio-escape "Maia regression cpio not unpacked")
            escaped=$(docker exec "$scan_reg" sh -c 'find / -xdev -name "*maia-escape*" ! -path "/var/lib/maia/tmp/*" 2>/dev/null' || true)
            if grep -q 'not unpacking with cpio' <<<"$(reg_log_since "$log_from")" && [ -z "$escaped" ] \
                    && quarantined_as "Maia regression cpio not unpacked" Maia-Test-Marker "$answer"; then
                ok "with \$pax naming cpio, a cpio archive is not unpacked with it, and is scanned packed; nothing from it or a tar archive lands outside the temporary directory"
            else
                fail "with \$pax naming cpio: ${answer:-no answer}; outside the temporary directory: ${escaped:-nothing}"
            fi
        else
            skipped "this Maia source's maiad unpacks with cpio"
        fi

        # Two ZIP archives joined into one file, read by Archive::Zip, which
        # sees the last one only: the file is now handed to the scanner as
        # well, and the marker stored in the first is found.
        if maiad_has 'two archives joined into one file Archive::Zip'; then
            answer=$(send_made joined-zip "Maia regression joined ZIP, Archive::Zip")
            if quarantined_as "Maia regression joined ZIP, Archive::Zip" Maia-Test-Marker "$answer"; then
                ok "read by Archive::Zip, a file in the first of two joined ZIP archives is found"
            else
                fail "read by Archive::Zip, a file in the first of two joined ZIP archives is not found"
            fi
        else
            skipped "this Maia source's maiad drops a ZIP archive once Archive::Zip has read it"
        fi

        # ARJ without rar or unrar: the decoder took its name from $unrar,
        # failed without it, and left every ARJ archive packed, where this
        # scanner cannot look.
        if maiad_has "basename((split(' ',\$unarj))[0])"; then
            answer=$(send_made attachment "Maia regression ARJ without unrar" --attach /tmp/test.arj --filename test.arj)
            if quarantined_as "Maia regression ARJ without unrar" Maia-Test-Marker "$answer"; then
                ok "without rar or unrar, an ARJ archive is unpacked, and the file inside found"
            else
                fail "without rar or unrar, the file inside an ARJ archive is not found"
            fi
        else
            skipped "this Maia source's maiad cannot unpack ARJ without rar or unrar"
        fi
        # SpamAssassin's report, 8-bit text and all, goes into X-Spam-Report
        # with escapes for what is not ASCII, its lines kept; it used to
        # become one encoded word labelled iso-8859-1, a line far over the
        # 998 characters a header line may have. (Spam is let through for
        # the administrator for this one, so that the header is seen.)
        if maiad_has 'sanitize_str($spam_report,1)'; then
            set_policy "spam_lover = 'Y'"
            answer=$(send_made gtube "Maia regression 8-bit report")
            set_policy "spam_lover = 'N'"
            report=$(sink_header "Maia regression 8-bit report" | awk '/^X-Spam-Report:/{p=1; print; next} p && /^[ \t]/{print; next} {p=0}')
            longest=$(sink_header "Maia regression 8-bit report" | awk '{ if (length($0) > n) n = length($0) } END { print n + 0 }')
            if [ -n "$report" ] && ! grep -q -i '=?iso-8859-1?' <<<"$report" && [ "$longest" -le 998 ] \
                    && grep -q 'MAIA_TEST_8BIT_REPORT' <<<"$report" && grep -q -F '\303' <<<"$report"; then
                ok "SpamAssassin's report with 8-bit text goes into X-Spam-Report escaped, its lines kept (longest header line: $longest)"
            else
                fail "X-Spam-Report with 8-bit text: longest header line $longest; $(head -c 300 <<<"${report:-no X-Spam-Report}")"
            fi
        else
            skipped "this Maia source's maiad puts SpamAssassin's report into X-Spam-Report as it is"
        fi

        # A white/blacklist pattern that a regular expression would take
        # forever over (with \$child_timeout at 20 seconds, the message would
        # be refused for now): maiad matches patterns without one.
        if maiad_has 'sub maia_wildcard_match'; then
            # Twelve a's and then a b, against forty a's and no b: as a
            # regular expression (.*a.*a...ab.*), every way of placing the
            # a's is tried before it fails, which takes far longer than the
            # 20 seconds the message has.
            slow_pattern='*a*a*a*a*a*a*a*a*a*a*a*ab*'
            wblist_add "$slow_pattern" B
            regression_sender=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa@test.example
            started=$(date +%s)
            answer=$(send_made clean "Maia regression slow pattern")
            took=$(( $(date +%s) - started ))
            regression_sender=sender@example.net
            wblist_remove "$slow_pattern"
            if grep -q '^answer: 2' <<<"$answer" && [ "$took" -lt 15 ]; then
                ok "a white/blacklist pattern that a regular expression would take forever over is matched at once (${took}s)"
            else
                fail "a white/blacklist pattern that a regular expression would take forever over: after ${took}s, ${answer:-no answer}"
            fi
        else
            skipped "this Maia source's maiad matches white/blacklist patterns with a regular expression"
        fi

        regression_filter=$scan
    else
        fail "the filter with the regression tests' settings did not come up"
        docker logs "$scan_reg" 2>&1 | tail -n 15
    fi
    docker rm -f -v "$scan_reg" >/dev/null 2>&1 || true
    # The filter filled its folders as root (spamassassin/channel.d among
    # them); a container removes what it wrote.
    docker run --rm -v "$reg_dir:/own" "$PYTHON_IMAGE" sh -c 'rm -rf /own/*' >/dev/null 2>&1 || true
    rm -rf "$reg_dir" 2>/dev/null || true
fi

# --- headers, white/blacklists, file types --------------------------------------------
note "regressions: subjects, white/blacklists, file types, link tokens"
# A subject in UTF-8 as it is, without RFC 2047 encoding, is stored as written.
if maiad_has 'Header text that is not inside an RFC 2047 encoded word'; then
    utf8_subject='Maia regression Größe ✓ unencoded'
    send_made utf8-subject "$utf8_subject" >/dev/null
    # compared as bytes, as the GB18030 test in tests/run.sh does
    utf8_stored=$(case "$db_type" in
            pgsql) echo "SELECT encode(convert_to(subject, 'UTF8'), 'hex') FROM maia_mail WHERE subject LIKE '%unencoded';" ;;
            *)     echo "SELECT LOWER(HEX(subject)) FROM maia_mail WHERE subject LIKE '%unencoded';" ;;
        esac | sql | tr -d '[:space:]')
    utf8_want=$(printf '%s' "$utf8_subject" | od -An -tx1 | tr -d ' \n')
    if [ "$utf8_stored" = "$utf8_want" ]; then
        ok "a subject in UTF-8 without RFC 2047 encoding is stored as written"
    else
        fail "a subject in UTF-8 without RFC 2047 encoding is stored as '$utf8_stored', expected '$utf8_want'"
    fi
else
    skipped "this Maia source's maiad does not decode subjects in 8-bit text without RFC 2047 encoding"
fi

# White/blacklist patterns with * and ? match as they always did.
wblist_add 'white?@regress.example' W
wblist_add '*@black.regress.example' B
regression_sender=white7@regress.example
send_made gtube "Maia regression whitelisted spam" >/dev/null
regression_sender=someone@black.regress.example
send_made clean "Maia regression blacklisted" >/dev/null
regression_sender=white77@regress.example
send_made gtube "Maia regression not whitelisted" >/dev/null
regression_sender=sender@example.net
wblist_remove 'white?@regress.example'
wblist_remove '*@black.regress.example'
if sink_subject "Maia regression whitelisted spam" && ! sink_subject "Maia regression blacklisted" \
        && ! sink_subject "Maia regression not whitelisted" \
        && [ "$(quarantined 'Maia regression not whitelisted' "'S','P'")" = 1 ]; then
    ok "white/blacklist patterns with ? and * match as they should (white?@, *@black.)"
else
    fail "white/blacklist patterns: whitelisted spam delivered: $(sink_subject 'Maia regression whitelisted spam' && echo yes || echo no), blacklisted held: $(sink_subject 'Maia regression blacklisted' && echo no || echo yes), one letter too many held: $(quarantined 'Maia regression not whitelisted' "'S','P'")"
fi

# file(1)'s wording of today: a script that starts with #! is a text, not a
# program to ban, and a Microsoft Cabinet archive is known as cab, which the
# banned-file rules name.
if maiad_has 'Microsoft Cabinet (file|archive)'; then
    send_made script "Maia regression script" >/dev/null
    send_made cab "Maia regression cabinet" >/dev/null
    if sink_subject "Maia regression script" && [ "$(quarantined 'Maia regression script' "'F'")" = 0 ]; then
        ok "a script that starts with #! is not banned as a program"
    else
        fail "a script that starts with #! is banned ($(quarantined 'Maia regression script' "'F'")) or not delivered"
    fi
    if [ "$(quarantined 'Maia regression cabinet' "'F'")" = 1 ] && ! sink_subject "Maia regression cabinet"; then
        ok "a Microsoft Cabinet archive is known as one, and banned by the rule for cab"
    else
        fail "a Microsoft Cabinet archive is not banned by the rule for cab ($(quarantined 'Maia regression cabinet' "'F'"))"
    fi
else
    skipped "this Maia source's maiad has the file-type map of 2005"
fi

# The links in the quarantine carry a token of 64 characters: a UUID and 32
# random letters and digits. Each is different. (The tokens maiad made for
# the messages of these tests; others were put in by the tests themselves.)
# How many there are depends on the Maia source: the tests for a fix that
# an older maiad lacks, such as einheit's, send no mail, so it leaves fewer
# (11 to 15, against 19 to 29). A handful is enough to see their form and
# that they differ.
tokens=$(echo "SELECT r.token FROM maia_mail_recipients r JOIN maia_mail m ON m.id = r.mail_id
               WHERE m.subject LIKE 'Maia regression%';" | sql)
token_count=$(grep -c . <<<"$tokens" || true)
if [ "$token_count" -ge 5 ] && ! grep -v -q -E '^$|^[0-9A-Fa-f]{32}[A-Z0-9]{32}$' <<<"$tokens" \
        && [ "$(sort -u <<<"$tokens" | grep -c .)" = "$token_count" ]; then
    ok "the $token_count link tokens are 64 characters each, as they should be, and all different"
else
    fail "link tokens: $token_count, of which $(sort -u <<<"$tokens" | grep -c .) different; $(grep -v -E '^$|^[0-9A-Fa-f]{32}[A-Z0-9]{32}$' <<<"$tokens" | head -n 2 | od -c | head -n 4 | tr '\n' ' ')"
fi

# The messages above, whitelisted ones among them, all came from the test mail
# server's address, and SpamAssassin's sender reputation (TxRep) has taken
# note: it would pull the scores of what tests/run.sh sends next. Forgotten.
echo "DELETE FROM txrep;" | sql

# cron_has TEXT FILE: the file in the maia-cron image has that text in it.
cron_has() { docker run --rm --entrypoint grep "$CRON_IMAGE" -q -F -- "$1" "$2"; }

# --- SpamAssassin's rule names ---------------------------------------------------------
note "regressions: SpamAssassin's rule names"
# Every filter copies the rule names into the database at its start, and
# two that start together (as tests/run.sh starts two) can both find a rule
# missing and both add it. The second one used to stop at the database's
# refusal, with the rest of its rules not looked at. Four runs at once, on
# rules no other test has, so that each has to be added: all four end
# well, and each rule is there once.
if cron_has 'Rule added by another run meanwhile' /var/lib/maia/scripts/load-sa-rules.pl; then
    race_rules=400
    # shellcheck disable=SC2016  # expanded in the container
    race_out=$(cron sh -c '
        d=$(mktemp -d); chmod 0755 "$d"; mkdir -m 0755 "$d/local" "$d/system" "$d/user"
        i=0
        while [ "$i" -lt "$1" ]; do
            echo "describe MAIA_REGRESS_RACE_$i Maia regression test rule $i"
            i=$((i + 1))
        done >"$d/local/maia-race.cf"
        chmod 0644 "$d/local/maia-race.cf"
        load() {
            status=0
            maia-as-maia /var/lib/maia/scripts/load-sa-rules.pl --local-cf-dir="$d/local" \
                --system-rules-dir="$d/system" --user-rules-dir="$d/user" >"$d/out.$1" 2>&1 || status=$?
            echo "$status" >"$d/status.$1"
        }
        load 1 & load 2 & load 3 & load 4 &
        wait
        echo "statuses: $(cat "$d/status.1" "$d/status.2" "$d/status.3" "$d/status.4" | tr "\n" " ")"
        cat "$d"/out.*
    ' sh "$race_rules" </dev/null 2>&1) || true
    race_counts=$(echo "SELECT COUNT(*), COUNT(DISTINCT rule_name) FROM maia_sa_rules WHERE rule_name LIKE 'MAIA%REGRESS%RACE%';" \
        | sql | tr -s '[:space:]|' ' ' | sed 's/^ //; s/ $//')
    if grep -q -x 'statuses: 0 0 0 0 ' <<<"$race_out" && [ "$race_counts" = "$race_rules $race_rules" ] \
            && ! grep -q -i 'duplicate\|FATAL' <<<"$race_out"; then
        ok "four load-sa-rules.pl runs at once all end well, and each of $race_rules new rules is there once"
    else
        fail "four load-sa-rules.pl runs at once: $(grep -m 1 '^statuses:' <<<"$race_out" || echo 'no statuses'); rules (count, distinct): $race_counts; $(grep -i -m 1 'duplicate\|FATAL' <<<"$race_out" || true)"
    fi
    echo "DELETE FROM maia_sa_rules WHERE rule_name LIKE 'MAIA%REGRESS%RACE%';" | sql
else
    skipped "this Maia source's load-sa-rules.pl stops when another run adds a rule at the same moment"
fi

# maiad records the rules each spam fired: it adds a rule it has not seen
# before, and counts a hit on each. Its processes work side by side, so two
# can find the same new rule missing and both add it; the second insert was
# refused, and since maiad's connection raises errors, the whole message was
# refused for now (451). And each read a rule's count and wrote that number
# plus one, so two that counted the same rule at the same moment lost one hit.
# Ten rounds of eight messages at once (as many as the filter has
# processes), each firing the 40 rules tests/run.sh gave this filter, with
# those rules taken out of the database first, so that each round adds them
# anew. (On a maiad without the fixes, hits were lost in every round; a
# message was refused in about one round in six.)
fix_added=0 fix_counted=0
if maiad_has 'added by another maiad process meanwhile'; then fix_added=1; fi
if maiad_has 'rule_count = rule_count + 1'; then fix_counted=1; fi
if [ "$fix_added$fix_counted" != 00 ]; then
    hit_rules=40 hit_mails=8 hit_rounds=10
    hit_log_from=$(docker logs "$scan" 2>&1 | wc -l)
    hit_problems="" hit_refused="" hit_counts_off=""
    for round in $(seq 1 "$hit_rounds"); do
        echo "DELETE FROM maia_sa_rules WHERE rule_name LIKE 'MAIA_TEST_HIT_RACE%';" | sql
        # shellcheck disable=SC2016  # expanded in the container
        hit_answers=$(docker exec "$sink" sh -c '
            i=0
            while [ "$i" -lt "$3" ]; do
                python /send-mail.py --host "$1" --to "$2" --kind clean --subject "Maia rule-hit race $4.$i" >/tmp/hit-race.$i 2>&1 &
                i=$((i + 1))
            done
            wait
            cat /tmp/hit-race.*; rm -f /tmp/hit-race.*' sh "$scan" "$admin" "$hit_mails" "$round" 2>&1) || true
        accepted=$(grep -c '^answer: 2' <<<"$hit_answers" || true)
        if [ "$accepted" != "$hit_mails" ]; then
            hit_refused="$hit_refused round $round: $accepted of $hit_mails accepted ($(grep '^answer:' <<<"$hit_answers" | grep -v '^answer: 2' | head -n 1 | cut -c 1-160));"
        fi
        counts=$(echo "SELECT COUNT(*), COUNT(DISTINCT rule_name), SUM(CASE WHEN rule_count = $accepted THEN 1 ELSE 0 END)
                         FROM maia_sa_rules WHERE rule_name LIKE 'MAIA_TEST_HIT_RACE%';" | sql | tr -s '[:space:]|' ' ' | sed 's/^ //; s/ $//')
        linked=$(echo "SELECT COUNT(*) FROM maia_sa_rules_triggered t JOIN maia_sa_rules r ON r.id = t.rule_id
                        JOIN maia_mail m ON m.id = t.mail_id
                       WHERE r.rule_name LIKE 'MAIA_TEST_HIT_RACE%' AND m.subject LIKE 'Maia rule-hit race $round.%';" | sql | tr -d '[:space:]')
        read -r rows names right <<<"$counts"
        # What every message that was accepted must show, fixes or not: the
        # rules there once each, and all 40 of its hits linked to it.
        if [ "$accepted" = 0 ] || [ "$rows" != "$hit_rules" ] || [ "$names" != "$hit_rules" ] \
                || [ "$linked" != $((hit_rules * accepted)) ]; then
            hit_problems="$hit_problems round $round: $accepted accepted, $rows rows for $names of $hit_rules rules, $linked hits linked;"
        fi
        # How many rules counted how many hits ("8x40" when all is well).
        spread=$(echo "SELECT rule_count, COUNT(*) FROM maia_sa_rules WHERE rule_name LIKE 'MAIA_TEST_HIT_RACE%'
                        GROUP BY rule_count ORDER BY rule_count;" | sql | tr -s ' |\t' 'x' | sed 's/^x//; s/x$//' | tr '\n' ' ')
        if [ "${right:-0}" != "$hit_rules" ]; then
            hit_counts_off="$hit_counts_off round $round, $accepted messages: ${spread% };"
        fi
    done
    hit_errors=$(docker logs "$scan" 2>&1 | tail -n +"$((hit_log_from + 1))" \
        | grep -i -E 'Duplicate entry|duplicate key value|\[record_tests\] Couldn' || true)
    if [ -n "$hit_problems" ]; then
        fail "messages that fire the same new rules at once:$hit_problems"
    fi
    if [ "$fix_added" = 1 ]; then
        if [ -z "$hit_refused" ] && [ -z "$hit_errors" ]; then
            ok "$hit_mails messages at once that add the same new rules are all accepted, in $hit_rounds rounds, with no error"
        else
            fail "messages at once that add the same new rules:${hit_refused:- all accepted;} lines about it in the log: $(grep -c . <<<"$hit_errors" || true)"
            head -n 2 <<<"$hit_errors" | cut -c 1-300 | sed 's/^/     /'
        fi
    else
        skipped "this Maia source's maiad refuses a message for now when another of its processes adds the same new rule"
    fi
    if [ "$fix_counted" = 1 ]; then
        if [ -z "$hit_counts_off" ]; then
            ok "every hit of $hit_mails messages at once on the same $hit_rules rules is counted, in $hit_rounds rounds"
        else
            fail "hits lost when messages at once count the same rules (hits x rules):$hit_counts_off"
        fi
    else
        skipped "this Maia source's maiad loses a hit when two of its processes count the same rule at once"
    fi
    sql <<SQL
DELETE FROM maia_sa_rules_triggered WHERE mail_id IN (SELECT id FROM maia_mail WHERE subject LIKE 'Maia rule-hit race%');
DELETE FROM maia_mail_recipients WHERE mail_id IN (SELECT id FROM maia_mail WHERE subject LIKE 'Maia rule-hit race%');
DELETE FROM maia_mail WHERE subject LIKE 'Maia rule-hit race%';
DELETE FROM maia_sa_rules WHERE rule_name LIKE 'MAIA_TEST_HIT_RACE%';
SQL
else
    skipped "this Maia source's maiad refuses a message for now when another of its processes adds the same new rule"
    skipped "this Maia source's maiad loses a hit when two of its processes count the same rule at once"
fi

# An insert of a new rule that the database refuses is tried again. MariaDB
# breaks a deadlock between processes adding the same rule by refusing one
# of the inserts outright, and the rule is not there to be found until the
# other process has finished its own: maiad then refused the message for now
# (451), which is what the rounds above ran into now and then, their rules
# being deleted and added again each round. Here the database itself refuses
# the first two inserts of one of those rules, through a trigger that counts
# on a sequence (a sequence keeps its count when the insert is undone). The
# message is accepted all the same, on the third insert of that rule.
if maiad_has 'was refused (%s), trying again'; then
    echo "DELETE FROM maia_sa_rules WHERE rule_name LIKE 'MAIA_TEST_HIT_RACE%';" | sql
    if [ "$db_type" = mysql ]; then
        sql <<'SQL'
DROP TRIGGER IF EXISTS maia_test_refuse;
DROP SEQUENCE IF EXISTS maia_test_refuse_seq;
CREATE SEQUENCE maia_test_refuse_seq START WITH 1 INCREMENT BY 1 NOCACHE;
DELIMITER //
CREATE TRIGGER maia_test_refuse BEFORE INSERT ON maia_sa_rules FOR EACH ROW
BEGIN
  IF NEW.rule_name = 'MAIA_TEST_HIT_RACE_07' AND NEXTVAL(maia_test_refuse_seq) <= 2 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused for the test';
  END IF;
END//
DELIMITER ;
SQL
        refuse_tried_sql="SELECT NEXTVAL(maia_test_refuse_seq) - 1;"
        refuse_drop_sql="DROP TRIGGER IF EXISTS maia_test_refuse; DROP SEQUENCE IF EXISTS maia_test_refuse_seq;"
    else
        sql <<'SQL'
SET client_min_messages = warning;
DROP TRIGGER IF EXISTS maia_test_refuse ON maia_sa_rules;
DROP SEQUENCE IF EXISTS maia_test_refuse_seq;
CREATE SEQUENCE maia_test_refuse_seq;
CREATE OR REPLACE FUNCTION maia_test_refuse_fn() RETURNS trigger AS $$
BEGIN
  IF NEW.rule_name = 'MAIA_TEST_HIT_RACE_07' AND nextval('maia_test_refuse_seq') <= 2 THEN
    RAISE EXCEPTION 'refused for the test';
  END IF;
  RETURN NEW;
END $$ LANGUAGE plpgsql;
CREATE TRIGGER maia_test_refuse BEFORE INSERT ON maia_sa_rules FOR EACH ROW EXECUTE FUNCTION maia_test_refuse_fn();
SQL
        refuse_tried_sql="SELECT nextval('maia_test_refuse_seq') - 1;"
        refuse_drop_sql="SET client_min_messages = warning; DROP TRIGGER IF EXISTS maia_test_refuse ON maia_sa_rules; DROP FUNCTION IF EXISTS maia_test_refuse_fn(); DROP SEQUENCE IF EXISTS maia_test_refuse_seq;"
    fi
    refuse_answer=$(lmtp --kind clean --subject "Maia rule-hit race refused" 2>&1 || true)
    refuse_tried=$(echo "$refuse_tried_sql" | sql | tr -d '[:space:]')
    echo "$refuse_drop_sql" | sql
    refuse_rules=$(echo "SELECT COUNT(*) FROM maia_sa_rules WHERE rule_name LIKE 'MAIA_TEST_HIT_RACE%' AND rule_count = 1;" | sql | tr -d '[:space:]')
    # (of the 40 test rules: the message fires a few of SpamAssassin's own as well)
    refuse_linked=$(echo "SELECT COUNT(*) FROM maia_sa_rules_triggered t JOIN maia_sa_rules r ON r.id = t.rule_id
                            JOIN maia_mail m ON m.id = t.mail_id
                           WHERE r.rule_name LIKE 'MAIA_TEST_HIT_RACE%' AND m.subject = 'Maia rule-hit race refused';" | sql | tr -d '[:space:]')
    sql <<SQL
DELETE FROM maia_sa_rules_triggered WHERE mail_id IN (SELECT id FROM maia_mail WHERE subject = 'Maia rule-hit race refused');
DELETE FROM maia_mail_recipients WHERE mail_id IN (SELECT id FROM maia_mail WHERE subject = 'Maia rule-hit race refused');
DELETE FROM maia_mail WHERE subject = 'Maia rule-hit race refused';
DELETE FROM maia_sa_rules WHERE rule_name LIKE 'MAIA_TEST_HIT_RACE%';
SQL
    if grep -q '^answer: 2' <<<"$refuse_answer" && [ "$refuse_tried" = 3 ] && [ "$refuse_rules" = 40 ] && [ "$refuse_linked" = 40 ]; then
        ok "a message whose new rule the database refuses twice is accepted, on the third insert, with all 40 rules counted and linked"
    else
        fail "a new rule refused twice by the database: $({ grep '^answer:' <<<"$refuse_answer" | head -n 1 | cut -c 1-160; } || true); inserts of it tried: ${refuse_tried:-?}; rules counted: ${refuse_rules:-?} of 40; hits linked: ${refuse_linked:-?}"
    fi
else
    skipped "this Maia source's maiad refuses a message for now when the database refuses the insert of a new rule once"
fi

# With each hit, maiad writes the score the rule had in the message back to
# the database where it differs from the stored one. It compared every rule
# with the stored score of the last rule the message fired, and as text: a
# rule whose score had changed kept its old one whenever that last rule had
# the same score as its new one. Here MAIA_TEST_SCORE_CHANGED is stored with
# 9 where its score is now 3, and ZZ_MAIA_TEST_SCORE_LAST, the last rule of
# the message, with 3.
if maiad_has 'compared with the score of the last rule looked up'; then
    sql <<SQL
DELETE FROM maia_sa_rules WHERE rule_name IN ('MAIA_TEST_SCORE_CHANGED', 'ZZ_MAIA_TEST_SCORE_LAST');
INSERT INTO maia_sa_rules (rule_name, rule_score_3) VALUES ('MAIA_TEST_SCORE_CHANGED', 9);
INSERT INTO maia_sa_rules (rule_name, rule_score_3) VALUES ('ZZ_MAIA_TEST_SCORE_LAST', 3);
SQL
    answer=$(docker exec "$sink" python /send-mail.py --host "$scan" --to "$admin" --kind clean \
        --subject "Maia rule score test" 2>&1) || true
    scores=$(echo "SELECT rule_name, rule_score_3, rule_count FROM maia_sa_rules
                   WHERE rule_name IN ('MAIA_TEST_SCORE_CHANGED', 'ZZ_MAIA_TEST_SCORE_LAST') ORDER BY rule_name;" \
        | sql | tr -s ' |\t' ' ' | sed 's/^ //; s/ $//' | tr '\n' ';')
    # Compared as numbers: PostgreSQL gives 3.000, MariaDB 3.
    if grep -q '^answer: 2' <<<"$answer" \
            && awk -F'[ ;]' '{ exit !($2 == 3 && $3 == 1 && $5 == 3 && $6 == 1) }' <<<"$scores"; then
        ok "a rule whose score has changed gets its new one, whatever the score of the message's last rule"
    else
        fail "the score of a rule whose score has changed (name score hits): ${scores:-none}; ${answer:-no answer}"
    fi
    sql <<SQL
DELETE FROM maia_sa_rules_triggered WHERE mail_id IN (SELECT id FROM maia_mail WHERE subject = 'Maia rule score test');
DELETE FROM maia_mail_recipients WHERE mail_id IN (SELECT id FROM maia_mail WHERE subject = 'Maia rule score test');
DELETE FROM maia_mail WHERE subject = 'Maia rule score test';
DELETE FROM maia_sa_rules WHERE rule_name IN ('MAIA_TEST_SCORE_CHANGED', 'ZZ_MAIA_TEST_SCORE_LAST');
SQL
else
    skipped "this Maia source's maiad compares each rule's score with that of the message's last rule"
fi

note "regressions: when the database fails"
# maiad turns on DBI's RaiseError once it has connected, so a query that
# fails stops with an error. In check_mail() that is caught, the message is
# refused for now (451) and what was stored for it is removed again. But the
# database work after that catch was not covered: removing a failed
# message's items, cleaning up after a delivered one, and closing the
# connection. An error there stopped maiad's answer from going out at all,
# and the connection was dropped. Here the database refuses chosen updates
# and deletes through triggers, by subject:
#   "..., item kept"      its status update and its removal are refused
#   "..., item removed"   its status update is refused, its removal is not
#   "... after delivery"  the removal of the item, which maiad does after
#                         delivering it because the account keeps no ham
#                         (discard_ham), is refused
db_error_subjects="'Maia database error, item kept', 'Maia database error, item removed', 'Maia database error after delivery'"
if [ "$db_type" = mysql ]; then
    sql <<'SQL'
DROP TRIGGER IF EXISTS maia_test_refuse_update;
DROP TRIGGER IF EXISTS maia_test_refuse_delete;
DELIMITER //
CREATE TRIGGER maia_test_refuse_update BEFORE UPDATE ON maia_mail_recipients FOR EACH ROW
BEGIN
  IF (SELECT subject FROM maia_mail WHERE id = NEW.mail_id)
       IN ('Maia database error, item kept', 'Maia database error, item removed') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused for the test';
  END IF;
END//
CREATE TRIGGER maia_test_refuse_delete BEFORE DELETE ON maia_mail FOR EACH ROW
BEGIN
  IF OLD.subject IN ('Maia database error, item kept', 'Maia database error after delivery') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused for the test';
  END IF;
END//
DELIMITER ;
SQL
    db_error_drop_sql="DROP TRIGGER IF EXISTS maia_test_refuse_update; DROP TRIGGER IF EXISTS maia_test_refuse_delete;"
else
    sql <<'SQL'
SET client_min_messages = warning;
DROP TRIGGER IF EXISTS maia_test_refuse_update ON maia_mail_recipients;
DROP TRIGGER IF EXISTS maia_test_refuse_delete ON maia_mail;
CREATE OR REPLACE FUNCTION maia_test_refuse_update_fn() RETURNS trigger AS $$
BEGIN
  IF (SELECT subject FROM maia_mail WHERE id = NEW.mail_id)
       IN ('Maia database error, item kept', 'Maia database error, item removed') THEN
    RAISE EXCEPTION 'refused for the test';
  END IF;
  RETURN NEW;
END $$ LANGUAGE plpgsql;
CREATE OR REPLACE FUNCTION maia_test_refuse_delete_fn() RETURNS trigger AS $$
BEGIN
  IF OLD.subject IN ('Maia database error, item kept', 'Maia database error after delivery') THEN
    RAISE EXCEPTION 'refused for the test';
  END IF;
  RETURN OLD;
END $$ LANGUAGE plpgsql;
CREATE TRIGGER maia_test_refuse_update BEFORE UPDATE ON maia_mail_recipients FOR EACH ROW EXECUTE FUNCTION maia_test_refuse_update_fn();
CREATE TRIGGER maia_test_refuse_delete BEFORE DELETE ON maia_mail FOR EACH ROW EXECUTE FUNCTION maia_test_refuse_delete_fn();
SQL
    db_error_drop_sql="SET client_min_messages = warning;
DROP TRIGGER IF EXISTS maia_test_refuse_update ON maia_mail_recipients;
DROP TRIGGER IF EXISTS maia_test_refuse_delete ON maia_mail;
DROP FUNCTION IF EXISTS maia_test_refuse_update_fn();
DROP FUNCTION IF EXISTS maia_test_refuse_delete_fn();"
fi
# first_line TEXT: the answer line of send-mail.py, or else its first line, short.
first_line() { { grep '^answer:' <<<"$1" || head -n 1 <<<"$1"; } | head -n 1 | cut -c 1-160; }
# db_lmtp: lmtp, without sending a message once more when nothing listens.
# What is tested here is maiad's answer to each message at the first try, so a
# maiad that went away while the database failed counts as a failure, not
# something to wait out.
db_lmtp() { lmtp --restart-wait 0 "$@"; }

# A message fails, and its removal fails too: the 451 still goes out.
if maiad_has "Couldn't remove mail item %s after the failure"; then
    kept_answer=$(db_lmtp --kind clean --subject "Maia database error, item kept" 2>&1 || true)
    if grep -q '^answer: 451 ' <<<"$kept_answer"; then
        ok "a message that fails, and whose removal the database refuses as well, still gets its 451"
    else
        fail "a message that fails, and whose removal the database refuses as well: $(first_line "$kept_answer")"
    fi
else
    skipped "this Maia source's maiad drops the connection when it cannot remove a failed message's items"
fi

# A message fails: all it stored is removed, its recipients' references too.
# Those were left behind, for expire-quarantine-cache.pl to find as "stray
# references", which it takes to mean a bug.
if maiad_has 'left behind as stray references'; then
    gone_prior=$(echo "SELECT COALESCE(MAX(id), 0) FROM maia_mail;" | sql | tr -d '[:space:]')
    gone_answer=$(db_lmtp --kind clean --subject "Maia database error, item removed" 2>&1 || true)
    gone_left=$(echo "SELECT (SELECT COUNT(*) FROM maia_mail WHERE id > $gone_prior),
                             (SELECT COUNT(*) FROM maia_mail_recipients WHERE mail_id > $gone_prior);" \
        | sql | tr -s ' |\t\n' ' ' | sed 's/^ //; s/ $//')
    if grep -q '^answer: 451 ' <<<"$gone_answer" && [ "$gone_left" = "0 0" ]; then
        ok "a message that fails leaves nothing behind, not even its recipients' references"
    else
        fail "a message that fails: $(first_line "$gone_answer"); items and recipients' references left: ${gone_left:-?}"
    fi
else
    skipped "this Maia source's maiad leaves a failed message's recipients' references behind"
fi

# The cleanup after a delivery fails: the message has been passed on, so it
# must get its 250, or the sending server sends it again. The message must be
# ham for this: by now the test message scores as spam on some systems, so
# the administrator's spam levels are out of reach meanwhile.
if maiad_has "Couldn't clean up mail item %s"; then
    discard_before=$(echo "SELECT discard_ham FROM maia_users WHERE id = $admin_user_id;" | sql | tr -d '[:space:]')
    read -r tag2_before kill_before <<<"$(echo "SELECT spam_tag2_level, spam_kill_level FROM policy WHERE id = $admin_policy;" | sql)"
    echo "UPDATE maia_users SET discard_ham = 'Y' WHERE id = $admin_user_id;" | sql
    set_policy "spam_tag2_level = 999, spam_kill_level = 999"
    after_answer=$(db_lmtp --kind clean --subject "Maia database error after delivery" 2>&1 || true)
    set_policy "spam_tag2_level = ${tag2_before:-5}, spam_kill_level = ${kill_before:-5}"
    echo "UPDATE maia_users SET discard_ham = '${discard_before:-N}' WHERE id = $admin_user_id;" | sql
    after_copies=$(docker logs "$sink" 2>/dev/null | grep -c -F '"subject": "Maia database error after delivery"' || true)
    # The item is still there (its removal was refused), without references:
    # so the cleanup did run into the refusal.
    after_item=$(echo "SELECT (SELECT COUNT(*) FROM maia_mail WHERE subject = 'Maia database error after delivery'),
                              (SELECT COUNT(*) FROM maia_mail_recipients r JOIN maia_mail m ON m.id = r.mail_id
                                WHERE m.subject = 'Maia database error after delivery');" \
        | sql | tr -s ' |\t\n' ' ' | sed 's/^ //; s/ $//')
    if grep -q '^answer: 250 ' <<<"$after_answer" && [ "$after_copies" = 1 ] && [ "$after_item" = "1 0" ]; then
        ok "a message whose cleanup after delivery the database refuses gets its 250, and is delivered once"
    else
        fail "a cleanup after delivery that the database refuses: $(first_line "$after_answer"); copies delivered: ${after_copies:-?}; items and references: ${after_item:-?} (1 0 expected)"
    fi
else
    skipped "this Maia source's maiad drops the connection when its cleanup after a delivery fails"
fi

echo "$db_error_drop_sql" | sql
# (the references a maiad without the fix left behind: theirs are the only
# ones above $gone_prior without an item)
[ -n "${gone_prior:-}" ] && echo "DELETE FROM maia_mail_recipients WHERE mail_id > $gone_prior
    AND NOT EXISTS (SELECT 1 FROM maia_mail m WHERE m.id = maia_mail_recipients.mail_id);" | sql
sql <<SQL
DELETE FROM maia_mail_recipients WHERE mail_id IN (SELECT id FROM maia_mail WHERE subject IN ($db_error_subjects));
DELETE FROM maia_sa_rules_triggered WHERE mail_id IN (SELECT id FROM maia_mail WHERE subject IN ($db_error_subjects));
DELETE FROM maia_mail WHERE subject IN ($db_error_subjects);
SQL

# The database stops, while a message is handed over, and starts again. With
# no connection made, maiad still closed the connection it had not made
# (maia_disconnect on nothing), so here too its answer was lost.
if maiad_has 'no connection was made, so there is none to close'; then
    # The maia-scan container's log from here on, the last of it indented:
    # shown when a check below fails, so that what happened meanwhile shows.
    scan_log_from=$(docker logs "$scan" 2>&1 | wc -l)
    scan_log_since_stop() { docker logs "$scan" 2>&1 | tail -n +"$((scan_log_from + 1))" || true; }
    # The watchdog's own lines, then the last of maiad's.
    show_scan_log() {
        local since
        since=$(scan_log_since_stop)
        { grep '^maia-scan: ' <<<"$since" || true; echo '...'; tail -n 30 <<<"$since"; } | sed 's/^/     /'
    }
    reg_maiad_master() { docker exec "$scan" cat /run/maia/maiad.supervised.pid 2>/dev/null || true; }
    master_before=$(reg_maiad_master)
    docker stop --time 30 "$db" >/dev/null
    stopped_at=$(date +%s)
    down_answer=$(db_lmtp --kind clean --subject "Maia database stopped" 2>&1 || true)
    # A recipient maiad has not looked up before: at RCPT TO it asks the
    # database for the recipient's message size limit. That lookup failing
    # ended the session without an answer.
    if maiad_has 'lookup failed, try again later'; then
        rcpt_answer=$(db_lmtp --to "maia-db-down-$$-$RANDOM@example.com" --kind clean \
            --subject "Maia database stopped, a new recipient" 2>&1 || true)
    fi

    # The watchdog in the maia-scan container: its probe finds that maiad
    # cannot reach the database (exit status 2), and maiad is left running,
    # since starting it again would not bring the database back. That holds
    # for a maiad that drops the connection at RCPT TO as well, so it does
    # not depend on the Maia source. The database stays away here for more
    # than three of the watchdog's checks, and meanwhile the count of failed
    # messages is set to 9, which would also have had maiad started again.
    probe_rc=0
    probe_out=$(docker exec "$scan" maia-scan-probe 2>&1) || probe_rc=$?
    if [ "$probe_rc" = 2 ] && grep -q 'the database at .* does not accept connections' <<<"$probe_out"; then
        ok "with the database stopped, the probe says so, with exit status 2"
    else
        fail "with the database stopped, the probe: exit status $probe_rc, $(head -n 1 <<<"$probe_out" | cut -c 1-200)"
    fi
    health_names_db() {
        local said
        said=$(docker exec "$scan" maia-scan-healthcheck 2>&1 || true)
        grep -q 'the database at .* does not accept connections' <<<"$said"
    }
    db_health=0
    if wait_until 60 health_names_db; then db_health=1; fi
    stopped_for=$(( stopped_at + 20 - $(date +%s) ))
    if [ "$stopped_for" -gt 0 ]; then sleep "$stopped_for"; fi
    # The count is put back as it was before the database is started again:
    # maia-scan-logwatch keeps its own and writes the file only when that
    # changes. In between, two of the watchdog's looks, seen by its writes
    # of the health status: the second began after the count was set. (A
    # look can take over 20 seconds here, where looking up the stopped
    # database's name keeps maiad waiting.)
    health_at() { docker exec "$scan" cat /run/maia/health 2>/dev/null | awk '{ print $2 }' || true; }
    health_after() { local at; at=$(health_at); [ -n "$at" ] && [ "$at" -gt "$seen_at" ]; }
    failures_kept=$(docker exec "$scan" cat /run/maia/failures 2>/dev/null || true)
    seen_at=$(date +%s)
    docker exec "$scan" sh -c 'printf "9\nTROUBLE in check_mail: written by the test\n" >/run/maia/failures'
    for _ in 1 2; do
        wait_until 90 health_after || true
        seen_at=$(health_at)
        seen_at=${seen_at:-0}
    done
    printf '%s\n' "$failures_kept" | docker exec -i "$scan" sh -c 'cat >/run/maia/failures'
    master_now=$(reg_maiad_master)
    watch_log=$(scan_log_since_stop)
    left_running=$(grep -c 'maia-scan: maiad is left running' <<<"$watch_log" || true)
    if [ "$db_health" = 1 ] && [ -n "$master_now" ] && [ "$master_now" = "$master_before" ] \
            && ! grep -q 'maia-scan: starting maiad again' <<<"$watch_log" && [ "$left_running" = 1 ]; then
        ok "with the database stopped for $(( $(date +%s) - stopped_at )) s and 9 failed messages on the count, the watchdog leaves maiad running, says so once, and the health check names the database"
    else
        fail "with the database stopped, the watchdog: health check named the database: $db_health; maiad's process ${master_before:-?} -> ${master_now:-?}; 'left running' logged ${left_running:-0} time(s)"
        show_scan_log
    fi

    docker start "$db" >/dev/null
    if [ "$kind" = maia-database ]; then wait_for_db || true; fi
    db_back=0
    for attempt in $(seq 1 60); do
        if echo 'SELECT 1;' | sql >/dev/null 2>&1; then db_back=1; break; fi
        sleep 2
    done
    [ "$db_back" = 1 ] || fail "the database did not come back after the test stopped it"
    if grep -q '^answer: 451 ' <<<"$down_answer"; then
        ok "with the database stopped, a message gets a 451"
    else
        fail "with the database stopped: $(first_line "$down_answer")"
        show_scan_log
    fi
    if maiad_has 'lookup failed, try again later'; then
        if grep -q '^answer: 451 4\.3\.0 ' <<<"$rcpt_answer"; then
            ok "with the database stopped, a recipient maiad has not looked up before gets a 451 at RCPT TO"
        else
            fail "with the database stopped, a recipient maiad has not looked up before: $(first_line "$rcpt_answer")"
            show_scan_log
        fi
    else
        skipped "this Maia source's maiad drops the connection when a recipient's lookup at RCPT TO fails"
    fi
    # Until maiad answers again. A maiad that does not connect again by
    # itself keeps failing once the database is back, and the watchdog then
    # starts it again; a message sent meanwhile would find no one listening.
    for attempt in $(seq 1 90); do
        docker exec "$scan" maia-scan-probe --quiet >/dev/null 2>&1 && break
        sleep 2
    done
    # maiad's processes keep a connection for their policy lookups from one
    # message to the next, and a restart of the database server closes it
    # under them. Here the database closes them itself, once a few messages
    # have made sure maiad's processes have one, so that the check does not
    # depend on how long the restart above took, or on whether the watchdog
    # restarted maiad meanwhile. The messages after it must not fail.
    if maiad_has 'try the lookup once more on a new connection'; then
        # A maiad that connects again by itself is healthy again without
        # being started again, and the watchdog says the database is back.
        healthy_again() { docker exec "$scan" maia-scan-healthcheck >/dev/null 2>&1; }
        if wait_until 60 healthy_again && [ "$(reg_maiad_master)" = "$master_before" ] \
                && grep -q -e 'maia-scan: the database answers again' -e 'maia-scan: the database accepts connections again' \
                    <<<"$(scan_log_since_stop)"; then
            ok "once the database is back the filter is healthy again, without maiad being started again"
        else
            fail "once the database is back: health '$(docker exec "$scan" maia-scan-healthcheck 2>&1 || true)'; maiad's process ${master_before:-?} -> $(reg_maiad_master)"
            show_scan_log
        fi
        for i in 1 2 3; do
            db_lmtp --kind clean --subject "Maia database back, before $i" >/dev/null 2>&1 || true
        done
        if [ "$db_type" = mysql ]; then
            closed=0
            for id in $(echo "SELECT ID FROM information_schema.PROCESSLIST
                              WHERE DB = DATABASE() AND ID <> CONNECTION_ID();" | sql); do
                echo "KILL CONNECTION $id;" | sql >/dev/null 2>&1 && closed=$((closed + 1))
            done
        else
            closed=$(echo "SELECT count(*) FROM (SELECT pg_terminate_backend(pid) AS gone FROM pg_stat_activity
                             WHERE datname = current_database() AND pid <> pg_backend_pid()
                               AND backend_type = 'client backend') AS t WHERE gone;" | sql | tr -d '[:space:]')
        fi
        back_answers=""
        for i in 1 2 3; do
            back_answer=$(db_lmtp --kind clean --subject "Maia database back $i" 2>&1 || true)
            grep -q '^answer: 250 ' <<<"$back_answer" || back_answers+=" message $i: $(first_line "$back_answer");"
        done
        if [ "${closed:-0}" -gt 0 ] && [ -z "$back_answers" ]; then
            ok "once the database has closed maiad's connections ($closed), the next messages are accepted at the first try"
        else
            fail "once the database has closed maiad's connections (${closed:-0} closed):${back_answers:- the messages were accepted, but there was no connection to close}"
        fi
        sql <<SQL
DELETE FROM maia_mail_recipients WHERE mail_id IN (SELECT id FROM maia_mail WHERE subject LIKE 'Maia database back %');
DELETE FROM maia_sa_rules_triggered WHERE mail_id IN (SELECT id FROM maia_mail WHERE subject LIKE 'Maia database back %');
DELETE FROM maia_mail WHERE subject LIKE 'Maia database back %';
SQL
    else
        skipped "this Maia source's maiad keeps a policy lookup connection that a database restart has closed"
    fi
else
    skipped "this Maia source's maiad drops the connection when the database cannot be reached"
    skipped "this Maia source's maiad keeps a policy lookup connection that a database restart has closed"
    skipped "this Maia source's maiad drops the connection when a recipient's lookup at RCPT TO fails"
fi

# --- quarantine processing, digests, reminders, the lists in the web interface ---------
note "regressions: quarantine processing, digests, reminders and lists"
admin_id=$(echo "SELECT id FROM maia_users WHERE user_name = '$admin';" | sql | tr -d '[:space:]')
# A second account, on the administrator's policy and domain, as tests/run.sh
# makes one further on.
other=regress-other@example.com
admin_domain=$(echo "SELECT maia_domain_id FROM users WHERE email = '$admin';" | sql | tr -d '[:space:]')
echo "INSERT INTO users (priority, policy_id, email, maia_user_id, maia_domain_id)
      VALUES (7, $admin_policy, '$other', 0, $admin_domain);" | sql
other_address=$(echo "SELECT id FROM users WHERE email = '$other';" | sql | tr -d '[:space:]')
sql <<SQL
INSERT INTO maia_users (user_name, primary_email_id) VALUES ('$other', $other_address);
UPDATE users SET maia_user_id = (SELECT id FROM maia_users WHERE user_name = '$other') WHERE email = '$other';
INSERT INTO maia_stats (user_id) SELECT id FROM maia_users WHERE user_name = '$other';
SQL
other_id=$(echo "SELECT id FROM maia_users WHERE user_name = '$other';" | sql | tr -d '[:space:]')
# put_item SUBJECT SENDER SIZE SCORE CONTENTS TYPE RECIPIENT_ID...: a
# quarantine item for those accounts; prints its id. (Each link token is made
# of the item's id and the account's, so that it is unique however the
# function is called.)
put_item() {
    local subject=$1 sender=$2 size=$3 score=$4 contents=$5 type=$6 recipient
    shift 6
    echo "INSERT INTO maia_mail (received_date, size, sender_email, envelope_to, subject, contents, score)
          VALUES (CURRENT_TIMESTAMP, $size, '$sender', '$admin', '$subject', '$contents', $score);" | sql
    local id
    id=$(echo "SELECT MAX(id) FROM maia_mail WHERE subject = '$subject';" | sql | tr -d '[:space:]')
    for recipient in "$@"; do
        echo "INSERT INTO maia_mail_recipients (mail_id, recipient_id, type, token)
              VALUES ($id, $recipient, '$type', '$(printf 'regressiontoken%024d%025d' "$id" "$recipient")');" | sql
    done
    echo "$id"
}
site_spam_count() { echo "SELECT COALESCE(MAX(spam_count), 0) FROM bayes_vars WHERE username = '$bayes_user';" | sql | tr -d '[:space:]'; }
# sink_since LINE: the test mail server's records from that line of its log on.
sink_lines() { docker logs "$sink" 2>/dev/null | wc -l; }
sink_since() { docker logs "$sink" 2>/dev/null | tail -n +"$(($1 + 1))"; }
# sink_pick LINE TO SUBJECT-PART FIELD: from the records since LINE, the
# FIELD of each message to TO whose subject holds SUBJECT-PART, one per line
# ("count" for how many there are).
sink_pick() {
    sink_since "$1" | docker exec -i "$sink" python -c '
import json, sys
to, part, field = sys.argv[1:4]
found = []
for line in sys.stdin:
    try:
        record = json.loads(line)
    except ValueError:
        continue
    if record.get("to") == [to] and part in record.get("subject", ""):
        found.append(record)
if field == "count":
    print(len(found))
else:
    import base64
    for record in found:
        if field + "_b64" in record:
            value = base64.b64decode(record[field + "_b64"]).decode("utf-8", "replace")
        else:
            value = record.get(field, "")
        print("\n".join(value) if isinstance(value, list) else value)' "$2" "$3" "$4"
}

# An item that two accounts confirm as spam is learned once. The rows of one
# item used to go to different workers, or the second found the item gone
# and had an empty message learned. Whether two workers learning at once
# count it twice depends on timing, so the check also looks at how many
# workers the item's rows went to: one.
if cron_has 'All rows of one mail item go to' /var/lib/maia/scripts/process-quarantine.pl; then
    cron maia-cron-run process-quarantine.pl --learn </dev/null >/dev/null 2>&1 || true
    before=$(site_spam_count)
    learn_text="From: learner@example.net
To: $admin, $other
Subject: Maia regression learned once
Message-ID: <regress-learned-once@example.net>

Marigold cutlery quarterly orchard lantern velvet harbor kettle ribbon
saddle meadow pewter thimble lagoon walnut tapestry brook."
    put_item "Maia regression learned once" learner@example.net 400 9.5 "$learn_text" C "$admin_id" "$other_id" >/dev/null
    cron_extra=(-e MAIA_PQ_LOG_LEVEL=info)
    pq_out=$(cron maia-cron-run process-quarantine.pl --learn </dev/null 2>&1) || true
    cron_extra=()
    after=$(site_spam_count)
    if [ "$after" = $((before + 1)) ] && grep -q ': 0 learned ham, 1 learned spam' <<<"$pq_out" \
            && grep -q 'Reducing number of workers to 1 for' <<<"$pq_out"; then
        ok "a spam two accounts confirm is learned once ($before -> $after), by one worker, and counted once"
    else
        fail "a spam two accounts confirm: the site-wide Bayes database went $before -> $after; $({ grep -o 'Reducing number of workers to [0-9]*' <<<"$pq_out"; } || echo 'workers not reduced')"
        { grep -E 'processed|learned|Learned' <<<"$pq_out" | tail -n 6; } || true
    fi
else
    skipped "this Maia source's process-quarantine.pl learns an item once for each account that confirms it"
fi

# The digest of a domain's default account, which goes to each of the
# domain's administrators: one digest each (the second used to get the
# first's as well, and so on), with one "Domain Account" on the To: line;
# each item under its own heading (virus, attachment and header items all
# came under whichever heading was prepared first); a score of 12 shown as
# 12.0 (MariaDB hands it back as 12, which showed as "(no score)"); and
# what comes from the mail escaped in the HTML.
if cron_has 'each admin gets one digest' /var/lib/maia/scripts/send-quarantine-digests.pl; then
    # the domain the first-time setup made (MAIA_MAIL_DOMAIN=First.Example)
    domain_user=$(echo "SELECT id FROM maia_users WHERE user_name = '@first.example';" | sql | tr -d '[:space:]')
    domain_id=$(echo "SELECT id FROM maia_domains WHERE domain = '@first.example';" | sql | tr -d '[:space:]')
    admin_interval=$(echo "SELECT quarantine_digest_interval FROM maia_users WHERE id = $admin_id;" | sql | tr -d '[:space:]')
    sql <<SQL
DELETE FROM maia_domain_admins WHERE domain_id = $domain_id AND admin_id IN ($admin_id, $other_id);
INSERT INTO maia_domain_admins (domain_id, admin_id) VALUES ($domain_id, $admin_id);
INSERT INTO maia_domain_admins (domain_id, admin_id) VALUES ($domain_id, $other_id);
UPDATE maia_users SET quarantine_digest_interval = 0;
UPDATE maia_users SET quarantine_digest_interval = 1, last_digest_sent = NULL WHERE id = $domain_user;
SQL
    put_item "Maia regression digest virus" virus@example.net 300 0 x V "$domain_user" >/dev/null
    put_item "Maia regression digest header" header@example.net 300 0 x B "$domain_user" >/dev/null
    put_item "<b>Maia regression digest markup</b>" "<i>mallory</i>@example.net" 300 12 x S "$domain_user" >/dev/null
    from_line=$(sink_lines)
    digest_out=$(cron maia-cron-run send-quarantine-digests.pl </dev/null 2>&1) || true
    sleep 2
    # Back as it was: the domain's account has no quarantine of its own in
    # the rest of the tests.
    sql <<SQL
UPDATE maia_users SET quarantine_digest_interval = ${admin_interval:-0} WHERE id = $admin_id;
UPDATE maia_users SET quarantine_digest_interval = 0 WHERE id = $domain_user;
DELETE FROM maia_mail_recipients WHERE recipient_id = $domain_user;
DELETE FROM maia_mail WHERE subject IN ('Maia regression digest virus', 'Maia regression digest header',
                                        '<b>Maia regression digest markup</b>');
DELETE FROM maia_domain_admins WHERE domain_id = $domain_id AND admin_id IN ($admin_id, $other_id);
SQL
    to_admin=$(sink_pick "$from_line" "$admin" 'Quarantine Digest' count)
    to_other=$(sink_pick "$from_line" "$other" 'Quarantine Digest' count)
    to_line=$(sink_pick "$from_line" "$other" 'Quarantine Digest' header | grep -i '^To:' || true)
    if [ "$to_admin" = 1 ] && [ "$to_other" = 1 ] && [ "$(grep -o 'Domain Account' <<<"$to_line" | wc -l)" = 1 ]; then
        ok "each of a domain's two administrators gets one digest of the domain's account, with one Domain Account on the To: line"
    else
        fail "the domain's digest: $to_admin to the first administrator, $to_other to the second; To: ${to_line:-none}"
        tail -n 5 <<<"$digest_out"
    fi
    # Each administrator's digest is their own: its links are to their own
    # account. (The second used to get the first one's digest as well.)
    digest_ids() {
        { sink_pick "$from_line" "$1" 'Quarantine Digest' html | grep -o 'viewer\.php?id=[0-9]*' \
              | sed 's/.*=//' | sort -u | tr '\n' ' '; } || true
    }
    admin_ids=$(digest_ids "$admin")
    other_ids=$(digest_ids "$other")
    if [ "$admin_ids" = "$admin_id " ] && [ "$other_ids" = "$other_id " ]; then
        ok "each administrator's digest links to their own account only"
    else
        fail "the digests' links: the first administrator's are to account(s) ${admin_ids:-none}, the second's to ${other_ids:-none}"
    fi
    if cron_has 'One statement per report type' /var/lib/maia/scripts/send-quarantine-digests.pl; then
        html=$(sink_pick "$from_line" "$other" 'Quarantine Digest' html)
        if [ "$(grep -o 'Maia regression digest virus' <<<"$html" | wc -l)" = 1 ] \
                && [ "$(grep -o 'Maia regression digest header' <<<"$html" | wc -l)" = 1 ]; then
            ok "the digest lists the virus and the bad-header item once each, each under its own heading"
        else
            fail "the digest lists the virus item $(grep -o 'Maia regression digest virus' <<<"$html" | wc -l) time(s), the bad-header item $(grep -o 'Maia regression digest header' <<<"$html" | wc -l) time(s)"
        fi
    else
        skipped "this Maia source's digest lists the items of one type under every heading that shares its sort order"
    fi
    html=$(sink_pick "$from_line" "$other" 'Quarantine Digest' html)
    if cron_has 'show one decimal place whichever database' /var/lib/maia/scripts/send-quarantine-digests.pl; then
        if grep -q '>12\.0<' <<<"$html" && ! grep -q '(no score)' <<<"$html"; then
            ok "a score of 12 is shown as 12.0 in the digest"
        else
            fail "a score of 12 is not shown as 12.0 in the digest: $(grep -o -e '>12[.0-9]*<' -e '(no score)' <<<"$html" | head -n 2 | tr '\n' ' ')"
        fi
    else
        skipped "this Maia source's digest shows a whole-number score from MariaDB as (no score)"
    fi
    if cron_has '[% subject | html %]' /var/lib/maia/templates/digest.tpl; then
        if grep -q -F '&lt;b&gt;Maia regression digest markup&lt;/b&gt;' <<<"$html" \
                && grep -q -F '&lt;i&gt;mallory&lt;/i&gt;@example.net' <<<"$html" \
                && ! grep -q -F '<b>Maia regression digest markup</b>' <<<"$html" && ! grep -q -F '<i>mallory</i>' <<<"$html"; then
            ok "markup in a subject and a sender is escaped in the digest"
        else
            fail "markup in a subject or a sender reaches the digest as markup"
        fi
    else
        skipped "this Maia source's digest takes subjects and senders into its HTML as they are"
    fi
else
    skipped "this Maia source's digest script sends a domain's second administrator the first one's digest as well"
fi

# Statistics. Two deliveries at the same time for an account without a
# statistics row both inserted it; the second INSERT was refused and maiad
# answered 451 (the mail came later, on a retry). Two at the same time for
# an account with a row both read the same numbers and wrote back one more,
# so one item was not counted. Now the row is made safely and each item is
# added in one UPDATE. Ten clean messages for the administrator, who has no
# row, are handed to the filter at once: all are accepted, and all counted.
# (The administrator's statistics are put back afterwards, and the ten
# messages taken away.)
if maiad_has 'sub maia_add_to_stats'; then
    echo "DROP TABLE IF EXISTS maia_stats_regression;
          CREATE TABLE maia_stats_regression AS SELECT * FROM maia_stats WHERE user_id = $admin_user_id;
          DELETE FROM maia_stats WHERE user_id = $admin_user_id;" | sql
    sr_answers=$(docker exec "$sink" sh -c 'n=$1 host=$2 to=$3 i=0
                     while [ "$i" -lt "$n" ]; do
                         python /send-mail.py --host "$host" --to "$to" --kind clean \
                             --subject "Maia regression statistics race $i" >"/tmp/statsrace.$i" 2>&1 &
                         i=$((i + 1))
                     done
                     wait; cat /tmp/statsrace.*; rm -f /tmp/statsrace.*' sh 10 "$regression_filter" "$admin" || true)
    sr_accepted=$(grep -c '^answer: 250' <<<"$sr_answers" || true)
    sr_counted=$(echo "SELECT total_suspected_ham_items + total_ham_items + total_suspected_spam_items + total_spam_items
                              + total_virus_items + total_bad_header_items + total_banned_file_items + total_wl_items
                              + total_bl_items + total_oversized_items
                       FROM maia_stats WHERE user_id = $admin_user_id;" | sql | tr -d '[:space:]')
    if [ "$sr_accepted" = 10 ] && [ "$sr_counted" = 10 ]; then
        ok "ten messages at once for an account without statistics: all accepted, all ten counted"
    else
        fail "ten messages at once for an account without statistics: $sr_accepted accepted, ${sr_counted:-no row,} counted"
        grep -v '^answer: 250' <<<"$sr_answers" | head -n 3 | sed 's/^/       /'
    fi
    echo "DELETE FROM maia_mail_recipients WHERE mail_id IN
              (SELECT id FROM maia_mail WHERE subject LIKE 'Maia regression statistics race %');
          DELETE FROM maia_mail WHERE subject LIKE 'Maia regression statistics race %';
          DELETE FROM maia_stats WHERE user_id = $admin_user_id;
          INSERT INTO maia_stats SELECT * FROM maia_stats_regression;
          DROP TABLE maia_stats_regression;" | sql
else
    skipped "this maiad reads the statistics and writes them back: two deliveries at once can lose an item, or get a 451"
fi

# The reminder gives the size of the items with broken headers, where it
# gave their number twice.
if cron_has '(%%HEADERSIZE%% bytes)' /var/lib/maia/templates/reminder.tpl; then
    put_item "Maia regression reminder header" header@example.net 4321 0 x B "$admin_id" >/dev/null
    read -r bcount bsize <<<"$(echo "SELECT COUNT(*), COALESCE(SUM(m.size), 0) FROM maia_mail m
                                      JOIN maia_mail_recipients r ON r.mail_id = m.id
                                     WHERE r.recipient_id = $admin_id AND r.type = 'B';" | sql | tr -s '[:space:]' ' ')"
    sql <<SQL
UPDATE maia_config SET reminder_threshold_count = 1, reminder_threshold_size = 1;
UPDATE maia_users SET reminders = 'Y' WHERE id = $admin_id;
SQL
    from_line=$(sink_lines)
    cron maia-cron-run send-quarantine-reminders.pl </dev/null >/dev/null 2>&1 || true
    sleep 2
    reminder=$(sink_pick "$from_line" "$admin" 'Quarantine Reminder' text)
    if grep -q -F "$bcount items with broken mail headers ($bsize bytes)" <<<"$reminder"; then
        ok "the reminder gives the size of the items with broken headers ($bcount items, $bsize bytes)"
    else
        fail "the reminder does not say $bcount items with broken mail headers ($bsize bytes): $(grep -i 'broken' <<<"$reminder" | head -n 1)"
    fi
else
    skipped "this Maia source's reminder gives the number of items with broken headers as their size"
fi

# A digest is due by the database's clock alone. It used to be written by
# the host's clock and counted by the database's: on PostgreSQL a maia-cron
# in New York time made every digest look five hours older than it was, so an
# 8-hour interval sent one every 3 hours. Here maia-cron runs in New York time
# under a full host name, and the administrator's interval is 4 hours: a
# second run right away sends nothing, nor does one when 239 minutes have
# passed by the database's clock; one when 241 have, does. The digests and a
# reminder carry a Date header as RFC 5322 has it, with New York's offset
# (the template's own was "04:10:01 19-Dec-2026", and the reminder had none),
# and greet the mail server with that host name, not localhost.localdomain.
if cron_has 'quarantine_digest_interval <= $minutes_since' /var/lib/maia/scripts/send-quarantine-digests.pl; then
    case "$db_type" in
        pgsql) minutes_ago() { echo "LOCALTIMESTAMP(0) - INTERVAL '$1 minutes'"; } ;;
        *) minutes_ago() { echo "NOW() - INTERVAL $1 MINUTE"; } ;;
    esac
    admin_interval=$(echo "SELECT quarantine_digest_interval FROM maia_users WHERE id = $admin_id;" | sql | tr -d '[:space:]')
    sql <<SQL
UPDATE maia_users SET quarantine_digest_interval = 0;
UPDATE maia_users SET quarantine_digest_interval = 240, last_digest_sent = NULL WHERE id = $admin_id;
SQL
    clock_item=$(put_item "Maia regression digest clock" clock@example.net 300 12 x S "$admin_id")
    cron_extra=(-e TZ=America/New_York --hostname cron.maia.test)
    # digests_now: runs the digest script, and prints how many digests the
    # administrator got from it.
    digests_now() {
        local from
        from=$(sink_lines)
        cron maia-cron-run send-quarantine-digests.pl </dev/null >/dev/null 2>&1 || true
        sleep 2
        sink_pick "$from" "$admin" 'Quarantine Digest' count
    }
    clock_from=$(sink_lines)
    first=$(digests_now)
    right_away=$(digests_now)
    echo "UPDATE maia_users SET last_digest_sent = $(minutes_ago 239) WHERE id = $admin_id;" | sql
    before_due=$(digests_now)
    echo "UPDATE maia_users SET last_digest_sent = $(minutes_ago 241) WHERE id = $admin_id;" | sql
    after_due=$(digests_now)
    if [ "$first" = 1 ] && [ "$right_away" = 0 ] && [ "$before_due" = 0 ] && [ "$after_due" = 1 ]; then
        ok "with maia-cron in New York time and a 4-hour interval, a digest goes out once, then not again until 4 hours have passed by the database's clock"
    else
        fail "digests with maia-cron in New York time and a 4-hour interval: $first at first, $right_away right after, $before_due after 239 minutes, $after_due after 241 (expected 1 0 0 1)"
    fi
    # The reminder, from the same maia-cron.
    read -r threshold_count threshold_size <<<"$(echo "SELECT reminder_threshold_count, reminder_threshold_size FROM maia_config WHERE id = 0;" | sql | tr -s '[:space:]' ' ')"
    admin_reminders=$(echo "SELECT reminders FROM maia_users WHERE id = $admin_id;" | sql | tr -d '[:space:]')
    sql <<SQL
UPDATE maia_config SET reminder_threshold_count = 1, reminder_threshold_size = 1;
UPDATE maia_users SET reminders = 'Y' WHERE id = $admin_id;
SQL
    cron maia-cron-run send-quarantine-reminders.pl </dev/null >/dev/null 2>&1 || true
    sleep 2
    cron_extra=()
    sql <<SQL
UPDATE maia_config SET reminder_threshold_count = ${threshold_count:-0}, reminder_threshold_size = ${threshold_size:-0};
UPDATE maia_users SET reminders = '${admin_reminders:-N}', quarantine_digest_interval = ${admin_interval:-0},
                      last_digest_sent = NULL WHERE id = $admin_id;
DELETE FROM maia_mail_recipients WHERE mail_id = $clock_item;
DELETE FROM maia_mail WHERE id = $clock_item;
SQL
    rfc_date='^Date: (Mon|Tue|Wed|Thu|Fri|Sat|Sun), [0-3][0-9] (Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) [0-9]{4} [0-2][0-9]:[0-5][0-9]:[0-6][0-9] -0[45]00$'
    if cron_has 'sub with_date_header' /var/lib/maia/scripts/send-quarantine-digests.pl; then
        for what in 'Quarantine Digest' 'Quarantine Reminder'; do
            headers=$(sink_pick "$clock_from" "$admin" "$what" header | tr -d '\r')
            sent=$(sink_pick "$clock_from" "$admin" "$what" count)
            dates=$(grep -i '^Date:' <<<"$headers" || true)
            if [ "${sent:-0}" -ge 1 ] && [ "$(grep -c . <<<"$dates")" = "$sent" ] \
                    && [ "$(grep -c -E "$rfc_date" <<<"$dates")" = "$sent" ]; then
                first_date=${dates%%$'\n'*}
                ok "the $what has one Date header, as RFC 5322 has it, with New York's offset: ${first_date#Date: }"
            else
                fail "the $what's Date header ($sent sent): $(head -n 2 <<<"${dates:-none}" | tr '\n' ' ')"
            fi
        done
    else
        skipped "this Maia source's digest has a Date header no mail program can read, and its reminder none"
    fi
    # (the image rewrites the connect line itself: look for the function)
    if cron_has 'sub smtp_hello()' /var/lib/maia/scripts/send-quarantine-digests.pl; then
        greetings=$({ sink_pick "$clock_from" "$admin" 'Quarantine Digest' helo
                      sink_pick "$clock_from" "$admin" 'Quarantine Reminder' helo; } | sort -u | tr '\n' ' ')
        if [ "$greetings" = "cron.maia.test " ]; then
            ok "the digest and the reminder greet the mail server as the host they come from, cron.maia.test"
        else
            fail "the digest and the reminder greet the mail server as: ${greetings:-nothing}"
        fi
    else
        skipped "this Maia source's scripts greet the mail server as localhost.localdomain"
    fi
else
    skipped "this Maia source counts the time since the last digest against the host's clock: in New York time an 8-hour interval sends one every 3 hours on PostgreSQL"
fi

# The quarantine list in the web interface escapes the envelope sender and
# the names of banned attachments, which come from the mail as they are.
# (all on one page: the login takes the number of items per page along)
echo "UPDATE maia_users SET items_per_page = 500 WHERE id = $admin_id;" | sql
list_jar=$(mktemp)
curl -s -o /dev/null -c "$list_jar" -b "$list_jar" \
    -d "username=$admin" --data-urlencode "pwd=$admin_pw" -d 'super=' -d 'offset=0' \
    -d 'language=en' -d 'charset=UTF-8' -d 'submit=Login' "$base/hosted-mail/xlogin.php"
list_page() { curl -s -b "$list_jar" "$base/hosted-mail/list-cache.php?cache_type=$1"; }
spam_markup=$(put_item "Maia regression list sender" "<i>mallory</i>@example.net" 300 9 x S "$admin_id")
banned_markup=$(put_item "Maia regression list attachment" banned@example.net 300 0 x F "$admin_id")
# (oldest of all, so that it comes first in the list, which is sorted by date)
echo "UPDATE maia_mail SET received_date = '2001-01-01 00:00:00' WHERE id = $banned_markup;" | sql
echo "INSERT INTO maia_banned_attachments_found (mail_id, file_name, file_type)
      VALUES ($banned_markup, '<img src=x onerror=alert(1)>.exe', 'exe');" | sql
# (each item is known by its id in the page)
spam_list=$(list_page spam)
banned_list=$(list_page attachment)
if grep -q "received_date$spam_markup\"" <<<"$spam_list" && grep -q "received_date$banned_markup\"" <<<"$banned_list"; then
    if ! grep -q -F '<i>mallory</i>' <<<"$spam_list" && ! grep -q -F '<img src=x' <<<"$banned_list"; then
        ok "the quarantine lists escape markup in an envelope sender and in the name of a banned attachment"
    else
        fail "markup in an envelope sender or a banned attachment's name reaches the quarantine list as markup"
    fi
else
    fail "the quarantine lists do not show the test items $spam_markup and $banned_markup (spam list $(wc -c <<<"$spam_list") bytes, attachment list $(wc -c <<<"$banned_list") bytes)"
    echo "       items in the spam list: $(grep -o 'received_date[0-9]*"' <<<"$spam_list" | tr -d '"' | sed 's/received_date//' | tr '\n' ' ' || true)"
    echo "       items in the attachment list: $(grep -o 'received_date[0-9]*"' <<<"$banned_list" | tr -d '"' | sed 's/received_date//' | tr '\n' ' ' || true)"
    echo "       the attachment list's end: $(sed -e 's/<[^>]*>/ /g' <<<"$banned_list" | tr -s ' \n\t' ' ' | tail -c 500)"
fi
view_page=$(curl -s -b "$list_jar" "$base/hosted-mail/view.php?id=$spam_markup&cache_type=spam")
if ! grep -q -F '<i>mallory</i>' <<<"$view_page"; then
    ok "the message viewer escapes markup in the envelope sender"
else
    fail "markup in the envelope sender reaches the message viewer as markup"
fi
# A message with no From:, To: or Subject:, and parts whose Content-Type
# has no parameters (no charset): the viewer shows it, with no PHP warnings
# in maia-web's log. It read the missing parameters and headers anyway, a
# warning for each. Sources from before the fix skip this.
if docker exec "$web" grep -q 'isset($structure->ctype_parameters' /var/www/maia/mime.php 2>/dev/null; then
    bare_mail=$(put_item "Maia regression bare parts" "bare@example.net" 120 9 \
        "$(printf 'Content-Type: multipart/mixed; boundary=b1\n\n--b1\nContent-Type: text/plain\n\nbare words\n--b1\nContent-Type: application/octet-stream\n\nAAAA\n--b1--\n')" \
        S "$admin_id")
    # (the wait comes first: the log is read from the start of the second
    # the time is taken in, so it would also have what the request before
    # this one logged in that second)
    sleep 1
    since=$(date -u +%Y-%m-%dT%H:%M:%S)
    bare_page=$(curl -s --max-time 60 -w '\n%{http_code}' -b "$list_jar" "$base/hosted-mail/view.php?id=$bare_mail&cache_type=spam" || true)
    sleep 1
    bare_log=$(docker logs --since "$since" "$web" 2>&1 | grep -E 'PHP (Fatal|Parse|Warning|Notice|Deprecated)' || true)
    if [ "$(tail -n 1 <<<"$bare_page")" = 200 ] && grep -q -F 'bare words' <<<"$bare_page" && [ -z "$bare_log" ]; then
        ok "the message viewer shows a message with no From:, To: or Subject: and parts with no Content-Type parameters, without PHP warnings"
    else
        fail "the viewer, with no From:, To:, Subject: or Content-Type parameters: HTTP $(tail -n 1 <<<"$bare_page"), the text shown $(grep -c -F 'bare words' <<<"$bare_page") times, $(grep -c . <<<"$bare_log") PHP log lines"
        head -n 6 <<<"$bare_log" | sed 's/^/       /'
    fi
    echo "DELETE FROM maia_mail_recipients WHERE mail_id = $bare_mail; DELETE FROM maia_mail WHERE id = $bare_mail;" | sql
else
    skipped "this Maia source's mail viewer reads Content-Type parameters and headers that are not there"
fi
# Encoded words in a charset iconv does not know, which iconv_mime_decode()
# leaves as they are: the viewer decodes them itself, each on its own, with
# no PHP warnings. It never replaced a Q encoded word and so looped on it
# until PHP's time limit; and it took two encoded words as one, losing the
# text between them. Sources from before the fix skip this.
if has_fix mime.php '[^?]*\?([BQ])'; then
    qword_mail=$(put_item "Maia regression encoded words" qword@example.net 200 9 \
        "$(printf 'From: =?x-unknown?Q?Ren=E9_Dupont?= <rene@example.net>\nTo: %s\nSubject: Re: =?x-unknown?Q?caf=E9_cr=E8me?= and =?x-unknown?B?Zmlyc3Q=?=\nContent-Type: text/plain\n\nencoded words\n' "$admin")" \
        S "$admin_id")
    sleep 1
    since=$(date -u +%Y-%m-%dT%H:%M:%S)
    qword_page=$(curl -s --max-time 60 -w '\n%{http_code} %{time_total}' -b "$list_jar" "$base/hosted-mail/view.php?id=$qword_mail&cache_type=spam" || true)
    sleep 1
    qword_log=$(docker logs --since "$since" "$web" 2>&1 | grep -E 'PHP (Fatal|Parse|Warning|Notice|Deprecated)' || true)
    qword_end=$(tail -n 1 <<<"$qword_page")
    if [ "${qword_end%% *}" = 200 ] && grep -q -F 'Re: café crème and first' <<<"$qword_page" \
            && grep -q -F 'René Dupont' <<<"$qword_page" && [ -z "$qword_log" ]; then
        ok "the message viewer decodes Q and B encoded words in a charset iconv does not know, each on its own, without PHP warnings"
    else
        fail "the viewer, with encoded words iconv does not decode: HTTP ${qword_end%% *} after ${qword_end#* } s, the subject decoded $(grep -c -F 'Re: café crème and first' <<<"$qword_page") times, the sender's name $(grep -c -F 'René Dupont' <<<"$qword_page") times, $(grep -c . <<<"$qword_log") PHP log lines"
        head -n 6 <<<"$qword_log" | sed 's/^/       /'
    fi
    echo "DELETE FROM maia_mail_recipients WHERE mail_id = $qword_mail; DELETE FROM maia_mail WHERE id = $qword_mail;" | sql
else
    skipped "this Maia source's mail viewer loops on a Q encoded word iconv does not decode"
fi
# A message in a charset iconv does not know, as spam names "unknown-8bit":
# the viewer shows its Latin-1 text and header words, and a header word in
# UTF-8, with no PHP warnings. iconv() warned and gave nothing, so they came
# out blank. Sources from before the fix skip this.
if has_fix mime.php 'function to_utf8('; then
    charset_mail=$(put_item "Maia regression unknown charset" charset@example.net 200 9 \
        "$(printf 'From: =?x-unknown?B?UmVuw6k=?= <rene@example.net>\nTo: %s\nSubject: =?x-unknown?Q?na=EFve?= subject\nContent-Type: text/plain; charset=unknown-8bit\nContent-Transfer-Encoding: quoted-printable\n\nna=EFve body\n' "$admin")" \
        S "$admin_id")
    sleep 1
    since=$(date -u +%Y-%m-%dT%H:%M:%S)
    charset_page=$(curl -s --max-time 60 -w '\n%{http_code}' -b "$list_jar" "$base/hosted-mail/view.php?id=$charset_mail&cache_type=spam" || true)
    sleep 1
    charset_log=$(docker logs --since "$since" "$web" 2>&1 | grep -E 'PHP (Fatal|Parse|Warning|Notice|Deprecated)' || true)
    if [ "$(tail -n 1 <<<"$charset_page")" = 200 ] && grep -q -F 'naïve subject' <<<"$charset_page" \
            && grep -q -F 'René' <<<"$charset_page" && grep -q -F 'naïve body' <<<"$charset_page" && [ -z "$charset_log" ]; then
        ok "the message viewer shows a message in a charset iconv does not know, its body and headers, without PHP warnings"
    else
        fail "the viewer, with a charset iconv does not know: HTTP $(tail -n 1 <<<"$charset_page"), the subject shown $(grep -c -F 'naïve subject' <<<"$charset_page") times, the sender's name $(grep -c -F 'René' <<<"$charset_page") times, the body $(grep -c -F 'naïve body' <<<"$charset_page") times, $(grep -c . <<<"$charset_log") PHP log lines"
        head -n 6 <<<"$charset_log" | sed 's/^/       /'
    fi
    echo "DELETE FROM maia_mail_recipients WHERE mail_id = $charset_mail; DELETE FROM maia_mail WHERE id = $charset_mail;" | sql
else
    skipped "this Maia source's mail viewer shows nothing, and logs PHP warnings, for text in a charset iconv does not know"
fi
# A message whose first line is an mbox ">From " line, with an empty
# Subject: header: the viewer shows it, with no PHP warnings. Maia's copy of
# Mail_mimeDecode called substring(), which PHP does not have, on the ">From "
# line, a fatal error; and it read the first character of the empty header,
# a warning. Modules from before the fix skip this.
if docker exec "$web" grep -q -F -- 'substr($value, 1); // remove mbox' /usr/share/maia/vendor/maia/mail-mimedecode/Mail/mimeDecode.php 2>/dev/null; then
    mbox_mail=$(put_item "Maia regression mbox line" mbox@example.net 200 9 \
        "$(printf '>From mbox@example.net Sun Dec 20 08:00:00 2026\nSubject:\nFrom: mbox@example.net\nTo: %s\nContent-Type: text/plain\n\nafter an mbox line\n' "$admin")" \
        S "$admin_id")
    sleep 1
    since=$(date -u +%Y-%m-%dT%H:%M:%S)
    mbox_page=$(curl -s --max-time 60 -w '\n%{http_code}' -b "$list_jar" "$base/hosted-mail/view.php?id=$mbox_mail&cache_type=spam" || true)
    sleep 1
    mbox_log=$(docker logs --since "$since" "$web" 2>&1 | grep -E 'PHP (Fatal|Parse|Warning|Notice|Deprecated)' || true)
    if [ "$(tail -n 1 <<<"$mbox_page")" = 200 ] && grep -q -F 'after an mbox line' <<<"$mbox_page" && [ -z "$mbox_log" ]; then
        ok "the message viewer shows a message that starts with an mbox \">From \" line and has an empty Subject:, without PHP warnings"
    else
        fail "the viewer, with an mbox \">From \" line and an empty Subject:: HTTP $(tail -n 1 <<<"$mbox_page"), the text shown $(grep -c -F 'after an mbox line' <<<"$mbox_page") times, $(grep -c . <<<"$mbox_log") PHP log lines"
        head -n 6 <<<"$mbox_log" | sed 's/^/       /'
    fi
    echo "DELETE FROM maia_mail_recipients WHERE mail_id = $mbox_mail; DELETE FROM maia_mail WHERE id = $mbox_mail;" | sql
else
    skipped "this Maia source's Mail_mimeDecode stops on an mbox \">From \" line, and warns on an empty header"
fi

# A quarantine list comes a page at a time: as many items as the account's
# "items per page" setting says, with links to the other pages. (Every item
# came out on one page, whatever the setting.) Five items at two to a page
# are two, two and one, each item on one page only, though all five arrived
# in the same second and so sort alike; a page number past the end gives the
# last page; and a list with nothing in it goes to the Welcome page, as it
# did before the lists stopped counting their items.
# (the bad-header items earlier tests left are set aside meanwhile, as type
# 'Q', which Maia does not use)
if has_fix maia_db/util.php '" OFFSET "'; then
    echo "UPDATE maia_mail_recipients SET type = 'Q' WHERE recipient_id = $admin_id AND type = 'B';" | sql
    empty_list=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' -b "$list_jar" \
        "$base/hosted-mail/list-cache.php?cache_type=header" || true)
    paging_ids=""
    for n in 1 2 3 4 5; do
        paging_ids="$paging_ids $(put_item "Maia regression paging $n" paging@example.net 300 0 x B "$admin_id")"
    done
    paging_ids=$({ tr ' ' '\n' <<<"$paging_ids" | grep . | sort -n | tr '\n' ' '; } || true)
    echo "UPDATE maia_users SET items_per_page = 2 WHERE id = $admin_id;" | sql
    # page_rows PAGE: the ids of the items the page lists, in order of id
    page_rows() { { grep -o 'id="row_[0-9]*"' <<<"$1" | tr -dc '0-9\n' | sort -n | tr '\n' ' '; } || true; }
    page1=$(list_page header)
    page3=$(list_page 'header&pageID=3')
    rows1=$(page_rows "$page1")
    rows2=$(page_rows "$(list_page 'header&pageID=2')")
    rows3=$(page_rows "$page3")
    rows9=$(page_rows "$(list_page 'header&pageID=9')")
    # Back as it was (500 to a page: what the tests above set).
    sql <<SQL
DELETE FROM maia_mail_recipients WHERE mail_id IN (SELECT id FROM maia_mail WHERE subject LIKE 'Maia regression paging %');
DELETE FROM maia_mail WHERE subject LIKE 'Maia regression paging %';
UPDATE maia_mail_recipients SET type = 'B' WHERE recipient_id = $admin_id AND type = 'Q';
UPDATE maia_users SET items_per_page = 500 WHERE id = $admin_id;
SQL
    all_rows=$({ tr ' ' '\n' <<<"$rows1$rows2$rows3" | grep . | sort -n | tr '\n' ' '; } || true)
    if [ "$(wc -w <<<"$rows1")" = 2 ] && [ "$(wc -w <<<"$rows2")" = 2 ] && [ "$(wc -w <<<"$rows3")" = 1 ] \
            && [ "$all_rows" = "$paging_ids" ]; then
        ok "a quarantine list of five items at two to a page comes as pages of two, two and one, each item once"
    else
        fail "five items at two to a page: page 1 lists ${rows1:-nothing}, page 2 ${rows2:-nothing}, page 3 ${rows3:-nothing}; the items are $paging_ids"
    fi
    if grep -q 'pageID=2' <<<"$page1" && grep -q 'pageID=3' <<<"$page1" && grep -q 'pageID=1' <<<"$page3" \
            && ! grep -q 'pageID=4' <<<"$page1"; then
        ok "its first page links to pages 2 and 3 and no further, and its last page back to page 1"
    else
        fail "the list's page links: on page 1 $({ grep -o 'pageID=[0-9]*' <<<"$page1" | sort -u | tr '\n' ' '; } || true), on page 3 $({ grep -o 'pageID=[0-9]*' <<<"$page3" | sort -u | tr '\n' ' '; } || true)"
    fi
    if [ -n "$rows3" ] && [ "$rows9" = "$rows3" ]; then
        ok "a page number past the end gives the last page"
    else
        fail "page 9 of 3 lists ${rows9:-nothing}; the last page lists ${rows3:-nothing}"
    fi
    case "$empty_list" in
        "302 "*/hosted-mail/welcome.php*) ok "a list with nothing in it goes to the Welcome page" ;;
        *) fail "a list with nothing in it answered: $empty_list" ;;
    esac
else
    skipped "this Maia source's quarantine lists show every item on one page"
fi

# The lists and the viewer take the name of the list from the address
# (cache_type). They passed it on to the page as it came, and the page puts
# it into its links. A name that is not one of the five lists now goes to the
# non-spam list, as a missing one does, and nothing of it is in the answer;
# the five names open their lists as before (one with nothing in it goes on
# to the Welcome page).
if has_fix list-cache.php 'mail_list_types()'; then
    odd_name='spam%22%3E%3Cb%3Emaia-odd-name%3C%2Fb%3E'
    # answer_to PATH: the status, where it sends the browser, and whether the odd name's markup is in what came back
    answer_to() {
        local out
        out=$(curl -s -w '\n%{http_code} %{redirect_url}' -b "$list_jar" "$base/hosted-mail/$1" || true)
        printf '%s%s' "$(tail -n 1 <<<"$out")" "$(grep -q -F '<b>maia-odd-name</b>' <<<"$out" && echo ' MARKUP' || true)"
    }
    odd_list=$(answer_to "list-cache.php?cache_type=$odd_name")
    odd_view=$(answer_to "view.php?id=$spam_markup&cache_type=$odd_name")
    if [[ "$odd_list" == "302 "*"list-cache.php?"*"cache_type=ham" ]] && [[ "$odd_view" == "302 "*"list-cache.php?"*"cache_type=ham" ]]; then
        ok "a list name that is not one of the five goes to the non-spam list, from the list and from the viewer, with none of it in the answer"
    else
        fail "a made-up list name: the list answered '$odd_list', the viewer '$odd_view'"
    fi
    known_wrong=""
    for known in ham spam virus attachment header; do
        known_answer=$(answer_to "list-cache.php?cache_type=$known")
        case "$known_answer" in
            "200 "|"302 "*/hosted-mail/welcome.php*) ;;
            *) known_wrong="$known_wrong $known: $known_answer;" ;;
        esac
    done
    known_view=$(answer_to "view.php?id=$spam_markup&cache_type=spam")
    if [ -z "$known_wrong" ] && [ "$known_view" = "200 " ]; then
        ok "the five list names open their lists as before, and the viewer its message"
    else
        fail "the lists by their own names:${known_wrong:- all open;} the viewer answered '$known_view'"
    fi
else
    skipped "this Maia source's lists and viewer take any list name from the address"
fi

# The first-run setup page (internal-init.php) sent everyone to
# /maia/index.php, wherever Maia is; it sends you to index.php beside it.
# A digest's confirm-all link logged a PHP warning in the login page, which
# read a user_token such a link does not have (a wrong token here: nothing
# is confirmed).
if has_fix internal-init.php 'header("Location: index.php")'; then
    ic_errors() { docker logs "$web" 2>&1 | grep -c -e 'PHP Warning' -e 'PHP Fatal' -e 'PHP Parse' || true; }
    ic_errors_before=$(ic_errors)
    ic_to=$(curl -s -o /dev/null -w '%{redirect_url}' "$base/hosted-mail/internal-init.php" || true)
    ic_code=$(curl -s -o /dev/null -w '%{http_code}' \
                  "$base/hosted-mail/xlogin.php?action=confirm.php&id=$admin_id&euid=$admin_id&token=not-a-token&ts=2099-01-01%2000%3A00%3A00" || true)
    ic_errors_after=$(ic_errors)
    case "$ic_to" in
        */hosted-mail/index.php)
            if [ "$ic_errors_after" = "$ic_errors_before" ] && [ "${ic_code:0:1}" != 5 ]; then
                ok "the first-run setup page sends you to index.php beside it, and a confirm-all link logs no PHP warning"
            else
                fail "a confirm-all link: HTTP $ic_code, PHP warnings or errors $((ic_errors_after - ic_errors_before))"
                docker logs "$web" 2>&1 | grep -e 'PHP Warning' -e 'PHP Fatal' | tail -n 3
            fi ;;
        *) fail "the first-run setup page sends you to '$ic_to', not index.php beside it" ;;
    esac
else
    skipped "this Maia source's first-run setup page sends you to /maia/index.php"
fi

# Admin > Themes: Install and Uninstall. Both stopped with a PHP error (the
# queries were written for the old database library), so a theme could be
# neither added nor removed there. Install now takes the plain name of a
# folder under themes/ that holds a "name" file, and nothing else; Uninstall
# moves the accounts on a theme to the default theme and never removes the
# default one. Two folders are put into the web container for it, one with a
# "name" file and one without.
if has_fix xadminthemes.php 'SELECT id FROM maia_themes WHERE path = ?'; then
    docker exec "$web" sh -c 'cd /var/www/maia/themes && mkdir -p maia_test_theme maia_test_noname \
                              && printf "Maia Test Theme\nsecond line\n" > maia_test_theme/name'
    themes_ufid=$({ curl -s -b "$list_jar" "$base/hosted-mail/adminthemes.php" | grep -o 'name="ufid" value="[^"]*"' \
                      | head -n 1 | sed 's/.*value="//; s/"$//'; } || true)
    # theme_post FIELD...: the form sent to the page; prints the status of the answer
    theme_post() {
        local args=() field
        for field in "$@"; do args+=(--data-urlencode "$field"); done
        curl -s -o /dev/null -w '%{http_code}' -b "$list_jar" --data-urlencode "ufid=$themes_ufid" "${args[@]}" \
            "$base/hosted-mail/xadminthemes.php" || true
    }
    # theme_rows: the themes installed besides the two Maia comes with, as "name=path;"
    theme_rows() {
        echo "SELECT CONCAT(name, '=', path, ';') FROM maia_themes WHERE path NOT IN ('ocean_surf', 'desert_sand') ORDER BY id;" \
            | sql | tr -d '\n'
    }
    theme_count() { echo "SELECT COUNT(*) FROM maia_themes;" | sql | tr -d '[:space:]'; }
    themes_before=$(theme_count)
    default_theme=$(echo "SELECT theme_id FROM maia_users WHERE user_name = '@.';" | sql | tr -d '[:space:]')
    other_theme=$(echo "SELECT theme_id FROM maia_users WHERE id = $other_id;" | sql | tr -d '[:space:]')

    install_code=$(theme_post "install=Install" "theme=maia_test_theme")
    install_rows=$(theme_rows)
    again_code=$(theme_post "install=Install" "theme=maia_test_theme")
    again_rows=$(theme_rows)
    if [ "$install_code" = 302 ] && [ "$install_rows" = "Maia Test Theme=maia_test_theme;" ] \
            && [ "$again_code" = 302 ] && [ "$again_rows" = "$install_rows" ]; then
        ok "Admin > Themes installs a theme folder under the first line of its name file, and only once"
    else
        fail "installing a theme: HTTP $install_code, themes '$install_rows'; a second time: HTTP $again_code, themes '$again_rows'"
    fi

    refused=""
    for odd_theme in maia_test_noname common ../themes/maia_test_theme maia_test_theme/ no_such_theme ""; do
        code=$(theme_post "install=Install" "theme=$odd_theme")
        [ "$code" = 302 ] && [ "$(theme_rows)" = "$install_rows" ] || refused="$refused '$odd_theme' (HTTP $code, themes '$(theme_rows)');"
    done
    code=$(theme_post "install=Install" "theme[]=maia_test_theme")
    [ "$code" = 302 ] && [ "$(theme_rows)" = "$install_rows" ] || refused="$refused a list of names (HTTP $code);"
    if [ -z "$refused" ]; then
        ok "it installs nothing for a folder without a name file, the shared folder, a path, a folder that is not there, or no name"
    else
        fail "installing what is not a theme:$refused"
    fi

    new_theme=$(echo "SELECT id FROM maia_themes WHERE path = 'maia_test_theme';" | sql | tr -d '[:space:]')
    echo "UPDATE maia_users SET theme_id = ${new_theme:-0} WHERE id = $other_id;" | sql
    nothing_code=$(theme_post "uninstall=Uninstall")
    odd_code=$(theme_post "uninstall=Uninstall" "themes[]=abc" "themes[]=${new_theme:-0} OR 1=1")
    default_code=$(theme_post "uninstall=Uninstall" "themes[]=$default_theme" "themes[]=${new_theme:-0}")
    kept_rows=$(theme_rows) kept_count=$(theme_count)
    if [ "$nothing_code$odd_code$default_code" = 302302302 ] && [ "$kept_rows" = "$install_rows" ] \
            && [ "$kept_count" = $((themes_before + 1)) ]; then
        ok "Uninstall removes nothing with no theme ticked, with something that is not a theme's number, or when the default theme is among those ticked"
    else
        fail "uninstalling nothing, a non-number, and the default theme: HTTP $nothing_code $odd_code $default_code; themes '$kept_rows', $kept_count in all (were $themes_before)"
    fi
    uninstall_code=$(theme_post "uninstall=Uninstall" "themes[]=${new_theme:-0}")
    moved_to=$(echo "SELECT theme_id FROM maia_users WHERE id = $other_id;" | sql | tr -d '[:space:]')
    if [ "$uninstall_code" = 302 ] && [ -z "$(theme_rows)" ] && [ "$(theme_count)" = "$themes_before" ] \
            && [ "$moved_to" = "$default_theme" ]; then
        ok "Uninstall removes the theme and moves the account that used it to the default theme"
    else
        fail "uninstalling the theme: HTTP $uninstall_code, themes '$(theme_rows)', the account on it now has theme ${moved_to:-none} (default $default_theme)"
    fi
    # Back as it was.
    docker exec "$web" sh -c 'cd /var/www/maia/themes && rm -rf maia_test_theme maia_test_noname'
    sql <<SQL
DELETE FROM maia_themes WHERE path LIKE 'maia_test%';
UPDATE maia_users SET theme_id = ${other_theme:-$default_theme} WHERE id = $other_id;
SQL
else
    skipped "this Maia source's Admin > Themes cannot install or uninstall a theme"
fi

# Admin Help. In every language but English some paragraphs were missing
# (Norwegian lacked 13), so the page logged PHP warnings and showed empty
# paragraphs; its link for ending an impersonation went to adminindex.php,
# which does not exist; and the Languages page's [?] led to an anchor the
# help page did not have (install_language). The redesigned pages' link
# from a domain's transport settings had the same problem (domain_tranport).
if has_fix adminhelp.php 'href="admindex.php'; then
    web_errors() { docker logs "$web" 2>&1 | grep -c -e 'PHP Warning' -e 'PHP Fatal' -e 'PHP Parse' || true; }
    help_page=$(mktemp)
    # the language is chosen at login: one session in each
    for help_code_lang in no de fr; do
        curl -s -o /dev/null -c "$help_page.$help_code_lang" -b "$help_page.$help_code_lang" \
            -d "username=$admin" --data-urlencode "pwd=$admin_pw" -d 'super=' -d 'offset=0' \
            -d "language=$help_code_lang" -d 'charset=UTF-8' -d 'submit=Login' "$base/hosted-mail/xlogin.php" || true
    done
    errors_before=$(web_errors)
    help_empty=0
    for help_code_lang in no de fr; do
        curl -s -b "$help_page.$help_code_lang" -o "$help_page" "$base/hosted-mail/adminhelp.php" || true
        help_empty=$((help_empty + $(grep -c -e '<p id="[a-z_]*">[[:space:]]*</p>' -e '<p></p>' -e '<b></b>' "$help_page" || true)))
        rm -f "$help_page.$help_code_lang"
    done
    errors_after=$(web_errors)
    help_links=$(grep -c -e 'href="admindex.php' "$help_page" || true)
    help_bad=$(grep -c -e 'adminindex.php' "$help_page" || true)
    # the anchor, as the original themes write it (name=) or the redesigned page (id=)
    help_ids=$(grep -c -e 'id="install_languages"' -e 'name="install_languages"' "$help_page" || true)
    lang_link=$(curl -s -b "$list_jar" "$base/hosted-mail/adminlanguages.php" | grep -c 'adminhelp.php[^"]*#install_languages["?]' || true)
    help_transport=1
    if has_fix themes/common/templates/adminhelp.tpl 'id="domain_transport"'; then
        help_transport=$(grep -c 'id="domain_transport"' "$help_page" || true)
    fi
    if [ "$errors_after" = "$errors_before" ] && [ "$help_empty" = 0 ] && [ "$help_links" -ge 1 ] && [ "$help_bad" = 0 ] \
            && [ "$help_ids" -ge 1 ] && [ "$lang_link" -ge 1 ] && [ "$help_transport" -ge 1 ]; then
        ok "Admin Help in Norwegian, German and French has every paragraph, logs no PHP warnings, and its links and anchors lead somewhere"
    else
        fail "Admin Help: $((errors_after - errors_before)) PHP warnings, $help_empty empty paragraphs, admindex.php link $help_links, adminindex.php $help_bad, install_languages anchor $help_ids, Languages' [?] to it $lang_link, domain_transport anchor $help_transport"
    fi
    rm -f "$help_page"
else
    skipped "this Maia source's Admin Help has missing paragraphs and links that lead nowhere"
fi

# Admin > Languages, Virus Aliases, Users and Domains. Installing or
# uninstalling a language, and adding or deleting a virus alias, stopped with
# a PHP error (the queries were written for the old database library), and
# the alias page offered no viruses to choose from (its list of viruses was
# never queried). Looking up an account with / or ( in the name gave PHP
# warnings, and a "." in it matched any character. Deleting a domain without
# ticking "Delete all addresses" gave a PHP warning, and a list of no domain
# numbers an SQL error. When the mail with a new account's login name and
# password could not be sent the page stopped with an error after making the
# account (or said the address had not been added).
if has_fix xadminlanguages.php "preg_match('/^[a-z]{2}\$/'" && has_fix xadminviruses.php 'AS both_names' \
        && has_fix xadminusers.php 'preg_quote($lookup' && has_fix xadmindomains.php "!empty(\$_POST['deleteaddresses'])"; then
    # web_errors: the PHP warnings and errors the web container has logged so far
    web_errors() { docker logs "$web" 2>&1 | grep -c -e 'PHP Warning' -e 'PHP Fatal' -e 'PHP Parse' || true; }
    adm_ufid=$({ curl -s -b "$list_jar" "$base/hosted-mail/adminusers.php" | grep -o 'name="ufid" value="[^"]*"' \
                   | head -n 1 | sed 's/.*value="//; s/"$//'; } || true)
    # adm_post PAGE FIELD...: the form sent to the page as the administrator;
    # prints the answer's status, and keeps the answer in $adm_page
    adm_page=$(mktemp)
    adm_post() {
        local page=$1 args=() field; shift
        for field in "$@"; do args+=(--data-urlencode "$field"); done
        curl -s -o "$adm_page" -w '%{http_code}' -b "$list_jar" --data-urlencode "ufid=$adm_ufid" "${args[@]}" \
            "$base/hosted-mail/$page" || true
    }
    errors_before=$(web_errors)

    # Languages: install Dutch, then uninstall it with the box of the
    # redesigned page and with the field of the old one; an account that had
    # chosen it is moved to the default language (the instance's own, then
    # the site's, as config.php takes them).
    site_lang=$(docker exec "$web" sh -c 'printf %s "${MAIA_INSTANCE_HOSTED_MAIL_DEFAULT_LANGUAGE:-${MAIA_DEFAULT_LANGUAGE:-en}}"' 2>/dev/null || true)
    nl_was=$(echo "SELECT installed FROM maia_languages WHERE abbreviation = 'nl';" | sql | tr -d '[:space:]')
    nl_id=$(echo "SELECT id FROM maia_languages WHERE abbreviation = 'nl';" | sql | tr -d '[:space:]')
    other_lang=$(echo "SELECT language FROM maia_users WHERE id = $other_id;" | sql | tr -d '[:space:]')
    echo "UPDATE maia_languages SET installed = 'N' WHERE abbreviation = 'nl';" | sql
    install_code=$(adm_post xadminlanguages.php "install=Install" "language=nl")
    installed=$(echo "SELECT installed FROM maia_languages WHERE abbreviation = 'nl';" | sql | tr -d '[:space:]')
    echo "UPDATE maia_users SET language = 'nl' WHERE id = $other_id;" | sql
    uninstall_code=$(adm_post xadminlanguages.php "uninstall=Uninstall" "languages[]=$nl_id")
    uninstalled=$(echo "SELECT installed FROM maia_languages WHERE abbreviation = 'nl';" | sql | tr -d '[:space:]')
    moved=$(echo "SELECT language FROM maia_users WHERE id = $other_id;" | sql | tr -d '[:space:]')
    echo "UPDATE maia_languages SET installed = 'Y' WHERE abbreviation = 'nl';" | sql
    old_code=$(adm_post xadminlanguages.php "uninstall=Uninstall" "nl=$nl_id")
    old_uninstalled=$(echo "SELECT installed FROM maia_languages WHERE abbreviation = 'nl';" | sql | tr -d '[:space:]')
    odd_code=$(adm_post xadminlanguages.php "install=Install" "language=../nl")
    if [ "$install_code$uninstall_code$old_code$odd_code" = 302302302302 ] && [ "$installed" = Y ] && [ "$uninstalled" = N ] \
            && [ "$moved" = "${site_lang:-en}" ] && [ "$old_uninstalled" = N ]; then
        ok "Admin > Languages installs and uninstalls a language (from either page's form), and moves its accounts to the default language"
    else
        fail "languages: install HTTP $install_code (installed '$installed'), uninstall HTTP $uninstall_code ('$uninstalled', account now '$moved', default '${site_lang:-en}'), old form HTTP $old_code ('$old_uninstalled'), '../nl' HTTP $odd_code"
    fi
    echo "UPDATE maia_languages SET installed = '${nl_was:-N}' WHERE abbreviation = 'nl';
          UPDATE maia_users SET language = '${other_lang:-en}' WHERE id = $other_id;" | sql

    # Virus aliases: both test viruses are offered; making B an alias of A
    # adds B's count to A's and removes B; the alias is deleted with the box
    # of the redesigned page, and another with the field of the old one.
    sql <<SQL
DELETE FROM maia_virus_aliases WHERE virus_alias LIKE 'Maia.Test.%';
DELETE FROM maia_viruses WHERE virus_name LIKE 'Maia.Test.%';
INSERT INTO maia_viruses (id, virus_name, count) VALUES (930001, 'Maia.Test.Virus-A', 3), (930002, 'Maia.Test.Virus-B', 2);
SQL
    offered=$(curl -s -b "$list_jar" "$base/hosted-mail/adminviruses.php" | grep -c -e '>Maia.Test.Virus-A<' -e '>Maia.Test.Virus-B<' || true)
    add_code=$(adm_post xadminviruses.php "add=Add" "alias=930002" "virus=930001")
    aliases=$(echo "SELECT CONCAT(virus_id, '=', virus_alias, ';') FROM maia_virus_aliases WHERE virus_alias LIKE 'Maia.Test.%';" | sql | tr -d '\n ')
    a_count=$(echo "SELECT count FROM maia_viruses WHERE id = 930001;" | sql | tr -d '[:space:]')
    b_left=$(echo "SELECT COUNT(*) FROM maia_viruses WHERE id = 930002;" | sql | tr -d '[:space:]')
    self_code=$(adm_post xadminviruses.php "add=Add" "alias=930001" "virus=930001")
    del_code=$(adm_post xadminviruses.php "delete=Delete" "aliases[]=930001:Maia.Test.Virus-B")
    echo "INSERT INTO maia_virus_aliases (virus_id, virus_alias) VALUES (930001, 'Maia.Test.Alias C');" | sql
    old_del_code=$(adm_post xadminviruses.php "delete=Delete" "Maia_Test_Alias_C=930001")
    left=$(echo "SELECT COUNT(*) FROM maia_virus_aliases WHERE virus_alias LIKE 'Maia.Test.%';" | sql | tr -d '[:space:]')
    a_left=$(echo "SELECT COUNT(*) FROM maia_viruses WHERE id = 930001;" | sql | tr -d '[:space:]')
    if [ "$offered" -ge 2 ] && [ "$add_code$self_code$del_code$old_del_code" = 302302302302 ] \
            && [ "$aliases" = "930001=Maia.Test.Virus-B;" ] && [ "$a_count" = 5 ] && [ "$b_left" = 0 ] \
            && [ "$left" = 0 ] && [ "$a_left" = 1 ]; then
        ok "Admin > Virus Aliases offers the viruses, makes one an alias of another (counted as one), and deletes aliases (from either page's form)"
    else
        fail "virus aliases: offered $offered of 2; add HTTP $add_code (aliases '$aliases', count $a_count, alias's own row left $b_left); alias of itself HTTP $self_code; delete HTTP $del_code and $old_del_code ($left left, virus kept $a_left)"
    fi
    echo "DELETE FROM maia_virus_aliases WHERE virus_alias LIKE 'Maia.Test.%';
          DELETE FROM maia_viruses WHERE virus_name LIKE 'Maia.Test.%';" | sql

    # Users: looking up names with / ( and . in them.
    adm_found() { grep -c 'ximpersonate.php' "$adm_page" || true; }
    slash_code=$(adm_post xadminusers.php "button_find=Find" "lookup=a/b")
    paren_code=$(adm_post xadminusers.php "button_find=Find" "lookup=admin(")
    adm_post xadminusers.php "button_find=Find" "lookup=$admin" >/dev/null; exact=$(adm_found)
    adm_post xadminusers.php "button_find=Find" "lookup=${admin%?}." >/dev/null; dotted=$(adm_found)
    adm_post xadminusers.php "button_find=Find" "lookup=${admin%%@*}*" >/dev/null; starred=$(adm_found)
    if [ "$slash_code$paren_code" = 200200 ] && [ "$exact" -ge 1 ] && [ "$dotted" = 0 ] && [ "$starred" -ge 1 ]; then
        ok "Admin > Users looks up names with / and ( in them, takes a . as a dot and * as any characters"
    else
        fail "looking up accounts: 'a/b' HTTP $slash_code, 'admin(' HTTP $paren_code; '$admin' found $exact, '${admin%?}.' found $dotted (should be 0), '${admin%%@*}*' found $starred"
    fi

    # Domains: delete one without its addresses, and send no domain number.
    add_code=$(adm_post xadmindomains.php "adddomain=Add" "newdomain=@maia-test-del.example")
    dom_id=$(echo "SELECT id FROM maia_domains WHERE domain = '@maia-test-del.example';" | sql | tr -d '[:space:]')
    domains_before=$(echo "SELECT COUNT(*) FROM maia_domains;" | sql | tr -d '[:space:]')
    odd_code=$(adm_post xadmindomains.php "delete=Delete" "domains[]=abc")
    odd_count=$(echo "SELECT COUNT(*) FROM maia_domains;" | sql | tr -d '[:space:]')
    del_code=$(adm_post xadmindomains.php "delete=Delete" "domains[]=${dom_id:-0}")
    dom_left=$(echo "SELECT COUNT(*) FROM maia_domains WHERE domain = '@maia-test-del.example';" | sql | tr -d '[:space:]')
    if [ "$add_code$odd_code$del_code" = 302302302 ] && [ -n "$dom_id" ] && [ "$odd_count" = "$domains_before" ] && [ "$dom_left" = 0 ]; then
        ok "Admin > Domains deletes a domain without its addresses, and nothing when no domain's number is sent"
    else
        fail "domains: add HTTP $add_code (id '${dom_id}'), no number HTTP $odd_code ($odd_count domains, were $domains_before), delete HTTP $del_code ($dom_left left)"
    fi
    echo "DELETE FROM maia_users WHERE user_name = '@maia-test-del.example';
          DELETE FROM users WHERE email = '@maia-test-del.example';
          DELETE FROM maia_domains WHERE domain = '@maia-test-del.example';" | sql

    errors_after=$(web_errors)
    if [ "$errors_after" = "$errors_before" ]; then
        ok "the administration pages logged no PHP warnings or errors doing all that"
    else
        fail "the administration pages logged $((errors_after - errors_before)) PHP warnings or errors:"
        docker logs "$web" 2>&1 | grep -e 'PHP Warning' -e 'PHP Fatal' -e 'PHP Parse' | tail -n $((errors_after - errors_before)) | sed 's/^/     /'
    fi

    # A new account whose login mail cannot be sent is still made, and the
    # page says both.
    if has_fix xadminusers.php 'login mail not sent'; then
        tpl_was=$(echo "SELECT newuser_template_file FROM maia_config WHERE id = 0;" | sql | tr -d '[:space:]')
        auth_was=$(echo "SELECT internal_auth FROM maia_config WHERE id = 0;" | sql | tr -d '[:space:]')
        echo "UPDATE maia_config SET newuser_template_file = '/nonexistent/newuser.tpl', internal_auth = 'Y' WHERE id = 0;" | sql
        mail_code=$(adm_post xadminusers.php "button_add=Add" "new_email=maia-test-nomail@example.com")
        made=$(echo "SELECT COUNT(*) FROM users WHERE email = 'maia-test-nomail@example.com';" | sql | tr -d '[:space:]')
        if [ "$mail_code" = 200 ] && [ "$made" = 1 ] && grep -q -F 'maia-test-nomail@example.com has been added' "$adm_page" \
                && grep -q -F '/nonexistent/newuser.tpl' "$adm_page"; then
            ok "a new account whose login mail cannot be sent is made, and the page says it was added and that the mail was not sent"
        else
            fail "adding an account with no mail template: HTTP $mail_code, made $made; the page says: $(grep -o -e 'has been added' -e 'could NOT be added' -e 'could not be sent[^<]*' "$adm_page" | tr '\n' ' ')"
        fi
        echo "UPDATE maia_config SET newuser_template_file = '${tpl_was}', internal_auth = '${auth_was:-N}' WHERE id = 0;
              DELETE FROM maia_users WHERE id IN (SELECT maia_user_id FROM users WHERE email = 'maia-test-nomail@example.com');
              DELETE FROM users WHERE email = 'maia-test-nomail@example.com';" | sql
    else
        skipped "this Maia source's Admin > Users stops with an error when a new account's login mail cannot be sent"
    fi
    rm -f "$adm_page"
else
    skipped "this Maia source's Admin > Languages and Virus Aliases stop with PHP errors"
fi

# Admin > System Configuration: a setting the database would refuse (an
# empty or too large number, too long a text) stopped the save with an error
# (HTTP 500), and nothing was saved. Now nothing is saved and the page comes
# back with what was entered; a save that sends only some settings
# changes those and keeps the rest; values no form offers are refused.
if has_fix xadminsystem.php 'adminsystem_invalid'; then
    web_errors() { docker logs "$web" 2>&1 | grep -c -e 'PHP Warning' -e 'PHP Fatal' -e 'PHP Parse' || true; }
    sys_ufid=$({ curl -s -b "$list_jar" "$base/hosted-mail/adminsystem.php" | grep -o 'name="ufid" value="[^"]*"' \
                   | head -n 1 | sed 's/.*value="//; s/"$//'; } || true)
    sys_post() {
        local args=() field
        for field in "$@"; do args+=(--data-urlencode "$field"); done
        curl -s -o /dev/null -w '%{http_code}' -b "$list_jar" --data-urlencode "ufid=$sys_ufid" "${args[@]}" \
            "$base/hosted-mail/xadminsystem.php" || true
    }
    sys_now() { echo "SELECT CONCAT(size_limit, '|', expiry_period, '|', smtp_port, '|', banner_title, '|', oversize_policy, '|', currency_label)
                       FROM maia_config WHERE id = 0;" | sql | tr -d '\n'; }
    sys_was=$(sys_now)
    errors_before=$(web_errors)
    bad_code=$(sys_post "size_limit=" "expiry_period=12" "smtp_port=70000" "currency_label=XXXXXXXXXXXXXXXXXXXX")
    after_bad=$(sys_now)
    # the page shows what was entered again (expiry period 12, not what is stored)
    reshown=$(curl -s -b "$list_jar" "$base/hosted-mail/adminsystem.php" | grep -o '<input[^>]*name="expiry_period"[^>]*>' \
                  | grep -c 'value="12"' || true)
    part_code=$(sys_post "banner_title=Maia Test Banner")
    after_part=$(sys_now)
    odd_code=$(sys_post "oversize_policy=X" "use_icons=maybe" "expiry_period=13")
    after_odd=$(sys_now)
    errors_after=$(web_errors)
    want_part=$(printf '%s' "$sys_was" | awk -F'|' -v OFS='|' '{ $4 = "Maia Test Banner"; print }')
    if [ "$bad_code$part_code$odd_code" = 302302302 ] && [ "$after_bad" = "$sys_was" ] && [ "${reshown:-0}" = 1 ] \
            && [ "$after_part" = "$want_part" ] && [ "$after_odd" = "$want_part" ] && [ "$errors_after" = "$errors_before" ]; then
        ok "Admin > System Configuration saves nothing when a setting is wrong (and shows what was entered), saves only what is sent, and logs no PHP errors"
    else
        fail "System Configuration: wrong values HTTP $bad_code (stored '$after_bad', was '$sys_was', entered values shown: $reshown); only the banner HTTP $part_code ('$after_part'); values no form offers HTTP $odd_code ('$after_odd'); PHP errors $((errors_after - errors_before))"
    fi
    banner_was=$(printf '%s' "$sys_was" | cut -d'|' -f4)
    sys_post "banner_title=$banner_was" >/dev/null
else
    skipped "this Maia source's Admin > System Configuration stops with an error when a setting is wrong"
fi

# The Czech and Latvian names in the schema's list of languages had a
# control character (U+009A, a Windows-1252 byte converted as if it were
# Latin-1) where "š" belongs. A new install's database has them right.
if docker exec "$web" grep -q -F 'Latvie&#x0161;u' /usr/share/maia/schema/maia-mysql.sql 2>/dev/null; then
    lang_names=$(echo "SELECT CONCAT(abbreviation, '=', language_name, ';') FROM maia_languages
                       WHERE abbreviation IN ('cs', 'lv') ORDER BY abbreviation;" | sql | tr -d '\n')
    if [ "$lang_names" = "cs=&#x010C;e&#x0161;tina;lv=Latvie&#x0161;u;" ]; then
        ok "a new install names Czech and Latvian with the right letters"
    else
        fail "the Czech and Latvian names in a new install: '$lang_names'"
    fi
else
    skipped "this Maia source's schema has a control character in the Czech and Latvian names"
fi

# The Welcome page names the protection level in use: one of the four presets,
# or "Custom". It compared the account's settings with each preset as text,
# and PostgreSQL gives a level as "5.000" where MySQL gives "5": there no
# preset ever matched, and the page said "Custom" whatever had been chosen.
# Both themes Maia comes with are tested: Ocean Surf marks the level with a
# radio button ("checked"), Desert Sand with the entry of a drop-down
# ("selected").
if has_fix welcome.php 'numbers compared as numbers'; then
    # welcome_marked: the levels the Welcome page shows as the one in use
    welcome_marked() {
        local page
        page=$({ curl -s -b "$list_jar" "$base/hosted-mail/welcome.php" || true; } | tr '\n' ' ')
        {
            grep -o 'name="protection_level" value="[a-z]*"[^>]*checked' <<<"$page" || true
            if grep -q '<select name="protection_level"' <<<"$page"; then
                sed 's/.*<select name="protection_level"//; s#</select>.*##' <<<"$page" \
                    | grep -o '<option value="[a-z]*"[^>]*selected' || true
            fi
        } | sed 's/.*value="//; s/".*//' | tr '\n' ' '
    }
    # (Choosing a level rewrites the policy of each of the account's
    # addresses: each one is noted first, column by column, and put back.
    # So is the account's theme.)
    welcome_theme=$(echo "SELECT theme_id FROM maia_users WHERE id = $admin_user_id;" | sql | tr -d '[:space:]')
    policies_before=""
    for policy_id in $(echo "SELECT DISTINCT policy_id FROM users WHERE maia_user_id = $admin_user_id;" | sql); do
        policy_set=""
        for policy_column in virus_lover spam_lover banned_files_lover bad_header_lover bypass_virus_checks \
                bypass_spam_checks bypass_banned_checks bypass_header_checks discard_viruses discard_spam \
                discard_banned_files discard_bad_headers spam_modifies_subj spam_tag_level spam_tag2_level spam_kill_level; do
            policy_value=$(echo "SELECT $policy_column FROM policy WHERE id = $policy_id;" | sql | tr -d '[:space:]')
            case "$policy_value" in
                ''|NULL) policy_set="$policy_set, $policy_column = NULL" ;;
                *)       policy_set="$policy_set, $policy_column = '$policy_value'" ;;
            esac
        done
        policies_before="$policies_before$policy_id|${policy_set#, }"$'\n'
    done
    welcome_results=""
    for welcome_theme_path in ocean_surf desert_sand; do
        case $welcome_theme_path in ocean_surf) welcome_theme_name="Ocean Surf" ;; *) welcome_theme_name="Desert Sand" ;; esac
        echo "UPDATE maia_users SET theme_id = (SELECT id FROM maia_themes WHERE path = '$welcome_theme_path')
              WHERE id = $admin_user_id;" | sql
        welcome_ufid=$({ curl -s -b "$list_jar" "$base/hosted-mail/welcome.php" | grep -o 'name="ufid" value="[^"]*"' \
                           | head -n 1 | sed 's/.*value="//; s/"$//'; } || true)
        levels_named=""
        for level in high medium low off; do
            curl -s -o /dev/null -b "$list_jar" --data-urlencode "ufid=$welcome_ufid" -d "protection_level=$level" \
                -d 'change_protection=Change' "$base/hosted-mail/welcome.php" || true
            marked=$(welcome_marked)
            levels_named="$levels_named $level:${marked:-none}"
        done
        welcome_results="$welcome_results$welcome_theme_name|$levels_named"$'\n'
    done
    # Back as they were, before anything else is filtered for the administrator.
    while IFS='|' read -r policy_id policy_set; do
        [ -z "$policy_id" ] || echo "UPDATE policy SET $policy_set WHERE id = $policy_id;" | sql
    done <<<"$policies_before"
    case "$welcome_theme" in
        ''|NULL) echo "UPDATE maia_users SET theme_id = NULL WHERE id = $admin_user_id;" | sql ;;
        *)       echo "UPDATE maia_users SET theme_id = $welcome_theme WHERE id = $admin_user_id;" | sql ;;
    esac
    while IFS='|' read -r welcome_theme_name levels_named; do
        [ -n "$welcome_theme_name" ] || continue
        if [ "$(tr -d ' ' <<<"$levels_named")" = "high:highmedium:mediumlow:lowoff:off" ]; then
            ok "the Welcome page names each preset protection level after it is chosen (High, Medium, Low, Off), in $welcome_theme_name"
        else
            fail "the Welcome page in $welcome_theme_name after choosing each level (chosen:marked):$levels_named"
        fi
    done <<<"$welcome_results"
else
    skipped "this Maia source's Welcome page compares the protection level with the presets as text"
fi

# The tab of the Settings page, and the domain of domainsettings.php, are
# numbers in the page's address. They were put into the page as they came,
# so that a link could carry markup or a script into it.
if ! has_fix settings.php "assign('tab', \$_GET['tab'])" && ! has_fix domainsettings.php 'trim($_GET["domain"])'; then
    param_bad=""
    # param_page PAGE PARAMETER VALUE: the page, asked for with that value
    param_page() { curl -s -G -b "$list_jar" --data-urlencode "$2=$3" "$base/hosted-mail/$1" || true; }
    # (the page's own part comes first: it is no use to look for the value
    # in a page that is not shown)
    param_text=$(param_page settings.php tab '1});maia_test(1);//</script><i>maia-test</i>')
    grep -q -F 'action="xsettings.php' <<<"$param_text" || param_bad="$param_bad settings.php is not shown;"
    ! grep -q -e 'maia_test(1)' -e '<i>maia-test' <<<"$param_text" || param_bad="$param_bad settings.php has the tab as it came;"
    param_text=$(param_page settings.php tab 1)
    grep -q -E 'selected: *1 *\}|settings\.php[^"]*tab=' <<<"$param_text" || param_bad="$param_bad settings.php?tab=1 does not open the second tab;"
    if docker exec "$web" test -e /var/www/maia/domainsettings.php; then
        param_text=$(param_page domainsettings.php domain "$admin_domain\"><i>maia-test</i>")
        grep -q -F "name=\"domain_id\" value=\"$admin_domain\"" <<<"$param_text" || param_bad="$param_bad domainsettings.php is not shown;"
        ! grep -q -F '<i>maia-test' <<<"$param_text" || param_bad="$param_bad domainsettings.php has the domain as it came;"
    fi
    if [ -z "$param_bad" ]; then
        ok "the Settings pages take the tab and the domain in their address as numbers alone"
    else
        fail "the tab or domain in the address of the Settings pages:$param_bad"
    fi
else
    skipped "this Maia source's Settings pages take the tab and the domain in their address as they come"
fi

# The allow/block list stores a whole domain as "*@domain" but looked it up
# as "@domain": a domain already in the list was never found, and adding it
# again stopped with a database error (HTTP 500).
wb_domain='maia-test-twice.example'
wb_post() {
    curl -s -o /dev/null -w '%{http_code}' -b "$list_jar" --data-urlencode "ufid=$wb_ufid" --data-urlencode "newaddr=$2" \
        "$base/hosted-mail/wblist.php?action=$1" || true
}
wb_rules() {
    echo "SELECT wblist.wb FROM wblist, mailaddr WHERE wblist.sid = mailaddr.id AND wblist.rid = $admin_user_id
          AND mailaddr.email = '*@$wb_domain';" | sql | tr -d '[:space:]'
}
if has_fix maia_db/wblist.php 'It is given that form before'; then
    wb_ufid=$({ curl -s -b "$list_jar" "$base/hosted-mail/wblist.php" | grep -o 'name="ufid" value="[^"]*"' \
                  | head -n 1 | sed 's/.*value="//; s/"$//'; } || true)
    first_code=$(wb_post addblock "@$wb_domain") first_rules=$(wb_rules)
    again_code=$(wb_post addblock "@$wb_domain") again_rules=$(wb_rules)
    allow_code=$(wb_post addallow "$wb_domain") allow_rules=$(wb_rules)
    if [ "$first_code$again_code$allow_code" = 302302302 ] && [ "$first_rules$again_rules" = BB ] && [ "$allow_rules" = W ]; then
        ok "a domain added to the allow/block list a second time changes its rule (blocked, blocked again, then allowed)"
    else
        fail "adding @$wb_domain as blocked, again, then as allowed: HTTP $first_code $again_code $allow_code; its rules after each: '$first_rules' '$again_rules' '$allow_rules'"
    fi
else
    skipped "this Maia source's allow/block list cannot add a domain that is already in it"
fi

# Words missing from languages. Eleven had none for the tabs of the Settings
# page, a domain's transport and the mail viewer's links, German none for the
# buttons of the mail lists; each was a blank label and a PHP warning. 21
# language files were not UTF-8, so that their accented letters were not
# shown. View Raw logged warnings in every language, and so did the settings
# of a domain with no user left to make its administrator.
if has_fix locale/de/listcache.php "'button_ns_delete'" && has_fix view.php "assign('headers', array())"; then
    # Every string English has, unless no page uses it, is in some file of
    # each language, and every file is UTF-8. (The Help page's own strings
    # are not looked at here.)
    lw_files=$(docker exec -w /var/www/maia "$web" php -r '
        $has = array(); $bad = array();
        foreach (glob("locale/*/*.php") as $file) {
            if (!preg_match("//u", file_get_contents($file))) { $bad[] = "$file is not UTF-8"; }
            $lang = array();
            include $file;
            $code = basename(dirname($file));
            $has[$code] = (isset($has[$code]) ? $has[$code] : array()) + $lang;
            if ($code == "en" && basename($file) == "help.php") { $help = $lang; }
        }
        $pages = "";
        foreach (array_merge(glob("*.php"), glob("maia_db/*.php"), glob("themes/*/templates/*.tpl"), glob("themes/*/templates/*/*.tpl")) as $file) {
            $pages .= file_get_contents($file);
        }
        foreach ($has as $code => $lang) {
            foreach (array_keys(array_diff_key($has["en"], $lang, $help)) as $key) {
                if (preg_match("/lang(\\.|\\[.)$key\\b/", $pages)) { $bad[] = "$code has no $key"; }
            }
        }
        echo count($has), " languages\n", implode("\n", $bad), "\n";' 2>&1 || true)
    if [ "$lw_files" = "13 languages" ]; then
        ok "each of the 13 languages has every string that a page uses, and its files are UTF-8"
    else
        fail "the language files: $(grep -c -e ' has no ' -e ' is not UTF-8' <<<"$lw_files" || true) things wrong"
        head -n 12 <<<"$lw_files" | sed 's/^/       /'
    fi

    # The pages themselves, in each language and theme: the settings of an
    # account and of a domain, and a mail as shown and raw.
    lw_errors() { docker logs "$web" 2>&1 | grep -e 'PHP Warning' -e 'PHP Fatal' -e 'PHP Parse' || true; }
    lw_theme=$(echo "SELECT theme_id FROM maia_users WHERE id = $admin_id;" | sql | tr -d '[:space:]')
    lw_mail=$(put_item "Maia regression languages" "words@sender.example" 120 9 \
        "$(printf 'From: words@example.net\nTo: %s\nSubject: words\n\na few words\n' "$admin")" S "$admin_id")
    lw_post() {
        # lw_post PAGE FIELD...: a form with the token of the page last shown
        local page=$1 args=() field; shift
        for field in "$@"; do args+=(--data-urlencode "$field"); done
        curl -s -L -o "$lw_jar.page" -b "$lw_jar" "${args[@]}" \
            --data-urlencode "ufid=$({ grep -o 'name="ufid" value="[^"]*"' "$lw_jar.page" | head -n 1 | sed 's/.*value="//; s/"$//'; } || true)" \
            "$base/hosted-mail/$page" || true
    }
    lw_said() { { grep -A 2 'class="messagebox"' "$lw_jar.page" | sed 's/<[^>]*>//g; s/^.*class="messagebox".*>//' | tr -d '\n'; } || true; }
    lw_bad="" lw_pages=0 lw_themes="" lw_domain='@maia-test-words.example'
    lw_before=$(lw_errors | wc -l)
    for lw_path in ocean_surf desert_sand; do
        lw_id=$(echo "SELECT id FROM maia_themes WHERE path = '$lw_path';" | sql | tr -d '[:space:]')
        [ -n "$lw_id" ] || continue
        lw_themes="$lw_themes $lw_path"
        echo "UPDATE maia_users SET theme_id = $lw_id WHERE id = $admin_id;" | sql
        for lw_lang in cs da de en fr hu it ja nl no pt ru sv; do
            lw_jar=$(mktemp)
            curl -s -o /dev/null -c "$lw_jar" -b "$lw_jar" \
                -d "username=$admin" --data-urlencode "pwd=$admin_pw" -d 'super=' -d 'offset=0' \
                -d "language=$lw_lang" -d 'charset=UTF-8' -d 'submit=Login' "$base/hosted-mail/xlogin.php" || true
            lw_get() {
                # lw_get PAGE WORDS: the page has these words
                lw_pages=$((lw_pages + 1))
                curl -s -L -o "$lw_jar.page" -b "$lw_jar" "$base/hosted-mail/$1" || true
                grep -q -F -- "$2" "$lw_jar.page" || lw_bad="$lw_bad $lw_path/$lw_lang ${1%%[?]*}: no '$2';"
            }
            lw_get settings.php '#addresslist_settings"'
            lw_get "view.php?id=$lw_mail&cache_type=spam" 'words@sender.example'
            # (Ocean Surf has links there, with words of their own)
            [ "$lw_path/$lw_lang" != desert_sand/de ] || grep -q 'Unbestimmt - Löschen' "$lw_jar.page" || lw_bad="$lw_bad $lw_path/de: the viewer's Delete button;"
            lw_get "view.php?id=$lw_mail&cache_type=spam&raw=y" 'words@sender.example'
            grep -q 'Subject: words' "$lw_jar.page" || lw_bad="$lw_bad $lw_path/$lw_lang: the raw mail is not shown;"
            lw_get admindomains.php 'name="newdomain"'
            lw_post xadmindomains.php "newdomain=$lw_domain" 'adddomain=Add'
            [ -n "$(lw_said | tr -d '[:space:]')" ] || lw_bad="$lw_bad $lw_path/$lw_lang: nothing said after adding a domain;"
            lw_user=$(echo "SELECT id FROM maia_users WHERE user_name = '$lw_domain';" | sql | tr -d '[:space:]')
            curl -s -o /dev/null -b "$lw_jar" "$base/hosted-mail/ximpersonate.php?id=$lw_user" || true
            lw_get settings.php '#transport"'
            lw_post xsettings.php "domain_id=$(echo "SELECT id FROM maia_domains WHERE domain = '$lw_domain';" | sql | tr -d '[:space:]')" \
                'routing_domain=' 'transport=smtp:[mx.example.net]' 'set_transport=Set'
            [ -n "$(lw_said | tr -d '[:space:]')" ] || lw_bad="$lw_bad $lw_path/$lw_lang: nothing said after setting a transport;"
            rm -f "$lw_jar" "$lw_jar.page"
        done
    done
    sleep 1
    lw_log=$(lw_errors | tail -n +"$((lw_before + 1))")
    echo "UPDATE maia_users SET theme_id = ${lw_theme:-1} WHERE id = $admin_id;
          DELETE FROM maia_mail_recipients WHERE mail_id = $lw_mail; DELETE FROM maia_mail WHERE id = $lw_mail;" | sql
    # (the domain is removed as it was added, with its form)
    lw_domain_id=$(echo "SELECT id FROM maia_domains WHERE domain = '$lw_domain';" | sql | tr -d '[:space:]')
    lw_jar=$(mktemp)
    cp "$list_jar" "$lw_jar"
    curl -s -o "$lw_jar.page" -b "$lw_jar" "$base/hosted-mail/admindomains.php" || true
    lw_post xadmindomains.php "domains[]=$lw_domain_id" 'deleteaddresses=on' 'delete=Delete'
    rm -f "$lw_jar" "$lw_jar.page"
    lw_left=$(echo "SELECT COUNT(*) FROM maia_domains WHERE domain = '$lw_domain';" | sql | tr -d '[:space:]')
    if [ -z "$lw_bad$lw_log" ] && [ "$lw_pages" -gt 0 ] && [ "$lw_left" = 0 ]; then
        ok "the settings of an account and of a domain, and a mail as shown and raw, log no PHP warnings in any of the 13 languages ($lw_pages pages; themes:$lw_themes)"
    else
        fail "the settings and the mail viewer in each language ($lw_pages pages; themes:${lw_themes:- none}; test domain left: $lw_left):${lw_bad:- all pages shown}"
        sed 's/^.*PHP /PHP /; s/ in \/.*\//, /' <<<"$lw_log" | sort | uniq -c | head -n 12 | sed 's/^/       /'
    fi
else
    skipped "this Maia source's languages lack words outside the Help page"
fi

# Languages. Nine languages lacked files that pages require: logging in with
# one of them chosen stopped with an error (no errors.php), and so did the
# mail lists and the mail viewer (no listcache.php); the Welcome page did in
# three of them (no quickstats.php) and Admin > Themes in four (no
# adminthemes.php). Eleven languages had no words for the allow/block list's
# buttons. Each language is logged in with here, with one rule in the list.
if has_fix locale/cs/errors.php 'lang'; then
    [ -n "$(wb_rules)" ] || wblist_add "*@$wb_domain" B
    lang_broken="" lang_wordless=""
    for lang_code in cs da de en fr hu it ja nl no pt ru sv; do
        lang_jar=$(mktemp)
        code=$(curl -s -o /dev/null -w '%{http_code}' -c "$lang_jar" -b "$lang_jar" \
                   -d "username=$admin" --data-urlencode "pwd=$admin_pw" -d 'super=' -d 'offset=0' \
                   -d "language=$lang_code" -d 'charset=UTF-8' -d 'submit=Login' "$base/hosted-mail/xlogin.php" || true)
        if [ "$code" != 302 ]; then
            lang_broken="$lang_broken $lang_code login (HTTP $code);"
            rm -f "$lang_jar"
            continue
        fi
        for lang_page in welcome.php 'list-cache.php?cache_type=spam' wblist.php adminthemes.php; do
            code=$(curl -s -o "$lang_jar.page" -w '%{http_code}' -b "$lang_jar" "$base/hosted-mail/$lang_page" || true)
            # (a list with nothing in it answers with a redirect)
            case "$lang_page:$code" in
                *:200|list-cache*:302) ;;
                *) lang_broken="$lang_broken $lang_code ${lang_page%%.php*} (HTTP $code);" ;;
            esac
            if [ "$lang_page" = wblist.php ] && [ "$code" = 200 ]; then
                grep -q -F "$wb_domain" "$lang_jar.page" || lang_broken="$lang_broken $lang_code wblist (the rule is not on the page);"
                wordless=$(grep -c -e '<span><img src="[^"]*"></span>' -e '<button[^>]*></button>' "$lang_jar.page" || true)
                [ "$wordless" = 0 ] || lang_wordless="$lang_wordless $lang_code ($wordless);"
            fi
        done
        rm -f "$lang_jar" "$lang_jar.page"
    done
    if [ -z "$lang_broken" ]; then
        ok "in each of the 13 languages: logging in, the Welcome page, a mail list, the allow/block list and Admin > Themes"
    else
        fail "what does not work in a language:$lang_broken"
    fi
    if [ -z "$lang_wordless" ]; then
        ok "the allow/block list's buttons have words in each of the 13 languages"
    else
        fail "allow/block list buttons without words, by language:$lang_wordless"
    fi
else
    skipped "this Maia source lacks language files that its pages require"
fi
wblist_remove "*@$wb_domain"

# The Help page. With icons off, two of its headings read a variable that
# does not exist, so their menu names were blank; English named buttons the
# allow/block page no longer has ("select the list ( or ) and click the
# button"); the links to its Mail Viewer section had the session ID after
# the "#", and led nowhere; and Danish, Norwegian and Swedish lacked other
# words of it. Each was a PHP warning too, but for the links. Danish lacked
# the same words on the Statistics page. In every language, with icons on
# and off, in each installed theme that has a Help page of its own.
if has_fix help.php '. $sid . "#mail_viewer"' && has_fix locale/da/display.php '"suspected_ham"'; then
    web_errors() { docker logs "$web" 2>&1 | grep -c -e 'PHP Warning' -e 'PHP Fatal' -e 'PHP Parse' || true; }
    hp_icons=$(echo "SELECT use_icons FROM maia_config WHERE id = 0;" | sql | tr -d '[:space:]')
    hp_theme=$(echo "SELECT theme_id FROM maia_users WHERE id = $admin_id;" | sql | tr -d '[:space:]')
    hp_bad="" hp_pages=0 hp_themes=""
    for hp_path in ocean_surf desert_sand ocean_surf_legacy desert_sand_legacy; do
        has_fix "themes/$hp_path/templates/help.tpl" '[{$lang.menu_quarantine}]' || continue
        hp_id=$(echo "SELECT id FROM maia_themes WHERE path = '$hp_path';" | sql | tr -d '[:space:]')
        [ -n "$hp_id" ] || continue
        hp_themes="$hp_themes $hp_path"
        echo "UPDATE maia_users SET theme_id = $hp_id WHERE id = $admin_id;" | sql
        for hp_lang in cs da de en fr hu it ja nl no pt ru sv; do
            hp_jar=$(mktemp)
            curl -s -o /dev/null -c "$hp_jar" -b "$hp_jar" \
                -d "username=$admin" --data-urlencode "pwd=$admin_pw" -d 'super=' -d 'offset=0' \
                -d "language=$hp_lang" -d 'charset=UTF-8' -d 'submit=Login' "$base/hosted-mail/xlogin.php" || true
            for hp_icon in Y N; do
                echo "UPDATE maia_config SET use_icons = '$hp_icon' WHERE id = 0;" | sql
                hp_before=$(web_errors)
                hp_code=$(curl -s -o "$hp_jar.page" -w '%{http_code}' -b "$hp_jar" "$base/hosted-mail/help.php" || true)
                [ "$hp_lang" != da ] || curl -s -o /dev/null -b "$hp_jar" "$base/hosted-mail/stats.php" || true
                hp_after=$(web_errors)
                hp_pages=$((hp_pages + 1))
                hp_blank=$(grep -c -e '<b></b>' -e '( *or *)' -e '^ *\[\]' "$hp_jar.page" || true)
                if [ "$hp_code" != 200 ] || [ "$hp_after" != "$hp_before" ] || [ "$hp_blank" != 0 ]; then
                    hp_bad="$hp_bad $hp_path/$hp_lang/icons $hp_icon (HTTP $hp_code, $((hp_after - hp_before)) PHP warnings, $hp_blank lines with blank words);"
                fi
                if [ "$hp_lang" = en ]; then
                    grep -q -F 'and press <b>Allow</b> or <b>Block</b>' "$hp_jar.page" || hp_bad="$hp_bad $hp_path/en: no Allow or Block button in the text;"
                    # (every link to the section ends with its name)
                    hp_links=$(grep -o 'help\.php[^"]*#mail_viewer[^"]*"' "$hp_jar.page" | sort -u | tr -d '\n' || true)
                    case "$hp_links" in
                        *'#mail_viewer"') ;;
                        *) hp_bad="$hp_bad $hp_path/en: the Mail Viewer links ($hp_links);" ;;
                    esac
                fi
            done
            rm -f "$hp_jar" "$hp_jar.page"
        done
    done
    echo "UPDATE maia_config SET use_icons = '${hp_icons:-Y}' WHERE id = 0; UPDATE maia_users SET theme_id = ${hp_theme:-1} WHERE id = $admin_id;" | sql
    if [ -z "$hp_bad" ] && [ "$hp_pages" -gt 0 ]; then
        ok "the Help page has all its words and no PHP warnings in each of the 13 languages, with icons on and off ($hp_pages pages; themes:$hp_themes), and so has the Statistics page in Danish"
    else
        fail "the Help page ($hp_pages pages; themes:${hp_themes:- none}):${hp_bad:- none looked at}"
    fi
else
    skipped "this Maia source's Help page has blank words, labels and links that lead nowhere"
fi

# A language code from outside: pages load the files of the language they
# are given. login.php?lang=.. (or any code Maia lacks) stopped with an
# error, and so did logging in with such a code (with a longer one, every
# page after it). A code sent to Settings was kept for the account, and all
# its pages stopped. A code Maia lacks now gives the default language, and
# Settings keeps only a language Maia has.
if has_fix maia_db/util.php 'function language_or_default'; then
    lc_errors() { docker logs "$web" 2>&1 | grep -c -e 'PHP Warning' -e 'PHP Fatal' -e 'PHP Parse' || true; }
    lc_errors_before=$(lc_errors)
    lc_bad=""
    for lc_query in 'lang=..' 'prevlang=..' 'lang=zz' 'lang=%2e%2e'; do
        code=$(curl -s -o /dev/null -w '%{http_code}' "$base/hosted-mail/login.php?$lc_query" || true)
        [ "$code" = 200 ] || lc_bad="$lc_bad login.php?$lc_query (HTTP $code);"
    done
    for lc_sent in '..' '../x'; do
        lc_jar=$(mktemp)
        code=$(curl -s -o /dev/null -w '%{http_code}' -c "$lc_jar" -b "$lc_jar" \
                   -d "username=$admin" --data-urlencode "pwd=$admin_pw" -d 'super=' -d 'offset=0' \
                   --data-urlencode "language=$lc_sent" -d 'charset=UTF-8' -d 'submit=Login' "$base/hosted-mail/xlogin.php" || true)
        page=$(curl -s -w '\n%{http_code}' -b "$lc_jar" "$base/hosted-mail/welcome.php" || true)
        if [ "$code" != 302 ] || [ "$(tail -n 1 <<<"$page")" != 200 ] || ! grep -q '</html>' <<<"$page"; then
            lc_bad="$lc_bad logging in with language '$lc_sent' (HTTP $code, then the Welcome page HTTP $(tail -n 1 <<<"$page"));"
        fi
        rm -f "$lc_jar"
    done
    lc_was=$(echo "SELECT language FROM maia_users WHERE id = $admin_id;" | sql | tr -d '[:space:]')
    lc_ufid=$({ curl -s -b "$list_jar" "$base/hosted-mail/settings.php" | grep -o 'name="ufid" value="[^"]*"' \
                  | head -n 1 | sed 's/.*value="//; s/"$//'; } || true)
    lc_settings() {
        curl -s -o /dev/null -w '%{http_code}' -b "$list_jar" --data-urlencode "ufid=$lc_ufid" -d 'update_misc=1' \
            --data-urlencode "language=$1" "$base/hosted-mail/xsettings.php" || true
    }
    code=$(lc_settings '../x')
    lc_kept=$(echo "SELECT language FROM maia_users WHERE id = $admin_id;" | sql | tr -d '[:space:]')
    lc_after=$(curl -s -o /dev/null -w '%{http_code}' -b "$list_jar" "$base/hosted-mail/welcome.php" || true)
    if [ "$lc_kept" != "$lc_was" ] || [ "$lc_after" != 200 ]; then
        lc_bad="$lc_bad Settings with language '../x' (HTTP $code, kept '$lc_kept', then the Welcome page HTTP $lc_after);"
    fi
    echo "UPDATE maia_users SET language = '$lc_was' WHERE id = $admin_id;" | sql
    lc_settings "$lc_was" >/dev/null
    lc_errors_after=$(lc_errors)
    if [ -z "$lc_bad" ] && [ "$lc_errors_after" = "$lc_errors_before" ]; then
        ok "a language code Maia lacks, in the login page's address, the login form or Settings, gives the default language"
    else
        fail "language codes:$lc_bad PHP warnings or errors $((lc_errors_after - lc_errors_before))"
        docker logs "$web" 2>&1 | grep -e 'PHP Warning' -e 'PHP Fatal' | tail -n 5
    fi
else
    skipped "this Maia source loads the files of any language code it is given (login.php?lang=.. stops with an error)"
fi

rm -f "$list_jar"

# --- the web interface's PHP files, compiled with every notice on ------------------------
# The image's PHP compiles every .php file of the web interface (php -l) with
# all notices on, which the image's settings leave out: nothing may be
# deprecated, warned about or refused. "${var}" in a string, deprecated since
# PHP 8.2 and gone in PHP 9, was in two themes' form tag and in the Japanese
# texts; (double) as a cast and "case ...;" with a semicolon, deprecated since
# PHP 8.5, in the settings pages and the allow/block list. Once is enough.
if [ "$kind" = maia-database ]; then
    if has_fix themes/ocean_surf/code/function.form.php "{\$params['action']}"; then
        # shellcheck disable=SC2016  # expanded in the container
        php_lint=$(docker exec "$web" sh -c '
            n=0
            for f in $(find /var/www/maia -name "*.php" -type f | sort); do
                n=$((n + 1))
                php -n -d error_reporting=-1 -d display_errors=1 -d log_errors=0 -l "$f" 2>&1 \
                    | grep -E "Deprecated|Warning|Notice|Parse error|Fatal error" | sed "s|^|$f: |"
            done
            echo "files: $n"' 2>&1) || true
        php_files=$(sed -n 's/^files: //p' <<<"$php_lint")
        php_notices=$(grep -v '^files: ' <<<"$php_lint" || true)
        if [ "${php_files:-0}" -gt 100 ] && [ -z "$php_notices" ]; then
            ok "all $php_files PHP files of the web interface compile without a notice, with every notice on"
        else
            fail "PHP files of the web interface ($php_files) that do not compile cleanly: $(grep -c . <<<"$php_notices" || true) notices"
            # Each file once, with what PHP said and on which lines.
            sed -E 's/^([^:]+): [A-Za-z ]+: (.*) in [^ ]+ on line ([0-9]+)$/\1|\2|\3/' <<<"$php_notices" \
                | awk -F'|' '{ k = $1 ": " $2; if (!(k in l)) { o[++n] = k; l[k] = $3 } else if (index(" " l[k] " ", " " $3 " ") == 0) l[k] = l[k] " " $3 }
                             END { for (i = 1; i <= n; i++) print o[i] " (line " l[o[i]] ")" }' \
                | cut -c 1-220 | sed 's/^/     /'
        fi
    else
        skipped "this Maia source's themes use \${var} in strings, deprecated since PHP 8.2"
    fi
fi

# --- logging in to the web interface with a mailbox's password (IMAP, POP3) -------------
# A Dovecot server, as a mail server whose mailboxes Maia's users log in
# with, and a maia-web of its own told to check passwords there
# (config.local.php): over IMAP with STARTTLS (port 143), over IMAP on TLS
# from the start (ssl://, port 993), and over POP3 (port 110). The image's
# IMAP client checks the server's certificate, made here by the test CA.
# Once is enough: the database plays no part beyond the new account. Then
# the same maia-web with an external program to check passwords.
if [ "$kind" = maia-database ]; then
    note "regressions: logging in with a mailbox's password, over IMAP and POP3, and through an external program"
    imap_dir=$(mktemp -d)
    mkdir "$imap_dir/tls" "$imap_dir/web"
    openssl req -new -newkey rsa:2048 -nodes -keyout "$imap_dir/tls/server.key" -out "$imap_dir/tls/server.csr" \
        -subj "/CN=imap.test" 2>/dev/null
    printf 'subjectAltName=DNS:imap.test\n' >"$imap_dir/tls/san.ext"
    openssl x509 -req -in "$imap_dir/tls/server.csr" -CA "$certs/ca.crt" -CAkey "$certs/ca.key" -CAcreateserial \
        -out "$imap_dir/tls/server.crt" -days 2 -extfile "$imap_dir/tls/san.ext" 2>/dev/null
    cp "$certs/ca.crt" "$imap_dir/web/imap-ca.crt"
    cat >"$imap_dir/dovecot.conf" <<'CONF'
protocols = imap pop3
listen = *
log_path = /dev/stderr
auth_mechanisms = plain login
disable_plaintext_auth = no
ssl = yes
ssl_cert = </etc/dovecot/tls/server.crt
ssl_key = </etc/dovecot/tls/server.key
passdb {
  driver = passwd-file
  args = scheme=PLAIN /etc/dovecot/users
}
userdb {
  driver = static
  args = uid=dovecot gid=dovecot home=/tmp/mail/%u
}
# the mailbox belongs to the system account "dovecot"
first_valid_uid = 1
first_valid_gid = 1
mail_location = maildir:/tmp/mail/%u
service imap-login {
  inet_listener imap {
    port = 143
  }
  inet_listener imaps {
    port = 993
    ssl = yes
  }
}
service pop3-login {
  inet_listener pop3 {
    port = 110
  }
}
CONF
    # The same mailbox under its address and its local part: Maia hands the
    # server whichever its settings make of the address.
    printf '%s\n' 'mailbox@example.com:{PLAIN}mailbox-password' 'mailbox:{PLAIN}mailbox-password' >"$imap_dir/users"
    chmod -R a+rX "$imap_dir"
    docker rm -f -v "$imap" "$imap_plain" "$web_auth" >/dev/null 2>&1 || true
    # web_login_as WHO PASSWORD SETTINGS: a maia-web with those lines in its
    # config.local.php; logs in, and prints where the login sent the browser
    # ("index.php" when it worked). What the page sent with it is in
    # $imap_dir/login-body.
    web_login_as() {
        printf '<?php\n%s\n' "$3" >"$imap_dir/web/config.local.php"
        chmod 0644 "$imap_dir/web/config.local.php"
        docker rm -f -v "$web_auth" >/dev/null 2>&1 || true
        docker run -d --name "$web_auth" --network "$net" -p 127.0.0.1::80 \
            -e MAIA_DB_TYPE="$db_type" -e MAIA_DB_HOST="$db" -e MAIA_DB_PASSWORD="$pass" \
            -e MAIA_DIR=/opt/maia -e MAIA_BASE_URL=http://mail.example.com/maia \
            -v "$imap_dir/web:/etc/maia/web" "${mail_env[@]}" "$WEB_IMAGE" >/dev/null
        local attempt
        for attempt in $(seq 1 30); do
            if docker exec "$web_auth" maia-web-healthcheck 2>/dev/null; then break; fi
            sleep 1
        done
        local auth_base
        auth_base="http://127.0.0.1:$(docker port "$web_auth" 80/tcp | head -n 1 | sed 's/.*://')"
        curl -s -o "$imap_dir/login-body" -D - \
            -d "username=$1" -d "address=$1" --data-urlencode "pwd=$2" -d 'super=' -d 'offset=0' \
            -d 'language=en' -d 'charset=UTF-8' -d 'submit=Login' "$auth_base/maia/xlogin.php" \
            | tr -d '\r' | sed -n 's/^[Ll]ocation: *//p'
    }
    # Dovecot from Debian's packages; on FreeBSD from FreeBSD's, in an image
    # tests/freebsd/suite.sh has built (DOVECOT_IMAGE, tests/platform.sh).
    # Either one reads /etc/dovecot/dovecot.conf.
    dovecot_image=""
    if [ -n "${DOVECOT_IMAGE:-}" ]; then
        docker image inspect "$DOVECOT_IMAGE" >/dev/null 2>&1 && dovecot_image=$DOVECOT_IMAGE
    elif docker build -q -t maia-test-dovecot - >/dev/null 2>&1 <<'DOCKERFILE'
FROM debian:12-slim
RUN apt-get update && apt-get install -y --no-install-recommends dovecot-imapd dovecot-pop3d \
    && rm -rf /var/lib/apt/lists/*
CMD ["dovecot", "-F"]
DOCKERFILE
    then
        dovecot_image=maia-test-dovecot
    fi
    if [ -n "${dovecot_image:-}" ]; then
        docker run -d --name "$imap" --network "$net" --network-alias imap.test \
            -v "$imap_dir/dovecot.conf:/etc/dovecot/dovecot.conf:ro" -v "$imap_dir/users:/etc/dovecot/users:ro" \
            -v "$imap_dir/tls:/etc/dovecot/tls:ro" "$dovecot_image" >/dev/null
        imap_ca="\$auth_imap_tls_ca_file = '/etc/maia/web/imap-ca.crt';"
        where=$(web_login_as mailbox@example.com mailbox-password \
            "\$auth_method = 'imap'; \$auth_imap_host = 'imap.test'; \$auth_imap_port = 143; $imap_ca")
        accounts=$(echo "SELECT COUNT(*) FROM users WHERE email = 'mailbox@example.com' AND maia_user_id > 0;" | sql | tr -d '[:space:]')
        if grep -q 'index\.php' <<<"$where" && [ "$accounts" = 1 ]; then
            ok "a mailbox's password logs in over IMAP with STARTTLS, and the account is made"
        else
            fail "logging in over IMAP with STARTTLS: sent to '${where:-nowhere}', accounts: $accounts"
            docker logs "$web_auth" 2>&1 | tail -n 8
            docker logs "$imap" 2>&1 | tail -n 5
        fi
        where=$(web_login_as mailbox@example.com wrong-password \
            "\$auth_method = 'imap'; \$auth_imap_host = 'imap.test'; \$auth_imap_port = 143; $imap_ca")
        if ! grep -q 'index\.php' <<<"$where"; then
            ok "a wrong password is refused over IMAP"
        else
            fail "a wrong password logs in over IMAP"
        fi
        where=$(web_login_as mailbox@example.com mailbox-password \
            "\$auth_method = 'imap'; \$auth_imap_host = 'ssl://imap.test'; \$auth_imap_port = 993; $imap_ca")
        if grep -q 'index\.php' <<<"$where"; then
            ok "a mailbox's password logs in over IMAP on TLS from the start (ssl://, port 993)"
        else
            fail "logging in over IMAP on TLS from the start: sent to '${where:-nowhere}'"
            docker logs "$web_auth" 2>&1 | tail -n 8
        fi
        where=$(web_login_as mailbox@example.com mailbox-password \
            "\$auth_method = 'pop3'; \$auth_pop3_host = 'imap.test'; \$auth_pop3_port = 110;")
        if grep -q 'index\.php' <<<"$where"; then
            ok "a mailbox's password logs in over POP3"
        else
            fail "logging in over POP3: sent to '${where:-nowhere}'"
            docker logs "$web_auth" 2>&1 | tail -n 8
            docker logs "$imap" 2>&1 | tail -n 5
        fi
        where=$(web_login_as mailbox@example.com wrong-password \
            "\$auth_method = 'pop3'; \$auth_pop3_host = 'imap.test'; \$auth_pop3_port = 110;")
        if ! grep -q 'index\.php' <<<"$where"; then
            ok "a wrong password is refused over POP3"
        else
            fail "a wrong password logs in over POP3"
        fi
        # A mail server that offers no STARTTLS gets the password as it is,
        # as with PEAR's Net_IMAP, and the mailbox logs in. With
        # $auth_imap_allow_plaintext false (MAIA_IMAP_ALLOW_PLAINTEXT=0, in
        # web/config.php), the login is refused and the server sees no
        # attempt at all.
        cat >"$imap_dir/dovecot-plain.conf" <<'CONF'
protocols = imap
listen = *
log_path = /dev/stderr
auth_mechanisms = plain login
disable_plaintext_auth = no
ssl = no
passdb {
  driver = passwd-file
  args = scheme=PLAIN /etc/dovecot/users
}
userdb {
  driver = static
  args = uid=dovecot gid=dovecot home=/tmp/mail/%u
}
first_valid_uid = 1
first_valid_gid = 1
mail_location = maildir:/tmp/mail/%u
CONF
        chmod a+r "$imap_dir/dovecot-plain.conf"
        # a fresh server each time, so that its log is one login's
        plain_imap_start() {
            docker rm -f -v "$imap_plain" >/dev/null 2>&1 || true
            docker run -d --name "$imap_plain" --network "$net" --network-alias imap-plain.test \
                -v "$imap_dir/dovecot-plain.conf:/etc/dovecot/dovecot.conf:ro" -v "$imap_dir/users:/etc/dovecot/users:ro" \
                "$dovecot_image" >/dev/null
        }
        # plain_imap_log PATTERN: the server's log, once it has PATTERN in it
        # (or after five seconds)
        plain_imap_log() {
            local attempt log=""
            for attempt in $(seq 1 10); do
                log=$(docker logs "$imap_plain" 2>&1)
                if grep -q -e "$1" <<<"$log"; then break; fi
                sleep 0.5
            done
            printf '%s\n' "$log"
        }
        plain_server="\$auth_method = 'imap'; \$auth_imap_host = 'imap-plain.test'; \$auth_imap_port = 143;"
        plain_imap_start
        where=$(web_login_as mailbox@example.com mailbox-password "$plain_server")
        plain_log=$(plain_imap_log 'Login: user=')
        if grep -q 'index\.php' <<<"$where" && grep -q 'Login: user=<mailbox' <<<"$plain_log"; then
            ok "a mail server that offers no STARTTLS gets the password as it is, and the mailbox logs in"
        else
            fail "a mail server without STARTTLS: sent to '${where:-nowhere}'; the server's log:"
            tail -n 6 <<<"$plain_log"
            docker logs "$web_auth" 2>&1 | tail -n 5
        fi
        plain_imap_start
        where=$(web_login_as mailbox@example.com mailbox-password "$plain_server \$auth_imap_allow_plaintext = false;")
        plain_log=$(plain_imap_log 'no auth attempts')
        if ! grep -q 'index\.php' <<<"$where" && grep -q 'no auth attempts' <<<"$plain_log" \
                && ! grep -q -e 'Login: user=' -e 'auth failed' <<<"$plain_log"; then
            ok "with \$auth_imap_allow_plaintext false, that server is not given the password: the login is refused, and the server saw no attempt"
        else
            fail "a mail server without STARTTLS, with \$auth_imap_allow_plaintext false: sent to '${where:-nowhere}'; the server's log:"
            tail -n 6 <<<"$plain_log"
            docker logs "$web_auth" 2>&1 | tail -n 5
        fi
        # MAIA_IMAP_ALLOW_PLAINTEXT is that setting: on unless it says 0.
        # (Asked of the suite's own maia-web, whose settings file sets nothing.)
        plain_setting() {
            docker exec "$@" -w /var/www/maia "$web" php -r \
                'require "config.php"; echo $auth_imap_allow_plaintext ? "allowed" : "refused";' 2>&1 | tail -n 1
        }
        if [ "$(plain_setting)" = allowed ] && [ "$(plain_setting -e MAIA_IMAP_ALLOW_PLAINTEXT=0)" = refused ] \
                && [ "$(plain_setting -e MAIA_IMAP_ALLOW_PLAINTEXT=1)" = allowed ]; then
            ok "MAIA_IMAP_ALLOW_PLAINTEXT=0 refuses such a login; without it, and with 1, it is allowed"
        else
            fail "MAIA_IMAP_ALLOW_PLAINTEXT: '$(plain_setting)' without it (allowed expected), '$(plain_setting -e MAIA_IMAP_ALLOW_PLAINTEXT=0)' with 0 (refused expected), '$(plain_setting -e MAIA_IMAP_ALLOW_PLAINTEXT=1)' with 1 (allowed expected)"
        fi
        docker rm -f -v "$imap_plain" >/dev/null 2>&1 || true
        # An account made at its first login has no statistics row yet. The
        # scripts that keep the statistics make one for it, and used to warn
        # "Use of uninitialized value" on the way. An old item of the
        # account's, which expire-quarantine-cache.pl expires, has it work
        # out the statistics of every account again.
        mailbox_id=$(echo "SELECT maia_user_id FROM users WHERE email = 'mailbox@example.com';" | sql | tr -d '[:space:]')
        if cron_has 'my ($stats_user_id) = $sth2->fetchrow_array();' /var/lib/maia/scripts/expire-quarantine-cache.pl; then
            mailbox_stats() { echo "SELECT COUNT(*) FROM maia_stats WHERE user_id = ${mailbox_id:-0};" | sql | tr -d '[:space:]'; }
            stats_before=$(mailbox_stats)
            old_item=$(put_item "Maia regression old item" old@example.net 300 9 x S "${mailbox_id:-0}")
            echo "UPDATE maia_mail SET received_date = '2001-01-01 00:00:00' WHERE id = $old_item;" | sql
            expire_out=$(cron maia-cron-run expire-quarantine-cache.pl </dev/null 2>&1) || true
            stats_after=$(mailbox_stats)
            if [ "$stats_before" = 0 ] && [ "$stats_after" = 1 ] && ! grep -q -i 'uninitialized' <<<"$expire_out"; then
                ok "for an account made at its first login, expire-quarantine-cache.pl makes the statistics row, without a warning"
            else
                fail "an account made at its first login: statistics rows $stats_before -> $stats_after; $({ grep -i -m 1 'uninitialized' <<<"$expire_out"; } || echo 'no warning')"
            fi
        else
            skipped "this Maia source's expire-quarantine-cache.pl warns for an account without a statistics row"
        fi
        # The account the logins made goes again, with its statistics.
        sql <<SQL
DELETE FROM maia_stats WHERE user_id = ${mailbox_id:-0};
DELETE FROM users WHERE email = 'mailbox@example.com';
DELETE FROM maia_users WHERE user_name IN ('mailbox@example.com', 'mailbox');
SQL
    else
        fail "the Dovecot test server could not be built"
    fi

    # Logging in through an external program ($auth_method = "external"):
    # Maia runs $auth_external with the name and the password as its two
    # arguments, and lets in on status 0. Its login page took the domain off
    # the name with ereg_replace(), which PHP 7 removed, so every such login
    # failed. And it put each argument in double quotes after escapeshellcmd(),
    # which left a backslash in front of characters such as & ; ( ) in a
    # password, and split one with a pair of double quotes into more
    # arguments. The program here lets extuser in with any of three passwords,
    # given as one argument each.
    cat >"$imap_dir/web/maia-auth-test" <<'SH'
#!/bin/sh
[ "$#" -eq 2 ] && [ "$1" = extuser ] || exit 1
case "$2" in
    'ext-password' | 'pa&ss;w(or)d' | 'two" "words') exit 0 ;;
    'ext-chatty') echo 'maia-auth-test says hello'; exit 0 ;;
esac
exit 1
SH
    chmod 0755 "$imap_dir/web/maia-auth-test"
    external="\$auth_method = 'external'; \$auth_external = '/etc/maia/web/maia-auth-test';"
    if has_fix xlogin.php "preg_replace('/@.*\$/', '', \$user_name)"; then
        where=$(web_login_as extuser@example.com ext-password "$external")
        accounts=$(echo "SELECT COUNT(*) FROM users WHERE email = 'extuser' AND maia_user_id > 0;" | sql | tr -d '[:space:]')
        if grep -q 'index\.php' <<<"$where" && [ "$accounts" = 1 ]; then
            ok "a mailbox logs in through an external program, and gets an account"
        else
            fail "logging in through an external program: sent to '${where:-nowhere}', accounts: $accounts; $(docker logs "$web_auth" 2>&1 | grep -i -m 1 'fatal\|error' | cut -c 1-200)"
        fi
        where=$(web_login_as extuser@example.com wrong-password "$external")
        if ! grep -q 'index\.php' <<<"$where"; then
            ok "a wrong password is refused through the external program"
        else
            fail "a wrong password logs in through the external program"
        fi
    else
        skipped "this Maia source's login page calls ereg_replace(), gone since PHP 7, for an external login"
    fi
    if has_fix auth.php 'escapeshellarg('; then
        odd_refused=""
        for odd in 'pa&ss;w(or)d' 'two" "words'; do
            where=$(web_login_as extuser@example.com "$odd" "$external")
            grep -q 'index\.php' <<<"$where" || odd_refused="$odd_refused [$odd]"
        done
        if [ -z "$odd_refused" ]; then
            ok "passwords with & ; ( ) or a pair of double quotes reach the external program as they are"
        else
            fail "passwords the external program never got as they are:$odd_refused"
        fi
    else
        skipped "this Maia source hands the external program a password with backslashes added, or split in two"
    fi
    # The program's output: auth_external() ran it with system(), which sends
    # whatever it prints to the browser, before the login page has sent its
    # redirect. With PHP's output buffering off, the redirect is then lost and
    # a right password ends on a blank page; with it on, the output still
    # reaches whoever is at the login page. With exec() it is kept from both.
    if has_fix auth.php 'exec("$auth_external'; then
        where=$(web_login_as extuser@example.com ext-chatty "$external")
        if grep -q 'index\.php' <<<"$where" && ! grep -q -F 'maia-auth-test says hello' "$imap_dir/login-body"; then
            ok "an external program that prints something logs in, and what it prints stays out of the page"
        else
            fail "an external program that prints something: sent to '${where:-nowhere}', its output in the page: $(grep -q -F 'maia-auth-test says hello' "$imap_dir/login-body" && echo yes || echo no)"
        fi
    else
        skipped "this Maia source sends what the external program prints to the browser"
    fi
    sql <<SQL
DELETE FROM maia_stats WHERE user_id IN (SELECT maia_user_id FROM users WHERE email = 'extuser');
DELETE FROM users WHERE email = 'extuser';
DELETE FROM maia_users WHERE user_name IN ('extuser', 'extuser@example.com');
SQL
    docker rm -f -v "$imap" "$imap_plain" "$web_auth" >/dev/null 2>&1 || true
    docker run --rm -v "$imap_dir:/own" "$PYTHON_IMAGE" sh -c 'rm -rf /own/*' >/dev/null 2>&1 || true
    rmdir "$imap_dir" 2>/dev/null || true
fi

# --- rspamd asked as well, for comparison ------------------------------------------------
# maiad can ask rspamd about each message SpamAssassin has looked at, and log
# what the two made of it side by side ($rspamd_url). It is for comparison
# only: whatever rspamd answers, and whether it answers at all, a message goes
# the way SpamAssassin's score sends it.
#
# A filter of its own asks tests/rspamd-stub.py, known to it as rspamd.test,
# which answers as the Subject of each message tells it to. The filter waits
# 3 seconds for an answer. It has maiad's usual number of processes, each of
# which makes way for a new one after ten messages: the failures in a row
# are counted for all of them together.
#
# The database only gives the item's number for the log line: one run with
# MariaDB and one with PostgreSQL is enough.
case "$kind" in maia-database|postgres)
    note "regressions: rspamd asked as well, for comparison"
    # shellcheck disable=SC2016  # the setting's name, not a shell variable
    if maiad_has '$rspamd_url'; then
        rspamd_dir=$(mktemp -d)
        mkdir "$rspamd_dir/scan"
        cat >"$rspamd_dir/scan/maiad.local.conf" <<'CONF'
# The regression tests' own settings (tests/regressions.sh).
$rspamd_url = 'http://rspamd.test:11333/checkv2';
$rspamd_timeout = 3;
CONF
        chmod 0755 "$rspamd_dir" "$rspamd_dir/scan"
        chmod 0644 "$rspamd_dir/scan/maiad.local.conf"
        # start_rspamd_stub: the stand-in, and wait until it takes connections.
        start_rspamd_stub() {
            docker rm -f -v "$rspamd_stub" >/dev/null 2>&1 || true
            docker run -d --name "$rspamd_stub" --network "$net" --network-alias rspamd.test \
                -v "$root/tests/rspamd-stub.py:/rspamd-stub.py:ro" \
                "$PYTHON_IMAGE" python /rspamd-stub.py >/dev/null
            wait_until 40 docker exec "$sink" python -c \
                'import socket; socket.create_connection(("rspamd.test", 11333), 2).close()' 2>/dev/null
        }
        # rspamd_send OPTION...: a message for the administrator, handed to
        # this filter; prints send-mail.py's answer. The clean messages come
        # from a sender of their own, and the spam from another (--from):
        # SpamAssassin's sender reputation (TxRep) would otherwise pull a
        # clean message's score up to that of the spam sent before it, from
        # here or from the tests before these, and quarantine it.
        rspamd_send() {
            docker exec "$sink" python /send-mail.py --host "$scan_rspamd" --to "$admin" \
                --from rspamd-test@clean.example "$@" 2>&1 || true
        }
        echo "DELETE FROM txrep;" | sql
        # rspamd_logged PATTERN: the filter's log has a line that matches.
        # log_has CONTAINER PATTERN: the container's log has a line that
        # matches. (Read into a variable first: with pipefail, a grep -q that
        # stops at the first match can fail the pipeline while docker logs is
        # still writing.)
        log_has() { local log; log=$(docker logs "$1" 2>&1) || true; grep -q -E -- "$2" <<<"$log"; }
        rspamd_logged() { log_has "$scan_rspamd" "$1"; }
        # rspamd_failures: how many times the log says rspamd gave no answer.
        rspamd_failures() { docker logs "$scan_rspamd" 2>&1 | grep -c -F 'rspamd-compare: rspamd was asked and gave no usable answer' || true; }
        # stub_saw SUBJECT: what the stand-in noted of the request about that
        # message, if it got one.
        stub_saw() { docker logs "$rspamd_stub" 2>/dev/null | grep -F "\"subject\": \"$1\"" || true; }
        # passed_on SUBJECT ANSWER: the filter took the message and the mail
        # server received it.
        passed_on() { grep -q '^answer: 2' <<<"$2" && wait_until 10 sink_subject "$1"; }
        # sa_said: SpamAssassin's verdict on the last message, from the log,
        # for a check that failed
        sa_said() { docker logs "$scan_rspamd" 2>&1 | grep -E '\) (Passed|Blocked) |\) (SPAM|CLEAN), .*tests=' | tail -n 2 | cut -c1-300; }

        docker rm -f -v "$scan_rspamd" >/dev/null 2>&1 || true
        docker run -d --name "$scan_rspamd" --network "$net" "${scan_env[@]}" \
            -e MAIA_REINJECT_HOST=smtp.test -e MAIA_REINJECT_PORT=2525 -e MAIA_SCAN_ALLOW="$test_subnet" \
            -v "$rspamd_dir/scan:/etc/maia/scan" "$SCAN_IMAGE" >/dev/null
        if start_rspamd_stub && wait_for_scan "$scan_rspamd"; then
            if rspamd_logged 'SpamControl: rspamd at http://rspamd\.test:11333/checkv2 is asked about each message as well, for comparison only'; then
                ok "maiad says at its start that rspamd is asked as well, for comparison only"
            else
                fail "maiad does not say at its start that rspamd is asked as well"
                docker logs "$scan_rspamd" 2>&1 | grep -i -E 'rspamd|SpamControl' | tail -n 5
            fi

            # A clean message, from a client the mail server names with XFORWARD.
            subject="Maia regression rspamd clean"
            answer=$(rspamd_send --subject "$subject" --xforward "ADDR=192.0.2.7 HELO=client.example NAME=host.client.example")
            if passed_on "$subject" "$answer" \
               && wait_until 10 rspamd_logged 'rspamd-compare: mail_id=[0-9]+ sa=-?[0-9.]+ rspamd=1\.50/15\.00 action="no action" time=[0-9.]+s$' \
               && rspamd_logged 'rspamd-compare: mail_id=[0-9]+ symbols=STAND_IN_SCORE\(1\.60\),MIME_GOOD\(-0\.10\)$'; then
                ok "a clean message is delivered, and the log has rspamd's score, action and symbols beside SpamAssassin's score"
            else
                fail "a clean message with rspamd asked as well: ${answer:-no answer}"
                docker logs "$scan_rspamd" 2>&1 | grep -F 'rspamd' | tail -n 5
            fi
            seen=$(stub_saw "$subject")
            if grep -q -F '"path": "/checkv2"' <<<"$seen" && grep -q -F '"ip": "192.0.2.7"' <<<"$seen" \
               && grep -q -F '"helo": "client.example"' <<<"$seen" && grep -q -F '"hostname": "host.client.example"' <<<"$seen" \
               && grep -q -F '"from": "rspamd-test@clean.example"' <<<"$seen" && grep -q -F "\"rcpt\": [\"$admin\"]" <<<"$seen"; then
                ok "rspamd is told the client's address, HELO name and host name, the sender and the recipient"
            else
                fail "what rspamd was told about the SMTP session: ${seen:-nothing}"
            fi
            # maiad puts three lines of its own in front of the message for
            # SpamAssassin; they are not the message's, and rspamd gets none.
            if grep -q -F '"header_names": ["From", "To", "Subject",' <<<"$seen" \
               && ! grep -q -E 'X-Envelope-To|X-Maia-AV-Status|Return-Path' <<<"$seen"; then
                ok "rspamd is sent the message as it came, without the lines maiad adds for SpamAssassin"
            else
                fail "the message rspamd was sent: ${seen:-nothing}"
            fi

            # rspamd would reject; SpamAssassin finds nothing: delivered.
            subject="Maia regression rspamd clean score=20"
            answer=$(rspamd_send --subject "$subject")
            if passed_on "$subject" "$answer" \
               && wait_until 10 rspamd_logged 'rspamd-compare: mail_id=[0-9]+ sa=-?[0-9.]+ rspamd=20\.00/15\.00 action="reject"'; then
                ok "a clean message that rspamd would reject is delivered all the same"
            else
                fail "a clean message that rspamd would reject: ${answer:-no answer}"
                sa_said
            fi

            # SpamAssassin's spam; rspamd finds nothing: quarantined. The
            # log line names the quarantine item.
            subject="Maia regression rspamd spam score=-2.5"
            answer=$(rspamd_send --kind spam --from rspamd-spam@spam.example --subject "$subject")
            spam_id=$(echo "SELECT id FROM maia_mail WHERE subject = '$subject';" | sql | tr -d '[:space:]')
            scan_spam_id=$spam_id   # spam_id is used again below; the report test needs this one
            if grep -q '^answer: 2' <<<"$answer" && [ "$(quarantined "$subject" "'S'")" = 1 ] && ! sink_subject "$subject" \
               && wait_until 10 rspamd_logged "rspamd-compare: mail_id=$spam_id sa=[0-9]{3,}[0-9.]* rspamd=-2\\.50/15\\.00 action=\"no action\""; then
                ok "spam that rspamd finds nothing wrong with is quarantined all the same, and the log line has the item's number"
            else
                fail "spam that rspamd finds nothing wrong with: ${answer:-no answer}, item ${spam_id:-none}"
                docker logs "$scan_rspamd" 2>&1 | grep -F 'rspamd-compare' | tail -n 3
            fi
            # SpamAssassin's own rules for that item are logged with their
            # scores, beside the symbols rspamd gave.
            if rspamd_logged "rspamd-compare: mail_id=$scan_spam_id sa-tests=([A-Za-z0-9_]+=-?[0-9.]+,)*GTUBE=1000(\\.0+)?(,[A-Za-z0-9_]+=-?[0-9.]+)*\$" \
               && rspamd_logged "rspamd-compare: mail_id=$scan_spam_id symbols=.*STAND_IN_SCORE\\(-2\\.40\\)"; then
                ok "the log has SpamAssassin's rules for the item with their scores, beside rspamd's symbols"
            else
                fail "no line with SpamAssassin's rules and scores for item ${scan_spam_id:-none}"
                docker logs "$scan_rspamd" 2>&1 | grep -E 'rspamd-compare: mail_id=[0-9,]+ (sa-tests|symbols)=' | tail -n 4 | cut -c1-400 || true
            fi
            # That spam came from the test mail server's address, as the
            # clean messages below do, and TxRep keeps a reputation for the
            # address as well: forgotten, or it pulls their scores up.
            echo "DELETE FROM txrep;" | sql

            # Nobody there. (What the log gives as the reason depends on how
            # the name, now unknown, fails to resolve.)
            docker rm -f -v "$rspamd_stub" >/dev/null 2>&1 || true
            before=$(rspamd_failures)
            subject="Maia regression rspamd nobody there"
            answer=$(rspamd_send --subject "$subject")
            rspamd_one_more() { [ "$(rspamd_failures)" = $((before + 1)) ]; }
            if passed_on "$subject" "$answer" && wait_until 10 rspamd_one_more; then
                ok "with no rspamd there, the message is delivered and the log says that rspamd gave no answer"
            else
                fail "with no rspamd there: ${answer:-no answer}"
                docker logs "$scan_rspamd" 2>&1 | grep -F 'rspamd-compare' | tail -n 3
            fi

            if start_rspamd_stub; then
                # An HTTP error, and then an answer again: the count of
                # failures in a row starts over.
                before=$(rspamd_failures)
                subject="Maia regression rspamd status=500"
                answer=$(rspamd_send --subject "$subject")
                if passed_on "$subject" "$answer" && wait_until 10 rspamd_logged 'gave no usable answer: HTTP status 500' \
                   && rspamd_one_more; then
                    ok "when rspamd answers with an HTTP error, the message is delivered and the log has the status"
                else
                    fail "when rspamd answers with an HTTP error: ${answer:-no answer}"
                    sa_said
                fi
                subject="Maia regression rspamd answers again score=7.25"
                answer=$(rspamd_send --subject "$subject")
                if passed_on "$subject" "$answer" \
                   && wait_until 10 rspamd_logged 'rspamd-compare: mail_id=[0-9]+ sa=-?[0-9.]+ rspamd=7\.25/15\.00 action="add header"'; then
                    ok "after failures, rspamd's next answer is logged as before"
                else
                    fail "rspamd's answer after failures: ${answer:-no answer}"
                    sa_said
                fi

                # Three failures in a row: no JSON, no score, no answer in time.
                subject="Maia regression rspamd garbage"
                answer=$(rspamd_send --subject "$subject")
                if passed_on "$subject" "$answer" && wait_until 10 rspamd_logged 'gave no usable answer: its answer is not a JSON object$'; then
                    ok "when rspamd's answer is not JSON, the message is delivered and the log says so"
                else
                    fail "when rspamd's answer is not JSON: ${answer:-no answer}"
                    sa_said
                fi
                subject="Maia regression rspamd no-score"
                answer=$(rspamd_send --subject "$subject")
                if passed_on "$subject" "$answer" && wait_until 10 rspamd_logged 'gave no usable answer: its answer holds no score$'; then
                    ok "when rspamd's answer holds no score, the message is delivered and the log says so"
                else
                    fail "when rspamd's answer holds no score: ${answer:-no answer}"
                    sa_said
                fi
                subject="Maia regression rspamd sleep=12"
                started=$(date +%s)
                answer=$(rspamd_send --subject "$subject")
                took=$(( $(date +%s) - started ))
                if passed_on "$subject" "$answer" && [ "$took" -lt 10 ] \
                   && wait_until 10 rspamd_logged 'gave no usable answer: no answer within 3 s; that is 3 in a row, it is not asked again for 60 s$'; then
                    ok "an rspamd that takes too long is waited for 3 seconds, not longer (${took}s), and the message is delivered"
                else
                    fail "an rspamd that takes too long: after ${took}s, ${answer:-no answer}"
                    docker logs "$scan_rspamd" 2>&1 | grep -F 'rspamd-compare' | tail -n 3
                fi

                # After three failures in a row rspamd is left alone for a minute.
                before=$(rspamd_failures)
                subject="Maia regression rspamd left alone"
                answer=$(rspamd_send --subject "$subject")
                if passed_on "$subject" "$answer" && [ -z "$(stub_saw "$subject")" ] && [ "$(rspamd_failures)" = "$before" ]; then
                    ok "after three failures in a row the next message is delivered without rspamd being asked"
                else
                    fail "after three failures in a row: ${answer:-no answer}; rspamd was asked: $(stub_saw "$subject" | cut -c1-80)"
                fi
            else
                fail "the stand-in for rspamd did not come back"
            fi

            # process-quarantine.pl teaches rspamd what users confirmed
            # ($rspamd_controller_url), through the stand-in's controller
            # port, with a password, and an autolearn threshold that has
            # SpamAssassin learn an unconfirmed spam by its score: one so
            # high that only the item made for it reaches it, so that the
            # suspected spam of the tests before stays where it is.
            # shellcheck disable=SC2016  # the setting's name
            if cron_has '$rspamd_controller_url' /var/lib/maia/scripts/process-quarantine.pl; then
                mkdir "$rspamd_dir/cron"
                cat >"$rspamd_dir/cron/maia.local.conf" <<'CONF'
# The regression tests' own settings (tests/regressions.sh).
$rspamd_controller_url = 'http://rspamd.test:11334';
$rspamd_password = 'maia-test-rspamd';
$rspamd_timeout = 3;
$autolearn_spam_threshold = 5000;
CONF
                chmod 0755 "$rspamd_dir/cron"
                chmod 0644 "$rspamd_dir/cron/maia.local.conf"
                # rspamd_item SUBJECT SCORE TYPE: an item for the administrator
                # (TYPE C confirmed spam, G confirmed non-spam, S suspected
                # spam); prints its id.
                rspamd_item() {
                    put_item "$1" rspamd-learn@example.org 400 "$2" "From: rspamd-learn@example.org
To: $admin
Subject: $1
Message-ID: <$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '-')@example.org>

Juniper ledger trellis pewter $1 quarterly lantern orchard." "$3" "$admin_id"
                }
                # pq_rspamd [OPTION...]: process-quarantine.pl with these
                # settings; prints its log.
                pq_rspamd() {
                    cron_extra=(-e MAIA_PQ_LOG_LEVEL=info -v "$rspamd_dir/cron:/etc/maia/cron")
                    cron maia-cron-run process-quarantine.pl --learn "$@" </dev/null 2>&1 || true
                    cron_extra=()
                }
                # what is in the quarantine already is learned first, without rspamd
                cron maia-cron-run process-quarantine.pl --learn </dev/null >/dev/null 2>&1 || true
                if start_rspamd_stub; then
                    spam_id=$(rspamd_item "Maia regression learn spam" 12 C)
                    ham_id=$(rspamd_item "Maia regression learn ham" -1 G)
                    # confirmed as non-spam by the second account, as spam by the administrator
                    both_id=$(put_item "Maia regression learn both" rspamd-learn@example.org 400 5 \
                        "From: rspamd-learn@example.org
Subject: Maia regression learn both
Message-ID: <regress-learn-both@example.org>

Juniper ledger trellis pewter both ways quarterly lantern orchard." G "$other_id")
                    echo "INSERT INTO maia_mail_recipients (mail_id, recipient_id, type, token)
                          VALUES ($both_id, $admin_id, 'C', '$(printf 'regressionboth%025d%025d' "$both_id" "$admin_id")');" | sql
                    already_id=$(rspamd_item "Maia regression learn already" 9 C)
                    auto_id=$(rspamd_item "Maia regression learn by score" 6000 S)
                    pq_out=$(pq_rspamd)
                    pq_logs=$pq_out
                    learned=$(docker logs "$rspamd_stub" 2>/dev/null | grep -F '"path": "/learn' || true)
                    # requests SUBJECT PATH: how many of that kind came for the item
                    requests() { grep -F "\"subject\": \"$1\"" <<<"$learned" | grep -c -F "\"path\": \"$2\"" || true; }
                    if grep -q 'rspamd at http://rspamd\.test:11334 is taught the items users confirm' <<<"$pq_out" \
                       && grep -q "rspamd-learn: mail_id=$spam_id spam: learned\$" <<<"$pq_out" \
                       && grep -q "rspamd-learn: mail_id=$ham_id ham: learned\$" <<<"$pq_out" \
                       && [ "$(requests "Maia regression learn spam" /learnspam)" = 1 ] \
                       && [ "$(requests "Maia regression learn ham" /learnham)" = 1 ]; then
                        ok "process-quarantine.pl teaches rspamd a confirmed spam and a confirmed non-spam, and logs each"
                    else
                        fail "process-quarantine.pl teaching rspamd the confirmations:"
                        { grep -E 'rspamd|WARN' <<<"$pq_out" | tail -n 8; } || true
                    fi
                    if [ -n "$learned" ] && ! grep -v -q -F '"password": "maia-test-rspamd"' <<<"$learned" \
                       && ! grep -q -F 'maia-test-rspamd' <<<"$pq_out"; then
                        ok "every request to rspamd's controller has the password, and the log does not"
                    else
                        fail "the password in the requests to rspamd's controller: $(grep -o '"password": [^,]*' <<<"$learned" | sort | uniq -c | tr '\n' ' ')"
                    fi
                    if [ "$(grep -c "rspamd-learn: mail_id=$both_id " <<<"$pq_out")" = 1 ] \
                       && grep -q "rspamd-learn: mail_id=$both_id spam: learned\$" <<<"$pq_out" \
                       && [ "$(requests "Maia regression learn both" /learnspam)" = 1 ] \
                       && [ "$(requests "Maia regression learn both" /learnham)" = 0 ]; then
                        ok "an item one account confirms as non-spam and another as spam is taught once, as spam"
                    else
                        fail "an item confirmed both ways: $(grep "rspamd-learn: mail_id=$both_id " <<<"$pq_out" | tr '\n' ' ')"
                    fi
                    if grep -q "rspamd-learn: mail_id=$already_id spam: learned already\$" <<<"$pq_out"; then
                        ok "a message rspamd had learned already is logged as such"
                    else
                        fail "a message rspamd had learned already: $(grep "mail_id=$already_id " <<<"$pq_out")"
                    fi
                    if [ "$(requests "Maia regression learn by score" /learnspam)" = 0 ] \
                       && ! grep -q "rspamd-learn: mail_id=$auto_id " <<<"$pq_out"; then
                        ok "an unconfirmed spam that SpamAssassin learns by its score is not taught to rspamd"
                    else
                        fail "an unconfirmed spam learned by its score went to rspamd"
                    fi
                    if grep -q 'rspamd: 2 learned as spam, 1 learned as ham, 1 learned already, 0 not learned' <<<"$pq_out"; then
                        ok "the run's summary counts what rspamd learned"
                    else
                        fail "the run's summary of rspamd: $(grep 'rspamd: ' <<<"$pq_out" || echo none)"
                    fi

                    # rspamd away: one worker, four confirmed spams. The
                    # items are dealt with and deleted all the same.
                    docker rm -f -v "$rspamd_stub" >/dev/null 2>&1 || true
                    down_ids=""
                    for n in 1 2 3 4; do
                        down_ids="$down_ids $(rspamd_item "Maia regression learn away $n" 12 C)"
                    done
                    pq_out=$(pq_rspamd --workers=1)
                    pq_logs+=$'\n'"$pq_out"
                    left=$(echo "SELECT COUNT(*) FROM maia_mail WHERE subject LIKE 'Maia regression learn away %';" | sql | tr -d '[:space:]')
                    not_learned=$(grep -c -E 'rspamd-learn: mail_id=[0-9]+ spam: not learned: ' <<<"$pq_out" || true)
                    if [ "$left" = 0 ] && [ "$not_learned" = 4 ] \
                       && grep -q 'rspamd-learn: 3 failures in a row, rspamd is not asked again by this worker in this run' <<<"$pq_out" \
                       && grep -q 'spam: not learned: rspamd is not asked again in this run, after 3 failures in a row$' <<<"$pq_out" \
                       && grep -q 'rspamd: 0 learned as spam, 0 learned as ham, 0 learned already, 4 not learned' <<<"$pq_out"; then
                        ok "with rspamd away, the confirmed items are learned by SpamAssassin and deleted, and rspamd is left alone after three failures"
                    else
                        fail "with rspamd away: $left of the items left, $not_learned logged as not learned (items$down_ids)"
                        { grep -E 'rspamd' <<<"$pq_out" | tail -n 6; } || true
                    fi

                    # rspamd-compare-report.pl sums up the lines of all the
                    # above: from this filter's log, four answers (the clean
                    # message, two that only rspamd counts as spam, and the
                    # spam it found nothing wrong with) and five failures,
                    # three of them in a row; from process-quarantine.pl's,
                    # nine confirmed items. The spam is one of them: confirmed
                    # now, and logged as not learned, rspamd being still away.
                    # SpamAssassin's level lies between the clean messages'
                    # scores and the spam's.
                    if cron_has 'rspamd-learn' /var/lib/maia/scripts/rspamd-compare-report.pl; then
                        echo "UPDATE maia_mail_recipients SET type = 'C' WHERE mail_id = $scan_spam_id;" | sql
                        pq_out=$(pq_rspamd)
                        pq_logs+=$'\n'"$pq_out"
                        report_in=$(docker logs "$scan_rspamd" 2>&1; printf '%s\n' "$pq_logs")
                        report_status=0
                        report=$(cron /var/lib/maia/scripts/rspamd-compare-report.pl --sa-level 100 \
                                     <<<"$report_in" 2>/dev/null) || report_status=$?
                        # report_has PATTERN: the report has a line that matches.
                        report_has() { grep -q -E -- "$1" <<<"$report"; }
                        if [ "$report_status" = 0 ] \
                           && report_has '^  SpamAssassin: spam +0 +1$' \
                           && report_has '^  SpamAssassin: not spam +2 +1$' \
                           && report_has '^  The two agree on 1 of 4 items \(25\.0%\)\.$' \
                           && report_has '^  no action +2 ' && report_has '^  add header +1 ' \
                           && report_has '^  reject +1 '; then
                            ok "rspamd-compare-report.pl counts from maiad's log where SpamAssassin and rspamd agreed, and rspamd's actions"
                        else
                            fail "rspamd-compare-report.pl on maiad's log (it ended with $report_status):"
                            sed -n '1,30p' <<<"$report"
                        fi
                        if report_has '^  confirmed spam +1 +1 \(100\.0%\) +0 +\(0\.0%\)$' \
                           && report_has '^  only SpamAssassin right +1$' \
                           && report_has "^    mail_id $scan_spam_id +SpamAssassin +[0-9.]+ +rspamd +-2\\.50 no action +confirmed spam\$" \
                           && report_has '^  8 confirmed items have no rspamd-compare line' \
                           && report_has '^  as spam +2$' && report_has '^  as not spam +1$' \
                           && report_has '^  learned already +1$' && report_has '^  not learned +5$'; then
                            ok "it joins process-quarantine.pl's rspamd-learn lines to them: who was right about a confirmed item, and what rspamd was taught"
                        else
                            fail "rspamd-compare-report.pl on what users confirmed (the spam is item ${scan_spam_id:-none}):"
                            sed -n '/^Items users confirmed/,/^rspamd.s answers/p' <<<"$report"
                            sed -n '/^Disagreements/,$p' <<<"$report" | head -n 12
                        fi
                        if report_has '^rspamd gave no usable answer 5 times$' \
                           && report_has 'made maiad leave it alone for a while once;$' \
                           && report_has '^  spam for rspamd only \(2 items\):$' \
                           && report_has '^    STAND_IN_SCORE +2$'; then
                            ok "it counts the times rspamd gave no answer, and the symbols rspamd gave where the two disagreed"
                        else
                            fail "rspamd-compare-report.pl on rspamd's failures and symbols:"
                            sed -n '/^rspamd gave no usable answer/,$p' <<<"$report" | head -n 20
                        fi
                        empty_status=0
                        empty=$(cron /var/lib/maia/scripts/rspamd-compare-report.pl </dev/null 2>/dev/null) || empty_status=$?
                        # shellcheck disable=SC2016  # the setting's name
                        if [ "$empty_status" = 1 ] \
                           && grep -q -F 'No rspamd-compare or rspamd-learn lines in standard input' <<<"$empty" \
                           && grep -q -F '$rspamd_url is set in maiad.conf' <<<"$empty"; then
                            ok "given a log without such lines, it says what writes them, and ends with 1"
                        else
                            fail "rspamd-compare-report.pl on a log without such lines (it ended with $empty_status): $empty"
                        fi

                        # A score made of both, from the rule-by-rule lines.
                        # The confirmed spam is SpamAssassin's by GTUBE alone:
                        # with every rule counted all three ways have it,
                        # with GTUBE left out none does. And of rspamd's
                        # answers above, one or two alone lift a clean
                        # message over a level of 5, but not once the
                        # stand-in's symbol is left out.
                        if cron_has 'leave-out' /var/lib/maia/scripts/rspamd-compare-report.pl; then
                            both=$(cron /var/lib/maia/scripts/rspamd-compare-report.pl --sa-level 100 --leave-out sa:GTUBE \
                                       <<<"$report_in" 2>&1) || true
                            lift=$(cron /var/lib/maia/scripts/rspamd-compare-report.pl --sa-level 5 --rspamd-factor 1 \
                                       <<<"$report_in" 2>&1) || true
                            flat=$(cron /var/lib/maia/scripts/rspamd-compare-report.pl --sa-level 5 --rspamd-factor 1 \
                                       --leave-out rspamd:STAND_IN_SCORE <<<"$report_in" 2>&1) || true
                            if grep -q -E '^Worked out for [0-9]+ items with both engines. rules in the log, 1 of them$' <<<"$both" \
                               && grep -q -E '^  SpamAssassin alone +0 / 0$' <<<"$both" \
                               && grep -q -E '^  rspamd alone +1 / 0$' <<<"$both" \
                               && grep -q -E '^  none +0 / 0 +0 / 0 +0 / 0$' <<<"$both" \
                               && grep -q -E '^  sa:GTUBE +1 / 0 +1 / 0 +1 / 0$' <<<"$both"; then
                                ok "rspamd-compare-report.pl works out a score made of both for a confirmed item, and what leaving a SpamAssassin rule out does to it"
                            else
                                fail "rspamd-compare-report.pl, a score made of both:"
                                sed -n '/^A score made of both/,$p' <<<"$both" | head -n 24
                            fi
                            if grep -q -E '^  sum +[12] more counted as spam, 0 fewer$' <<<"$lift" \
                               && grep -q -F '(left out: rspamd:STAND_IN_SCORE):' <<<"$flat" \
                               && grep -q -E '^  sum +0 more counted as spam, 0 fewer$' <<<"$flat"; then
                                ok "on all items it counts what rspamd's score adds, and nothing once the symbol behind it is left out"
                            else
                                fail "rspamd-compare-report.pl, a score made of both on all items:"
                                sed -n '/^On all/,$p' <<<"$lift" | head -n 5
                                sed -n '/^On all/,$p' <<<"$flat" | head -n 5
                            fi
                        else
                            skipped "this Maia source's rspamd-compare-report.pl has no score made of both"
                        fi
                    else
                        skipped "this Maia source has no rspamd-compare-report.pl"
                    fi
                else
                    fail "the stand-in for rspamd did not come back for process-quarantine.pl"
                fi
            else
                skipped "this Maia source's process-quarantine.pl cannot teach rspamd"
            fi

            # None of it may count as trouble with a message.
            if log_has "$scan_rspamd" 'TROUBLE'; then
                fail "maiad reported trouble with a message while rspamd was asked as well"
                docker logs "$scan_rspamd" 2>&1 | grep -F 'TROUBLE' | tail -n 3
            else
                ok "none of this is trouble with a message, as far as maiad's log goes"
            fi
        else
            fail "the filter that asks rspamd as well, or the stand-in for rspamd, did not come up"
            docker logs "$scan_rspamd" 2>&1 | tail -n 15
            docker logs "$rspamd_stub" 2>&1 | tail -n 5
        fi
        docker rm -f -v "$scan_rspamd" "$rspamd_stub" >/dev/null 2>&1 || true
        # What TxRep noted of these senders is forgotten again, as above.
        echo "DELETE FROM txrep;" | sql
        docker run --rm -v "$rspamd_dir:/own" "$PYTHON_IMAGE" sh -c 'rm -rf /own/*' >/dev/null 2>&1 || true
        rmdir "$rspamd_dir" 2>/dev/null || true
    else
        skipped "this Maia source's maiad cannot ask rspamd as well"
    fi
    ;;
esac

# --- maia-rspamd and maia-valkey (compose.rspamd.yaml) ----------------------------------
# The two containers compose.rspamd.yaml adds, with a real rspamd: maia-scan
# given MAIA_RSPAMD_URL asks it, maia-cron given MAIA_RSPAMD_CONTROLLER_URL and
# MAIA_RSPAMD_PASSWORD teaches it, and what it learned is still there once
# Valkey has been stopped and started again. The images are built here when
# this run has none (RSPAMD_IMAGE, VALKEY_IMAGE). Linux images only, for now:
# on FreeBSD the log says so.
#
# Once, with the database in the project's own container.
# shellcheck disable=SC2016  # the settings' names
if [ "$kind" = maia-database ]; then
    note "regressions: maia-rspamd and maia-valkey"
    if [ "$MAIA_OS" = FreeBSD ]; then
        echo "     maia-rspamd and maia-valkey are Linux images for now; not tested on FreeBSD"
    elif ! maiad_has '$rspamd_url' \
         || ! cron_has '$rspamd_controller_url' /var/lib/maia/scripts/process-quarantine.pl; then
        skipped "this Maia source can neither ask rspamd nor teach it"
    else
        real_ok=1
        for pair in "maia-rspamd $RSPAMD_IMAGE" "maia-valkey $VALKEY_IMAGE"; do
            target=${pair%% *} image=${pair#* }
            docker image inspect "$image" >/dev/null 2>&1 && continue
            build_log=$(mktemp)
            if docker build --progress=plain --target "$target" -t "$image" "$root" >"$build_log" 2>&1; then
                echo "     built $image"
            else
                fail "$image could not be built"
                tail -n 25 "$build_log"
                real_ok=0
            fi
            rm -f "$build_log"
        done
        # the fingerprint of rspamd's package signing key the image was built
        # with, as the Dockerfile can pin it (RSPAMD_KEY_FINGERPRINT)
        if [ "$real_ok" = 1 ]; then
            echo "     rspamd's package signing key: $(docker run --rm --entrypoint cat "$RSPAMD_IMAGE" \
                /usr/share/maia/rspamd-key.fingerprint 2>/dev/null | tr '\n' ' ')"
        fi
        healthy() { [ "$(docker inspect -f '{{.State.Health.Status}}' "$1" 2>/dev/null)" = healthy ]; }
        start_valkey() {
            docker run -d --name "$valkey_real" --network "$net" --network-alias valkey.test \
                -v "$valkey_volume:/var/lib/valkey" "$VALKEY_IMAGE" >/dev/null
        }
        # learns spam|ham: how many messages rspamd's Bayes has learned as that
        learns() { docker exec "$valkey_real" valkey-cli hget RS "learns_$1" 2>/dev/null | tr -cd '0-9-'; }
        real_password=maia-test-rspamd-real
        if [ "$real_ok" = 1 ]; then
            docker rm -f -v "$valkey_real" "$rspamd_real" >/dev/null 2>&1 || true
            docker volume rm "$valkey_volume" >/dev/null 2>&1 || true
            start_valkey
            docker run -d --name "$rspamd_real" --network "$net" --network-alias rspamd.test \
                -e MAIA_RSPAMD_PASSWORD="$real_password" -e MAIA_VALKEY_HOST=valkey.test \
                "$RSPAMD_IMAGE" >/dev/null
            if wait_until 90 healthy "$valkey_real" && wait_until 240 healthy "$rspamd_real"; then
                ok "maia-valkey and maia-rspamd start and report healthy"
            else
                fail "maia-valkey or maia-rspamd did not become healthy"
                docker logs "$valkey_real" 2>&1 | tail -n 8
                docker logs "$rspamd_real" 2>&1 | tail -n 15
                real_ok=0
            fi
        fi
        if [ "$real_ok" = 1 ]; then
            rspamd_log=$(docker logs "$rspamd_real" 2>&1)
            if grep -q 'maia-rspamd: rspamd for comparison only: Valkey at valkey.test:6379, autolearn true' <<<"$rspamd_log" \
               && ! grep -q -F "$real_password" <<<"$rspamd_log" \
               && docker exec "$rspamd_real" grep -q '^password = "\$2\$' /etc/rspamd/local.d/worker-controller.inc; then
                ok "maia-rspamd says what it uses, and keeps only a hash of the controller's password"
            else
                fail "maia-rspamd's start: $(grep 'maia-rspamd:' <<<"$rspamd_log" | tail -n 3 | tr '\n' ' ')"
            fi

            # maia-scan, told MAIA_RSPAMD_URL
            docker rm -f -v "$scan_rspamd" >/dev/null 2>&1 || true
            docker run -d --name "$scan_rspamd" --network "$net" "${scan_env[@]}" \
                -e MAIA_REINJECT_HOST=smtp.test -e MAIA_REINJECT_PORT=2525 -e MAIA_SCAN_ALLOW="$test_subnet" \
                -e MAIA_RSPAMD_URL=http://rspamd.test:11333/checkv2 "$SCAN_IMAGE" >/dev/null
            if wait_for_scan "$scan_rspamd"; then
                subject="Maia regression real rspamd"
                answer=$(docker exec "$sink" python /send-mail.py --host "$scan_rspamd" --to "$admin" \
                    --from rspamd-test@clean.example --subject "$subject" \
                    --xforward "ADDR=192.0.2.7 HELO=client.example NAME=host.client.example" 2>&1 || true)
                real_line() { log_has "$scan_rspamd" 'rspamd-compare: mail_id=[0-9]+ sa=-?[0-9.]+ rspamd=-?[0-9.]+/15\.00 action="[a-z ]+" time=[0-9.]+s$'; }
                if grep -q '^answer: 2' <<<"$answer" && wait_until 20 real_line \
                   && log_has "$scan_rspamd" 'rspamd-compare: mail_id=[0-9]+ symbols=[A-Z]' \
                   && log_has "$scan_rspamd" 'rspamd-compare: mail_id=[0-9]+ sa-tests=[A-Za-z0-9_]+=-?[0-9.]+'; then
                    ok "maia-scan, given MAIA_RSPAMD_URL, has rspamd's real score and symbols in its log beside SpamAssassin's score and rules"
                else
                    fail "maia-scan with MAIA_RSPAMD_URL: ${answer:-no answer}"
                    docker logs "$scan_rspamd" 2>&1 | grep -E 'rspamd|SpamControl' | tail -n 4
                fi
                if wait_until 10 log_has "$rspamd_real" 'ip: 192\.0\.2\.7'; then
                    ok "rspamd logs the message to the container log, with the client's address maiad passed on"
                else
                    fail "rspamd's log has no line for the message from 192.0.2.7"
                    docker logs "$rspamd_real" 2>&1 | tail -n 5 | cut -c1-200
                fi
            else
                fail "maia-scan with MAIA_RSPAMD_URL did not come up"
                docker logs "$scan_rspamd" 2>&1 | tail -n 10
            fi
            docker rm -f -v "$scan_rspamd" >/dev/null 2>&1 || true

            # maia-cron, told MAIA_RSPAMD_CONTROLLER_URL and MAIA_RSPAMD_PASSWORD
            cron maia-cron-run process-quarantine.pl --learn </dev/null >/dev/null 2>&1 || true
            real_text() {
                printf '%s\n' "From: rspamd-real@example.org" "To: $admin" "Subject: $1" \
                    "Message-ID: <$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '-')@example.org>" "" \
                    "$2 harbour lantern orchard marigold cutlery quarterly velvet kettle ribbon" \
                    "saddle meadow pewter thimble lagoon walnut tapestry brook juniper ledger" \
                    "trellis seedling greenhouse perennial compost brochure petunia mulch."
            }
            spam_before=$(learns spam) ham_before=$(learns ham)
            spam_id=$(put_item "Maia regression real learn spam" rspamd-real@example.org 600 12 \
                "$(real_text "Maia regression real learn spam" "Discount pharmacy winnings")" C "$admin_id")
            ham_id=$(put_item "Maia regression real learn ham" rspamd-real@example.org 600 -1 \
                "$(real_text "Maia regression real learn ham" "Minutes of the garden club")" G "$admin_id")
            cron_extra=(-e MAIA_RSPAMD_CONTROLLER_URL=http://rspamd.test:11334 -e MAIA_RSPAMD_PASSWORD="$real_password"
                        -e MAIA_PQ_LOG_LEVEL=info)
            pq_out=$(cron maia-cron-run process-quarantine.pl --learn </dev/null 2>&1) || true
            cron_extra=()
            spam_after=$(learns spam) ham_after=$(learns ham)
            if grep -q "rspamd-learn: mail_id=$spam_id spam: learned\$" <<<"$pq_out" \
               && grep -q "rspamd-learn: mail_id=$ham_id ham: learned\$" <<<"$pq_out" \
               && [ "${spam_after:-0}" -gt "${spam_before:-0}" ] && [ "${ham_after:-0}" -gt "${ham_before:-0}" ]; then
                ok "maia-cron, given MAIA_RSPAMD_CONTROLLER_URL and the password, teaches rspamd a confirmed spam and non-spam (spam ${spam_before:-0} -> $spam_after, ham ${ham_before:-0} -> $ham_after)"
            else
                fail "maia-cron teaching rspamd: spam ${spam_before:-none} -> ${spam_after:-none}, ham ${ham_before:-none} -> ${ham_after:-none}"
                { grep -E 'rspamd|WARN' <<<"$pq_out" | tail -n 5; } || true
                docker exec "$valkey_real" valkey-cli --scan --count 100 2>/dev/null | head -n 5 | sed 's/^/     key: /'
            fi
            if grep -q -F "$real_password" <<<"$pq_out"; then
                fail "process-quarantine.pl's log has rspamd's password in it"
            fi

            # Valkey stopped and started again, on the same volume
            docker stop -t 30 "$valkey_real" >/dev/null 2>&1 || true
            docker rm -f "$valkey_real" >/dev/null 2>&1 || true
            start_valkey
            if wait_until 90 healthy "$valkey_real" && [ -n "$spam_after" ] \
               && [ "$(learns spam)" = "$spam_after" ] && [ "$(learns ham)" = "$ham_after" ]; then
                ok "what rspamd learned is still in Valkey after it is stopped and started again"
            else
                fail "after Valkey started again: spam $(learns spam) (was ${spam_after:-none}), ham $(learns ham) (was ${ham_after:-none})"
                docker logs "$valkey_real" 2>&1 | tail -n 5
            fi
        fi
        docker rm -f -v "$valkey_real" "$rspamd_real" >/dev/null 2>&1 || true
        docker volume rm "$valkey_volume" >/dev/null 2>&1 || true
    fi
fi
