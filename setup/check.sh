# setup/check.sh: ./maia-setup --check, which looks over the Maia Mailguard on
# this host and says what is right, what is not, and what helps. It changes
# nothing. Read by maia-setup once it has read .env.
#
# Each line of the report is one of these, with what helps under it:
#
#   ok        it is as it should be
#   warning   it works, or may, and wants a look
#   problem   it does not work
#   --        neither: a part that is not here, or something not looked at
#
# The exit status is 0 without a warning or a problem, 1 with a warning, 2
# with a problem, and 3 when nothing could be checked: what Nagios and its
# kind go by, too.
#
# This file has what the host knows: .env, your folder, the containers and
# their images. What takes a container's own tools is asked of the
# containers: maia-mx-check, maia-scan-check, maia-web-check, maia-cron-check
# and "maia-db-check --check" there, and maia_check_image for each. They print
# lines of a word (ok, warn, bad, note, do) and a text, which this shows. So
# does maia-check.pl in maia-cron and maia-scan, the checks that Maia's own
# ./install --check has too: the containers' programs ask it, and this file has
# it read the filter's log and send the messages of --mail.
#
# From maia-setup: check_mail, dir, self_dir, compose_cmd, engine, engine_cmd, freebsd,
# state, env_file, had_env, default_dir, and the functions old, has_old,
# is_loose, host_memory_mb, memory_mb and as_gb.
# shellcheck shell=sh disable=SC2154

ck_warns=0 ck_bads=0 ck_group=""
ck_tmp=$(mktemp -d "${TMPDIR:-/tmp}/maia-check.XXXXXX") || die "could not make a temporary folder"
ck_pids=""      # what runs meanwhile, for --mail
trap 'rm -rf "$ck_tmp"; [ -z "$ck_pids" ] || kill $ck_pids 2>/dev/null' EXIT
trap 'exit 130' INT TERM
: >"$ck_tmp/again"

# --- the report ---------------------------------------------------------------------
# The width of the terminal, between 60 and 110.
ck_wide=80
c_ok="" c_warn="" c_bad="" c_off="" c_head=""
if [ -t 1 ]; then
    _cols=$(stty size </dev/tty 2>/dev/null | awk '{ print $2 }')
    case "$_cols" in
        "" | *[!0-9]*) ;;
        *) if [ "$_cols" -gt 110 ]; then ck_wide=110; elif [ "$_cols" -ge 60 ]; then ck_wide=$_cols; fi ;;
    esac
    if [ "${TERM:-dumb}" != dumb ]; then
        _esc=$(printf '\033')
        c_ok="${_esc}[32m" c_warn="${_esc}[33m" c_bad="${_esc}[31m" c_off="${_esc}[0m" c_head="${_esc}[1m"
    fi
