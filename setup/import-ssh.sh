# frontend/import-ssh.sh: the old hosts of an earlier Maia Mailguard, reached
# over ssh (./install --import USER@HOST, docs/import.txt). Read by
# frontend/import.sh.
#
# An old host is named by a login there: USER@HOST, or ssh://USER@HOST:PORT.
# maia-export is taken there, into a folder of that user's own, and run as
# root: with sudo, doas or su where the login is not root's. Its file comes
# back the same way, and the folder there is removed. What is asked for on the
# way, a password or whether the host's key is right, ssh, sudo and su ask for
# themselves, on the terminal: nothing here sees it.
#
# Where the installer was itself started with sudo or doas, ssh runs as the
# user who did so: the keys and the settings in ~/.ssh are theirs.
#
# One connection to each host serves for all of it, and stays open until the
# old database has been copied, which can go through it too. ssh-logins, in
# import_in and then in import_home, has a line for each, with tabs between:
#
#   HOST    the old host, as maia-export names it
#   LOGIN   the login, as it was given
#   HOW     "old" where the server knows only methods that ssh does not use
#           by itself any more, or "-"
#   DIR     the folder of the open connection
#
# old-database (frontend/import-db.sh) has two lines more:
#
#   there    the old database's server, as the old host calls it
#   through  the old host that is gone through, where that is needed
ssh_dir= ssh_there= ssh_how=

import_ssh_file() { if [ -n "$import_in" ]; then echo "$import_in/ssh-logins"; else echo "$import_home/ssh-logins"; fi; }
# import_ssh_batch: is there nobody who could be asked?
import_ssh_batch() { [ "${MAIA_INSTALL_UNATTENDED:-${UNATTENDED:-0}}" = 1 ] || ! ( : </dev/tty ) 2>/dev/null; }

