#!/usr/bin/env bash
# tests/import-login.sh
#
# maia-setup --import you@old-host, and --import-db --dump-from you@old-host:
# with an ssh server of this machine's own as the old hosts, on a port of its
# own. Its accounts become root with sudo and su, with a password and without,
# with sh and csh; the old hosts are folders (tests/old-host.sh). One of them
# is a FreeBSD host with jails, by stand-ins for jls, jexec and uname. Docker is
# a stand-in too (tests/stand-ins.sh).
#
# It makes accounts, writes sudo's settings and sets root's password: only on a
# machine that is thrown away afterwards. Run as root, with
# MAIA_TEST_THROWAWAY=1; needs python3, ssh and sshd, sudo and tcsh.
#
# setup/import-ssh.sh is the file of Maia's own ./install, which tests it
# against the ssh servers of old systems. This is about what maia-setup makes
# of it.
set -uo pipefail
[ "${MAIA_TEST_THROWAWAY:-0}" = 1 ] || { echo "this is for a machine that is thrown away afterwards (MAIA_TEST_THROWAWAY=1)" >&2; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd)
failures=0
note() { printf '\n=== %s\n' "$*"; }
ok()   { printf 'ok   - %s\n' "$*"; }
fail() { printf 'FAIL - %s\n' "$*"; failures=$((failures + 1)); }
umask 022
work=$(mktemp -d /tmp/maia-login-test.XXXXXX)
chmod 755 "$work"
at_end() {
    [ ! -s "$work/sshd.pid" ] || kill "$(cat "$work/sshd.pid")"
    for u in old-key old-sudo old-su old-jails; do pkill -u "$u"; done
    [ ! -e "$work/jails/list" ] || rm -f /usr/local/bin/jls /usr/sbin/jexec /usr/local/bin/uname
    rm -rf "${work:?}"
} 2>/dev/null
trap at_end EXIT
stub=$work/stub
# shellcheck source=stand-ins.sh
. "$root/tests/stand-ins.sh"
unset SUDO_USER DOAS_USER MAIA_EXPORT_ROOT MAIA_EXPORT_PS MAIA_EXPORT_HOST
export PATH="$stub:$PATH" MAIA_SETUP_HOST_MEMORY_MB=8192 MAIA_SETUP_HOST_SETUP=$stub/host-setup MAIA_SETUP_DEFAULT_DIR=$work/none TMPDIR=$work/tmp
mkdir "$work/tmp"