fi
# ck_wrap WIDTH: its input in lines of that width, between words only: a path
# or a command stays whole, to be copied.
ck_wrap() {
    awk -v w="$1" '
        { line = ""
          for (i = 1; i <= NF; i++) {
              if (line != "" && length(line) + 1 + length($i) > w) { print line; line = "" }
              line = line (line == "" ? "" : " ") $i
          }
          print line }'
}
# ck_put COLOR WORD TEXT: a line of the report, its text set in under itself.
ck_put() {
    printf '%s\n' "$3" | ck_wrap "$((ck_wide - 13))" | awk -v on="$1" -v off="$c_off" -v word="$2" '
        NR == 1 { printf "  %s%-8s%s  %s\n", on, word, off, $0; next }
        { print "            " $0 }'
}
ck_head() { ck_group=$1; printf '\n%s==> %s%s\n' "$c_head" "$2" "$c_off"; }
ck_ok()   { ck_put "$c_ok" ok "$1"; }
ck_note() { ck_put "" "--" "$1"; }
# ck_warn TEXT [HELP], ck_bad TEXT [HELP]
ck_warn() {
    ck_warns=$((ck_warns + 1))
    ck_put "$c_warn" warning "$1"
    printf 'warning|%s|%s\n' "$ck_group" "$1" >>"$ck_tmp/again"
    [ -z "${2:-}" ] || ck_help "$2"
}
ck_bad() {
    ck_bads=$((ck_bads + 1))
    ck_put "$c_bad" problem "$1"
    printf 'problem|%s|%s\n' "$ck_group" "$1" >>"$ck_tmp/again"
    [ -z "${2:-}" ] || ck_help "$2"
}
# What helps, under the line before it. (The containers say "docker compose",
# whatever runs them.)
ck_help() {
    printf '%s\n' "$1" | sed "s/docker compose/$compose_cmd/g" | ck_wrap "$((ck_wide - 16))" | awk 'NR == 1 { print "            -> " $0; next } { print "               " $0 }'
}
# ck_lines FILE: the lines a container's program printed. Status 1 when
# there were none.
ck_lines() {
    _any=1
    while IFS= read -r _line <&3 || [ -n "$_line" ]; do
        _text=${_line#* }
        case "$_line" in
            "ok "*) ck_ok "$_text" ;;
            "warn "*) ck_warn "$_text" ;;
            "bad "*) ck_bad "$_text" ;;
            "note "*) ck_note "$_text" ;;
            "do "*) ck_help "$_text" ;;
            *) continue ;;
        esac
        _any=0
    done 3<"$1"
    return "$_any"
}
# ck_end: what was found, once more in short, and the exit status.
ck_end() {
    if [ "$ck_warns$ck_bads" = 00 ]; then
        printf '\n%sNothing is wrong with what was checked.%s\n' "$c_ok" "$c_off"
        exit 0
    fi
    _p=problems; [ "$ck_bads" != 1 ] || _p=problem
    _w=warnings; [ "$ck_warns" != 1 ] || _w=warning
    printf '\n%s==> What wants a look: %s %s, %s %s%s\n' "$c_head" "$ck_bads" "$_p" "$ck_warns" "$_w" "$c_off"
    for _k in problem warning; do
        if [ "$_k" = problem ]; then _c=$c_bad; else _c=$c_warn; fi
        sed -n "s/^$_k|//p" "$ck_tmp/again" | while IFS='|' read -r _g _t; do
            printf '%s: %s\n' "$_g" "$_t" | awk -v w="$((ck_wide - 13))" -v on="$_c" -v off="$c_off" -v word="$_k" '
                { if (length($0) > w) { $0 = substr($0, 1, w - 3); if (match($0, / [^ ]*$/) && RSTART > w / 2) $0 = substr($0, 1, RSTART - 1); $0 = $0 "..." }
                  printf "  %s%-8s%s  %s\n", on, word, off, $0 }'
        done
    done
    printf '\nWhat helps is under each, above. Nothing was changed.\n'
    [ "$ck_bads" = 0 ] || exit 2
    exit 1
}

echo "Maia Mailguard on $(uname -n), looked over on $(date '+%Y-%m-%d at %H:%M'). Nothing is changed${check_mail:+, and three messages are sent to $check_mail}." | ck_wrap "$ck_wide"
if [ "$had_env" = 0 ]; then
    ck_head Setup "This host"
    ck_bad "there is no .env here ($([ -n "$env_file" ] && echo "$env_file" || echo "$env_link")): Maia was not set up from this folder" \
        "./maia-setup sets it up; or name the folder it was set up from with --dir"
    exit 3
fi
if command -v timeout >/dev/null 2>&1; then ck_limit="timeout -k 10 300"; else ck_limit=""; fi

# --------------------------------------------------------------------------
# .env
# --------------------------------------------------------------------------
ck_head .env "The settings, in $env_file"
if is_loose "$env_file"; then
    ck_warn "other accounts on this host can read it, and the database password in it" "chmod 600 $env_file"
fi
if [ "$state" = both ]; then
    ck_warn "there is another one, $home_file, that differs: $engine Compose reads the one beside compose.yaml" "./maia-setup asks which to keep"
fi
for _f in "$env_file".*; do
    [ -f "$_f" ] || continue
    if is_loose "$_f"; then
        ck_warn "other accounts on this host can read an old copy of it, $_f" "chmod 600 $_f, or delete it"
    fi