# import_ssh_login LOGIN: read into ssh_user, ssh_host and ssh_port, and
# ssh_name for people. Status 1, with $problem, where it is none.
import_ssh_login() {
    _sl=${1#ssh://}
    _sl=${_sl%/}
    ssh_name=$_sl ssh_user= ssh_port=
    case "$_sl" in *@*) ssh_user=${_sl%@*} _sl=${_sl##*@} ;; esac
    case "$_sl" in
    *"]:"*) ssh_port=${_sl##*:} _sl=${_sl%:*} ;;
    *:*:*) ;;
    *:*) ssh_port=${_sl##*:} _sl=${_sl%:*} ;;
    esac
    ssh_host=$(printf '%s' "$_sl" | tr -d '][')
    problem="'$ssh_name' is not a login that ssh can use: name it as you@old-host, or ssh://you@old-host:PORT."
    case "$ssh_host" in "" | -* | *[!A-Za-z0-9._:-]*) return 1 ;; esac
    case "$ssh_user" in -* | *[!A-Za-z0-9._@+-]*) return 1 ;; esac
    case "$ssh_port" in *[!0-9]*) return 1 ;; esac
    problem=
    # whose ssh it is
    ssh_as=
    if [ "$(id -u)" = 0 ]; then
        for _su in "${SUDO_USER:-}" "${DOAS_USER:-}"; do
            case "$_su" in "" | root | -* | *[!A-Za-z0-9._@+-]*) continue ;; esac
            if id "$_su" >/dev/null 2>&1; then ssh_as=$_su; break; fi
        done
    fi
}
# import_ssh OPTIONS [COMMAND]: ssh to that host, with more options (words
# without spaces). A command is read by the login's shell there, which can be
# csh: it is one word here, and "sh -c '...'" for all but the plainest.
import_ssh() {
    _xo=$1
    shift
    # (a server from before 2016 knows an RSA key's signature in its old form alone,
    # which ssh does not offer by itself any more. It is only used there.)
    # shellcheck disable=SC2086
    set -- ssh -a -x -o "ControlPath=$ssh_dir/c/s" -o ServerAliveInterval=30 -o PermitLocalCommand=no -o RemoteCommand=none \
        -o PubkeyAcceptedKeyTypes=+ssh-rsa \
        ${ssh_port:+-p "$ssh_port"} ${ssh_user:+-l "$ssh_user"} $ssh_how $_xo "$ssh_host" "$@"
    if [ -z "$ssh_as" ]; then
        "$@"
        return
    fi
    if [ -n "${SSH_AUTH_SOCK:-}" ]; then set -- env "SSH_AUTH_SOCK=$SSH_AUTH_SOCK" "$@"; fi
    if [ "$ssh_as" = "${SUDO_USER:-}" ] && command -v sudo >/dev/null 2>&1; then
        sudo -H -u "$ssh_as" "$@"
        return
    fi
    # (doas lets root become another only where doas.conf says so)
    for _xw in "$@"; do printf "'%s' " "$(printf '%s' "$_xw" | sed "s/'/'\\\\''/g")"; done >"$ssh_dir/run"
    chmod 644 "$ssh_dir/run"
    su "$ssh_as" -c "sh $ssh_dir/run"
}
# import_ssh_old: the options that let ssh talk to a server of about 2010, of
# those that the ssh here still has
import_ssh_old() {
    for _oq in "kex KexAlgorithms diffie-hellman-group14-sha1 diffie-hellman-group-exchange-sha1 diffie-hellman-group1-sha1" \
        "key HostKeyAlgorithms ssh-rsa ssh-dss" \
        "cipher Ciphers aes128-cbc 3des-cbc" "mac MACs hmac-sha1 hmac-md5"; do
        # shellcheck disable=SC2086
        set -- $_oq
        _ok=$1 _on=$2 _ol=
        shift 2
        for _oa in "$@"; do
            if ssh -Q "$_ok" 2>/dev/null | grep -x -e "$_oa" >/dev/null; then _ol="$_ol,$_oa"; fi
        done
        [ -z "$_ol" ] || printf ' -o %s=+%s' "$_on" "${_ol#,}"
    done
}
# import_ssh_open [old]: the connection. Status 1, with $problem.
import_ssh_open() {
    ssh_how=
    [ "${1:-}" != old ] || ssh_how=$(import_ssh_old)
    if ! command -v ssh >/dev/null 2>&1; then
        problem="There is no ssh on this host. Install it (the package openssh, openssh-client or openssh-clients), or bring the files of maia-export here yourself."
        return 1
    fi
    ssh_dir=$(mktemp -d /tmp/maia-ssh.XXXXXX) && chmod 711 "$ssh_dir" && mkdir "$ssh_dir/c" && chmod 700 "$ssh_dir/c" || { problem="No temporary folder could be made."; return 1; }
    [ -z "$ssh_as" ] || chown "$ssh_as" "$ssh_dir/c"
    _ob=
    if import_ssh_batch; then _ob="-o BatchMode=yes"; fi
    while :; do
        # (what it says goes into a file, also later, as of a port it may not forward)
        if import_ssh "$_ob -E $ssh_dir/c/log -o ClearAllForwardings=yes -o ConnectTimeout=30 -o ControlMaster=yes -o ControlPersist=4h" true </dev/null >/dev/null 2>"$ssh_dir/said" \
            && import_ssh "-O check" </dev/null >/dev/null 2>&1; then
            return 0
        fi
        cat "$ssh_dir/c/log" >>"$ssh_dir/said" 2>/dev/null
        rm -f "$ssh_dir/c/log"
        _os=$(tr -d '\r' <"$ssh_dir/said" | grep . | tail -n 1)
        [ -z "$ssh_how" ] && grep -E 'no matching (host key type|key exchange method|cipher|MAC)' "$ssh_dir/said" >/dev/null || break
        if import_ssh_batch; then
            [ "${MAIA_IMPORT_OLD_SSH:-0}" = 1 ] || { _os="$_os (MAIA_IMPORT_OLD_SSH=1 allows such old methods for this connection)"; break; }
        else
            echo
            warn "$ssh_name has an old ssh server. It knows only methods that ssh does not use"
            warn "by itself any more, as they are weak: $(printf '%s\n' "$_os" | sed 's/.*[Tt]heir offer: //')"
            ask "Allow them, for this connection alone? [Y/n]"
            read -r _oa || _oa=n
            case "$_oa" in [Nn]*) _os="its old ssh server was not to be used"; break ;; esac
        fi
        ssh_how=$(import_ssh_old)
    done
    # (the last line says that it did not work, and one before it often why)
    grep -v -e 'Permanently added' -e '^[^A-Za-z]*$' "$ssh_dir/said" | sed '$d' | cut -c1-200 | sed 's/^/  /'
    _os=${_os%.}
    problem="No login on $ssh_name over ssh${ssh_as:+ (as $ssh_as here)}: ${_os:-it did not say why}."
    case "$_os" in
    *"ermission denied"*)
        [ "$ssh_user" != root ] || problem="$problem Many systems let nobody log in as root over ssh: name your own account there, and sudo, doas or su is used on it." ;;
    *"error in libcrypto"* | *"no matching"* | *"ad key types"* | *"rypto"*)
        problem="$problem This system may not allow what the old server needs at all. Bring the files of maia-export here yourself (docs/import.txt)." ;;
    esac
    rm -rf "${ssh_dir:?}"
    ssh_dir=
    return 1
}
# import_ssh_note HOST LOGIN: the connection that is open, for later
import_ssh_note() {
    _nf=$(import_ssh_file)
    if [ -f "$_nf" ]; then awk -F "$import_tab" -v h="$1" '$1 != h' "$_nf" >"$_nf.new"; else : >"$_nf.new"; fi
    printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$(if [ -n "$ssh_how" ]; then echo old; else echo -; fi)" "$ssh_dir" >>"$_nf.new"
    chmod 600 "$_nf.new"
    mv -f "$_nf.new" "$_nf"
}
import_ssh_field() { awk -F "$import_tab" -v h="$1" -v n="$2" '$1 == h { v = $n } END { print v }' "$(import_ssh_file)" 2>/dev/null; }
import_ssh_hosts() { cut -f 1 "$(import_ssh_file)" 2>/dev/null; }
# import_ssh_use HOST: that old host's connection: the one that is open, or a new
# one. Status 1, with $problem.
import_ssh_use() {
    _ul=$(import_ssh_field "$1" 2)
    [ -n "$_ul" ] || { problem="No login is known for $1."; return 1; }
    import_ssh_login "$_ul" || return 1
    ssh_dir=$(import_ssh_field "$1" 4) _uh=$(import_ssh_field "$1" 3) ssh_how=
    [ "$_uh" != old ] || ssh_how=$(import_ssh_old)
    if [ -n "$ssh_dir" ] && [ -d "$ssh_dir/c" ] && import_ssh "-O check" </dev/null >/dev/null 2>&1; then return 0; fi
    case "$ssh_dir" in /tmp/maia-ssh.*) rm -rf "${ssh_dir:?}" ;; esac
    echo "Logging in on $ssh_name with ssh."
    import_ssh_open "$_uh" || return 1
    import_ssh_note "$1" "$_ul"
}
# import_ssh_close [HOST]: all connections, but for that host's
import_ssh_close() {
    if [ -n "$ssh_there" ] && [ -n "$ssh_dir" ]; then import_ssh "" "rm -rf $ssh_there" </dev/null >/dev/null 2>&1; fi
    ssh_there=
    for _cd in $(awk -F "$import_tab" -v h="${1:-}" '$1 != h { print $4 }' "$(import_ssh_file)" 2>/dev/null) "${ssh_dir:-}"; do
        case "$_cd" in /tmp/maia-ssh.*) ;; *) continue ;; esac
        [ -z "${1:-}" ] || [ "$_cd" != "$(import_ssh_field "$1" 4)" ] || continue
        [ -d "$_cd" ] || continue
        # (over its socket alone: the host's name does not matter)
        if [ -S "$_cd/c/s" ]; then ssh -o "ControlPath=$_cd/c/s" -O exit "${ssh_host:-old-host}" </dev/null >/dev/null 2>&1; fi
        rm -rf "${_cd:?}"
    done
    ssh_dir=
}