# --- the old hosts, and their ssh server
port=2222
account() { useradd -m -s "$2" "$1" && printf '%s:%s\n' "$1" "$3" | chpasswd || fail "the account $1"; }
account old-sudo "$(command -v tcsh)" sudo-pw
account old-key /bin/sh key-pw
account old-su /bin/sh su-pw
account old-jails /bin/sh jails-pw
account new-admin /bin/sh admin-pw
echo root:root-pw | chpasswd
# (what the server says of the old host has to get through)
cat >/etc/sudoers.d/maia-test <<'S'
Defaults env_keep += "MAIA_EXPORT_ROOT MAIA_EXPORT_PS MAIA_EXPORT_HOST"
old-sudo ALL=(ALL) ALL
old-key ALL=(ALL) NOPASSWD: ALL
old-jails ALL=(ALL) NOPASSWD: ALL
S
chmod 440 /etc/sudoers.d/maia-test
for kind in debian-webcron debian-all freebsd-mxscan; do sh "$root/tests/old-host.sh" "$work/$kind" "$kind"; done
ssh-keygen -q -t ed25519 -N '' -f "$work/hostkey"
rm -f /root/.ssh/known_hosts
admin=$(eval echo ~new-admin)
mkdir -p "$admin/.ssh"
ssh-keygen -q -t ed25519 -N '' -f "$admin/.ssh/id_ed25519"
printf 'Host old-web\n  HostName 127.0.0.1\n  Port %s\n  User old-key\nHost *\n  StrictHostKeyChecking accept-new\n' "$port" >"$admin/.ssh/config"
chown -R new-admin "$admin/.ssh"
chmod 700 "$admin/.ssh"
chmod 600 "$admin/.ssh"/*
for u in old-key old-su old-jails; do
    home=$(eval "echo ~$u")
    mkdir -p "$home/.ssh"
    cp "$admin/.ssh/id_ed25519.pub" "$home/.ssh/authorized_keys"
    chown -R "$u" "$home/.ssh"
    chmod 755 "$home"
    chmod 700 "$home/.ssh"
    chmod 600 "$home/.ssh/authorized_keys"
done
{
    printf 'Port %s\nListenAddress 127.0.0.1\nHostKey %s\nPidFile %s\n' "$port" "$work/hostkey" "$work/sshd.pid"
    printf 'PasswordAuthentication yes\nKbdInteractiveAuthentication no\nPermitRootLogin no\n'
    for old in old-key:debian-all:mail.example.org old-sudo:debian-webcron:web1.example.com old-su:freebsd-mxscan:mx2.example.net; do
        IFS=: read -r u kind name <<<"$old"
        printf 'Match User %s\n    SetEnv MAIA_EXPORT_ROOT=%s MAIA_EXPORT_PS=%s MAIA_EXPORT_HOST=%s\n' "$u" "$work/$kind" "$work/$kind/ps" "$name"
    done
    # (the host of the jails has no Maia itself)
    printf 'Match User old-jails\n    SetEnv MAIA_EXPORT_ROOT=%s MAIA_EXPORT_PS=%s\n' "$work/no-maia" "$work/no-maia/ps"
} >"$work/sshd_config"
mkdir "$work/no-maia"
: >"$work/no-maia/ps"
mkdir -p /run/sshd
"$(command -v sshd || echo /usr/sbin/sshd)" -f "$work/sshd_config" -E "$work/sshd.log" || { fail "sshd"; cat "$work/sshd.log"; exit 1; }

new_host() {
    rm -rf "${work:?}/$1"
    mkdir -p "$work/$1"
    cp "$root/compose.yaml" "$root/compose.multihost.yaml" "$work/$1/"
}
# keyed COMMAND: started with sudo by new-admin, whose keys then count
keyed() { env SUDO_USER=new-admin "$@"; }
# at_keyboard ANSWERS COMMAND: tests/on-terminal.py; what it showed in $work/said
at_keyboard() { ON_TERMINAL_SECONDS=${seconds:-120} python3 "$root/tests/on-terminal.py" "when:$1" "$2" >"$work/said" 2>&1; }
said() { tr '\r\n' '  ' <"$work/said" | tr -s ' ' | grep -q -F -e "$1"; }
# nothing_left: on the old hosts, and in the folders for temporary files here
nothing_left() {
    local left
    sleep 1
    left=$(ls -d /tmp/maia-export.* /var/tmp/maia-export.* /tmp/maia-ssh.?????? "$work"/tmp/* "$work"/*/opt/import/.dump.* 2>/dev/null)
    if [ -z "$left" ]; then ok "nothing is left on either host"; else fail "left behind: $left"; rm -rf $left; fi
}
answers="COMPOSE_PROFILES=mx,scan,web,cron,database MAIA_BASE_URL=https://maia.example.com/ MAIA_SMTP_HOST=mail.example.com MAIA_ADMIN_EMAIL=postmaster@example.com MAIA_INTERNAL_ADDRESS=10.0.0.9"