done
# The settings that something here reads: docs/settings.md describes them all, and
# the Compose files and scripts name them.
( cd "$self_dir" && for _f in .env.example README.md ARCHITECTURE.md docs compose*.yaml Dockerfile Containerfile.freebsd maia-setup common cron database mx perl scan web freebsd; do
    [ -e "$_f" ] && echo "$_f"
done | xargs grep -r -h -o -E '\bMAIA_[A-Z0-9_]+' 2>/dev/null ) | sort -u >"$ck_tmp/known"
sed -n -E 's/^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*[=:].*/\2/p' "$env_file" >"$ck_tmp/names"
_odd=""
if [ -s "$ck_tmp/known" ]; then
    while IFS= read -r _name <&3; do
        case "$_name" in
            MAIA_INSTANCE_*_*)
                # MAIA_INSTANCE_<NAME>_<SETTING> stands for MAIA_<SETTING>.
                _rest=${_name#MAIA_INSTANCE_}
                _hit=0
                while [ "$_rest" != "${_rest#*_}" ]; do
                    _rest=${_rest#*_}
                    if grep -q -x -F -e "MAIA_$_rest" "$ck_tmp/known"; then _hit=1; break; fi
                done
                [ "$_hit" = 1 ] || _odd="$_odd $_name" ;;
            MAIA_*)
                grep -q -x -F -e "$_name" -e "${_name%_FILE}" "$ck_tmp/known" || _odd="$_odd $_name" ;;
        esac
    done 3<"$ck_tmp/names"
fi
if [ -n "$_odd" ]; then
    ck_warn "it has settings that nothing here reads:$_odd" "see how they are spelled (docs/settings.md, \"Settings by container\"), or take them out"
fi
_twice=$(sort "$ck_tmp/names" | uniq -d | tr '\n' ' ')
if [ -n "$_twice" ]; then
    ck_warn "it has these more than once, and the last line counts: ${_twice% }" "keep one line of each"
fi
# The Maia source: the one this checkout names, unless .env names another.
if [ "$freebsd" = 1 ]; then _build=$dir/Containerfile.freebsd; else _build=$dir/Dockerfile; fi
ck_repo=$(sed -n 's/^ARG MAIA_REPO=//p' "$_build" 2>/dev/null | head -n 1)
ck_ref=$(sed -n 's/^ARG MAIA_REF=//p' "$_build" 2>/dev/null | head -n 1)
if [ -n "$(old MAIA_REF)" ] || [ -n "$(old MAIA_REPO)" ]; then
    if [ "$(old MAIA_REF)" != "$ck_ref" ] || { [ -n "$(old MAIA_REPO)" ] && [ "$(old MAIA_REPO)" != "$ck_repo" ]; }; then
        ck_warn "it names a Maia source of its own (${ck_ref:+this checkout goes with $(printf '%.7s' "$ck_ref"), and }MAIA_REF is $(old MAIA_REF | cut -c1-40)): git pull brings no newer Maia while it does" \
            "take MAIA_REF and MAIA_REPO out, unless you mean to stay on that one"
    fi
    [ -n "$(old MAIA_REPO)" ] && ck_repo=$(old MAIA_REPO)
    [ -n "$(old MAIA_REF)" ] && ck_ref=$(old MAIA_REF)
fi
# The filter's memory ceiling, against the memory this host has.
ck_profiles=$(old COMPOSE_PROFILES | tr ',' ' ')
case " $ck_profiles " in
    *" scan "*)
        _host=$(host_memory_mb) _have=$(old MAIA_SCAN_MEMORY)
        case "$_host" in "" | *[!0-9]*) _host=0 ;; esac
        if [ "$_host" -gt 0 ] && [ -n "$_have" ]; then
            _ceiling=$(memory_mb "$_have")
            _share=$((_host * 70 / 100 / 100 * 100))
            if [ "$_ceiling" = 0 ]; then
                ck_note "the filter has no memory ceiling (MAIA_SCAN_MEMORY=0)"
            elif [ "$_ceiling" -gt "$_host" ]; then
                ck_warn "the filter's memory ceiling, $_have, is more than this host has ($(as_gb "$_host")): it protects nothing" "./maia-setup proposes ${_share}M"
            elif [ "$_ceiling" -lt $((_share / 2)) ]; then
                ck_note "the filter's memory ceiling is $_have, and this host has $(as_gb "$_host"): ./maia-setup proposes ${_share}M, and more messages at the same time"
            else
                ck_ok "the filter's memory ceiling, $_have, fits this host ($(as_gb "$_host"))"
            fi
        fi ;;
