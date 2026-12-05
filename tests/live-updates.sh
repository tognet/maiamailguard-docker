#!/usr/bin/env bash
# tests/live-updates.sh
#
# Starts the standard compose.yaml with all five containers, the way a new
# installation starts: freshclam downloads ClamAV's real signatures and
# sa-update fetches SpamAssassin's current rules. Then sends the EICAR test
# file to the mail server's port 25 and expects to find it in the virus
# quarantine.
#
# Needs the Internet, a few hundred megabytes of download and several minutes,
# and depends on other people's servers, so it is not part of the normal build.
# In GitHub: Actions, "build", "Run workflow".
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
export MAIA_WEB_IMAGE=${WEB_IMAGE:-maia-web:ci}
export MAIA_CRON_IMAGE=${CRON_IMAGE:-maia-cron:ci}
export MAIA_SCAN_IMAGE=${SCAN_IMAGE:-maia-scan:ci}
export MAIA_DATABASE_IMAGE=${DATABASE_IMAGE:-maia-database:ci}
export MAIA_MX_IMAGE=${MX_IMAGE:-maia-mx:ci}

cd "$root"
cp .env.example .env
# A temporary folder in place of /opt/maia.
maia_dir=$(mktemp -d)
chmod 0755 "$maia_dir"
{
    # Port 25 of the test machine is left alone.
    echo "MAIA_MX_LISTEN=127.0.0.1:2025"
    echo "MAIA_DIR=$maia_dir"
    # There is no final mail server here to ask about recipients.
    echo "MAIA_MX_VERIFY_RECIPIENTS=0"
} >>.env
# This test has no IMAP server to log in through.
sed -i -e 's/^MAIA_AUTH_METHOD=.*/MAIA_AUTH_METHOD=internal/' .env
# The test message comes "from" example.net, a domain that publishes that it
# accepts no mail, and the mail server rightly refuses such senders. For this
# test only, that check is relaxed with a settings file of the administrator's
# own, put where the mail server looks for it before its first start.
mkdir "$maia_dir/mx"
printf '%s\n' 'smtpd_sender_restrictions = reject_non_fqdn_sender' >"$maia_dir/mx/main.local.cf"
chmod 0755 "$maia_dir/mx"
chmod 0644 "$maia_dir/mx/main.local.cf"
cleanup() {
    docker compose down --volumes --remove-orphans >/dev/null 2>&1 || true
    rm -f "$root/.env"
    # The containers wrote their starter files here as root; a container
    # removes them.
    docker run --rm --entrypoint sh -v "$maia_dir:/work" "$MAIA_WEB_IMAGE" -c 'rm -rf /work/*' >/dev/null 2>&1 || true
    rmdir "$maia_dir" 2>/dev/null || true
}
trap cleanup EXIT

docker compose up --detach --no-build

echo "waiting for the filter: signature download, then clamd loading them"
state=""
for attempt in $(seq 1 120); do
    container=$(docker compose ps --all --quiet maia-scan)
    state=$(docker inspect -f '{{.State.Health.Status}} {{.State.Status}} restarts={{.RestartCount}}' "$container")
    case "$state" in
        healthy*) break ;;
    esac
    if [ $((attempt % 6)) = 0 ]; then echo "  ... $state"; fi
    sleep 10
done
docker compose logs --no-color maia-scan | grep -v -e '-> Limits:' -e 'support enabled' | tail -n 60
echo
docker compose exec -T maia-scan sh -c 'ls -l /var/lib/clamav; echo; ps -o pid,rss,args -e | grep -e clamd -e freshclam -e maiad | grep -v grep'
case "$state" in
    healthy*) echo "ok   - the filter is up with downloaded signatures ($state)" ;;
    *) echo "FAIL - the filter did not become healthy: $state"; exit 1 ;;
esac

# An account with a real protection level (a new Maia account lets everything
# through), then the EICAR test file for it.
sql() { docker compose exec -T maia-database mariadb --batch --skip-column-names maia; }
docker compose exec -T maia-web maia-create-admin admin@example.com >/dev/null
sql <<'SQL'
UPDATE policy SET virus_lover = 'N', bypass_virus_checks = 'N'
 WHERE id = (SELECT policy_id FROM users WHERE email = 'admin@example.com');
SQL
docker compose exec -T maia-cron maia-cron-run maiadbtool.pl --add-domain example.com
python3 "$root/tests/send-mail.py" --protocol smtp --host 127.0.0.1 --port 2025 --to admin@example.com \
    --kind virus --subject "Maia live EICAR test" --retries 5
found=0
for attempt in $(seq 1 30); do
    found=$(echo "SELECT COUNT(*) FROM maia_mail m JOIN maia_mail_recipients r ON r.mail_id = m.id WHERE m.subject = 'Maia live EICAR test' AND r.type = 'V';" | sql | tr -d '[:space:]')
    if [ "$found" = 1 ]; then break; fi
    sleep 2
