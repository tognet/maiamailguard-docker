# Shell helpers shared by the Maia container entrypoints. Sourced, not run.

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

# maia_host_path PATH
#   A path in one of those folders as the person running Docker knows it:
#   under MAIA_DIR on the host. Any other path is printed as it is. Used in
#   log messages.
maia_host_path() {
    _maia_etc=${MAIA_ETC_DIR:-/etc/maia}
    if [ -n "${MAIA_DIR:-}" ]; then
        for _maia_folder in web cron scan mx templates spamassassin tls; do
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
#   SOURCE defaults to the image's copy, /usr/share/maia/local/FOLDER/NAME.
#   Does nothing when the folder is not mounted or cannot be written to.
maia_populate() {
    _maia_dir=${MAIA_ETC_DIR:-/etc/maia}/$1
    _maia_src=${3:-${MAIA_LOCAL_DIR:-/usr/share/maia/local}/$1/$2}
    [ -d "$_maia_dir" ] || return 0
    if [ -e "$_maia_dir/$2" ] || [ -L "$_maia_dir/$2" ]; then
        return 0
    fi
    # Written under another name first and then renamed without replacing, so
    # two containers that share a folder never see half a file or overwrite
    # each other.
    _maia_tmp=$_maia_dir/.$2.$$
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

# maia_spamassassin_local
#   maia-cron and maia-scan: your own SpamAssassin settings, local.cf in the
#   shared spamassassin folder. The file may be root-only on the host; the copy
#   is readable by the maia user. SpamAssassin reads it after the generated
#   Bayes settings, so its lines win.
maia_spamassassin_local() {
    maia_populate spamassassin local.cf
    _maia_sa=$(maia_local spamassassin local.cf spamassassin-local.cf)
    [ -n "$_maia_sa" ] || return 0
    install -o root -g maia -m 0640 "$_maia_sa" /etc/spamassassin/local.cf
    if maia_has_settings "$_maia_sa"; then
        echo "maia: using your SpamAssassin settings, $(maia_host_path "$_maia_sa")" >&2
    fi
}

# maia_db_env
#   Checks the database settings, fills in the defaults that depend on the
#   database type, and says in the log which database this container will use.
#   MAIA_DB_TYPE ends up as "mysql" (MariaDB or MySQL) or "pgsql" (PostgreSQL).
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