note "with a key, and nobody to ask"
new_host keyed
# shellcheck disable=SC2086 # one word for each answer
keyed "$root/maia-setup" --yes --no-up --dir "$work/keyed" --import ssh://old-web $answers MAIA_DIR="$work/keyed/opt" >"$work/said" 2>&1 </dev/null
status=$?
kept=$work/keyed/opt/import/mail.example.org
if [ "$status" = 0 ] && [ -f "$kept/amavisd.conf" ] && [ "$(sed -n 's/^login\t//p' "$kept/manifest")" = ssh://old-web ] && ! grep -q '^archive' "$kept/manifest" \
        && grep -q '^MAIA_MAIL_DOMAIN=.' "$work/keyed/opt/.env" && said "The old host old-web, over ssh"; then
    ok "the keys and names in ~/.ssh of the one who used sudo; the settings are read, and the login is kept for --import-db"
else
    fail "with a key: status $status"; cat "$work/said"; cat "$kept/manifest"
fi
nothing_left
# (.env goes to standard output, and nothing else)
new_host printed
# shellcheck disable=SC2086
keyed "$root/maia-setup" --yes --print --dir "$work/printed" --import ssh://old-web $answers MAIA_DIR="$work/printed/opt" >"$work/env" 2>"$work/said" </dev/null
if head -n 1 "$work/env" | grep -q '^# Written by maia-setup' && ! grep -q -i -e 'over ssh' -e fetch "$work/env" && grep -q '^MAIA_MX_HOSTNAME=mail.example.org' "$work/env" && said "Fetched." && [ ! -e "$work/printed/opt" ]; then
    ok "--print: nothing of it on standard output, and nothing is written"
else
    fail "--print:"; cat "$work/env" "$work/said"
fi
nothing_left

note "what is asked on the way"
# As plain text, in the questions: a login that is none, then two hosts, one
# with passwords for ssh and sudo, one with root's for su.
new_host asked
if at_keyboard "How this host begins>Number [=2|The earlier installation's files>: =you@bad;host|cannot be used>The earlier installation's files>: =old-sudo@127.0.0.1:$port old-su@127.0.0.1:$port|(yes/no=yes|assword:=sudo-pw|sudo asks for the password of>assword=sudo-pw|Is that right?=|assword:=su-pw|sudo asks for the password of>assword=su-pw|su asks for ROOT's>assword:=root-pw|Is that right?=|*Write these answers?=|*start Maia now?=n" \
        "'$root/maia-setup' --plain --dir '$work/asked' MAIA_DIR='$work/asked/opt' ${answers#* }" \
        && said "is not a login that ssh can use" && [ -f "$work/asked/opt/import/web1.example.com/config.php" ] && [ -f "$work/asked/opt/import/mx2.example.net/maiad.conf" ] \
        && [ -f "$work/asked/opt/.env" ] && ! grep -q -e 'sudo-pw' -e 'root-pw' -e 'su-pw' "$work/said"; then
    ok "ssh, sudo and su ask for their passwords, maia-export what the host is, and the questions go on from there"
else
    fail "the questions:"; ls -R "$work/asked/opt/import"; cat "$work/said"
fi
nothing_left
# In boxes: the terminal is ssh's in between, and the boxes come back.
if command -v whiptail >/dev/null; then
    new_host boxes
    ON_TERMINAL_SECONDS=100 python3 "$root/tests/on-terminal.py" 'keys:\r|sudo-pw\r|sudo-pw\r|\r|\e|\e|\e' "'$root/maia-setup' --dir '$work/boxes' MAIA_DIR='$work/boxes/opt' $answers --import old-sudo@127.0.0.1:$port" >"$work/said" 2>&1
    if said "sudo asks for the password of old-sudo" && said "Is that right?" && said "Fetched." && grep -q 'An earlier installation' "$work/said" && said "Setup left. Nothing was written."; then
        ok "in boxes: passwords are typed on the terminal, and the boxes go on after that"
    else
        fail "in boxes:"; cat -v "$work/said" | tail -n 80
    fi
    nothing_left
else
    echo "(no whiptail here)"
fi

note "what does not work"
new_host none
# shellcheck disable=SC2086
if ! keyed "$root/maia-setup" --yes --no-up --dir "$work/none" --import "ssh://old-su@127.0.0.1:$port" $answers MAIA_DIR="$work/none/opt" >"$work/said" 2>&1 </dev/null \
        && said "could not be run as root on old-su@127.0.0.1:$port" && [ ! -e "$work/none/opt" ]; then
    ok "no root there without a password: it says so, and nothing is written"
else
    fail "no root:"; cat "$work/said"
fi
# shellcheck disable=SC2086
if ! keyed "$root/maia-setup" --yes --no-up --dir "$work/none" --import root@127.0.0.1:1 $answers MAIA_DIR="$work/none/opt" >"$work/said" 2>&1 </dev/null && said "No login on root@127.0.0.1:1 over ssh" && said "refused"; then
    ok "no ssh server there: it says so"
else
    fail "no server:"; cat "$work/said"
fi
nothing_left

note "the old database, by a dump that is made over ssh"
# (that old host has no database that could be asked: a reason comes back)
report=$work/report
docker compose run maia-db-import --report </dev/null >"$work/report-ok"
gone() { printf 'report source=amavis@mail.example.org:3306/maia\nreport status=unreachable\nreport error=nobody is let in\n' >"$report"; }
gone
import_db() { : >"$work/log"; keyed env DOCKER_LOG="$work/log" CONTAINERS_UP=1 OLD_DB_REPORT="$report" "$@"; }
if ! import_db "$root/maia-setup" --yes --import-db --dir "$work/keyed" --dump-from ssh://old-web >"$work/said" 2>&1 </dev/null && said "--dump-from: maia-export wrote nothing on old-web: --dump: the database did not answer" && ! grep -q 'maia-db-import' "$work/log"; then
    ok "a dump that cannot be made: it says why, and nothing is copied"
else
    fail "no dump:"; cat "$work/said"
fi
if ! import_db "$root/maia-setup" --yes --import-db --dir "$work/keyed" >"$work/said" 2>&1 </dev/null && said "nobody is let in" && said "--dump-from you@old-host"; then ok "where the server does not answer, --dump-from is named"; else fail "no word of --dump-from:"; cat "$work/said"; fi
nothing_left
# From here on maia-export is a stand-in, in a copy of the checkout: one that
# has a dump, after which the old database can be read.
mkdir "$work/tree"
cp -R "$root/maia-setup" "$root/setup" "$root/opt-maia" "$root/compose.yaml" "$root/compose.multihost.yaml" "$root/.env.example" "$work/tree/"
cat >"$work/tree/maia-export" <<S
#!/bin/sh
echo "\$*" >"$work/asked-for"
while [ "\$#" -gt 0 ]; do case "\$1" in --out) out=\$2; shift ;; --owner) owner=\$2; shift ;; esac; shift; done
cd "\$out" && mkdir maia-export-mail.example.org && cd maia-export-mail.example.org || exit 1
printf 'format\t1\nhost\tmail.example.org\nparts\tscan\n' >manifest
echo 'SELECT 1;' | gzip >database.sql.gz
cd .. && tar -cf - maia-export-mail.example.org | gzip >maia-export-mail.example.org-20261231.tar.gz && rm -rf maia-export-mail.example.org
chown "\$owner" maia-export-*.tar.gz
cp "$work/report-ok" "$report"
S
gone
if import_db "$work/tree/maia-setup" --yes --import-db --dir "$work/keyed" --dump-from ssh://old-web >"$work/said" 2>&1 </dev/null \
        && grep -q -e '--dump --yes' "$work/asked-for" && grep -q "/opt/import/.dump.[A-Za-z0-9]*/database.sql.gz:/old-database.sql.gz:ro .*maia-db-import --copy --dump /old-database.sql.gz" "$work/log"; then
    ok "--dump-from: the dump is made there, fetched, and copied from"
