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
