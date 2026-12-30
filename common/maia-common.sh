# Shell helpers shared by the Maia container entrypoints. Sourced, not run.

# What differs between the Linux and FreeBSD images: MAIA_OS, locations, and
# helpers in place of commands only one of them has.
. "${MAIA_LIB_DIR:-/usr/local/lib/maia}/platform.sh"

# maia_file_env NAME
#   Docker-secret style setting: if NAME_FILE is set, NAME becomes the contents
#   of that file. Read here, as root, so the file need not be readable by the
#   unprivileged user the service runs as.
maia_file_env() {
    _maia_var=$1
    eval "_maia_file=\${${_maia_var}_FILE:-}"
    [ -n "$_maia_file" ] || return 0
    if [ ! -r "$_maia_file" ]; then
        echo "maia: cannot read ${_maia_var}_FILE ($_maia_file)" >&2
        exit 1
    fi
    eval "${_maia_var}=\$(cat \"\$_maia_file\")"
    export "${_maia_var?}"
    unset "${_maia_var}_FILE"
}

# --- your own files ---------------------------------------------------------
# Compose mounts one folder of /opt/maia (MAIA_DIR) at /etc/maia/FOLDER in
# each container: web, cron, scan, mx, and the shared templates and
# spamassassin. The helpers below fill such a folder on first use and find the
# files in it.

# maia_install_key USER
#   Mail stored encrypted (MAIA_KEY_FILE): maiad, process-quarantine.pl and the
#   web interface read the key from /run/maia-key/blowfish.key, a copy made
#   here, as root, that only USER can read. So the file can be root-only on the
#   host, and each container's own user reads its copy. Without MAIA_KEY_FILE
#   there is no copy. A key file that cannot be read stops the container; what
#   is in it is checked by maiad and the others when they read it.
maia_install_key() {
    rm -rf /run/maia-key
    [ -n "${MAIA_KEY_FILE:-}" ] || return 0
    if [ ! -f "$MAIA_KEY_FILE" ] || [ ! -r "$MAIA_KEY_FILE" ]; then
        echo "maia: MAIA_KEY_FILE: $(maia_host_path "$MAIA_KEY_FILE") is not a file this container can read" >&2
        exit 1
    fi
    install -d -o "$1" -m 0500 /run/maia-key
    install -o "$1" -m 0400 "$MAIA_KEY_FILE" /run/maia-key/blowfish.key
    echo "maia: mail is stored encrypted, with the key in $(maia_host_path "$MAIA_KEY_FILE")" >&2
}