else
    fail "--dump-from:"; cat "$work/said" "$work/log"
fi
nothing_left
gone
if at_keyboard "*The old database cannot be reached>Number [=2|*Copy the old database?>Number [=|*Check this Maia now?>Number [=3" "SUDO_USER=new-admin DOCKER_LOG='$work/log' CONTAINERS_UP=1 OLD_DB_REPORT='$report' '$work/tree/maia-setup' --plain --import-db --dir '$work/keyed'" \
        && said "have a dump made on old-web" && grep -q -e '--parts ' "$work/asked-for" && grep -q -e '--copy --dump /old-database.sql.gz' "$work/log"; then
    ok "without --yes, it is offered where --import had a login"
else
    fail "the dump in the questions:"; cat "$work/asked-for"; tail -n 60 "$work/said"
fi
nothing_left

note "a Maia in a FreeBSD jail"
# jls, jexec and uname as FreeBSD 15 has them, for two jails that run:
# mailfilter, number 3, which is mx2.example.net, and www, without a Maia. (The
# stand-ins are as in Maia's own tests, tests/import/jail-host.sh.)
jails=$work/jails
mkdir -p "$jails/www" /usr/local/bin
sh "$root/tests/old-host.sh" "$jails/mailfilter" freebsd-mxscan
printf '3|mailfilter|mx2.example.net|disable|127.0.0.5|inherit\n4|www|www.example.net|inherit||inherit\n' >"$jails/list"
printf '#!/bin/sh\nif [ "$1" = -r ]; then echo 15.1-RELEASE; else exec %s "$@"; fi\n' "$(command -v uname)" >/usr/local/bin/uname
{
    printf '#!/bin/sh\nlist=%s\n' "$jails/list"
    cat <<'J'
j=
if [ "$1" = -j ]; then j=$2; shift 2; fi
case "$1" in jid) n=1 ;; name) n=2 ;; host.hostname) n=3 ;; ip4) n=4 ;; ip4.addr) n=5 ;; vnet) n=6 ;; *) echo "jls: unknown parameter: $1" >&2; exit 1 ;; esac
awk -F '|' -v j="$j" -v n="$n" 'j == "" || $1 == j || $2 == j { print ($n == "" ? "\"\"" : $n) }' "$list"
J
} >/usr/local/bin/jls
{
    printf '#!/bin/sh\nlist=%s\njails=%s\n' "$jails/list" "$jails"
    cat <<'J'
name=$(awk -F '|' -v j="$1" '$1 == j { print $2 }' "$list")
[ -n "$name" ] || { echo "jexec: jail \"$1\" not found" >&2; exit 1; }
shift
MAIA_EXPORT_ROOT=$jails/$name MAIA_EXPORT_PS=$jails/$name/ps
MAIA_EXPORT_HOST=$(awk -F '|' -v n="$name" '$2 == n { print $3 }' "$list")
export MAIA_EXPORT_ROOT MAIA_EXPORT_PS MAIA_EXPORT_HOST
[ -f "$MAIA_EXPORT_PS" ] || : >"$MAIA_EXPORT_PS"
exec "$@"
J
} >/usr/sbin/jexec
chmod 755 /usr/local/bin/uname /usr/local/bin/jls /usr/sbin/jexec
bsd=old-jails@127.0.0.1:$port
new_host jailed
# shellcheck disable=SC2086
keyed "$root/maia-setup" --yes --no-up --dir "$work/jailed" --import "ssh://$bsd/3" $answers MAIA_DIR="$work/jailed/opt" >"$work/said" 2>&1 </dev/null
status=$?
kept=$work/jailed/opt/import/mx2.example.net
if [ "$status" = 0 ] && [ -f "$kept/maiad.conf" ] && [ "$(sed -n 's/^login\t//p' "$kept/manifest")" = "ssh://$bsd/mailfilter" ] && said "The jail 3 on $bsd, over ssh"; then
    ok "a jail by its number: maia-export runs in it, and the login is kept with the jail's name"