# --------------------------------------------------------------------------
# What an old host is set up with
# --------------------------------------------------------------------------
# import_ssh_run OPTIONS: what is run on the old host: maia-export with OPTIONS,
# as root. It is for shells of about 2008, as maia-export is.
import_ssh_run() {
    if import_ssh_batch; then _rb=1; else _rb=0; fi
    echo "d=$ssh_there o='$1' batch=$_rb"
    cat <<'RUN'
PATH=$PATH:/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:/usr/bin:/bin:/usr/pkg/sbin:/usr/pkg/bin
export PATH
if [ "${1:-}" = go ]; then
    echo ran >"$d/ran"
    sh "$d/maia-export" $o --out "$d" --owner "$2" 2>"$d/why"
    st=$?
    cat "$d/why"
    chmod 644 "$d/why"
    exit "$st"
fi
me=$(id -u)
[ "$me" != 0 ] || exec sh "$d/run" go 0
here=$(hostname 2>/dev/null || uname -n)
who=$(id -un 2>/dev/null || echo you)
echo "maia-export has to be root on $here. It only reads, and changes nothing there."
# (first what needs no password)
for how in sudo doas; do
    "$how" -n true >/dev/null 2>&1 </dev/null || continue
    "$how" sh "$d/run" go "$me"
    st=$?
    [ ! -f "$d/ran" ] || exit "$st"
done
# (sudo before 1.7, of 2008, cannot be told not to ask)
old=no
case "$(sudo -n true 2>&1 </dev/null)" in *[Uu]"sage:"*) old=yes ;; esac
if [ "$batch" = 1 ]; then
    [ "$old" = no ] || sudo sh "$d/run" go "$me" </dev/null
    exit
