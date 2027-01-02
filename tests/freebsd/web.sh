#!/bin/sh
# maia-web on FreeBSD, as root, on a host that freebsd/host-setup.sh has
# prepared (.github/workflows/freebsd.yml runs it after cron.sh). Its database
# is the FreeBSD maia-database; its mail goes to tests/smtp-sink.py, run on this
# host and known to the containers as smtp.test. The checks follow the Linux
# ones in tests/run.sh.
#
#   1  maia-web builds from Containerfile.freebsd, and its smoke test passes
#   2  it serves Maia at two URL paths, each with its own settings
#   3  HTTPS on port 443: the login form, the redirect, the Secure cookie
#   4  the certificate: kept in your folder, the same in a new container,
#      yours when you put one there, the self-signed one when yours does not fit
#   5  what is never served; admin/configtest.php
#   6  logins: a wrong password; the first administrator; the session
#   7  outgoing mail: STARTTLS, SSL, rescued mail, a wrong password
#   8  the health check, run by maia_healthchecks; the key copy; the log; stop
#   9  through Docker Compose, with the database
#
# ok or FAIL for each check; the exit status is the number of FAILs.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
image=localhost/maia-web
db_image=localhost/maia-database
net=maia-web-test
work=$(mktemp -d /tmp/web.XXXXXX)
results=""
failures=0
times=""
pass=maia-test-password
PODMAN_COMPOSE_WARNING_LOGS=false
export PODMAN_COMPOSE_WARNING_LOGS

