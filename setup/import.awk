# setup/import.awk
#
# Reads the configuration files of an earlier Maia installation, for
# maia-setup --import: maiad.conf (or amavisd.conf, as Maia 1.0 called it),
# maia.conf and the web interface's config.php, from Maia 1.0.x on. They are
# read as text, statement by statement; nothing in them is run.
#
#   awk -f import.awk -v out=FOLDER -v defaults=maia-defaults.txt FILE...
#
# Each FILE's part comes from its name (maiad.conf, amavisd.conf, maia.conf,
# config.php), or from role=maiad|maia|web given before it. Into FOLDER go:
#
#   answers   NAME<TAB>value<TAB>where: maia-setup's answers (.env settings it
#             asks about or writes itself)
#   extras    the same, for .env settings of yours that the old files set
#   keep      NAME<TAB>value<TAB>where<TAB>reason: values found but not taken
#   scan, cron, web
#             the settings that go to maiad.local.conf, maia.local.conf and
#             config.local.php, as they were written in the old files
#   carried   ROLE<TAB>file<TAB>line<TAB>name: what those files hold
#   left      file<TAB>line<TAB>name<TAB>reason: what was left out, and why
#   same      file<TAB>name: settings with the value Maia ships with
#   files     file<TAB>role<TAB>note: the files read
#   facts     KEY<TAB>value: key_file (the encryption key's file name),
#             daemon_user, and the like
#
# maia-defaults.txt (beside this file) lists the values the settings have in
# Maia's own templates, of every version, and the settings each part of the
# current version reads.
#
#   awk -f import.awk -v mode=defaults [-v with_knows=1] [role=R] FILE...
#
# prints those lines for the templates given (D lines; with with_knows=1, K lines
# for the web interface's settings too), and
#
#   awk -f import.awk -v mode=maiad-vars maiad
#
# the settings a maiad program declares (K lines).

BEGIN {
    ST_CODE = 0; ST_SQ = 1; ST_DQ = 2; ST_BLOCK = 3; ST_Q = 4; ST_POD = 5; ST_DOC = 6; ST_BT = 7
    if (mode == "") mode = "read"
    nfiles = 0
    load_defaults()
    load_rules()
    if (mode == "report") { report(); exit }
}

# --------------------------------------------------------------------------
# The rules: what becomes of each setting.
#   env NAME [how]   an answer or .env line (how: see take())
#   db               the database connection
#   key              the encryption key's file
#   image REASON     the image sets it itself
#   drop REASON      left out
# Settings without a rule go to your own file when they differ from Maia's
# value (and, for maiad, when maiad still knows them).
# --------------------------------------------------------------------------
function rule(role, names, what,    n, a, i) {
    n = split(names, a, " ")
    for (i = 1; i <= n; i++) rules[role, a[i]] = what
}
function load_rules() {
    # maiad.conf
    rule("maiad", "@lookup_sql_dsn", "db")
    rule("maiad", "$mydomain", "env MAIA_MAIL_DOMAIN domain")
    rule("maiad", "$myhostname", "env MAIA_MX_HOSTNAME fqdn")
    rule("maiad", "$max_servers", "env MAIA_SCAN_PROCESSES changed")
    rule("maiad", "$sa_per_user_bayes", "env MAIA_PER_USER_BAYES on")
    rule("maiad", "$sa_local_tests_only", "env MAIA_SA_LOCAL_TESTS_ONLY on")
    rule("maiad", "@local_domains_acl", "env MAIA_LOCAL_DOMAINS list")
    rule("maiad", "$key_file", "key")
    rule("maiad", "$daemon_user", "image account")
    rule("maiad", "$daemon_group $daemon_chroot_dir", "image account")
    rule("maiad", "$MYHOME $TEMPBASE $QUARANTINEDIR $db_home $helpers_home $pid_file $lock_file $unix_socketname $path", "image path")
    rule("maiad", "$inet_socket_bind $inet_socket_port @inet_acl $daemonize", "image listen")
    rule("maiad", "$forward_method $notify_method", "image forward")
    rule("maiad", "$log_level $DO_SYSLOG $SYSLOG_LEVEL $LOGFILE $DEBUG", "image log")
    rule("maiad", "$file $gzip $bzip2 $lzop $lha $unarj $uncompress $unfreeze $unrar $zoo $pax $cpio $ar $rpm2cpio $cabextract $ripole $sevenzip $arc $dspam", "image decoder")
    rule("maiad", "@av_scanners @av_scanners_backup", "image virus")
    rule("maiad", "$enable_db $enable_global_cache", "image cache")
    rule("maiad", "$X_HEADER_LINE $myproduct_name $myversion $myversion_id $myversion_id_numeric $myversion_date", "image version")
    rule("maiad", "$sa_auto_whitelist", "image awl")
    # maia.conf
    rule("maia", "$dsn $username $password", "db")
    rule("maia", "$base_url", "env MAIA_BASE_URL url")
    rule("maia", "$address_rewriting_type", "env MAIA_ADDRESS_REWRITING_TYPE number")
    rule("maia", "$routing_domain", "env MAIA_ROUTING_DOMAIN set")
    rule("maia", "$auth_method", "env MAIA_AUTH_METHOD word")
    rule("maia", "$sa_per_user_bayes", "env MAIA_PER_USER_BAYES on")
    rule("maia", "$key_file", "key")
    rule("maia", "$script_dir $sa_learn $pid_dir $log_dir $template_dir $local_cf_dir $system_rules_dir $user_rules_dir", "image path")
    rule("maia", "$pq_log_level", "image log")
    # config.php
    rule("web", "$maia_sql_dsn $maia_dbuser $maia_dbuser_pass", "db")
    rule("web", "$maia_sql_connect_options", "image dbopts")
    rule("web", "$auth_method", "env MAIA_AUTH_METHOD word")
    rule("web", "$auth_imap_host $auth_imap_port", "imap")
    rule("web", "$auth_pop3_host $auth_pop3_port", "pop3")
    rule("web", "$address_rewriting_type", "env MAIA_ADDRESS_REWRITING_TYPE number")
    rule("web", "$auth_internal_login", "env MAIA_INTERNAL_LOGIN word")
    rule("web", "$routing_domain", "env MAIA_ROUTING_DOMAIN set")
    rule("web", "$default_display_language", "env MAIA_DEFAULT_LANGUAGE changed")
    rule("web", "$default_session_timeout", "env MAIA_SESSION_TIMEOUT changed")
    rule("web", "$sa_per_user_bayes", "env MAIA_PER_USER_BAYES on")
    rule("web", "$base_url", "env MAIA_BASE_URL url")
    rule("web", "date_default_timezone_set()", "tz")
    rule("web", "$purifier_cache $smarty_path $smarty_dir $purifier_path $maia_lib_dir", "image path")
    rule("web", "$loglevel $debuglevel $debug_popup", "image weblog")
    rule("web", "$auth_imap_tls_ca_file $auth_imap_tls_peer_name $auth_imap_tls_verify $auth_imap_allow_plaintext $auth_imap_timeout $maia_smtp", "image webenv")

    reason["account"]  = "the account maiad ran as; the image has its own"
    reason["path"]     = "a path on the old host; the image has its own"
    reason["listen"]   = "where maiad listened, and who could connect; in the image it listens on port 10024 for the mail server (MAIA_SCAN_ALLOW names other hosts)"
    reason["forward"]  = "where filtered mail went; the image sends it back to the mail server it came from (MAIA_REINJECT_HOST, MAIA_REINJECT_PORT)"
    reason["log"]      = "logging; the containers log to their own output"
    reason["weblog"]   = "the web interface's logging; the image's own"
    reason["decoder"]  = "an unpacking program on the old host; the image has its own"
    reason["virus"]    = "the virus scanners; the image uses its own ClamAV"
    reason["cache"]    = "maiad's caches; the image switches them off"
    reason["version"]  = "the version maiad names in mail headers; the new maiad has its own"
    reason["awl"]      = "SpamAssassin's AWL; the images keep sender reputation with TxRep instead (MAIA_TXREP_SQL)"
    reason["dbopts"]   = "the database connection; the image makes its own"
    reason["webenv"]   = "set from .env in the image"
    reason["unknown"]  = "the new maiad has no such setting, and with it maiad would not start"
    reason["webgone"]  = "the new web interface does not read it"
    reason["code"]     = "not a plain setting; add it by hand if it is still needed"
    reason["file"]     = "reads a file of the old host: copy that file into your folder and add the line with its new path"
    reason["module"]   = "loads a Perl module of the old host"
    reason["notvalue"] = "its value is worked out in code, so it could not be taken; set it by hand"
    reason["dbmany"]   = "the database: see the answers"
}