esac
[ -n "$_odd$_twice" ] || ck_ok "every setting in it is one that something here reads"

# --------------------------------------------------------------------------
# The folder for your own files
# --------------------------------------------------------------------------
ck_dir=$(old MAIA_DIR)
ck_dir=${ck_dir:-$default_dir}
find "$ck_dir" -type f \( -name '*.imported' -o -name '*.from-earlier' -o -name '*.shared' \) 2>/dev/null | sort >"$ck_tmp/waiting"
if [ -s "$ck_tmp/waiting" ]; then
    ck_head Files "Your files, in $ck_dir"
    ck_warn "settings wait beside your own files, to be merged: $(tr '\n' ' ' <"$ck_tmp/waiting" | sed 's/ $//')" \
        "compare the two, take over what you want, and delete the one that waited"
fi

# --------------------------------------------------------------------------
# The containers
# --------------------------------------------------------------------------
ck_head Containers "The containers"
if ! command -v "${compose_cmd%% *}" >/dev/null 2>&1 || ! $compose_cmd version >/dev/null 2>&1; then
    ck_bad "$compose_name was not found on this host: nothing more can be checked" "./maia-setup, as root, offers to install it"
    ck_end
fi
# ck_compose ARGS...: Compose, for this folder, with nothing to read.
# shellcheck disable=SC2086 # "docker compose" or "podman compose", and the time limit
ck_compose() { ( cd "$dir" && $ck_limit $compose_cmd "$@" </dev/null ); }
if ! ck_compose ps >/dev/null 2>"$ck_tmp/err"; then
    ck_bad "$compose_cmd cannot be used here: $(tail -n 1 "$ck_tmp/err")" "run this as root, or as an account that may use $engine; and see that $engine runs"
    ck_end
fi
if [ -z "$ck_profiles" ]; then
    ck_bad "COMPOSE_PROFILES in .env names no part of Maia: nothing runs here" "./maia-setup asks which parts this host has"
    ck_end