note() { printf '\n=== %s\n' "$*"; }
ok()   { printf 'ok   - %s\n' "$*"; results="$results
ok   - $*"; }
fail() { printf 'FAIL - %s\n' "$*"; results="$results
FAIL - $*"; failures=$((failures + 1)); }
show() { sed 's/^/     /'; }
now()  { date +%s; }
timed() { times="$times
     $1: $(($(now) - $2)) s"; }

sink_pid=""
cleanup() {
    (cd "$work/compose" 2>/dev/null && timeout -k 10 60 podman compose down -v >/dev/null 2>&1)
    podman rm -f -v db web web2 >/dev/null 2>&1
    podman volume rm -f maia-web-test-db >/dev/null 2>&1
    podman network rm -f "$net" >/dev/null 2>&1
    [ -z "$sink_pid" ] || kill "$sink_pid" 2>/dev/null
    rm -rf "$work"
}
trap cleanup EXIT
# Stopped by the workflow's time limit (SIGTERM): clean up all the same.
trap 'exit 143' INT TERM

egress=$(route -n get default 2>/dev/null | awk '/interface:/ { print $2 }')
host_ip=$(ifconfig "$egress" 2>/dev/null | awk '$1 == "inet" { print $2; exit }')

# health NAME [SECONDS]: wait until the container reports healthy.
health() {
    _until=$(($(now) + ${2:-180}))
    while :; do
        _status=$(podman inspect -f '{{.State.Health.Status}}' "$1" 2>/dev/null)
        [ "$_status" = healthy ] && break
        [ "$(podman inspect -f '{{.State.Status}}' "$1" 2>/dev/null)" = running ] || break
        [ "$(now)" -lt "$_until" ] || break
        sleep 3
    done
    echo "$_status"
}
# The settings every maia-web container here gets: the database, and the
# mail server, as in tests/run.sh.
web_env() {
    printf '%s\n' --network "$net" --add-host "smtp.test:$host_ip" \
        -e MAIA_DB_TYPE=mysql -e MAIA_DB_HOST=db \
        -e MAIA_SMTP_HOST=smtp.test -e MAIA_SMTP_PORT=2587 \
        -e MAIA_SMTP_USER=maia -e MAIA_SMTP_PASSWORD=sink-password \
        -e MAIA_SMTP_CA_FILE=/etc/maia/smtp-ca.crt -v "$work/certs/ca.crt:/etc/maia/smtp-ca.crt:ro"
}
# sink_saw TO MODE LOGIN: tests/smtp-sink.py logged a message to TO, received
# in MODE (plain, starttls, ssl) with LOGIN (a JSON value).
sink_saw() {
    grep -F "\"to\": [\"$1\"]" "$work/sink.log" | grep -F "\"mode\": \"$2\"" | grep -q -F "\"login\": $3"
}
# status URL: "CODE REDIRECT-TARGET"
status() { curl -s -o /dev/null -w '%{http_code} %{redirect_url}' "$1"; }
# The session cookie a page sets, if any.
session_cookie() { curl -ksS -o /dev/null -D - "$@" | tr -d '\r' | grep -i '^set-cookie:' || true; }
secure_cookie() { session_cookie "$@" | grep -qi '; *secure'; }
# fingerprint NAME: the SHA-256 fingerprint of the certificate the container
# NAME serves on its port 443.
fingerprint() {
    podman exec "$1" sh -c 'openssl s_client -connect 127.0.0.1:443 </dev/null 2>/dev/null | openssl x509 -noout -fingerprint -sha256' 2>/dev/null \
        | sed 's/^[^=]*=//'
}
# answering NAME: wait until its health check passes (up to 60 s).
answering() {
    _i=0
    while [ "$_i" -lt 30 ]; do
        podman exec "$1" maia-web-healthcheck >/dev/null 2>&1 && return 0
        _i=$((_i + 1)); sleep 2
    done
    return 1
}

# --- 1 ------------------------------------------------------------------------------------
note "1. Building maia-web (and maia-database, for the database)"
pkg install -y curl python3 >/dev/null 2>&1 || true
t=$(now)
for target in maia-database maia-web; do
    if (cd "$root" && timeout -k 10 2400 podman build --format docker --build-arg "MAIA_FREEBSD_PKG_MIRROR=${MAIA_FREEBSD_PKG_MIRROR:-}" --build-arg "FREEBSD_RELEASE=${FREEBSD_RELEASE:-15.1}" -f Containerfile.freebsd \
            --target "$target" -t "localhost/$target" .) >"$work/build-$target.log" 2>&1; then
        ok "$target builds"
    else
        tail -n 40 "$work/build-$target.log" | show
        fail "$target does not build"
        note "summary"; printf '%s\n' "$results" | sed '/^$/d'; exit "$failures"
    fi
done
timed "building maia-web, with maia-database cached" "$t"
grep -E -e '^package: ' -e '^PHP [0-9]' -e '^maia: stored mail' -e '^maia-fix: ' \
    "$work/build-maia-web.log" | sort -u | show
if grep -q '^RESULT: all checks passed' "$work/build-maia-web.log"; then
    ok "maia-smoke-test at build: $(grep '^RESULT:' "$work/build-maia-web.log" | head -n 1)"
else
    grep -E '^  FAIL|^RESULT' "$work/build-maia-web.log" | show
    fail "maia-smoke-test at build did not pass"
fi
podman image ls --format '{{.Repository}}:{{.Tag}} {{.Size}}' "$image" | show
# What the build took out (freebsd/maia-trim), and where the size is: the
# build's own report (Containerfile.freebsd).
grep -E '^maia: (removing|keeping|common files|every program)' "$work/build-maia-web.log" | sed 's/^maia: //' | show
grep '^size: ' "$work/build-maia-web.log" | sed 's/^size: //' | show

# --- the database, a mail server to send to, and maia-web -----------------------------------
podman network create "$net" >/dev/null
podman volume create maia-web-test-db >/dev/null
# The starting values (the admin address, the server mail is handed back
# to) are written when the schema is first loaded, as in tests/run.sh.
podman run -d --name db --network "$net" -v maia-web-test-db:/var/lib/mysql \
    -e MAIA_DB_PASSWORD="$pass" -e MAIA_ADMIN_EMAIL=maia@example.com \
    -e MAIA_BASE_URL=https://mail.example.com/mail/ \
    -e MAIA_REINJECT_HOST=smtp.test -e MAIA_REINJECT_PORT=2525 "$db_image" >/dev/null
certs=$work/certs
mkdir -p "$certs"
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$certs/ca.key" -out "$certs/ca.crt" \
    -subj "/CN=Maia test CA" -days 2 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$certs/server.key" -out "$certs/server.csr" \
    -subj "/CN=smtp.test" 2>/dev/null
printf 'subjectAltName=DNS:smtp.test\n' >"$certs/san.ext"
openssl x509 -req -in "$certs/server.csr" -CA "$certs/ca.crt" -CAkey "$certs/ca.key" \
    -CAcreateserial -out "$certs/server.crt" -days 2 -extfile "$certs/san.ext" 2>/dev/null
chmod 0755 "$certs"; chmod 0644 "$certs"/*
python3 "$root/tests/smtp-sink.py" --cert "$certs/server.crt" --key "$certs/server.key" \
    >"$work/sink.log" 2>"$work/sink.err" &
sink_pid=$!
status=$(health db 300)
[ "$status" = healthy ] || { podman logs db 2>&1 | tail -n 20 | show; fail "the database is '$status'"; }

# The password reaches this container as a file, the way a secret would; the
# key for mail stored encrypted from a folder, as maia-setup lays it out.
printf '%s\n' "$pass" >"$work/secret"
mkdir -p "$work/keys"
printf 'not a real key, but a key file all the same\n' >"$work/keys/blowfish.key"
chmod 0600 "$work/keys/blowfish.key"
t=$(now)
# shellcheck disable=SC2046 # one option per line
podman run -d --name web $(web_env) -p 127.0.0.1:18080:80 -p 127.0.0.1:18443:443 \
    -v "$work/secret:/run/secrets/maia-db-password:ro" -e MAIA_DB_PASSWORD_FILE=/run/secrets/maia-db-password \
    -e MAIA_URL_PATH=/mail -e MAIA_EXTRA_PATHS=/hosted-mail \
    -e MAIA_DEFAULT_LANGUAGE=en -e MAIA_INSTANCE_HOSTED_MAIL_DEFAULT_LANGUAGE=de \
    -e MAIA_ADMIN_TOOLS=1 \
    -e MAIA_KEY_FILE=/etc/maia/keys/blowfish.key -v "$work/keys:/etc/maia/keys:ro" \
    "$image" >/dev/null
base=http://127.0.0.1:18080
tls_base=https://127.0.0.1:18443

# --- 2 ------------------------------------------------------------------------------------
note "2. Two URL paths"
i=0
until curl -fsS -o /dev/null "$base/mail/favicon.ico" 2>/dev/null; do
    i=$((i + 1))
    if [ "$i" -ge 60 ]; then
        podman logs web 2>&1 | tail -n 30 | show
        fail "maia-web does not answer on port 18080 (published from port 80)"
        note "summary"; printf '%s\n' "$results" | sed '/^$/d'; exit "$failures"
    fi
    sleep 1
done
timed "maia-web, until it answered" "$t"
ok "maia-web answers, through the published port"
podman logs web 2>&1 | grep '^maia' | show
got=$(status "$base/")
case "$got" in
    30?\ */mail/) ok "/ redirects to /mail/" ;;
    *) fail "/ should redirect to /mail/, got: $got" ;;
esac
for path in mail hosted-mail; do
    page=$(curl -fsSL "$base/$path/login.php") || page=""
    if echo "$page" | grep -q 'id="loginform"'; then
        ok "/$path/login.php shows the login form"
    else
        echo "$page" | sed -e 's/<[^>]*>/ /g' | grep -v '^[[:space:]]*$' | head -n 15 | show
        fail "/$path/login.php has no login form"
    fi
    # The two paths were given different languages: the label of the password
    # field shows which settings a path used.
    case "$path" in mail) want="Password:" ;; *) want="Kennwort:" ;; esac
    if echo "$page" | grep -q "$want"; then
        ok "/$path uses its own settings (\"$want\")"
    else
        fail "/$path should show \"$want\""
    fi