# maia_host_path PATH
#   A path in one of those folders as the person running Docker knows it:
#   under MAIA_DIR on the host. Any other path is printed as it is. Used in
#   log messages.
maia_host_path() {
    _maia_etc=${MAIA_ETC_DIR:-/etc/maia}
    if [ -n "${MAIA_DIR:-}" ]; then
        for _maia_folder in web cron scan mx templates spamassassin tls keys; do
            case "$1" in
                "$_maia_etc/$_maia_folder" | "$_maia_etc/$_maia_folder"/*)
                    printf '%s\n' "${MAIA_DIR%/}/${1#"$_maia_etc"/}"
                    return 0
                    ;;
            esac
        done
    fi
    printf '%s\n' "$1"
}

# maia_populate FOLDER NAME [SOURCE]
#   Puts the starter file NAME into the mounted folder /etc/maia/FOLDER if the
#   folder has no file by that name. A file that is there is never touched.
#   NAME may be in a folder below it (channel.d/KAM_channel.conf.example),
#   which is made when it is not there, owned as FOLDER is.
#   SOURCE defaults to the image's copy, /usr/share/maia/local/FOLDER/NAME.
#   Does nothing when the folder is not mounted or cannot be written to.
maia_populate() {
    _maia_dir=${MAIA_ETC_DIR:-/etc/maia}/$1
    _maia_src=${3:-${MAIA_LOCAL_DIR:-/usr/share/maia/local}/$1/$2}
    [ -d "$_maia_dir" ] || return 0
    if [ -e "$_maia_dir/$2" ] || [ -L "$_maia_dir/$2" ]; then
        return 0
    fi
    case "$2" in
        */*)
            if [ ! -d "$_maia_dir/${2%/*}" ]; then
                mkdir "$_maia_dir/${2%/*}" 2>/dev/null || return 0
                chmod 0755 "$_maia_dir/${2%/*}"
                # Owned as the folder it is in, so that whoever can add
                # files there can add them here too (stat -c on Linux, -f
                # on FreeBSD).
                if _maia_owner=$(stat -c '%u:%g' "$_maia_dir" 2>/dev/null || stat -f '%u:%g' "$_maia_dir" 2>/dev/null); then
                    chown "$_maia_owner" "$_maia_dir/${2%/*}" 2>/dev/null || true
                fi
            fi
            ;;
    esac
    # Written under another name first and then renamed without replacing, so
    # two containers that share a folder never see half a file or overwrite
    # each other.
    case "$2" in
        */*) _maia_tmp=$_maia_dir/${2%/*}/.${2##*/}.$$ ;;
        *) _maia_tmp=$_maia_dir/.$2.$$ ;;
    esac
    if cp "$_maia_src" "$_maia_tmp" 2>/dev/null; then
        chmod 0644 "$_maia_tmp"
        mv -n "$_maia_tmp" "$_maia_dir/$2" 2>/dev/null || true
        if [ ! -e "$_maia_tmp" ]; then
            echo "maia: new file $(maia_host_path "$_maia_dir/$2")" >&2
        fi
    fi
    rm -f "$_maia_tmp"
    return 0
}

# maia_local FOLDER NAME [OLDNAME]
#   Prints the path of your own file NAME: /etc/maia/FOLDER/NAME, or else
#   /etc/maia/OLDNAME, where such a file was mounted by itself before the
#   folders existed. Prints nothing when there is neither.
maia_local() {
    _maia_etc=${MAIA_ETC_DIR:-/etc/maia}
    if [ -f "$_maia_etc/$1/$2" ]; then
        printf '%s\n' "$_maia_etc/$1/$2"
    elif [ -n "${3:-}" ] && [ -f "$_maia_etc/$3" ]; then
        printf '%s\n' "$_maia_etc/$3"
    fi
    return 0
}

# maia_has_settings FILE
#   True when FILE holds anything besides comments (# or ;) and empty lines:
#   a starter file nobody has edited holds nothing else.
maia_has_settings() {
    grep -q -v -E '^[[:space:]]*([#;].*)?$' "$1" 2>/dev/null
}