fi
ck_running=""
# What is likely to be so for several of them is gathered, and said once.
ck_old_env="" ck_old_names="" ck_old_image="" ck_old_build="" ck_old_files="" ck_old_source="" ck_was_source=""
ck_add() { eval "$1=\"\${$1}\${$1:+, }\$2\""; }
for ck_part in $ck_profiles; do
    ck_service=maia-$ck_part
    _id=$(ck_compose ps -a -q "$ck_service" 2>/dev/null | head -n 1)
    if [ -z "$_id" ]; then
        ck_bad "$ck_service is not there: it was never started, or was removed" "docker compose up -d"
        continue
    fi
    _state=$($engine_cmd inspect -f '{{.State.Status}}' "$_id" 2>/dev/null)
    _health=$($engine_cmd inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$_id" 2>/dev/null) || _health=""
    _again=$($engine_cmd inspect -f '{{.RestartCount}}' "$_id" 2>/dev/null) || _again=0
    case "$_again" in "" | *[!0-9]*) _again=0 ;; esac
    case "$_state" in
        running) ;;
        *)
            # The container's own last words: a file of yours it cannot read, say.
            ck_compose logs --no-color --no-log-prefix --tail 40 "$ck_service" >"$ck_tmp/log" 2>/dev/null
            _why=$(grep '^maia: ' "$ck_tmp/log" | sed 's/^maia: //' | tail -n 2 | tr '\n' ' ' | sed 's/ $//')
            [ -n "$_why" ] || _why=$(grep . "$ck_tmp/log" | tail -n 1)
            ck_bad "$ck_service does not run (${_state:-unknown})${_why:+: $_why}" "docker compose logs --tail 50 $ck_service says more; then docker compose up -d"
            continue ;;
    esac
    ck_running="$ck_running $ck_part"
    eval "ck_id_$ck_part=\$_id"
    case "$_health" in
        unhealthy)
            _why=$($engine_cmd inspect -f '{{range .State.Health.Log}}{{.Output}}{{end}}' "$_id" 2>/dev/null | grep . | tail -n 1)
            ck_bad "$ck_service runs, and is unhealthy${_why:+: $_why}" "docker compose logs --tail 50 $ck_service" ;;
        starting) ck_note "$ck_service is still starting" ;;
        *) ck_ok "$ck_service runs${_health:+ and is $_health}" ;;
    esac
    if [ "$_again" -ge 3 ]; then
        ck_warn "$ck_service has been started again $_again times because it had stopped" "docker compose logs $ck_service says what it said before"
    fi
    # The container's image against the one of that name now.
    _uses=$($engine_cmd inspect -f '{{.Image}}' "$_id" 2>/dev/null | sed 's/^sha256://')
    _image=$($engine_cmd inspect -f '{{.Config.Image}}' "$_id" 2>/dev/null)
    _is=$($engine_cmd image inspect -f '{{.Id}}' "$_image" 2>/dev/null | sed 's/^sha256://')
    if [ -n "$_uses" ] && [ -n "$_is" ] && [ "$_uses" != "$_is" ]; then
        ck_add ck_old_image "$ck_service"
    fi
    # What .env has now, against what the container was given at its start.
    $engine_cmd inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$_id" 2>/dev/null >"$ck_tmp/given"
    _changed=""
    if [ -s "$ck_tmp/given" ]; then
        while IFS= read -r _name <&3; do
            case "$_name" in MAIA_* | TZ) ;; *) continue ;; esac
            # (Compose makes these from other settings.)
            case "$_name" in MAIA_MX_TRUSTED | MAIA_SCAN_ALLOW | MAIA_REINJECT_HOST) continue ;; esac
            _now=$(old "$_name")
            grep -q -x -F -e "$_name=$_now" "$ck_tmp/given" && continue
            _changed=1
            case " $ck_old_names " in *" $_name "*) ;; *) ck_old_names="$ck_old_names $_name" ;; esac
        done 3<"$ck_tmp/names"
    fi
    [ -z "$_changed" ] || ck_add ck_old_env "$ck_service"
    # Its scripts against this checkout's: whether it was built since the last
    # "git pull". By their checksums; an image's date says less.
    ( cd "$dir" && for _f in common/* "$ck_part"/* perl/*; do
        [ -f "$_f" ] || continue
        case "$_f" in
            common/maia-common.sh) _as=common.sh ;;
            common/maia-platform.sh) _as=platform.sh ;;
            */entrypoint.sh) _as=$ck_service-entrypoint ;;
            *) _as=${_f##*/} ;;
        esac
        echo "$_as $(cksum <"$_f" | awk '{ print $1 "-" $2 }')"
    done ) >"$ck_tmp/ours" 2>/dev/null
    _names=$(awk '{ printf "%s ", $1 }' "$ck_tmp/ours")
    # shellcheck disable=SC2016 # the container's shell expands these
    ck_compose exec -T "$ck_service" sh -c 'for n in $0; do for d in /usr/local/bin /usr/local/sbin /usr/local/lib/maia; do
            [ -f "$d/$n" ] && echo "$n $(cksum <"$d/$n" | sed "s/ /-/; s/ .*//")"; done; done
        echo "source $(cat /usr/share/maia/upstream-source 2>/dev/null)"' "$_names" >"$ck_tmp/theirs" 2>/dev/null
    _older=$(awk 'NR == FNR { ours[$1] = $2; next } ($1 in ours) && ours[$1] != $2 { print $1 }' "$ck_tmp/ours" "$ck_tmp/theirs")
    _source=$(sed -n 's/^source //p' "$ck_tmp/theirs")
    if [ -n "$_older" ]; then
        ck_add ck_old_build "$ck_service"
        ck_old_files="$ck_old_files$_older$nl"
    fi
    if [ -n "$_source" ] && [ -n "$ck_ref" ] && [ "$_source" != "$ck_repo $ck_ref" ]; then
        ck_add ck_old_source "$ck_service"
        ck_was_source=$(printf '%.7s' "${_source##* }")
    fi
    if ck_compose exec -T "$ck_service" sh -c '. /usr/local/lib/maia/common.sh && maia_check_image "$0"' "$ck_service" 2>/dev/null \
            | sed -e "s/^\\(ok\\|warn\\|bad\\|note\\) /&$ck_service: /" >"$ck_tmp/lines"; then
        # (What is right about each is not worth a line of its own.)
        grep -v '^ok ' "$ck_tmp/lines" >"$ck_tmp/lines2"
        ck_lines "$ck_tmp/lines2" || true
    fi