done

# --- 3 ------------------------------------------------------------------------------------
note "3. HTTPS on port 443"
if curl -ksS "$tls_base/mail/login.php" | grep -q 'id="loginform"'; then
    ok "port 443 serves the login form over HTTPS"
else
    podman logs web 2>&1 | grep -i -e https -e certificate -e ssl | tail -n 8 | show
    fail "no login form over HTTPS on port 443"
fi
got=$(curl -ks -o /dev/null -w '%{http_code} %{redirect_url}' "$tls_base/")
case "$got" in
    30?\ "$tls_base/mail/") ok "over HTTPS, / redirects to /mail/ on the same port, still HTTPS" ;;
    *) fail "over HTTPS / should redirect to $tls_base/mail/, got: $got" ;;
esac
[ -n "$(session_cookie "$base/mail/welcome.php")" ] \
    || fail "welcome.php, asked for without a login, sets no session cookie to look at"
if secure_cookie "$tls_base/mail/welcome.php"; then
    ok "over HTTPS the session cookie is marked Secure"
else
    fail "over HTTPS the session cookie is not marked Secure"
fi
if secure_cookie "$base/mail/welcome.php"; then
    fail "over plain HTTP the session cookie is marked Secure"
elif secure_cookie -H 'X-Forwarded-Proto: https' "$base/mail/welcome.php"; then
    ok "over plain HTTP it is not, unless a reverse proxy says the visitor came by HTTPS"