done
docker compose logs --no-color --tail 25 maia-mx
docker compose logs --no-color --tail 12 maia-scan
if [ "$found" = 1 ]; then
    echo "ok   - sent to port 25, recognised by clamd with the real signatures, and in the virus quarantine"
else
    echo "FAIL - the EICAR message is not in the virus quarantine"
    exit 1
fi

# --- memory, with ClamAV's real signatures loaded ----------------------------------------
# The ceiling compose.yaml gives the filter, and what the filter uses at rest
# after one message. maia-setup's proposal for the number of processes rests on
# these figures (its "reserve" for ClamAV and the filter at rest).
container=$(docker compose ps --quiet maia-scan)
ceiling=$(docker inspect -f '{{.HostConfig.Memory}} {{.HostConfig.MemorySwap}}' "$container")
if [ "$ceiling" = "4294967296 4294967296" ]; then
    echo "ok   - the filter's container has the default ceiling of 4G, swap included"
else
    echo "FAIL - the filter's memory ceiling is '$ceiling', expected 4G for memory and for memory with swap"
    exit 1
fi
echo "memory in use, for information:"
docker stats --no-stream --format '  the filter container as a whole: {{.MemUsage}}' "$container"
docker compose exec -T maia-scan sh -c '
    [ -r /sys/fs/cgroup/memory.peak ] && echo "  its highest so far: $(($(cat /sys/fs/cgroup/memory.peak) / 1048576)) MB"
    for p in /proc/[0-9]*; do
        name=$(tr " " "_" <"$p/comm" 2>/dev/null) || continue
        case "$name" in maiad*) name=maiad ;; esac
        pss=$(awk "/^Pss:/ {print \$2}" "$p/smaps_rollup" 2>/dev/null)
        rss=$(awk "/^VmRSS:/ {print \$2}" "$p/status" 2>/dev/null)
        size=$(awk "/^VmSize:/ {print \$2}" "$p/status" 2>/dev/null)
        echo "$name ${pss:-0} ${rss:-0} ${size:-0}"
    done | awk "
        { n[\$1]++; pss[\$1] += \$2; if (\$3 > rss[\$1]) rss[\$1] = \$3; if (\$4 > size[\$1]) size[\$1] = \$4 }
        END { for (k in n) if (rss[k] > 10240) printf \"  %-10s %2d process(es); the largest has %4d MB resident and %4d MB addressed%s\\n\", k, n[k], rss[k] / 1024, size[k] / 1024, (pss[k] > 0 ? sprintf(\"; %d MB in all, shared pages counted once\", pss[k] / 1024) : \"\") }"'
maiad_processes=$(docker compose exec -T maia-scan sh -c 'n=0; for p in /proc/[0-9]*; do case "$(cat "$p/comm" 2>/dev/null)" in maiad*) n=$((n + 1)) ;; esac; done; echo $n' | tr -d '[:space:]')
if [ "$maiad_processes" = 9 ]; then
    echo "ok   - maiad runs its master and the default 8 processes"
else
    echo "FAIL - $maiad_processes maiad processes, expected the master and 8"
    exit 1
fi

# --- the checksum networks, for information --------------------------------------------
# Razor and Pyzor are asked about every message. Whether their servers can be
# reached from here depends on this machine's network, so this only reports.
echo "the checksum networks, asked from inside the filter (for information):"
docker compose exec -T maia-scan sh -c '
    printf "%s\n" "From: sender@example.net" "To: admin@example.com" "Subject: a test for the checksum networks" \
        "Message-Id: <checksum-test@example.net>" "Date: Sat, 05 Dec 2026 12:00:00 +0000" "" \
        "This is a test message for the checksum networks. It has enough ordinary words" \
        "in its body for a checksum to be made of it, and it is otherwise of no interest." >/tmp/checksum-test.eml
    setpriv --reuid=maia --regid=maia --init-groups env -i HOME=/var/lib/maia PATH=/usr/local/bin:/usr/bin:/bin \
        spamassassin -D pyzor,razor2,dcc -t </tmp/checksum-test.eml 2>&1 \
        | grep -E "dbg: (pyzor|razor2|dcc): " | sed -e "s/^.*dbg: /  /" | cut -c1-150 | head -n 24
    echo "  --- Razor asked directly:"
    setpriv --reuid=maia --regid=maia --init-groups env -i HOME=/var/lib/maia PATH=/usr/local/bin:/usr/bin:/bin \
        razor-check -d </tmp/checksum-test.eml 2>&1 | grep -v -e "^ *$" | sed -e "s/^/  /" | cut -c1-150 | tail -n 14
' || echo "  (could not ask)"
