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