else
    fail "behind a reverse proxy (X-Forwarded-Proto: https) the session cookie is not marked Secure"
fi
served=$(fingerprint web)
web_log=$(podman logs web 2>&1)
if [ -n "$served" ] && echo "$web_log" | grep -q -F "$served"; then
    ok "the certificate is self-signed, and the log has the fingerprint a browser would show"
else
    fail "the served certificate's fingerprint ($served) is not in the log"
fi
if echo "$web_log" | grep -q 'will be a different one after the container is re-created'; then
    ok "without a folder to keep it in, the log says the certificate will not last"
else
    fail "a maia-web without its folder does not say that the certificate is temporary"
fi

# --- 4 ------------------------------------------------------------------------------------
note "4. The certificate, with your folder"
own=$work/web-own
mkdir -p "$own"; chmod 0755 "$own"
start_web2() {
    podman rm -f -v web2 >/dev/null 2>&1
    # shellcheck disable=SC2046 # one option per line
    podman run -d --name web2 $(web_env) -e MAIA_DB_PASSWORD="$pass" \
        -e MAIA_DIR=/opt/maia -e MAIA_BASE_URL=https://mailcp.example.com/maia \
        -v "$own:/etc/maia/web" "$image" >/dev/null
    answering web2
}
start_web2 || fail "a second maia-web, with its folder, did not start"
first=$(fingerprint web2)
names=$(podman exec web2 sh -c 'openssl s_client -connect 127.0.0.1:443 </dev/null 2>/dev/null | openssl x509 -noout -ext subjectAltName' 2>/dev/null | tr -d '\n')
if [ -n "$first" ] && [ -s "$own/self-signed.pem" ] && [ -s "$own/self-signed.key" ] \
        && [ "$(stat -f %Lp "$own/self-signed.key")" = 600 ] \
        && podman logs web2 2>&1 | grep -q 'new file /opt/maia/web/self-signed.pem'; then
    ok "the self-signed certificate and its key (mode 600) are kept in the folder, and the log names them"
else
    ls -l "$own" | show
    fail "the self-signed certificate was not kept in the web folder"