done
if [ -n "$ck_old_env" ]; then
    ck_warn "started before .env was changed, and going by the old values: $ck_old_env. Changed since:$ck_old_names" "docker compose up -d"
fi
if [ -n "$ck_old_image" ]; then
    ck_warn "running an older image than the one that was built since: $ck_old_image" "docker compose up -d"
fi
if [ -n "$ck_old_build" ]; then
    _files=$(printf '%s' "$ck_old_files" | sort -u | awk 'NR <= 4 { s = s (NR > 1 ? ", " : "") $0 } END { print s (NR > 4 ? " and " NR - 4 " more" : "") }')
    ck_warn "built before the last change to this checkout (a git pull, say): $ck_old_build. What differs: $_files" "docker compose up -d --build"
fi
if [ -n "$ck_old_source" ]; then
    ck_warn "built from another Maia source, $ck_was_source, than the one named now, $(printf '%.7s' "$ck_ref"): $ck_old_source" "docker compose up -d --build"
fi

# --------------------------------------------------------------------------
# What each container says of its set-up
# --------------------------------------------------------------------------
# ck_ask GROUP TITLE SERVICE COMMAND...
ck_ask() {
    _group=$1 _title=$2 _service=$3
    shift 3
    ck_head "$_group" "$_title"
    ck_compose exec -T "$_service" "$@" >"$ck_tmp/lines" 2>"$ck_tmp/err"
    _st=$?
    if ! ck_lines "$ck_tmp/lines"; then
        if [ "$_st" = 126 ] || [ "$_st" = 127 ]; then
            ck_note "not checked: the image of $_service is older than this check (docker compose up -d --build)"
        elif [ "$_st" = 0 ]; then
            ck_ok "nothing to say"
        else
            ck_note "this could not be checked (status $_st): $(grep . "$ck_tmp/err" | tail -n 1)"
        fi
    elif [ "$_st" = 124 ]; then
        ck_warn "this was broken off after five minutes; what it had found is above"
    fi
}
# The checks shared with Maia's own installer, in maia-cron and maia-scan.
ck_shared=/usr/local/lib/maia/maia-check.pl
ck_has() { case " $ck_running " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
# The database: from the container that has its tools.
if ck_has cron; then ck_ask Database "The database" maia-cron maia-db-check --check
elif ck_has scan; then ck_ask Database "The database" maia-scan maia-db-check --check
fi
if ck_has mx; then ck_ask "Mail server" "The mail server, maia-mx" maia-mx maia-mx-check; fi
if ck_has scan; then
    ck_ask Filter "The mail filter, maia-scan" maia-scan maia-scan-check
    # What it logged in the last day. (The errors of an older image, without
    # the program, are left out: that was said above.)
    # shellcheck disable=SC2086 # the time limit
    $engine_cmd logs --since 24h "$ck_id_scan" 2>&1 \
        | $ck_limit $engine_cmd exec -i "$ck_id_scan" perl "$ck_shared" log - 2>/dev/null \
        | sed "s/ that is found here (looked in the log that was given)/ (docker compose logs maia-scan)/
               s/in the log that was given)/in docker compose logs maia-scan)/; s/docker compose/$compose_cmd/" >"$ck_tmp/lines"
    ck_lines "$ck_tmp/lines" || true
fi
if ck_has cron; then ck_ask Maintenance "The maintenance jobs, maia-cron" maia-cron maia-cron-check; fi
if ck_has web; then ck_ask "Web interface" "The web interface, maia-web" maia-web maia-web-check; fi

