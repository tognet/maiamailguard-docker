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