fi
case "$names" in
    *DNS:mailcp.example.com*) ok "it carries the name from MAIA_BASE_URL" ;;
    *) fail "the self-signed certificate's names: '$names'" ;;
esac
if [ -s "$own/config.local.php" ] && [ -s "$own/php.ini" ]; then
    ok "the empty folder got its starter files (config.local.php, php.ini)"
else
    fail "no starter files in the web folder"
fi
start_web2 || fail "the second maia-web did not start again"
if [ -n "$first" ] && [ "$(fingerprint web2)" = "$first" ]; then
    ok "a new container on the same folder serves the same certificate"
else
    fail "a new container made a new certificate"
fi
cp "$certs/server.crt" "$own/fullchain.pem"
cp "$certs/server.key" "$own/privkey.pem"
chmod 0600 "$own/privkey.pem"
real=$(openssl x509 -in "$certs/server.crt" -noout -fingerprint -sha256 | sed 's/^[^=]*=//')
podman restart web2 >/dev/null 2>&1; answering web2
if [ "$(fingerprint web2)" = "$real" ] \
        && podman logs web2 2>&1 | grep -q 'HTTPS with your certificate, /opt/maia/web/fullchain.pem'; then
    ok "fullchain.pem and privkey.pem in the folder are served after a restart, and the log says so"
else
    podman logs web2 2>&1 | grep 'maia:' | tail -n 6 | show
    fail "the certificate from the folder is not the one served"
fi
cp "$certs/ca.key" "$own/privkey.pem"
podman restart web2 >/dev/null 2>&1; answering web2
if [ "$(fingerprint web2)" = "$first" ] && podman logs web2 2>&1 | grep -q 'are not a certificate and its'; then
    ok "with a key that does not fit, the self-signed certificate is served again and the log says why"
else
    fail "a mismatched key: the self-signed certificate is not served, or the log does not say why"
fi
# Your php.ini, read after the image's settings.
printf 'max_input_vars = 1234\n' >"$own/php.ini"
podman restart web2 >/dev/null 2>&1; answering web2
if [ "$(podman exec web2 php -r 'echo ini_get("max_input_vars");')" = 1234 ] \
        && podman logs web2 2>&1 | grep -q 'using your PHP settings'; then
    ok "a php.ini of yours is read after the image's settings, and the log says so"
else
    fail "the php.ini in the folder is not used"
fi
podman rm -f -v web2 >/dev/null 2>&1

# --- 5 ------------------------------------------------------------------------------------
note "5. What is never served; admin/configtest.php"
# (a template of the redesigned pages, or of the old ones in a source without them)
login_tpl=themes/common/templates/login.tpl
podman exec web test -e "/var/www/maia/$login_tpl" || login_tpl=themes/ocean_surf/templates/login.tpl
for denied in config.php.dist "$login_tpl" locale/en/smtp.php; do
    got=$(status "$base/mail/$denied")
    case "$got" in
        403*) ok "/mail/$denied is not served" ;;
        *) fail "/mail/$denied should be refused, got: $got" ;;
    esac
done
if page=$(curl -fsS "$base/mail/admin/configtest.php"); then
    text=$(printf '%s\n' "$page" | awk '{ gsub(/<\/tr>/, "\n"); gsub(/<[^>]*>/, " "); gsub(/[ \t]+/, " "); print }')
    if echo "$text" | grep 'FAILED' | show | grep .; then
        fail "admin/configtest.php reports failures (above)"
    else
        ok "admin/configtest.php reports no failures"
    fi
    if echo "$text" | grep -q -i 'mcrypt [a-z ]*version [0-9]'; then
        ok "admin/configtest.php finds PHP's mcrypt extension"
    else
        echo "$text" | grep -i -o 'mcrypt.\{0,120\}' | head -n 2 | show
        fail "admin/configtest.php does not find PHP's mcrypt extension"
    fi
    echo "$text" | grep -i -o -E 'PHP (version )?[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 | show
else
    fail "admin/configtest.php could not be fetched"