# --------------------------------------------------------------------------
# The defaults table
# --------------------------------------------------------------------------
function load_defaults(    line, f, n, v) {
    if (defaults == "") return
    while ((getline line < defaults) > 0) {
        if (line ~ /^#/ || line == "") continue
        n = split(line, f, "\t")
        if (f[1] == "D" && n >= 4) {
            v = f[4]
            for (n = 5; n in f; n++) v = v "\t" f[n]
            dflt[f[2], f[3], v] = 1
            if (literal(v, f[2] == "web" ? "php" : "perl")) dflt_lit[f[2], f[3], lit] = 1
            dflt_any[f[2], f[3]] = 1
        } else if (f[1] == "K" && n >= 3) {
            knows[f[2], f[3]] = 1
            knows_any[f[2]] = 1
        }
    }
    close(defaults)
}

# --------------------------------------------------------------------------
# Reading: statements out of Perl and PHP, with their text as written (raw),
# their code without comments (code), and a form for comparing (norm: the
# code with its spacing taken out).
# --------------------------------------------------------------------------
FNR == 1 { start_file() }
{ if (!skip_file) scan_line($0) }
END {
    if (mode == "report") exit
    if (nfiles > 0) end_file()
    if (mode == "read") finish()
}

function start_file(    base) {
    if (nfiles > 0) end_file()
    nfiles++
    base = FILENAME
    sub(/.*\//, "", base)
    cur_file = base
    if (role != "") cur_role = role
    else if (base ~ /^(maiad|amavisd)\.conf/) cur_role = "maiad"
    else if (base ~ /^maia\.conf/) cur_role = "maia"
    else if (base ~ /^config\.php/) cur_role = "web"
    else cur_role = ""
    role = ""
    lang = (cur_role == "web") ? "php" : "perl"
    skip_file = 0
    if (mode == "maiad-vars") { in_tags = 0; in_conf = 0; lang = "none"; return }
    if (cur_role == "") { skip_file = 1; return }
    st = ST_CODE; depth = 0; in_stmt = 0; ctrl = 0; pend = 0; stopped = 0
    in_php = (lang == "php") ? 0 : 1
    doc_term = ""; doc_next = ""; last_sig = ""; end_after_doc = 0
    if (mode == "read") files_line(cur_file "\t" cur_role)
}

function end_file() {
    if (lang == "none") return
    if (!skip_file && in_stmt) end_stmt()
}

function add(c, kind) {
    # kind: "s" string or quoted text (kept in code and norm), "c" code,
    # "x" comment (raw only)
    raw = raw c
    if (kind == "x") {
        if (code !~ / $/) code = code " "
        return
    }
    code = code c
    if (kind == "s") {
        if (c ~ /^[ \t\r\n]+$/) {
            if (norm !~ / $/) norm = norm " "
        } else norm = norm c
        return
    }
    if (c ~ /^[ \t\r\n]+$/) { gap = 1; return }
    if (gap && norm ~ /[A-Za-z0-9_]$/ && c ~ /^[A-Za-z0-9_$@%]/) norm = norm " "
    norm = norm c
    gap = 0
    last_sig = c
}

function begin_stmt(rest) {
    in_stmt = 1; stmt_line = FNR; raw = ""; code = ""; norm = ""; gap = 0; pend = 0
    ctrl = (rest ~ /^(if|unless|foreach|for|while|until|switch|function|sub|try|else|elsif|elseif)([^A-Za-z0-9_]|$)/ \
            || rest ~ /^do[ \t]*\{/ || rest ~ /^\{/)
}

function end_stmt() {
    if (!in_stmt) return
    in_stmt = 0
    sub(/[ \t\r\n]+$/, "", raw)
    sub(/;$/, "", norm)
    statement(raw, code, norm, stmt_line)
    raw = ""; code = ""; norm = ""; ctrl = 0; pend = 0
}

function closing(d) {
    if (d == "(") return ")"
    if (d == "[") return "]"
    if (d == "{") return "}"
    if (d == "<") return ">"
    return d
}

function scan_line(line,    n, i, c, rest, t, m, d, w) {
    if (mode == "maiad-vars") { maiad_vars(line); return }
    # The settings config.php.dist shows switched off are settings too.
    if (mode == "defaults" && with_knows && cur_role == "web" && match(line, /^[ \t]*(\/\/|#)[ \t]*\$[A-Za-z_][A-Za-z0-9_]*[ \t]*=/)) {
        t = substr(line, 1, RLENGTH)
        sub(/^[^$]*/, "", t)
        sub(/[ \t]*=$/, "", t)
        print "K\tweb\t" t
    }
    if (stopped) return
    if (st == ST_POD) { if (line ~ /^=cut/) st = ST_CODE; return }
    if (st == ST_DOC) {
        t = line
        sub(/^[ \t]+/, "", t)
        if (t == doc_term || (lang == "php" && index(t, doc_term) == 1 && substr(t, length(doc_term) + 1, 1) !~ /[A-Za-z0-9_]/)) {
            # The closing line: in PHP, what follows the name is code.
            st = ST_CODE
            i = index(line, doc_term) + length(doc_term)
            add(substr(line, 1, i - 1), "s")
            line = substr(line, i)
            # A Perl statement whose ; came before its text ends here.
            if (end_after_doc) { end_after_doc = 0; end_stmt() }
            if (line == "") { if (in_stmt) add("\n", "c"); return }
        } else {
            add(line "\n", "s")
            return
        }
    } else if (lang == "perl" && st == ST_CODE && !in_stmt) {
        if (line ~ /^=[A-Za-z]/) { st = ST_POD; return }
        if (line ~ /^__(END|DATA)__/) { stopped = 1; return }
    }
    n = length(line)
    i = 1
    while (i <= n + 1) {
        c = (i <= n) ? substr(line, i, 1) : "\n"
        if (st == ST_SQ || st == ST_DQ || st == ST_BT) {
            if (c == "\\" && i < n) { add(c substr(line, i + 1, 1), "s"); i += 2; continue }
            add(c, "s")
            if ((st == ST_SQ && c == "'") || (st == ST_DQ && c == "\"") || (st == ST_BT && c == "`")) st = ST_CODE
            i++
            continue
        }
        if (st == ST_BLOCK) {
            if (c == "*" && substr(line, i + 1, 1) == "/") { if (in_stmt) add("*/", "x"); st = ST_CODE; i += 2; continue }
            if (in_stmt) add(c, "x")
            i++
            continue
        }
        if (st == ST_Q) {
            if (c == "\\" && i < n) { add(c substr(line, i + 1, 1), "s"); i += 2; continue }
            if (q_open != q_close && c == q_open) { q_nest++; add(c, "s"); i++; continue }
            if (c == q_close) {
                if (q_nest > 0) { q_nest--; add(c, "s"); i++; continue }
                add(c, "s")
                i++
                q_parts--
                if (q_parts > 0) {
                    if (q_open != q_close) {
                        while (substr(line, i, 1) ~ /[ \t]/) { add(substr(line, i, 1), "s"); i++ }
                        q_open = substr(line, i, 1)
                        q_close = closing(q_open)
                        add(q_open, "s")
                        i++
                    }
                    continue
                }
                while (substr(line, i, 1) ~ /[a-z]/) { add(substr(line, i, 1), "s"); i++ }
                st = ST_CODE
                continue
            }
            add(c, "s")
            i++
            continue
        }
        # ST_CODE
        if (!in_php) {
            if (substr(line, i, 5) == "<?php") { in_php = 1; i += 5; continue }
            if (substr(line, i, 2) == "<?") { in_php = 1; i += 2; continue }
            i++
            continue
        }
        if (c == "\n") {
            if (in_stmt) add("\n", "c")
            if (doc_next != "") { doc_term = doc_next; doc_next = ""; st = ST_DOC }
            i++
            continue
        }
        rest = substr(line, i)
        if (lang == "php" && substr(rest, 1, 2) == "?>") {
            if (in_stmt) end_stmt()
            in_php = 0
            i += 2
            continue
        }
        # Comments
        if ((c == "#" && !(lang == "perl" && i > 1 && substr(line, i - 1, 1) == "$")) \
                || (lang == "php" && substr(rest, 1, 2) == "//")) {
            if (in_stmt) add(rest, "x")
            i = n + 1
            continue
        }
        if (lang == "php" && substr(rest, 1, 2) == "/*") {
            if (in_stmt) add("/*", "x")
            st = ST_BLOCK
            i += 2
            continue
        }
        if (c ~ /[ \t\r]/) {
            if (in_stmt) add(c, "c")
            i++
            continue
        }
        # A control statement ends at its last }, unless an else follows.
        if (in_stmt && pend) {
            if (rest ~ /^(else|elsif|elseif|catch|finally)([^A-Za-z0-9_]|$)/) {
                pend = 0
            } else if (c == ";") {
                add(c, "c")
                end_stmt()
                i++
                continue
            } else {
                end_stmt()
            }
        }
        if (!in_stmt) begin_stmt(rest)
        # Quotes
        if (c == "'" || c == "\"" || c == "`") {
            if (lang == "perl" && i > 1 && substr(line, i - 1, 1) == "$") { add(c, "c"); i++; continue }
            st = (c == "'") ? ST_SQ : (c == "\"") ? ST_DQ : ST_BT
            add(c, "s")
            i++
            continue
        }
        # Perl's quote-like operators: q qq qw qr m s tr y
        if (lang == "perl" && c ~ /[qmsty]/ && (i == 1 || substr(line, i - 1, 1) !~ /[A-Za-z0-9_$@%&:>]/) \
                && match(rest, /^(qq|qw|qr|q|m|tr|s|y)[ \t]*/)) {
            m = RLENGTH
            w = substr(rest, 1, m)
            d = substr(rest, m + 1, 1)
            if (d != "" && d !~ /[]A-Za-z0-9_ \t,;=)}>]/ && !(w ~ /[ \t]$/ && d == "#")) {
                q_open = d
                q_close = closing(d)
                q_nest = 0
                q_parts = (w ~ /^(s|tr|y)[ \t]*$/) ? 2 : 1
                add(w d, "s")
                st = ST_Q
                i += m + 1
                continue
            }
        }
        # A regular expression after =~ or !~
        if (lang == "perl" && c == "/" && last_sig == "~") {
            q_open = "/"; q_close = "/"; q_nest = 0; q_parts = 1
            add(c, "s")
            st = ST_Q
            i++
            continue
        }
        # Here-documents: the text starts on the next line.
        if (c == "<" && substr(rest, 1, 2) == "<<") {
            if (lang == "php" && match(rest, /^<<<[ \t]*["']?[A-Za-z_][A-Za-z0-9_]*["']?/)) {
                t = substr(rest, 1, RLENGTH)
                add(t, "s")
                gsub(/^<<<[ \t]*|["']/, "", t)
                doc_next = t
                i += RLENGTH
                continue
            }
            if (lang == "perl" && match(rest, /^<<~?(["'][A-Za-z_][A-Za-z0-9_]*["']|[A-Za-z_][A-Za-z0-9_]*)/)) {
                t = substr(rest, 1, RLENGTH)
                add(t, "s")
                gsub(/^<<~?|["']/, "", t)
                doc_next = t
                i += RLENGTH
                continue
            }
        }
        if (c == "(" || c == "[" || c == "{") {
            depth++
            add(c, "c")
            i++
            continue
        }
        if (c == ")" || c == "]" || c == "}") {
            if (depth > 0) depth--
            add(c, "c")
            if (c == "}" && depth == 0 && ctrl) pend = 1
            i++
            continue
        }
        if (c == ";" && depth == 0) {
            add(c, "c")
            # A here-document's text, on the lines that follow, is part of it.
            if (doc_next != "") end_after_doc = 1
            else end_stmt()
            i++
            continue
        }
        add(c, "c")
        i++
    }
}

# maiad's own list of the settings maiad.conf may set: the variables in
# Amavis::Conf's %EXPORT_TAGS.
function maiad_vars(line,    t) {
    if (line ~ /^package Amavis::Conf;/) { in_conf = 1; return }
    if (line ~ /^package /) { in_conf = 0; return }
    if (!in_conf) return
    if (line ~ /%EXPORT_TAGS[ \t]*=[ \t]*\(/) { in_tags = 1; return }
    if (!in_tags) return
    if (line ~ /^[ \t]*\);/) { in_tags = 0; return }
    t = line
    sub(/#.*/, "", t)
    while (match(t, /[$@%][A-Za-z_][A-Za-z0-9_]*/)) {
        print "K\tmaiad\t" substr(t, RSTART, RLENGTH)
        t = substr(t, RSTART + RLENGTH)
    }
}

# --------------------------------------------------------------------------
# One statement: what it sets.
#   kind    assign ($x = ...), elem ($x{...} = ...), modify (push, .=, ...),
#           call (name(...)), use, value (a bare value such as 1;), other
#   name    the setting: $x, @x, %x; name() for a call
#   value   the code after =
# --------------------------------------------------------------------------
function parse(c,    s, r, nm) {
    s = c
    sub(/^[ \t\r\n]+/, "", s)
    kind = "other"; name = ""; value = ""
    if (match(s, /^[$@%][A-Za-z_][A-Za-z0-9_]*(::[A-Za-z_][A-Za-z0-9_]*)*/) && (lang == "perl" || substr(s, 1, 1) == "$")) {
        nm = substr(s, 1, RLENGTH)
        r = substr(s, RLENGTH + 1)
        sub(/^[ \t\r\n]+/, "", r)
        if (r ~ /^=([^=~>]|$)/) {
            kind = "assign"; name = nm; value = substr(r, 2)
        } else if (substr(nm, 1, 1) == "$" && r ~ /^(\{|\[|->)/) {
            kind = "elem"
            if (lang == "php") name = nm
            else name = (substr(r, 1, 1) == "[" ? "@" : "%") substr(nm, 2)
        } else if (r ~ /^(\.|\|\||&&|\/\/|\+|-|\*|\/|x)=/) {
            kind = "modify"; name = nm
        }
    } else if (lang == "perl" && match(s, /^(push|unshift)[ \t\r\n(]*[@$][A-Za-z_][A-Za-z0-9_]*/)) {
        kind = "modify"
        name = substr(s, 1, RLENGTH)
        sub(/^(push|unshift)[ \t\r\n(]*/, "", name)
        if (substr(name, 1, 1) == "$") name = "@" substr(name, 2)
    } else if (match(s, /^(use|no|require|require_once|include|include_once|do)([^A-Za-z0-9_]|$)/)) {
        kind = "use"; name = substr(s, 1, RLENGTH)
        sub(/[^A-Za-z_]$/, "", name)
    } else if (match(s, /^[A-Za-z_][A-Za-z0-9_:]*/)) {
        name = substr(s, 1, RLENGTH)
        r = substr(s, RLENGTH + 1)
        sub(/^[ \t\r\n]+/, "", r)
        if (name ~ /^(if|unless|foreach|for|while|until|switch|function|sub|try|else|elsif|elseif)$/) kind = "other"
        else { kind = "call"; name = name "()" }
    } else if (s ~ /^[0-9]/) {
        kind = "value"
    }
    sub(/[ \t\r\n]*;[ \t\r\n]*$/, "", value)
    sub(/^[ \t\r\n]+/, "", value)
    sub(/[ \t\r\n]+$/, "", value)
}

# literal(CODE, LANG): whether CODE is a plain value, which is then in lit:
# a string, a number, a sum or product of numbers, undef/null, true/false,
# or a list of strings (its items separated by spaces).
function literal(v, lg,    t, n, i, a, b, s, p, fac, items) {
    lit = ""
    t = v
    sub(/^[ \t\r\n]+/, "", t)
    sub(/[ \t\r\n;]+$/, "", t)
    if (t == "") return 0
    if (lg == "perl" && t == "undef") { lit = ""; lit_undef = 1; return 1 }
    lit_undef = 0
    if (lg == "php" && tolower(t) == "null") { lit = ""; lit_undef = 1; return 1 }
    if (lg == "php" && tolower(t) == "true") { lit = "1"; return 1 }
    if (lg == "php" && tolower(t) == "false") { lit = "0"; return 1 }
    if (string_value(t, lg)) { lit = sv; return 1 }
    if (t ~ /^[-+]?[0-9]+(\.[0-9]+)?([ \t]*[-+*][ \t]*[0-9]+(\.[0-9]+)?)*$/) {
        # Products first, then the sum.
        gsub(/[ \t]/, "", t)
        gsub(/-/, "+-", t)
        n = split(t, a, "+")
        s = 0
        for (i = 1; i <= n; i++) {
            if (a[i] == "") continue
            p = 1
            b = split(a[i], fac, "*")
            for (b = b; b >= 1; b--) p *= fac[b] + 0
            s += p
        }
        lit = s ""
        return 1
    }
    # Lists of strings: qw(...), ( 'a', 'b' ), [ 'a', 'b' ], array('a', 'b')
    if (lg == "perl" && match(t, /^qw[ \t]*[^A-Za-z0-9_ \t]/)) {
        b = substr(t, RLENGTH, 1)
        if (substr(t, length(t), 1) != closing(b)) return 0
        t = substr(t, RLENGTH + 1, length(t) - RLENGTH - 1)
        gsub(/[ \t\r\n]+/, " ", t)
        sub(/^ /, "", t)
        sub(/ $/, "", t)
        lit = t
        return 1
    }
    if (lg == "php") sub(/^array[ \t]*\(/, "(", t)
    if (t ~ /^\(.*\)$/ || t ~ /^\[.*\]$/) {
        t = substr(t, 2, length(t) - 2)
        items = ""
        while (1) {
            sub(/^[ \t\r\n]+/, "", t)
            if (t == "") break
            if (!match(t, /^('([^'\\]|\\.)*'|"([^"\\$@]|\\.)*")/)) return 0
            if (!string_value(substr(t, 1, RLENGTH), lg)) return 0
            items = items (items == "" ? "" : " ") sv
            t = substr(t, RLENGTH + 1)
            sub(/^[ \t\r\n]+/, "", t)
            if (t == "") break
            if (substr(t, 1, 1) != ",") return 0
            t = substr(t, 2)
        }
        lit = items
        return 1
    }
    return 0
}

# string_value(T, LANG): a quoted string with nothing worked out in it; its
# text is then in sv.
function string_value(t, lg,    q, body, out, i, c, n) {
    q = substr(t, 1, 1)
    if ((q != "'" && q != "\"") || length(t) < 2 || substr(t, length(t), 1) != q) return 0
    body = substr(t, 2, length(t) - 2)
    out = ""
    n = length(body)
    for (i = 1; i <= n; i++) {
        c = substr(body, i, 1)
        if (c == q) return 0
        if (q == "\"" && (c == "$" || (lg == "perl" && c == "@"))) return 0
        if (c == "\\" && i < n) {
            c = substr(body, ++i, 1)
            if (q == "\"") {
                if (c == "n") c = "\n"
                else if (c == "t") c = "\t"
            } else if (c != "\\" && c != "'") c = "\\" c
        }
        out = out c
    }
    sv = out
    return 1
}

# --------------------------------------------------------------------------
# Defaults mode: the table's lines
# --------------------------------------------------------------------------
function statement(r, c, nrm, ln) {
    parse(c)
    if (mode == "defaults") {
        if (kind == "assign" || kind == "elem")
            print "D\t" cur_role "\t" name "\t" (kind == "elem" ? nrm : value_norm(nrm))
        if (with_knows && cur_role == "web" && kind == "assign") print "K\tweb\t" name
        return
    }
    if (mode == "read") read_statement(r, c, nrm, ln)
}

# The norm of the value alone: what follows the first =.
function value_norm(nrm,    i) {
    i = index(nrm, "=")
    return i ? substr(nrm, i + 1) : nrm
}

# --------------------------------------------------------------------------
# Read mode
# --------------------------------------------------------------------------
function files_line(s) { print s > (out "/files") }
function left(ln, nm, why) { print cur_file "\t" ln "\t" nm "\t" why > (out "/left") }
function fact(k, v) { facts[k] = v }

function is_default(nm, nrm,    vn) {
    vn = (kind == "elem") ? nrm : value_norm(nrm)
    if ((cur_role, nm, vn) in dflt) return 1
    if (kind == "assign" && literal(value, lang) && ((cur_role, nm, lit) in dflt_lit)) return 1
    return 0
}

function read_statement(r, c, nrm, ln,    what, nm) {
    nm = name
    cur_norm = nrm
    call_code = c
    # The header line and the closing "1;" of every maiad.conf and maia.conf
    if (kind == "use" && nm == "use" && c ~ /^[ \t\r\n]*use[ \t]+strict/) return
    if (kind == "value") return
    if (kind == "use") {
        if (nm == "use" || nm == "no") left(ln, first_word(c), "module")
        else left(ln, nm, "file")
        return
    }
    if (kind == "call") {
        if ((cur_role, nm) in rules) { what = rules[cur_role, nm]; apply(what, ln, nm); return }
        if (nm ~ /^read_(hash|array|text|l10n_templates)\(\)$/) left(ln, nm, "file")
        else left(ln, nm, "code")
        return
    }
    if (kind == "other") { left(ln, "(" first_word(c) ")", "code"); return }
    if (cur_role == "maiad" && nm == "$X_HEADER_LINE" && literal(value, lang) && lit ~ /^Maia Mailguard [0-9.]+[a-z0-9.-]*$/) {
        version = lit
        sub(/^Maia Mailguard /, "", version)
        versions[cur_file] = version
    }
    if (cur_role == "maiad" && nm == "$daemon_user" && literal(value, lang)) fact("daemon_user", lit)
    if (cur_role == "maiad" && nm == "$MYHOME" && literal(value, lang)) myhome = lit
    if ((cur_role, nm) in rules) {
        what = rules[cur_role, nm]
        # A setting that becomes an answer, but whose value is worked out in
        # code, goes to your own file as it is, where that file can hold it.
        if (what ~ /^env/ && kind == "assign" && !literal(value, lang) && may_carry(nm)) { carry(r, ln, nm); return }
        if (kind == "assign" || what !~ /^env/) { apply(what, ln, nm); return }
    }
    # A setting of yours, if it differs from Maia's
    if (is_default(nm, nrm)) { print cur_file "\t" nm > (out "/same"); return }
    if (!may_carry(nm)) { left(ln, nm, cur_role == "maiad" ? "unknown" : "webgone"); return }
    carry(r, ln, nm)
}

# Whether the new version reads the setting: maiad refuses one it does not
# know; the web interface ignores it. maia.conf may hold anything.
function may_carry(nm) {
    if (cur_role == "maiad" && knows_any["maiad"] && !(("maiad", nm) in knows)) return 0
    if (cur_role == "web" && knows_any["web"] && !(("web", nm) in knows)) return 0
    return 1
}

function first_word(c,    s) {
    s = c
    sub(/^[ \t\r\n]+/, "", s)
    if (match(s, /^[A-Za-z_][A-Za-z0-9_:]*/)) return substr(s, 1, RLENGTH)
    return substr(s, 1, 1)
}

function carry(r, ln, nm,    dest) {
    dest = (cur_role == "maiad") ? "scan" : (cur_role == "maia") ? "cron" : "web"
    printf "%s\n\n", r > (out "/" dest)
    print dest "\t" cur_file "\t" ln "\t" nm > (out "/carried")
}

function apply(what, ln, nm,    w, n) {
    n = split(what, w, " ")
    if (w[1] == "image") { left(ln, nm, w[2]); return }
    if (w[1] == "drop") { left(ln, nm, w[2]); return }
    if (w[1] == "db") { db_setting(ln, nm); return }
    if (w[1] == "key") {
        if (literal(value, lang) && lit != "") {
            fact("key_file", lit)
            fact("key_where", cur_file " " nm)
        } else if (match(value, /"\$MYHOME\/[A-Za-z0-9._\/-]+"/)) {
            # (as amavisd.conf had it: only the file's name matters)
            fact("key_file", (myhome != "" ? myhome : "$MYHOME") substr(value, RSTART + 8, RLENGTH - 9))
            fact("key_where", cur_file " " nm)
        } else if (!(literal(value, lang) && lit == "")) left(ln, nm, "notvalue")
        return
    }
    if (w[1] == "imap" || w[1] == "pop3") {
        if (!literal(value, lang)) { left(ln, nm, "notvalue"); return }
        mail_login[w[1], nm ~ /host/ ? "host" : "port"] = lit
        mail_login[w[1], "where"] = cur_file
        return
    }
    if (w[1] == "tz") {
        if (match(value_of_call(), /^[ \t]*('[^']*'|"[^"$]*")[ \t]*$/) && string_value(trimmed(value_of_call()), lang)) {
            take("TZ", sv, cur_file " " nm, "tz", ln, nm)
        } else left(ln, nm, "notvalue")
        return
    }
    if (w[1] == "env") {
        if (!literal(value, lang)) { left(ln, nm, "notvalue"); return }
        take(w[2], lit, cur_file " " nm, w[3], ln, nm)
        return
    }
}

function trimmed(s) { sub(/^[ \t\r\n]+/, "", s); sub(/[ \t\r\n]+$/, "", s); return s }

# The argument of a call such as date_default_timezone_set('Europe/Berlin')
function value_of_call(    s) {
    s = call_code
    sub(/^[^(]*\(/, "", s)
    sub(/\)[ \t\r\n;]*$/, "", s)
    return s
}

# take NAME VALUE WHERE HOW: an answer, unless HOW says the value is one to
# leave alone.
#   domain, fqdn   a name with a dot, and not a template's
#   changed        only a value other than Maia's own
#   on             only when switched on (written as 1)
#   list           a list (written separated by spaces)
#   set            only when not empty
#   number, word   as it is
#   url, tz        as it is, unless it is the template's example
function take(env, v, where, how, ln, nm,    t) {
    if (how == "domain" || how == "fqdn") {
        if (v !~ /\./ || v ~ /(^|\.)(yourdomain|domain)\.tld$/ || v ~ /__/) { keep(env, v, where, "the template's example"); return }
    } else if (how == "changed") {
        if (is_default(nm, cur_norm)) { print cur_file "\t" nm > (out "/same"); return }
    } else if (how == "on") {
        if (v == "" || v == "0") return
        v = 1
    } else if (how == "set") {
        if (v == "") return
    } else if (how == "url") {
        if (v ~ /^https?:\/\/example\.com\/?$/ || v == "") { keep(env, v, where, "the template's example"); return }
        # The mail templates add the page name: no slash at the end.
        sub(/\/+$/, "", v)
    } else if (how == "tz") {
        if (v == "America/Los_Angeles" && cur_role == "web") { keep(env, v, where, "the example in Maia's config.php.dist; this host's own zone is offered"); return }
    }
    if (how == "list" && kind != "assign") return
    want(env, v, where)
}

function keep(env, v, where, why) { print env "\t" v "\t" where "\t" why > (out "/keep") }

# want NAME VALUE WHERE: the first file to name a value decides it (maia.conf
# is read first, then maiad.conf, then config.php), except for the settings
# of logins, where config.php's decides; a file that differs is noted.
function want(env, v, where,    pri) {
    if (v == "") return
    pri = (cur_role == "web" && env ~ /^(MAIA_AUTH_METHOD|MAIA_ADDRESS_REWRITING_TYPE|MAIA_ROUTING_DOMAIN)$/) ? 2 : 1
    if (env in got) {
        if (got[env] == v) return
        if (pri > got_pri[env]) {
            differs[env] = differs[env] "\n" got_where[env] "\t" got[env]
            got[env] = v
            got_where[env] = where
            got_pri[env] = pri
        } else differs[env] = differs[env] "\n" where "\t" v
        return
    }
    got[env] = v
    got_where[env] = where
    got_pri[env] = pri
    order[++norder] = env
}

# --------------------------------------------------------------------------
# The database connection, from any of the three files
# --------------------------------------------------------------------------
function db_setting(ln, nm,    v, d, n, f, i, kv) {
    if (nm == "@lookup_sql_dsn") {
        # ( ['DBI:...', 'user', 'password'], ... ): the first entry
        v = value
        gsub(/[ \t\r\n]+/, " ", v)
        if (!match(v, /\[ ?('([^'\\]|\\.)*'|"([^"\\$@]|\\.)*") ?, ?('([^'\\]|\\.)*'|"([^"\\$@]|\\.)*") ?, ?('([^'\\]|\\.)*'|"([^"\\$@]|\\.)*") ?,? ?\]/)) { left(ln, nm, "notvalue"); return }
        v = substr(v, RSTART + 1, RLENGTH - 2)
        n = 0
        while (match(v, /'([^'\\]|\\.)*'|"([^"\\$@]|\\.)*"/)) {
            string_value(substr(v, RSTART, RLENGTH), "perl")
            f[++n] = sv
            v = substr(v, RSTART + RLENGTH)
        }
        dbi_dsn(f[1], "maiad")
        db["maiad", "user"] = f[2]
        db["maiad", "password"] = f[3]
        db_where["maiad"] = cur_file " " nm
        return
    }
    if (!literal(value, lang)) { left(ln, nm, "notvalue"); return }
    if (nm == "$dsn") { dbi_dsn(lit, "maia"); db_where["maia"] = cur_file " $dsn"; return }
    if (nm == "$username") { db["maia", "user"] = lit; return }
    if (nm == "$password") { db["maia", "password"] = lit; return }
    if (nm == "$maia_dbuser") { db["web", "user"] = lit; return }
    if (nm == "$maia_dbuser_pass") { db["web", "password"] = lit; return }
    if (nm == "$maia_sql_dsn") {
        db_where["web"] = cur_file " $maia_sql_dsn"
        if (lit ~ /^[A-Za-z0-9]+(\([^)]*\))?:\/\//) { pear_dsn(lit); fact("web_dsn", "pear") }
        else pdo_dsn(lit)
        return
    }
}

function db_type(t) {
    t = tolower(t)
    if (t == "mysql" || t == "mysqli" || t == "mariadb") return "mysql"
    if (t == "pg" || t == "pgsql" || t == "postgres" || t == "postgresql") return "pgsql"
    return "?" t
}

# DBI: DBI:mysql:database=maia;host=db;port=3306, DBI:mysql:maia:db:3306,
# DBI:Pg:dbname=maia;host=db;port=5432
function dbi_dsn(s, r,    rest, n, a, i, kv, k) {
    db[r, "dsn"] = 1
    if (!match(s, /^[Dd][Bb][Ii]:[A-Za-z]+:/)) { db[r, "type"] = "?"; return }
    n = split(s, a, ":")
    db[r, "type"] = db_type(a[2])
    rest = substr(s, RLENGTH + 1)
    if (rest ~ /=/) {
        n = split(rest, a, ";")
        for (i = 1; i <= n; i++) {
            k = a[i]; sub(/=.*/, "", k); k = tolower(k)
            kv = a[i]; sub(/^[^=]*=/, "", kv)
            if (k == "database" || k == "dbname" || k == "db") db[r, "name"] = kv
            else if (k == "host" || k == "hostname") db[r, "host"] = kv
            else if (k == "port") db[r, "port"] = kv
            else if (k ~ /socket/) db[r, "socket"] = kv
        }
    } else {
        n = split(rest, a, ":")
        db[r, "name"] = a[1]
        if (n >= 2) db[r, "host"] = a[2]
        if (n >= 3) db[r, "port"] = a[3]
    }
}

# PDO: mysql:host=db;port=3306;dbname=maia, pgsql:host=db;dbname=maia
function pdo_dsn(s,    n, a, i, k, kv) {
    db["web", "dsn"] = 1
    if (!match(s, /^[a-z]+:/)) { db["web", "type"] = "?"; return }
    db["web", "type"] = db_type(substr(s, 1, RLENGTH - 1))
    n = split(substr(s, RLENGTH + 1), a, ";")
    for (i = 1; i <= n; i++) {
        k = a[i]; sub(/=.*/, "", k); k = tolower(k)
        kv = a[i]; sub(/^[^=]*=/, "", kv)
        if (k == "dbname") db["web", "name"] = kv
        else if (k == "host") db["web", "host"] = kv
        else if (k == "port") db["web", "port"] = kv
        else if (k == "unix_socket") db["web", "socket"] = kv
    }
}

# PEAR DB, as Maia before 1.05 had it: mysqli://user:password@tcp(host:port)/maia,
# pgsql://user:password@unix(/tmp/.s.PGSQL.5432)/maia; read as PEAR DB read it
# (upgrade/convert-config.php in Maia does the same).
function pear_dsn(s,    t, i, at, str, p, proto, opts, rest) {
    db["web", "dsn"] = 1
    i = index(s, "://")
    t = substr(s, 1, i - 1)
    sub(/\(.*/, "", t)
    db["web", "type"] = db_type(t)
    rest = substr(s, i + 3)
    at = 0
    for (i = length(rest); i >= 1; i--) if (substr(rest, i, 1) == "@") { at = i; break }
    if (at) {
        str = substr(rest, 1, at - 1)
        rest = substr(rest, at + 1)
        p = index(str, ":")
        if (p) {
            db["web", "user"] = url_decode(substr(str, 1, p - 1))
            db["web", "password"] = url_decode(substr(str, p + 1))
        } else db["web", "user"] = url_decode(str)
    }
    proto = ""; opts = ""
    if (match(rest, /^[^(]+\(/)) {
        proto = substr(rest, 1, RLENGTH - 1)
        rest = substr(rest, RLENGTH + 1)
        i = index(rest, ")")
        opts = substr(rest, 1, i - 1)
        rest = substr(rest, i + 1)
        sub(/^\//, "", rest)
    } else {
        if (index(rest, "+")) { proto = substr(rest, 1, index(rest, "+") - 1); rest = substr(rest, index(rest, "+") + 1) }
        if (index(rest, "/")) { opts = substr(rest, 1, index(rest, "/") - 1); rest = substr(rest, index(rest, "/") + 1) }
        else { opts = rest; rest = "" }
    }
    if (proto == "") proto = "tcp"
    opts = url_decode(opts)
    if (proto == "tcp") {
        if (index(opts, ":")) { db["web", "port"] = substr(opts, index(opts, ":") + 1); opts = substr(opts, 1, index(opts, ":") - 1) }
        db["web", "host"] = opts
    } else if (proto == "unix") db["web", "socket"] = opts
    if (rest != "") {
        sub(/\?.*/, "", rest)
        db["web", "name"] = url_decode(rest)
    }
}

function url_decode(s,    out, i, c, h) {
    out = ""
    for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (c == "%" && substr(s, i + 1, 2) ~ /^[0-9A-Fa-f][0-9A-Fa-f]$/) {
            h = substr(s, i + 1, 2)
            out = out sprintf("%c", hexval(h))
            i += 2
        } else out = out c
    }
    return out
}
function hexval(h,    d) {
    d = "0123456789abcdef"
    h = tolower(h)
    return (index(d, substr(h, 1, 1)) - 1) * 16 + index(d, substr(h, 2, 1)) - 1
}

# --------------------------------------------------------------------------
# The end: the answers, from what all the files said
# --------------------------------------------------------------------------
function finish(    r, n, i, roles, first, k, keys, h, p, env, t, sep, x) {
    # The database: maia.conf, then maiad.conf, then config.php
    n = split("maia maiad web", roles, " ")
    first = ""
    for (i = 1; i <= n; i++) if ((roles[i], "dsn") in db) { first = roles[i]; break }
    if (first != "") {
        t = db[first, "type"]
        if (t !~ /^\?/) {
            want_db("MAIA_DB_TYPE", t, first)
            h = (first, "host") in db ? db[first, "host"] : ""
            if (h == "" || h == "localhost" || h == "127.0.0.1" || h == "::1" || h ~ /^\// || (first, "socket") in db) {
                keep("MAIA_DB_HOST", h == "" ? "(a socket)" : h, db_where[first], "the old host itself: name the database server as these containers reach it")
            } else want_db("MAIA_DB_HOST", h, first)
            p = (first, "port") in db ? db[first, "port"] : ""
            if (p != "" && !((t == "mysql" && p == "3306") || (t == "pgsql" && p == "5432"))) want_db("MAIA_DB_PORT", p, first)
            if ((first, "name") in db && db[first, "name"] != "") want_db("MAIA_DB_NAME", db[first, "name"], first)
            if ((first, "user") in db && db[first, "user"] != "") want_db("MAIA_DB_USER", db[first, "user"], first)
            if ((first, "password") in db && db[first, "password"] != "") {
                if (db[first, "password"] ~ /^(password|passwd|__PASSWORD__)$/) keep("MAIA_DB_PASSWORD", "", db_where[first], "the template's example")
                else want_db("MAIA_DB_PASSWORD", db[first, "password"], first)
            }
        } else keep("MAIA_DB_TYPE", substr(t, 2), db_where[first], "a database these images do not connect to")
        # Do the other files agree?
        for (i = 1; i <= n; i++) {
            r = roles[i]
            if (r == first || !((r, "dsn") in db)) continue
            split("type host port name user password", keys, " ")
            for (k = 1; k <= 6; k++) {
                x = keys[k]
                if (((first, x) in db) && ((r, x) in db) && db[first, x] != db[r, x]) {
                    print db_where[r] "\t" x "\t" (x == "password" ? "" : db[r, x]) "\t" db_where[first] > (out "/dbdiffer")
                }
            }
        }
    }
    # Logins through IMAP or POP3: their server, as MAIA_IMAP_HOST and the
    # like, when that is how people log in
    cur_role = "web"
    if (got["MAIA_AUTH_METHOD"] == "imap") login_host("imap", "MAIA_IMAP_HOST", "MAIA_IMAP_PORT", 143, 993)
    if (got["MAIA_AUTH_METHOD"] == "pop3") login_host("pop3", "MAIA_POP3_HOST", "MAIA_POP3_PORT", 110, 995)

    for (i = 1; i <= norder; i++) {
        env = order[i]
        if (env ~ /^(MAIA_DB_TYPE|MAIA_DB_HOST|MAIA_DB_PORT|MAIA_DB_NAME|MAIA_DB_USER|MAIA_DB_PASSWORD|MAIA_MAIL_DOMAIN|MAIA_MX_HOSTNAME|MAIA_SCAN_PROCESSES|MAIA_BASE_URL|MAIA_AUTH_METHOD|MAIA_IMAP_HOST|MAIA_ADDRESS_REWRITING_TYPE|MAIA_DNS_RESOLVERS|TZ)$/)
            f_out = out "/answers"
        else f_out = out "/extras"
        print env "\t" got[env] "\t" got_where[env] > f_out
        if (env in differs) {
            t = differs[env]
            sub(/^\n/, "", t)
            print env "\t" t > (out "/differs")
        }
    }
    n = split("key_file key_where daemon_user web_dsn", keys, " ")
    for (i = 1; i <= n; i++) if (keys[i] in facts) print keys[i] "\t" facts[keys[i]] > (out "/facts")
    for (k in versions) print "version\t" k "\t" versions[k] > (out "/facts")
}

function want_db(env, v, r) { want(env, v, db_where[r]) }

function login_host(kind, host_env, port_env, plain, tls,    h, p, where) {
    if (!((kind, "host") in mail_login)) return
    h = mail_login[kind, "host"]
    p = ((kind, "port") in mail_login) ? mail_login[kind, "port"] : ""
    where = mail_login[kind, "where"]
    if (h == "" || h == "localhost" || h == "127.0.0.1" || h == "::1") {
        keep(host_env, h, where, "the old host itself: name the mail server as these containers reach it")
        return
    }
    if (h ~ /[{}\/]/ && h !~ /^(ssl|tls):\/\/[^\/{}]+$/) { keep(host_env, h, where, "not a plain host name; set it by hand"); return }
    if (h !~ /:\/\// && p == tls) h = "ssl://" h
    want(host_env, h, where " $auth_" kind "_host")
    if (p != "" && p != plain && p != tls) want(port_env, p, where " $auth_" kind "_port")
}

# --------------------------------------------------------------------------
# Report mode: what was taken and what was left out, for maia-setup to show
# and keep. Reads the folder read mode wrote (out), with what maia-setup
# added to it:
#   taken     NAME<TAB>value<TAB>where<TAB>answer|env
#   final     NAME<TAB>the value .env has now
#   keep      (also) values maia-setup did not take, and why
#   written   PART<TAB>path<TAB>new|added|beside
#   elsewhere PART: settings for a part that does not run here
#   key       copied|same|differs|missing<TAB>path
#   also      what else is in the folder, one line each
#
#   awk -f import.awk -v mode=report -v out=FOLDER -v from=DIR [-v full=1]
#
# full=1 lists every setting left out; without it, how many, by reason.
# Passwords are never shown.
# --------------------------------------------------------------------------
function rl(file, arr,    n, line) {
    n = 0
    while ((getline line < (out "/" file)) > 0) arr[++n] = line
    close(out "/" file)
    return n
}
function shown(name, v) {
    if (name ~ /PASSWORD/) return "(the old files' password)"
    if (v ~ /[^A-Za-z0-9_@%+=:,.\/-]/) return "'" v "'"
    return v
}
function pad(s, w) { while (length(s) < w) s = s " "; return s }
function report(    n, i, f, a, line, m, final, k, part, file, ln, nm, why, cnt, byreason, files, fl, nf, order, x, said, w) {
    n = rl("exports", a)
    if (n) printf "From the old hosts, by maia-export:\n"
    else printf "From the earlier installation in %s\n", from
    for (i = 1; i <= n; i++) {
        split(a[i], f, "\t")
        print "  " f[1] (f[2] != "" ? " (" f[2] ")" : "") ": " f[3]
    }
    n = rl("files", a)
    nf = 0
    for (i = 1; i <= n; i++) { split(a[i], f, "\t"); files[++nf] = f[1] }
    m = rl("facts", x)
    for (i = 1; i <= m; i++) {
        split(x[i], f, "\t")
        if (f[1] == "version") version_of[f[2]] = f[3]
        if (f[1] == "web_dsn" && f[2] == "pear") pear = 1
        if (f[1] == "daemon_user") daemon_user = f[2]
    }
    if (nf) printf "\nRead:\n"
    for (i = 1; i <= nf; i++) {
        line = "  " pad(files[i], 13)
        if (files[i] in version_of) line = line "Maia " version_of[files[i]]
        else if (files[i] == "config.php" && pear) line = line "with the database string of Maia before 1.05 (PEAR DB)"
        sub(/ +$/, "", line)
        print line
    }

    m = rl("final", x)
    for (i = 1; i <= m; i++) { k = x[i]; sub(/\t.*/, "", k); v = x[i]; sub(/^[^\t]*\t/, "", v); final[k] = v }
    n = rl("taken", a)
    said = 0
    for (i = 1; i <= n; i++) {
        split(a[i], f, "\t")
        if (f[4] != "answer") continue
        if (!said++) printf "\nTaken as answers (the values offered):\n"
        line = "  " pad(f[1] "=" shown(f[1], f[2]), 40) " " f[3]
        if ((f[1] in final) && final[f[1]] != f[2]) {
            if (final[f[1]] == "") line = line "; not used on this host"
            else if (f[1] ~ /PASSWORD/) line = line "; you gave another"
            else line = line "; you answered " final[f[1]]
        }
        print line
    }
    said = 0
    for (i = 1; i <= n; i++) {
        split(a[i], f, "\t")
        if (f[4] != "env") continue
        if (!said++) printf "\nAdded to .env, as settings of yours:\n"
        print "  " pad(f[1] "=" shown(f[1], f[2]), 40) " " f[3]
    }
    n = rl("keep", a)
    if (n) printf "\nNot taken:\n"
    for (i = 1; i <= n; i++) {
        split(a[i], f, "\t")
        line = "  " f[1] (f[2] != "" ? "=" shown(f[1], f[2]) : "") " (" f[3] "): " f[4]
        print line
    }
    # What was taken, and from where: to say which file's value won.
    cnt = rl("answers", x)
    for (i = 1; i <= cnt; i++) { split(x[i], f, "\t"); took[f[1]] = f[3] }
    cnt = rl("extras", x)
    for (i = 1; i <= cnt; i++) { split(x[i], f, "\t"); took[f[1]] = f[3] }
    n = rl("differs", a)
    m = rl("dbdiffer", x)
    if (n + m) printf "\nThe files disagree:\n"
    for (i = 1; i <= n; i++) {
        k = a[i]; sub(/\t.*/, "", k)
        line = a[i]; sub(/^[^\t]*\t/, "", line)
        cnt = split(line, f, "\n")
        for (w = 1; w <= cnt; w++) {
            split(f[w], fl, "\t")
            print "  " k ": " fl[1] " says " shown(k, fl[2]) "; " took[k] " was taken"
        }
    }
    for (i = 1; i <= m; i++) {
        split(x[i], f, "\t")
        if (f[2] == "password") print "  the database's password: " f[1] " has another; " f[4] " was taken"
        else print "  the database's " (f[2] == "name" ? "name" : f[2] == "type" ? "kind" : f[2]) ": " f[1] " says " f[3] "; " f[4] " was taken"
    }

    n = rl("hosts", a)
    if (n) printf "\nThe old hosts differ. These have otherwise:\n"
    for (i = 1; i <= n; i++) {
        line = a[i]; k = line; sub(/\t.*/, "", k); sub(/^[^\t]*\t/, "", line)
        if (k != said) { print "  " k ":"; said = k }
        print "    " line
    }

    n = rl("key", a)
    if (n) {
        split(a[1], f, "\t")
        printf "\nThe key of the mail stored encrypted:\n"
        if (f[1] == "copied") print "  copied to " f[2] " (MAIA_KEY_FILE)"
        else if (f[1] == "same") print "  " f[2] " has it already (MAIA_KEY_FILE)"
        else if (f[1] == "differs") print "  NOT copied: " f[2] " is there already and is another file. Mail stored with the old key cannot be read without it"
        else print "  " f[2]
    }

    n = rl("written", a)
    m = rl("carried", x)
    if (n || m) printf "\nYour own files:\n"
    for (i = 1; i <= n; i++) {
        split(a[i], f, "\t")
        part = f[1]
        if (f[3] == "new") print "  " f[2] " (new)"
        else if (f[3] == "added") print "  " f[2] " (added at its end)"
        else print "  " f[2] " (beside your own file, which has settings already: copy over what you want)"
        written_part[part] = 1
        carried_list(x, m, part)
    }
    n = rl("elsewhere", a)
    for (i = 1; i <= n; i++) {
        part = a[i]
        written_part[part] = 1
        print "  For a host that runs the " (part == "scan" ? "mail filter" : part == "cron" ? "maintenance scripts" : "web interface") \
            " (" (part == "scan" ? "maiad.local.conf" : part == "cron" ? "maia.local.conf" : "config.local.php") \
            "): run maia-setup --import there too. They are:"
        carried_list(x, m, part)
    }
    # Settings for a file not written (maia-setup --print)
    for (i = 1; i <= m; i++) {
        split(x[i], f, "\t")
        part = f[1]
        if (part in written_part) continue
        written_part[part] = 1
        print "  For " (part == "scan" ? "maiad.local.conf" : part == "cron" ? "maia.local.conf" : "config.local.php") ":"
        carried_list(x, m, part)
    }
    as_is("jobs")
    as_is("templates")
    as_is("postfix")
    if (daemon_user != "" && daemon_user != "maia") {
        printf "\nSpamAssassin's data:\n"
        print "  maiad ran as " daemon_user ", and SpamAssassin filed its Bayes data and sender"
        print "  reputation under that name unless its own files said otherwise. With a"
        print "  database in use, maia-db-check (which maia-setup runs before the start)"
        print "  finds the names, and MAIA_BAYES_USER and MAIA_TXREP_USER follow them."
    }

    n = rl("left", a)
    if (n) {
        printf "\nLeft out:\n"
        if (full) {
            file = ""
            for (i = 1; i <= n; i++) {
                split(a[i], f, "\t")
                if (f[1] != file) { file = f[1]; print "  " file }
                print "    " pad("line " f[2], 10) " " pad(f[3], 26) " " reason[f[4]]
            }
        } else {
            for (i = 1; i <= n; i++) { split(a[i], f, "\t"); cnt = ++byreason[f[4]]; if (cnt == 1) order[++w2] = f[4]; names[f[4]] = names[f[4]] (cnt > 1 ? ", " : "") f[3] }
            for (i = 1; i <= w2; i++) print "  " names[order[i]] ": " reason[order[i]]
        }
    }
    n = rl("same", a)
    if (n) {
        printf "\nAs Maia has them, so left to the new version's own: %d settings%s\n", n, full ? ":" : ""
        if (full) {
            file = ""; line = ""
            for (i = 1; i <= n; i++) {
                split(a[i], f, "\t")
                if (f[1] != file) { if (line != "") print line; file = f[1]; line = "  " file ":" }
                line = line " " f[2]
            }
            if (line != "") print line
        }
    }
    n = rl("also", a)
    if (n) printf "\nAlso there:\n"
    for (i = 1; i <= n; i++) print "  " a[i]
}
# as_is NAME: a part of the list that is written already. A line that begins
# with "+" is for the whole list only, one with "-" for the short one only.
function as_is(name,    a, n, i, c) {
    n = rl(name, a)
    if (n) print ""
    for (i = 1; i <= n; i++) {
        c = substr(a[i], 1, 1)
        if (c == "+" || c == "-") { if ((c == "+") == (full ? 1 : 0)) print substr(a[i], 2) }
        else print a[i]
    }
}
function carried_list(x, m, part,    i, f, line, file) {
    line = ""; file = ""
    for (i = 1; i <= m; i++) {
        split(x[i], f, "\t")
        if (f[1] != part) continue
        if (f[2] != file) { if (line != "") print line; file = f[2]; line = "    from " file ":" ; first = 1 }
        line = line (first ? " " : ", ") f[4] " (line " f[3] ")"
        first = 0
    }
    if (line != "") print line
}
