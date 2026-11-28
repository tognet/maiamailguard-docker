#!/usr/bin/env bash
# tests/live-updates.sh
#
# Starts the MariaDB example complete with the mail filter, the way a new
# installation starts: freshclam downloads ClamAV's real signatures and
# sa-update fetches SpamAssassin's current rules. Then hands the filter the
# EICAR test file and expects to find it in the virus quarantine.
#
# Needs the Internet, a few hundred megabytes of download and several minutes,
# and depends on other people's servers, so it is not part of the normal build.
# In GitHub: Actions, "build", "Run workflow".
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
export MAIA_WEB_IMAGE=${WEB_IMAGE:-maia-web:ci}
export MAIA_CRON_IMAGE=${CRON_IMAGE:-maia-cron:ci}
export MAIA_SCAN_IMAGE=${SCAN_IMAGE:-maia-scan:ci}

cd "$root/examples/mariadb"
cp .env.example .env
# The test talks to the filter from this host, which the container sees as an
# address in Docker's private range.
sed -i 's|^MAIA_SCAN_ALLOW=.*|MAIA_SCAN_ALLOW=172.16.0.0/12 192.168.0.0/16 10.0.0.0/8|' .env
cleanup() {
    docker compose down --volumes --remove-orphans >/dev/null 2>&1 || true
    rm -f "$root/examples/mariadb/.env"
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
sql() { docker compose exec -T maia-database mariadb --batch --skip-column-names -h 127.0.0.1 -u maia -pchange-this-password maia; }
docker compose exec -T maia-web maia-create-admin admin@example.org >/dev/null
sql <<'SQL'
UPDATE policy SET virus_lover = 'N', bypass_virus_checks = 'N'
 WHERE id = (SELECT policy_id FROM users WHERE email = 'admin@example.org');
SQL
python3 "$root/tests/lmtp-send.py" --host 127.0.0.1 --to admin@example.org --kind virus --subject "Maia live EICAR test"
docker compose logs --no-color --tail 12 maia-scan
found=$(echo "SELECT COUNT(*) FROM maia_mail m JOIN maia_mail_recipients r ON r.mail_id = m.id WHERE m.subject = 'Maia live EICAR test' AND r.type = 'V';" | sql | tr -d '[:space:]')
if [ "$found" = 1 ]; then
    echo "ok   - clamd recognised the EICAR file with the real signatures; it is in the virus quarantine"
else
    echo "FAIL - the EICAR message is not in the virus quarantine"
    exit 1
fi