fi

# The PEAR modules Maia loads: installed by Composer from the lock file in
# Maia's source (files/composer), the same as in the Linux image, with no
# PEAR installer in the image.
if modules=$(podman exec web maia-web-modules 2>&1); then
    ok "maia-web-modules: the image has the modules of its lock file, and every file Maia loads is found"
    echo "$modules" | grep '^module ' | show
else
    echo "$modules" | show
    fail "maia-web-modules reports a problem with the PEAR modules (above)"
fi
# Nothing of PHP's settings loads them: Maia does, in core.php.
prepend=$(podman exec web php -r 'echo ini_get("auto_prepend_file");' 2>&1)
if [ -z "$prepend" ]; then
    ok "PHP's auto_prepend_file is not set: Maia loads the modules itself"
else
    fail "PHP's auto_prepend_file is set: $prepend"
fi
if podman exec web sh -c 'command -v pear || command -v pecl' >/dev/null 2>&1; then
    fail "the image has a PEAR installer: $(podman exec web sh -c 'command -v pear; command -v pecl' | tr '\n' ' ')"
else
    ok "the image has no PEAR installer (pear, pecl)"
fi
if podman exec web sh -c 'pkg query %n | grep -i pear' >/dev/null 2>&1; then
    fail "the image has PEAR packages of FreeBSD's: $(podman exec web sh -c 'pkg query %n | grep -i pear' | tr '\n' ' ')"
else
    ok "the image has none of FreeBSD's PEAR packages"
fi
# Under Apache: the page says where it finds the modules, and names versions
# that only Composer's loader knows.
rows=$(printf '%s\n' "${page:-}" | tr '\n' ' ' | awk '{ gsub(/<tr/, "\n<tr"); gsub(/<[^>]*>/, " "); gsub(/[ \t]+/, " "); print }')
log_version=$(echo "$modules" | awk '$1 == "module" && $2 == "pear/log" { print $3 }')
if echo "$rows" | grep -q '^ *PEAR modules from OK : Composer, in /usr/share/maia/vendor *$' \
        && [ -n "$log_version" ] && echo "$rows" | grep -q "^ *PEAR::Log OK : $log_version *\$"; then
    ok "admin/configtest.php, run by Apache, finds the modules in Composer's folder and names PEAR Log $log_version and the others' versions"
else
    fail "admin/configtest.php, run by Apache, does not find the modules in /usr/share/maia/vendor, or does not name PEAR Log ${log_version:-(version unknown)}"
fi
echo "$rows" | grep '^ *PEAR' | show

# --- 6 ------------------------------------------------------------------------------------
note "6. Logins"
got=$(curl -s -o /dev/null -w '%{http_code}' \
    -d 'username=nobody@example.com' -d 'pwd=wrong' -d 'super=' -d 'offset=0' \
    -d 'language=en' -d 'charset=UTF-8' -d 'submit=Login' "$base/hosted-mail/xlogin.php")
case "$got" in
    200) ok "a wrong password is refused" ;;
    *) fail "a login with a wrong password returned HTTP $got" ;;
esac
admin=admin@example.com
if created=$(podman exec web maia-create-admin --path /hosted-mail "$admin" 2>&1); then
    ok "maia-create-admin"
else
    echo "$created" | tail -n 10 | show
    fail "maia-create-admin"
fi
admin_pw=$(echo "$created" | sed -n 's/^  Password:  //p')
jar=$work/cookies
got=$(curl -s -o /dev/null -w '%{http_code}' -c "$jar" -b "$jar" \
    -d "username=$admin" --data-urlencode "pwd=$admin_pw" -d 'super=' -d 'offset=0' \
    -d 'language=en' -d 'charset=UTF-8' -d 'submit=Login' "$base/hosted-mail/xlogin.php")
case "$got" in
    30?) ok "the administrator can log in" ;;
    *) fail "the administrator's login returned HTTP $got" ;;