fi
for how in sudo doas su; do
    command -v "$how" >/dev/null 2>&1 || continue
    if [ "$how" = su ]; then
        echo "su asks for ROOT's password on $here:"
        su root -c "sh $d/run go $me"
    else
        # (doas says at once that it is not for this user; sudo only after a password)
        case "$("$how" -n true 2>&1 </dev/null)" in *"not enabled"* | *"not permitted"*) continue ;; esac
        if [ "$how$old" = sudoyes ]; then echo "sudo may ask for the password of $who on $here:"
        else echo "$how asks for the password of $who on $here:"; fi
        "$how" sh "$d/run" go "$me"
    fi
    st=$?
    [ ! -f "$d/ran" ] || exit "$st"
    echo "$how did not do it."
done
exit 1
RUN
}
# import_ssh_ask COMMAND: one that asks on the terminal. (By a file that is open
# on it already: OpenBSD's and NetBSD's ssh hear nothing that is typed to
# /dev/tty itself.)
import_ssh_ask() {
    if [ -t 0 ]; then import_ssh "-t -o LogLevel=ERROR" "$1"
    elif [ -t 1 ]; then import_ssh "-t -o LogLevel=ERROR" "$1" <&1
    elif [ -t 2 ]; then import_ssh "-t -o LogLevel=ERROR" "$1" <&2
    else import_ssh "-t -o LogLevel=ERROR" "$1" </dev/tty; fi
}
import_ssh_get() { import_ssh "" "cat $1" </dev/null >"$2" 2>"$ssh_dir/said"; }
# import_ssh_export WHERE OPTIONS: maia-export run on the host whose connection
# is open; its file in the folder WHERE, its path in ssh_got. Status 1, with
# $problem.
import_ssh_export() {
    ssh_got=
    [ -f maia-export ] || { problem="maia-export is not in this source tree."; return 1; }
    # (/var/tmp first, for a dump: /tmp is small on some)
    ssh_there=$(import_ssh "" "sh -c 'umask 077; for t in /var/tmp /tmp; do d=\$t/maia-export.\$\$; if mkdir \$d 2>/dev/null; then cat >\$d/maia-export && echo dir \$d; exit; fi; done'" <maia-export 2>"$ssh_dir/said" \
        | tr -d '\r' | sed -n -e 's,^dir \(/tmp/maia-export\.[0-9][0-9]*\)$,\1,p' -e 's,^dir \(/var/tmp/maia-export\.[0-9][0-9]*\)$,\1,p' | tail -n 1)
    if [ -z "$ssh_there" ] || ! import_ssh_run "$2" | import_ssh "" "cat >$ssh_there/run" 2>"$ssh_dir/said"; then
        problem="maia-export could not be put on $ssh_name: $(grep . "$ssh_dir/said" | tail -n 1)"
        [ -s "$ssh_dir/said" ] || problem="maia-export could not be put on $ssh_name: neither /var/tmp nor /tmp could be written to, or that login has no shell."
        return 1
    fi
    if import_ssh_batch; then
        import_ssh "" "sh $ssh_there/run" </dev/null 2>&1
    else
        import_ssh_ask "sh $ssh_there/run"
    fi
    _es=$?
    import_ssh "" "ls $ssh_there" </dev/null 2>/dev/null | tr -d '\r' >"$ssh_dir/there"
    _ef=$(grep -E '^maia-export-[A-Za-z0-9.-]+\.tar\.gz$' "$ssh_dir/there" | tail -n 1)
    if [ -z "$_ef" ]; then
        if grep -x ran "$ssh_dir/there" >/dev/null; then
            _ew=$(import_ssh "" "cat $ssh_there/why" </dev/null 2>/dev/null | tr -d '\r' | grep . | tail -n 1)
            problem="maia-export wrote nothing on $ssh_name${_ew:+: ${_ew#maia-export: }}"
        else problem="maia-export could not be run as root on $ssh_name (status $_es). The account needs sudo or doas there, or root's password for su."; fi
    else
        ssh_got=$1/$_ef
        ( umask 077; : >"$ssh_got" )
        if ! behind "Fetching what it wrote" import_ssh_get "$ssh_there/$_ef" "$ssh_got"; then
            problem="$_ef could not be fetched from $ssh_name: $(grep . "$ssh_dir/said" | tail -n 1)"
        elif ! gzip -dc <"$ssh_got" >/dev/null 2>&1; then
            problem="$_ef did not arrive from $ssh_name as it is there. Does something in that login's shell setup (.bashrc, .cshrc) print a text?"
        else problem=; fi
        [ -z "$problem" ] || rm -f "$ssh_got"
    fi
    import_ssh "" "rm -rf $ssh_there" </dev/null >/dev/null 2>&1
    ssh_there=
    [ -z "$problem" ]
}
# import_ssh_fetch LOGIN: one old host's settings, into import_in
import_ssh_fetch() {
    import_ssh_login "$1" || return 1
    stage "The old host $ssh_name, over ssh"
    import_ssh_open || return 1
    if import_ssh_batch; then _fo="--yes --no-dump"; else _fo=--no-dump; fi
    import_ssh_export "$import_in" "$_fo" || return 1
    import_unpack "$ssh_got" || return 1
    rm -f "$ssh_got"
    import_ssh_note "$_host" "$ssh_name"
    ok "fetched what $_host is set up with. Nothing was changed there, and nothing is left"
}
# import_ssh_dump HOST: a dump of the old database, made there and fetched. It
# goes beside import_home, as it can be large.
import_ssh_dump() {
    import_ssh_use "$1" || return 1
    echo "The dump is made on $ssh_name, and fetched. With a large quarantine that takes a while."
    mkdir -p "${import_home%/*}"
    # (the parts as they were said to be, the first time)
    _dp=$(sed -n "s/^parts$import_tab//p" "$import_in/$1/manifest" 2>/dev/null | head -n 1)
    import_ssh_export "${import_home%/*}" "--dump --yes${_dp:+ --parts $_dp}" || return 1
    mkdir -p "$import_in/$1"
    printf '%s\n' "$ssh_got" >"$import_in/$1/archive"
    rm -f "$import_in/database.sql.gz"
    ok "the dump is in $ssh_got: delete that once this host does all it should"
}