# maia_spamassassin_files
#   maia-cron and maia-scan: your own SpamAssassin files. Every .cf (settings
#   and rules), .pre (which plugins are loaded) and .pm (plugins) in the shared
#   spamassassin folder is copied to SpamAssassin's own folder
#   ($MAIA_SPAMASSASSIN_ETC: /etc/spamassassin on Linux,
#   /usr/local/etc/mail/spamassassin on FreeBSD), where SpamAssassin reads it.
#
#   - A file of yours replaces the image's file of the same name; the log
#     names it. When your file is gone again, the image's comes back.
#   - The files this image writes itself keep their names to themselves.
#   - The files may be root-only on the host; the copies are readable by the
#     maia user.
#   - Afterwards SpamAssassin is asked what it makes of the result
#     (spamassassin --lint). Its complaints go to the log; the container
#     starts all the same, with whatever SpamAssassin could read.
maia_spamassassin_files() {
    maia_populate spamassassin local.cf
    _maia_sa_dir=${MAIA_ETC_DIR:-/etc/maia}/spamassassin
    _maia_sa_dist=/usr/share/maia/spamassassin-dist
    _maia_sa_list=$MAIA_SPAMASSASSIN_ETC/.maia-yours
    _maia_sa_lint=0

    # Take back what the last start put there, so that a file removed from
    # the folder is removed here too.
    if [ -f "$_maia_sa_list" ]; then
        while IFS= read -r _maia_sa_name; do
            [ -n "$_maia_sa_name" ] || continue
            rm -f "$MAIA_SPAMASSASSIN_ETC/$_maia_sa_name"
            if [ -f "$_maia_sa_dist/$_maia_sa_name" ]; then
                cp -p "$_maia_sa_dist/$_maia_sa_name" "$MAIA_SPAMASSASSIN_ETC/$_maia_sa_name"
            fi
        done <"$_maia_sa_list"
    fi
    : >"$_maia_sa_list"

    for _maia_sa in "$_maia_sa_dir"/*.cf "$_maia_sa_dir"/*.pre "$_maia_sa_dir"/*.pm; do
        [ -f "$_maia_sa" ] || continue
        _maia_sa_name=${_maia_sa##*/}
        case "$_maia_sa_name" in
            10_maia_*.cf | maia.pre | maia-*.pre)
                echo "maia: $(maia_host_path "$_maia_sa") is not used: this image writes a file of that name itself" >&2
                continue ;;
            *[!A-Za-z0-9._-]* | .*)
                echo "maia: $(maia_host_path "$_maia_sa") is not used: file names here may hold letters, digits and . _ - only" >&2
                continue ;;
        esac
        install -o root -g maia -m 0640 "$_maia_sa" "$MAIA_SPAMASSASSIN_ETC/$_maia_sa_name"
        echo "$_maia_sa_name" >>"$_maia_sa_list"
        # The starter local.cf holds only comments: nothing to report.
        if [ "$_maia_sa_name" = local.cf ] && ! maia_has_settings "$_maia_sa"; then
            continue
        fi
        _maia_sa_lint=1
        if [ "$_maia_sa_name" != local.cf ] && [ -f "$_maia_sa_dist/$_maia_sa_name" ]; then
            echo "maia: using your $(maia_host_path "$_maia_sa") in place of the image's $_maia_sa_name" >&2
        else
            echo "maia: using your SpamAssassin file $(maia_host_path "$_maia_sa")" >&2
        fi
    done

    # A local.cf mounted by itself, from before the folders existed.
    if [ ! -f "$_maia_sa_dir/local.cf" ] && [ -f "${MAIA_ETC_DIR:-/etc/maia}/spamassassin-local.cf" ]; then
        install -o root -g maia -m 0640 "${MAIA_ETC_DIR:-/etc/maia}/spamassassin-local.cf" "$MAIA_SPAMASSASSIN_ETC/local.cf"
        echo local.cf >>"$_maia_sa_list"
        _maia_sa_lint=1
        echo "maia: using your SpamAssassin settings, ${MAIA_ETC_DIR:-/etc/maia}/spamassassin-local.cf" >&2
    fi

    if [ "$_maia_sa_lint" = 1 ] && [ "${MAIA_SA_LINT:-1}" != 0 ]; then
        if ! _maia_sa_out=$(maia-as-maia spamassassin --lint 2>&1); then
            printf '%s\n' "$_maia_sa_out" | sed 's/^/maia: spamassassin --lint: /' >&2
            echo "maia: SpamAssassin has complaints about its configuration with your files (above). It runs with what it could read." >&2
        fi
    fi
    return 0
}

# maia_db_env
#   Checks the database settings, fills in the defaults that depend on the
#   database type, and says in the log which database this container will use.
#   MAIA_DB_TYPE ends up as "mysql" (MariaDB or MySQL) or "pgsql" (PostgreSQL).
# maia_db_password_check
#   Stops the container when MAIA_DB_PASSWORD is still the example from
#   .env.example, which anyone can read.
maia_db_password_check() {
    [ "${MAIA_DB_PASSWORD:-}" = change-this-password ] || return 0
    echo "maia: MAIA_DB_PASSWORD is still change-this-password, the example from .env.example," >&2
    echo "      which anyone can read. Run ./maia-setup: it makes up a password and writes it" >&2
    echo "      to .env. Then docker compose up -d; maia-database sets its account to the" >&2
    echo "      new password when it starts. (A database server of your own needs the new" >&2
    echo "      password set there as well.)" >&2
    exit 1
}