# --------------------------------------------------------------------------
# --mail: three messages, sent as from outside
# --------------------------------------------------------------------------
# maia-check.pl sends them from maia-cron (or maia-scan) to the mail server's
# port 25, and finds them again in the database, by their subject, and in the
# logs, by the names that Postfix and maiad give them. The logs of those two
# are written along into a file there meanwhile.
ck_send() {
    if ck_has cron; then _box=$ck_id_cron; else _box=$ck_id_scan; fi
    _file=/tmp/maia-check-mail.log
    if ! $engine_cmd exec "$_box" sh -c '[ -s "$0" ] && : >"$1"' "$ck_shared" "$_file" 2>/dev/null; then
        ck_note "not sent: the image is older than this check (docker compose up -d --build), or its Maia source is"
        return 0
    fi
    ck_note "on their way; what becomes of them takes up to two minutes"
    if mkfifo "$ck_tmp/pipe"; then
        $engine_cmd exec -i "$_box" sh -c 'cat >>"$0"' "$_file" <"$ck_tmp/pipe" >/dev/null 2>&1 &
        ck_pids="$!"
        exec 4>"$ck_tmp/pipe"
        $engine_cmd logs -f --since 2s "$ck_id_mx" >&4 2>&1 </dev/null &
        ck_pids="$ck_pids $!"
        if ck_has scan; then
            $engine_cmd logs -f --since 2s "$ck_id_scan" >&4 2>&1 </dev/null &
            ck_pids="$ck_pids $!"
        fi
    fi
    # shellcheck disable=SC2086 # the time limit
    $ck_limit $engine_cmd exec "$_box" perl "$ck_shared" mail "$check_mail" maia-mx:25 120 /etc/maia/maia.conf "$_file" \
        >"$ck_tmp/lines" 2>"$ck_tmp/err" </dev/null
    _st=$?
    exec 4>&-
    # (Waited for, as bash would say "Terminated" of each otherwise.)
    # shellcheck disable=SC2086 # several of them
    [ -z "$ck_pids" ] || { kill $ck_pids; wait $ck_pids; } 2>/dev/null
    ck_pids=""
    $engine_cmd exec "$_box" rm -f "$_file" >/dev/null 2>&1
    ck_lines "$ck_tmp/lines" || ck_warn "that did not work (status $_st): $(grep . "$ck_tmp/err" | tail -n 1)"
}
if [ -n "$check_mail" ]; then
    ck_head Mail "Three messages to $check_mail"
    if ! ck_has mx; then
        ck_warn "not sent: the mail server, maia-mx, does not run on this host" "./maia-setup --check --mail=$check_mail on the host that has it"
    elif ! ck_has cron && ! ck_has scan; then
        ck_warn "not sent: that takes maia-cron or maia-scan on this host, to see what becomes of them" "./maia-setup --check --mail=$check_mail on a host that has maia-mx and one of these"
    else
        ck_send
    fi
fi

# --------------------------------------------------------------------------
# Room on the disks
# --------------------------------------------------------------------------
if [ "$freebsd" = 1 ]; then
    _store=$($engine_cmd info -f '{{.Store.GraphRoot}}' 2>/dev/null)
else
    _store=$($engine_cmd info -f '{{.DockerRootDir}}' 2>/dev/null)
fi
ck_head Disks "Room on the disks"
for _d in "$_store" "$ck_dir"; do
    [ -n "$_d" ] && [ -d "$_d" ] && df -Pk "$_d" 2>/dev/null | sed -n '2p'
done | awk '!seen[$6]++ { print $4, $5, $6 }' >"$ck_tmp/disks"
while read -r _free _used _on <&3; do
    _text="$_on, where the containers' data or your files are, has $(as_gb $((_free / 1024))) free ($_used used)"
    if [ "$_free" -lt 524288 ]; then
        ck_bad "$_text" "make room: with a full disk mail is not taken, and the database can stop. $engine_cmd system df shows what $engine keeps, and $engine_cmd image prune removes images without a name"
    elif [ "$_free" -lt 2097152 ] || [ "${_used%\%}" -ge 95 ]; then
        ck_warn "$_text" "$engine_cmd system df shows what $engine keeps; $engine_cmd image prune removes images without a name"
    else
        ck_ok "$_text"
    fi
done 3<"$ck_tmp/disks"
[ -s "$ck_tmp/disks" ] || ck_note "it could not be read"

ck_end