# --------------------------------------------------------------------------
# The old database, through an old host
# --------------------------------------------------------------------------
import_old_file() { echo "${import_old:-$import_in/old-database}"; }
import_old_value() { sed -n "s/^$1$import_tab//p" "$(import_old_file)" 2>/dev/null | head -n 1; }
# import_ssh_for_db: the old host that reaches the old database, among those
# with a login
import_ssh_for_db() {
    [ -s "$(import_ssh_file)" ] || return 1
    _dbh=$(sed -n "s/^database$import_tab//p" "$(dirname "$(import_ssh_file)")/used" 2>/dev/null | head -n 1)
    if [ -n "$_dbh" ] && [ -n "$(import_ssh_field "$_dbh" 2)" ]; then echo "$_dbh"; return 0; fi
    # (another one has nothing of a server that only answers its own host)
    case "$(import_old_value there)" in "" | 127.* | ::1) return 1 ;; esac
    import_ssh_hosts | head -n 1
}
import_through_off() {
    _tf=$(import_old_file)
    grep -v "^through$import_tab" "$_tf" >"$_tf.new"
    chmod 600 "$_tf.new"
    mv -f "$_tf.new" "$_tf"
}
import_through_on() {
    import_through_off
    printf 'through\t%s\n' "$1" >>"$(import_old_file)"
}
import_through_words() { echo "through ssh to $(import_ssh_field "$(import_old_value through)" 2)"; }
# import_through: opens the way to the old database that old-database names, where
# it names one: import_port is its end on this host. Status 1, with $problem.
import_through() {
    import_port=
    _tv=$(import_old_value through)
    [ -n "$_tv" ] || return 0
    import_ssh_use "$_tv" || return 1
    _tt=$(import_old_value there) _tp=$(import_old_value port)
    [ -n "$_tp" ] || case "$(import_old_value type)" in pgsql) _tp=5432 ;; *) _tp=3306 ;; esac
    case "$_tt" in *:*) _tt="[$_tt]" ;; esac
    _tl=$((20000 + $$ % 20000)) _tn=0
    while [ "$_tn" -lt 20 ]; do
        if import_ssh "-O forward -L 127.0.0.1:$_tl:$_tt:$_tp" </dev/null >/dev/null 2>"$ssh_dir/said"; then
            import_port=$_tl
            return 0
        fi
        _tl=$((_tl + 7)) _tn=$((_tn + 1))
    done
    problem="no port on this host could be forwarded to $_tt:$_tp $(import_through_words): $(grep . "$ssh_dir/said" | tail -n 1)"
    return 1
}
# import_through_shut: is the server not reached from there either? Then $problem
# says why.
import_through_shut() {
    _tv=$(import_old_value through)
    import_ssh_use "$_tv" || return 0
    _tt=$(import_old_value there) _tp=$(import_old_value port)
    [ -n "$_tp" ] || case "$(import_old_value type)" in pgsql) _tp=5432 ;; *) _tp=3306 ;; esac
    case "$_tt" in *:*) _tt="[$_tt]" ;; esac
    if import_ssh "-W $_tt:$_tp" </dev/null >/dev/null 2>"$ssh_dir/said"; then return 1; fi
    # (why is what the connection itself was told: "channel 3: open failed: ...")
    _tw=$(sed -n 's/.*open failed: //p' "$ssh_dir/c/log" "$ssh_dir/said" 2>/dev/null | tr -d '\r' | tail -n 1)
    case "$_tw" in
    *rohibited*) problem="the ssh server of $ssh_name does not forward ports (AllowTcpForwarding in its sshd_config)" ;;
    *) problem="seen from $ssh_name, nothing answers on $_tt:$_tp either${_tw:+ (${_tw#connect failed: })}" ;;
    esac
    return 0
}