else
    fail "a jail by its number: status $status"; cat "$work/said"; cat "$kept/manifest"
fi
nothing_left
new_host jailed
# shellcheck disable=SC2086
if keyed "$root/maia-setup" --yes --print --dir "$work/jailed" --import "$bsd/mx2.example.net" $answers MAIA_DIR="$work/jailed/opt" >"$work/env" 2>"$work/said" </dev/null \
        && grep -q '^MAIA_SCAN_PROCESSES=' "$work/env" && said "The jail mx2.example.net on $bsd, over ssh" && said "maia-export runs in the jail mailfilter on"; then
    ok "a jail by its host name, and without ssh:// in front"
else
    fail "a jail by its host name:"; cat "$work/said"
fi
# shellcheck disable=SC2086
if ! keyed "$root/maia-setup" --yes --no-up --dir "$work/jailed" --import "$bsd" $answers MAIA_DIR="$work/jailed/opt" >"$work/said" 2>&1 </dev/null \
        && said "No Maia Mailguard was found on $bsd itself. If it is in a jail there, name that too: ssh://$bsd/JAIL." && said "3 mailfilter (mx2.example.net)" && [ ! -e "$work/jailed/opt" ]; then
    ok "the host alone: it says to name the jail, how, and which ones run there"
else
    fail "the host of the jails alone:"; cat "$work/said"
fi
# shellcheck disable=SC2086
if ! keyed "$root/maia-setup" --yes --no-up --dir "$work/jailed" --import "$bsd/mailfliter" $answers MAIA_DIR="$work/jailed/opt" >"$work/said" 2>&1 </dev/null \
        && said 'There is no running jail "mailfliter"' && said "4 www" \
        && ! keyed "$root/maia-setup" --yes --no-up --dir "$work/jailed" --import "$bsd/www" $answers MAIA_DIR="$work/jailed/opt" >"$work/said" 2>&1 </dev/null \
        && said 'No Maia Mailguard was found in the jail "www"'; then
    ok "a jail that is not there, and one without a Maia: both are said, with the jails that run"
else
    fail "a wrong jail:"; cat "$work/said"
fi
nothing_left

echo
if [ "$failures" = 0 ]; then echo "all checks passed"; exit 0; fi
echo "$failures checks failed; what the ssh server says:"
grep -v -e 'Starting session' -e 'Close session' "$work/sshd.log" | tail -n 40
exit 1