maia_db_env() {
    case "$(printf '%s' "${MAIA_DB_TYPE:-mysql}" | tr '[:upper:]' '[:lower:]')" in
        mysql | mariadb)
            MAIA_DB_TYPE=mysql
            : "${MAIA_DB_PORT:=3306}"
            ;;
        pgsql | pg | postgres | postgresql)
            MAIA_DB_TYPE=pgsql
            : "${MAIA_DB_PORT:=5432}"
            ;;
        *)
            echo "maia: MAIA_DB_TYPE must be mysql (MariaDB, MySQL) or pgsql (PostgreSQL), not '${MAIA_DB_TYPE}'" >&2
            exit 1
            ;;
    esac
    if [ -z "${MAIA_DB_HOST:-}" ]; then
        echo "maia: MAIA_DB_HOST is not set for this container" >&2
        exit 1
    fi
    : "${MAIA_DB_NAME:=maia}" "${MAIA_DB_USER:=maia}"
    maia_db_password_check
    export MAIA_DB_TYPE MAIA_DB_HOST MAIA_DB_PORT MAIA_DB_NAME MAIA_DB_USER
    echo "maia: database: ${MAIA_DB_TYPE}, ${MAIA_DB_USER}@${MAIA_DB_HOST}:${MAIA_DB_PORT}/${MAIA_DB_NAME}" >&2
}

# maia_smtp_env
#   Checks the outgoing mail settings (MAIA_SMTP_*), fills in the port that goes
#   with the kind of encryption, and says in the log where mail will go.
#   MAIA_SMTP_HOST is required: it is the server digests, reminders and
#   new-account mail are sent through. The inbound mail server (maia-mx) is not
#   for that; only mail released from the quarantine goes back through it.
maia_smtp_env() {
    maia_file_env MAIA_SMTP_PASSWORD
    if [ -z "${MAIA_SMTP_HOST:-}" ]; then
        echo "maia: MAIA_SMTP_HOST is not set. It names the mail server Maia sends its own mail" >&2
        echo "      through, and is necessary in order to send out digests, reminders and" >&2
        echo "      new-account mail. Set it together with MAIA_SMTP_SECURITY (starttls, ssl or" >&2
        echo "      none), MAIA_SMTP_PORT and, if the server wants a login, MAIA_SMTP_USER and" >&2
        echo "      MAIA_SMTP_PASSWORD." >&2
        exit 1
    fi
    MAIA_SMTP_SECURITY=$(printf '%s' "${MAIA_SMTP_SECURITY:-starttls}" | tr '[:upper:]' '[:lower:]')
    case "$MAIA_SMTP_SECURITY" in
        none) : "${MAIA_SMTP_PORT:=25}" ;;
        starttls) : "${MAIA_SMTP_PORT:=587}" ;;
        ssl) : "${MAIA_SMTP_PORT:=465}" ;;
        *)
            echo "maia: MAIA_SMTP_SECURITY must be none, starttls or ssl, not '${MAIA_SMTP_SECURITY}'" >&2
            exit 1
            ;;
    esac
    export MAIA_SMTP_HOST MAIA_SMTP_SECURITY MAIA_SMTP_PORT
    echo "maia: outgoing mail: digests, reminders and new-account mail through ${MAIA_SMTP_HOST} port ${MAIA_SMTP_PORT} (${MAIA_SMTP_SECURITY}${MAIA_SMTP_USER:+, login as ${MAIA_SMTP_USER}}); mail released from the quarantine through the server in System Configuration" >&2
    if [ "$MAIA_SMTP_SECURITY" = none ] && [ -n "${MAIA_SMTP_USER:-}" ]; then
        echo "maia: warning: MAIA_SMTP_SECURITY=none sends the mail login without encryption" >&2
    fi
}