esac
got=$(curl -s -o /dev/null -w '%{http_code}' -b "$jar" "$base/hosted-mail/admindex.php")
case "$got" in
    200) ok "the administration pages open for that account" ;;
    *) fail "admindex.php returned HTTP $got for the administrator" ;;
esac
sessions=$(podman exec web sh -c 'ls /var/lib/maia-sessions | grep -c "^sess_"' 2>/dev/null)
if [ "${sessions:-0}" -gt 0 ]; then
    ok "PHP keeps its sessions in /var/lib/maia-sessions ($sessions)"
else
    fail "no session files in /var/lib/maia-sessions"
fi
if podman exec web maia-create-admin second@example.com >/dev/null 2>&1; then
    fail "a second maia-create-admin should be refused"
else
    ok "a second maia-create-admin is refused"
fi

# --- 7 ------------------------------------------------------------------------------------
note "7. Outgoing mail"
if podman exec web maia-mail-check --send web-starttls@example.net >"$work/mail.log" 2>&1 \
        && sink_saw web-starttls@example.net starttls '"maia"'; then
    ok "maia-mail-check --send: arrived over STARTTLS, with the login"
else
    grep -E 'PROBLEM|maia-mail-check:|rror' "$work/mail.log" | show; tail -n 5 "$work/mail.log" | show
    fail "maia-mail-check --send over STARTTLS"
fi
if podman exec -e MAIA_SMTP_SECURITY=ssl -e MAIA_SMTP_PORT=2465 web \
        maia-mail-check --send web-ssl@example.net >"$work/mail.log" 2>&1 \
        && sink_saw web-ssl@example.net ssl '"maia"'; then
    ok "and over SSL, with the login"
else
    tail -n 8 "$work/mail.log" | show
    fail "maia-mail-check --send over SSL"
fi
if podman exec web maia-mail-check --send-rescue web-rescue@example.net >"$work/mail.log" 2>&1 \
        && sink_saw web-rescue@example.net plain null; then
    ok "rescued mail goes to the server in System Configuration, as it is"
else
    tail -n 8 "$work/mail.log" | show
    fail "the rescue-route message did not arrive at the re-injection listener"
fi
if podman exec -e MAIA_SMTP_PASSWORD=wrong web maia-mail-check --send web-bad@example.net >/dev/null 2>&1; then
    fail "a wrong mail password should be reported"
elif sink_saw web-bad@example.net starttls '"maia"'; then
    fail "mail was accepted with a wrong password"
else
    ok "a wrong mail password is reported and nothing is sent"
fi

# --- 8 ------------------------------------------------------------------------------------
note "8. Health, the key, the log, stopping"
if podman exec web maia-web-healthcheck; then ok "maia-web-healthcheck passes"; else fail "maia-web-healthcheck fails"; fi
status=$(health web 120)
[ "$status" = healthy ] && ok "healthy, with nobody calling the check (maia_healthchecks)" \
    || fail "the container's health is '$status'"
[ "$(podman exec web stat -f '%Su %Lp' /run/maia-key/blowfish.key 2>/dev/null)" = "www 400" ] \
    && ok "MAIA_KEY_FILE: Apache's own copy (user www), 0400" || fail "no key copy for www"
version=$(podman exec web php -r 'echo PHP_VERSION;')
case "$version" in 8.5.*) ok "PHP $version" ;; *) fail "PHP is '$version', not 8.5" ;; esac
web_log=$(podman logs web 2>&1)
if echo "$web_log" | grep -q '"GET /mail/login.php HTTP/1.1" 200'; then
    ok "Apache's access log is in the container log"
else
    echo "$web_log" | tail -n 5 | show
    fail "no access log lines in the container log"
fi
if echo "$web_log" | grep -E 'PHP (Fatal|Parse) error|Uncaught' | show | grep .; then
    fail "PHP errors in the maia-web log (above)"
else
    ok "no PHP errors in the maia-web log"
