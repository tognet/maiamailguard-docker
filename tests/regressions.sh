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
regression_filter=$scan
send_made() {
    docker exec "$sink" sh -c 'kind=$1 subject=$2 to=$3 host=$4; shift 4
                               python /make-mail.py --kind "$kind" --subject "$subject" --to "$to" "$@" >/tmp/regression.eml \
                               && python /send-mail.py --host "$host" --to "$to" --raw /tmp/regression.eml' \
        sh "$1" "$2" "$admin" "$regression_filter" "${@:3}" 2>&1 || true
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
# No 7-Zip: the image's 7-Zip would take ZIP, ARJ, tar and cpio archives
# over from the decoders these tests are about.
$sevenzip = undef;
CONF
    chmod 0755 "$reg_dir" "$reg_dir/scan"
    chmod 0644 "$reg_dir/scan/maiad.local.conf"
    docker rm -f -v "$scan_reg" >/dev/null 2>&1 || true
    docker run -d --name "$scan_reg" --network "$net" "${scan_env[@]}" \
        -e MAIA_REINJECT_HOST=smtp.test -e MAIA_REINJECT_PORT=2525 -e MAIA_SCAN_ALLOW="$test_subnet" \
        -v "$reg_dir/scan:/etc/maia/scan" -v "$root/tests/regression-filter:/opt/maia-test:ro" \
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
            hanging=$(docker exec "$scan_reg" sh -c 'for p in /proc/[0-9]*; do tr "\0" " " <"$p/cmdline" 2>/dev/null; echo; done' | grep -c '^sleep 600' || true)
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
        regression_filter=$scan
    else
        fail "the filter with the regression tests' settings did not come up"
        docker logs "$scan_reg" 2>&1 | tail -n 15
    fi
    docker rm -f -v "$scan_reg" >/dev/null 2>&1 || true
    rm -rf "$reg_dir"
fi