# maia_check_image
#   What this container can say of its image and its memory, for maia-setup
#   --check: lines of a word (ok, warn, bad, note, or do: what helps) and a
#   text, as the images' own maia-...-check programs print them.
maia_check_image() {
    # When packages were last installed: the image is built from them, and
    # nothing updates them inside a container.
    _maia_pkgs=/var/lib/dpkg/status
    [ -e "$_maia_pkgs" ] || _maia_pkgs=/var/db/pkg/local.sqlite
    _maia_when=$(stat -c %Y "$_maia_pkgs" 2>/dev/null || stat -f %m "$_maia_pkgs" 2>/dev/null) || _maia_when=""
    if [ -n "$_maia_when" ]; then
        _maia_days=$((($(date +%s) - _maia_when) / 86400))
        if [ "$_maia_days" -gt 45 ]; then
            echo "warn its system packages are of $_maia_days days ago: security updates since then are not in it"
            echo "do docker compose build --pull --no-cache, then docker compose up -d (docs/production.md, \"Updating\")"
        else
            echo "ok its system packages are of $([ "$_maia_days" -lt 1 ] && echo today || echo "$_maia_days days ago")"
        fi
    fi
    # Processes the kernel stopped at the container's memory ceiling (Linux).
    _maia_oom=$(sed -n 's/^oom_kill //p' /sys/fs/cgroup/memory.events 2>/dev/null) || _maia_oom=""
    case "$_maia_oom" in
        "" | 0 | *[!0-9]*) ;;
        *)
            echo "warn at its memory ceiling, $_maia_oom of its processes were stopped since it started"
            [ "$1" = maia-scan ] && echo "do raise MAIA_SCAN_MEMORY, or lower MAIA_SCAN_PROCESSES: ./maia-setup proposes both"
            ;;
    esac
    return 0
}

# maia_check_certificate CERT KEY WHAT WITHOUT
#   For the maia-...-check programs: whether a certificate of yours is there,
#   goes with its key, and how long it is good for. WITHOUT says what follows
#   from having none.
maia_check_certificate() {
    _maia_cert=$(maia_host_path "$1")
    if [ ! -e "$1" ] && [ ! -e "$2" ]; then
        echo "note there is no $_maia_cert: $4"
        return 0
    fi
    command -v openssl >/dev/null 2>&1 || { echo "note $3 is not looked at: this image has no openssl"; return 0; }
    if ! _maia_end=$(openssl x509 -in "$1" -noout -enddate 2>/dev/null); then
        echo "bad $3, $_maia_cert, cannot be read"
        echo "do it has to be a real file in PEM form, not a link that leads out of the folder"
        return 0
    fi
    _maia_ck=$(openssl x509 -in "$1" -noout -pubkey 2>/dev/null)
    _maia_kk=$(openssl pkey -in "$2" -passin pass: -pubout 2>/dev/null)
    if [ -z "$_maia_kk" ] || [ "$_maia_ck" != "$_maia_kk" ]; then
        echo "bad $3, $_maia_cert, and the key $(maia_host_path "$2") do not go together"
        echo "do copy both from the same place, at the same time; the key must have no passphrase"
        return 0
    fi
    _maia_end=${_maia_end#*=}
    if ! openssl x509 -in "$1" -noout -checkend 0 >/dev/null 2>&1; then
        echo "bad $3 has run out: $_maia_end ($_maia_cert)"
        echo "do renew it, copy it there, and restart the container"
    elif ! openssl x509 -in "$1" -noout -checkend 1296000 >/dev/null 2>&1; then
        echo "warn $3 runs out within 15 days: $_maia_end ($_maia_cert)"
        echo "do renew it, copy it there, and restart the container; see that this happens by itself from now on"
    else
        echo "ok $3 is good until $_maia_end"
    fi
}