fi
echo "$web_log" | grep -E 'PHP (Warning|Notice|Deprecated)' | sort | uniq -c | head -n 10 | show
t=$(now)
timeout -k 10 60 podman stop -t 30 web >/dev/null 2>&1
timed "podman stop" "$t"
code=$(podman inspect -f '{{.State.ExitCode}}' web)
if [ "$code" = 0 ] && [ $(($(now) - t)) -lt 20 ]; then
    ok "it stops at once, cleanly (SIGWINCH, Apache's graceful stop; exit 0)"
else
    podman logs web 2>&1 | tail -n 5 | show
    fail "podman stop: exit code $code after $(($(now) - t)) s"
fi
podman rm -f -v web >/dev/null 2>&1

# --- 9 ------------------------------------------------------------------------------------
note "9. Through Docker Compose, with the database"
podman rm -f -v db >/dev/null 2>&1
mkdir -p "$work/compose/opt/web" "$work/compose/opt/templates" "$work/compose/opt/keys"
cp "$root/compose.yaml" "$root/compose.freebsd.yaml" "$work/compose/"
cat >"$work/compose/.env" <<EOF
COMPOSE_PROFILES=database,web
COMPOSE_FILE=compose.yaml:compose.freebsd.yaml
MAIA_DIR=$work/compose/opt
MAIA_DB_PASSWORD=$pass
MAIA_SMTP_HOST=smtp.test
MAIA_BASE_URL=https://mail.example.com/maia/
MAIA_WEB_LISTEN=127.0.0.1:18081
MAIA_WEB_HTTPS_LISTEN=127.0.0.1:18444
MAIA_DATABASE_IMAGE=$db_image
MAIA_WEB_IMAGE=$image
EOF
t=$(now)
if (cd "$work/compose" && timeout -k 10 300 podman compose up -d) >"$work/up.log" 2>&1; then
    ok "podman compose up -d starts maia-database, then maia-web once it is healthy"
else
    tail -n 20 "$work/up.log" | show
    fail "podman compose up -d"
fi
cid=$(podman ps -q --filter label=com.docker.compose.service=maia-web | head -n 1)
i=0
until curl -fsS "http://127.0.0.1:18081/maia/login.php" 2>/dev/null | grep -q 'id="loginform"'; do
    i=$((i + 1)); [ "$i" -lt 60 ] || break; sleep 1
done
timed "Compose, until the login form came" "$t"
if [ "$i" -lt 60 ]; then
    ok "under Compose, the login form is at /maia/ on MAIA_WEB_LISTEN"
else
    podman logs "$cid" 2>&1 | tail -n 20 | show
    fail "under Compose, no login form on 127.0.0.1:18081"
fi
if curl -ksS "https://127.0.0.1:18444/maia/login.php" | grep -q 'id="loginform"'; then
    ok "and over HTTPS on MAIA_WEB_HTTPS_LISTEN"
else
    fail "under Compose, no login form over HTTPS on 127.0.0.1:18444"
fi
if [ -s "$work/compose/opt/web/self-signed.pem" ] && [ -s "$work/compose/opt/web/config.local.php" ]; then
    ok "the web folder under MAIA_DIR has the certificate and the starter files"
else
    fail "nothing was put in MAIA_DIR/web"
fi
[ "$(podman inspect -f '{{.HostConfig.RestartPolicy.Name}}' "$cid" 2>/dev/null)" = always ] \
    && ok "restart: always, from compose.freebsd.yaml" || fail "the restart policy is not always"
(cd "$work/compose" && timeout -k 10 120 podman compose down -v) >/dev/null 2>&1

note "time"
printf '%s\n' "$times" | sed '/^$/d'
note "summary"
printf '%s\n' "$results" | sed '/^$/d'
echo
if [ "$failures" = 0 ]; then echo "Every check passed."; else echo "$failures check(s) failed."; fi
exit "$failures"
