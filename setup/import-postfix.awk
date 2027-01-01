# setup/import-postfix.awk: what the Postfix of an old mail server of Maia's
# was set up to do, for maia-setup --import. It reads what maia-export packed:
# postconf-n, master.cf, and the maps under files/, with their old paths. Beside
# one that asks a database there is PATH.list, what it says of each domain.
#
#   awk -f setup/import-postfix.awk -v base=EXPORT/postfix -v out=DIR
#       -v host=NAME -v main_domain=DOMAIN </dev/null
#
# maia-mx writes a configuration of its own: Postfix's settings are not carried
# over. What this host's said that maia-mx needs to know, or that somebody has
# to decide on, goes to DIR:
#
#   answers   NAME<TAB>value<TAB>where: the settings of .env that do the same
#   domains   DOMAIN<TAB>ROUTE<TAB>NOTE: the domains it took mail for, with the
#             route each had, as Maia's Domain Transport is written ("" for
#             none; "here" when the mail was kept on the old host itself)
#   settings  settings of its own that maia-mx can have too, for main.local.cf,
#             each switched off with a #
#   maps      OLD-PATH<TAB>NAME: the maps that those name
#   text      the part of the list on it, for people. A line that begins with
#             "+" is for the whole list only, the one that is kept; one with "-"
#             for the short one only.
#
# It has to run under every awk that a host of these containers may have: gawk,
# mawk, BusyBox's, and the one-true-awk of FreeBSD.
BEGIN {
    read_settings()
    if (!count) exit
    read_manifest()
    if (!("myhostname" in set)) set["myhostname"] = host
    if (!("mydomain" in set)) { d = expand("$myhostname"); sub(/^[^.]*\./, "", d); set["mydomain"] = d; implied["mydomain"] = 1 }
    if (!("mydestination" in set)) { set["mydestination"] = "$myhostname, localhost.$mydomain, localhost"; implied["mydestination"] = 1 }
    if (!("config_directory" in set)) { set["config_directory"] = "/etc/postfix"; implied["config_directory"] = 1 }
    myname = tolower(expand("$myhostname"))
    read_master()
    domains()
    blocklists()
    answers()
    own_settings()
    text()
    exit
}

function trim(s) { sub(/^[ \t\r]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }

# --- main.cf, as postconf -n said it --------------------------------------------
function read_settings(    line, at, name) {
    count = 0
    while ((getline line < (base "/postconf-n")) > 0) {
        if (line ~ /^[ \t]*(#|$)/) continue
        if (line ~ /^[ \t]/ && name != "") { set[name] = set[name] " " trim(line); continue }
        at = index(line, "=")
        if (!at) continue
        name = trim(substr(line, 1, at - 1))
        if (!(name in set)) order[++count] = name
        set[name] = trim(substr(line, at + 1))
    }
    close(base "/postconf-n")
}
# What maia-export could not pack, and why; and the hosts it found behind the
# name of a filter (a name can stand for several, by its MX records)
function read_manifest(    line, f, n) {
    while ((getline line < (base "/../manifest")) > 0) {
        n = split(line, f, "\t")
        if (n >= 3 && f[1] == "left") why_left[f[2]] = f[3]
        if (n >= 4 && f[1] == "filter_host") { fh_filter[++n_fh] = f[2]; fh_host[n_fh] = f[3]; fh_is[n_fh] = f[4] }
    }
    close(base "/../manifest")
}
# there FILE: 1 when it is there; an empty one is, too
function there(file,    line, got) { got = (getline line < file); close(file); return got >= 0 }
# not_read SETTING MAP: said at the end, with the reason.
function not_read(name, word,    path, why) {
    path = word; sub(/^[^\/]*/, "", path)
    why = (path in why_left) ? why_left[path] : ""
    sub(/^[a-z_]+: /, "", why)
    if (word ~ /^(proxy:)?(mysql|pgsql|ldap|sqlite):/)
        unread[++n_unread] = name " asks a database (" word "): " (name ~ /^(relay_domains|virtual_mailbox_domains|virtual_alias_domains|mydestination|transport_maps)$/ \
            ? (why != "" ? why : "its domains are not in the export") ". Look them up there, and compare them with Maia's own (Admin, Domains)." \
            : "not taken. maia-mx asks Maia's database, and no other.")
    else unread[++n_unread] = name " = " word ": not taken" (why != "" ? "; " why : there(base "/files" path) ? ", as maia-mx has nothing of that kind" : ", as it is not in the export") "."
}
# $name, ${name} and $(name), put in place
function expand(s,    guard, name, before, after, n) {
    guard = 0
    while (match(s, /\$([A-Za-z0-9_]+|\{[A-Za-z0-9_]+\}|\([A-Za-z0-9_]+\))/) && guard++ < 60) {
        name = substr(s, RSTART + 1, RLENGTH - 1)
        before = substr(s, 1, RSTART - 1)
        after = substr(s, RSTART + RLENGTH)
        gsub(/[{}()]/, "", name)
        s = before (name in set ? set[name] : "") after
    }
    return s
}
function value(name) { return (name in set) ? expand(set[name]) : "" }

# --- master.cf -----------------------------------------------------------------------
function read_master(    line, entry) {
    entry = ""
    while ((getline line < (base "/master.cf")) > 0) {
        if (line ~ /^[ \t]*(#|$)/) continue
        if (line ~ /^[ \t]/) { entry = entry " " trim(line); continue }
        service(entry)
        entry = line
    }
    service(entry)
    close(base "/master.cf")
}
function service(entry,    f, n, i, name, opts) {
    n = split(entry, f, /[ \t]+/)
    if (n < 8) return
    opts = ""
    for (i = 9; i <= n; i++) opts = opts " " f[i]
    if (f[2] != "inet") command[f[1]] = f[8]
    if (f[2] == "inet" && f[8] == "smtpd") {
        name = f[1]
        if (name == "smtp" || name == "25" || name ~ /^[0-9.]+:(smtp|25)$/) return
        # The way back from the filter: maia-mx has its own.
        if (name ~ /^(127\.|localhost:|\[::1\])/ || name ~ /(^|:)10025$/) return
        if (name == "submission" || name == "587" || name == "smtps" || name == "submissions" || name == "465" || opts ~ /smtpd_sasl_auth_enable=yes/) {
            logins = logins (logins == "" ? "" : ", ") name
        } else listeners = listeners (listeners == "" ? "" : ", ") name
    }
    if (f[8] == "pipe" && f[1] !~ /^(maildrop|uucp|ifmail|bsmtp|scalemail-backend|mailman|cyrus|old-cyrus|vmail)$/)
        pipes = pipes (pipes == "" ? "" : ", ") f[1]
}

# --- maps -----------------------------------------------------------------------------
# read_map WORD KIND: reads TYPE:/PATH into keys[], vals[] (n_keys of them).
# 1 when it did, 0 when it is of a kind that has no list of keys, or not packed.
# One that asks a database is read from the list that maia-export made of it.
function read_map(word,    at, type, path, line, file, key, val, ok) {
    n_keys = 0
    at = index(word, ":")
    type = at ? substr(word, 1, at - 1) : ""
    path = at ? substr(word, at + 1) : word
    if (type == "proxy") return read_map(path)
    file = base "/files" path
    if (type ~ /^(mysql|pgsql)$/) {
        file = file ".list"
        if (there(file) && !((type, path) in from_sql)) { from_sql[type, path] = 1; sql_maps = sql_maps (sql_maps == "" ? "" : ", ") type ":" path }
    } else if (type != "" && type !~ /^(hash|btree|dbm|cdb|lmdb|sdbm|texthash)$/) return 0
    ok = there(file)
    while ((getline line < file) > 0) {
        if (line ~ /^[ \t]*(#|$)/) continue
        if (line ~ /^[ \t]/ && n_keys) { vals[n_keys] = vals[n_keys] " " trim(line); continue }
        line = trim(line)
        key = line; sub(/[ \t].*$/, "", key)
        val = trim(substr(line, length(key) + 1))
        n_keys++
        keys[n_keys] = tolower(key)
        vals[n_keys] = val
    }
    close(file)
    return ok
}

# --- the domains, and where each one's mail went ------------------------------------------
function domain_ok(d) { return d ~ /^[a-z0-9_-]+(\.[a-z0-9_-]+)+$/ && d !~ /^[0-9.]+$/ && d !~ /^localhost\./ && d != myname }
function add_domain(d, class) {
    d = tolower(d)
    if (d ~ /^\./) { if (!(d in dotted)) { dotted[d] = 1; dotted_list = dotted_list (dotted_list == "" ? "" : ", ") d }; return }
    if (!domain_ok(d) || (d in class_of)) return
    class_of[d] = class
    domain[++n_domains] = d
}
# A list such as relay_domains': names, files and maps
function domain_list(name, class,    w, n, i, k, v) {
    n = split(value(name), w, /[ \t,]+/)
    for (i = 1; i <= n; i++) {
        v = w[i]
        if (v == "" || v ~ /^!/) continue
        if (v ~ /[:\/]/) {
            if (read_map(v)) { for (k = 1; k <= n_keys; k++) add_domain(keys[k], class) }
            else if (v !~ /^static:/) not_read(name, v)
        } else add_domain(v, class)
    }
}
function domains(    i, k, n, w, d, p, t) {
    domain_list("relay_domains", "relay")
    domain_list("virtual_mailbox_domains", "kept")
    domain_list("mydestination", "kept")
    domain_list("virtual_alias_domains", "alias")
    # Old style: a key without @ in virtual_alias_maps makes a domain
    n = split(value("virtual_alias_maps"), w, /[ \t,]+/)
    for (i = 1; i <= n; i++) if (w[i] ~ /:\// && read_map(w[i])) for (k = 1; k <= n_keys; k++) if (keys[k] !~ /@/ && keys[k] ~ /\./) add_domain(keys[k], "alias")
    n = split(value("transport_maps"), w, /[ \t,]+/)
    for (i = 1; i <= n; i++) {
        if (w[i] == "") continue
        if (!read_map(w[i])) { not_read("transport_maps", w[i]); continue }
        for (k = 1; k <= n_keys; k++) {
            if (keys[k] in route) continue
            route[keys[k]] = vals[k]
            if (keys[k] ~ /@./) per_address = per_address (per_address == "" ? "" : ", ") keys[k]
            # (Often the list of domains itself, where relay_domains names no more)
            else if (keys[k] !~ /^[.*]/ && !("relay_domains" in set)) add_domain(keys[k], "relay")
        }
    }
    for (i = 1; i <= n_domains; i++) {
        d = domain[i]
        if (d in route) t = route[d]
        else {
            t = ""; p = d
            while (t == "" && index(p, ".")) { sub(/^[^.]*/, "", p); if (p in route) t = route[p]; sub(/^\./, "", p) }
            if (t == "" && ("*" in route)) t = route["*"]
        }
        if (t == "" && class_of[d] == "relay" && value("relay_transport") != "" && value("relay_transport") != "relay") t = value("relay_transport")
        if (t == "" && class_of[d] == "relay" && value("relayhost") != "") t = "smtp:" value("relayhost")
        went[d] = normal(t, class_of[d])
        if (went[d] == "" && note_of == "by its MX record") { n_by_mx++; by_mx = by_mx (by_mx == "" ? "" : ", ") d }
        print d "\t" went[d] "\t" note_of > (out "/domains")
    }
    if (n_domains) close(out "/domains")
}
# normal TRANSPORT CLASS: as Maia's Domain Transport is written; note_of says
# what that leaves out.
function normal(t, class,    at, name, hop, what, bare) {
    note_of = ""
    if (t == "" || t == ":") {
        if (class == "relay") { note_of = "by its MX record"; return "" }
        if (class == "alias") { note_of = "addresses passed on to others"; return "" }
        return "here"
    }
    at = index(t, ":")
    name = at ? substr(t, 1, at - 1) : t
    hop = at ? substr(t, at + 1) : ""
    what = (name == "") ? "smtp" : (name in command) ? command[name] : name
    if (name ~ /^(error|discard|retry)$/) return t
    if (what != "smtp" && what != "lmtp" && what != "relay") return "here"
    if (hop ~ /^unix:/ || hop ~ /^\//) return "here"
    sub(/^inet:/, "", hop)
    if (hop == "") { note_of = "by its MX record"; return "" }
    bare = hop; sub(/^\[/, "", bare); sub(/\].*$/, "", bare); if (hop !~ /^\[/) sub(/:[0-9a-z]*$/, "", bare)
    if (bare == "localhost" || bare ~ /^127\./ || bare == "::1") return "here"
    return (what == "lmtp" ? "lmtp:" : "smtp:") hop
}
# host_of, port_of ROUTE: smtp:[mail.example.com]:2525
function host_of(r) {
    if (r !~ /^smtp:/) return ""
    sub(/^smtp:/, "", r)
    if (r ~ /^\[/) { sub(/^\[/, "", r); sub(/\].*$/, "", r) } else sub(/:[0-9a-z]*$/, "", r)
    return r ~ /^[A-Za-z0-9.-]+$/ ? r : ""
}
function port_of(r) {
    if (r !~ /^smtp:/) return ""
    sub(/^smtp:/, "", r)
    if (r ~ /^\[/) sub(/^\[[^]]*\]/, "", r); else if (r !~ /:/) return ""; else sub(/^[^:]*/, "", r)
    sub(/^:/, "", r)
    return r ~ /^[0-9]+$/ ? r : ""
}

# --- DNS blocklists ------------------------------------------------------------------------
# closed NAME: a list that is no more, and what became of it. Some of these
# answer every question with "listed", which refuses all mail.
function closed(name) {
    if (name ~ /(^|\.)(njabl|ahbl)\.org$/) return "closed, and answers that every server is listed: it would refuse all mail"
    if (name ~ /(^|\.)(dsbl\.org|ordb\.org|blitzed\.org|sorbs\.net|csma\.biz|inps\.de|emailbasura\.org|spamcannibal\.org|webiron\.net|megarbl\.net|orbitrbl\.com|rfc-ignorant\.org|dul\.ru)$/ || name == "ix.dnsbl.manitu.net")
        return "closed"
    if (name ~ /(^|\.)mail-abuse\.(org|com)$/) return "only for its customers"
    return ""
}
function blocklists(    names, n, i, w, m, k, zone, bare, codes) {
    n = split("smtpd_client_restrictions smtpd_helo_restrictions smtpd_sender_restrictions smtpd_relay_restrictions smtpd_recipient_restrictions smtpd_data_restrictions maps_rbl_domains", names, " ")
    m = split(value("smtpd_restriction_classes"), w, /[ \t,]+/)
    for (i = 1; i <= m; i++) if (w[i] != "") names[++n] = w[i]
    for (i = 1; i <= n; i++) {
        m = split(value(names[i]), w, /[ \t,]+/)
        for (k = 1; k <= m; k++) {
            if (w[k] == "reject_rbl_client" || w[k] == "reject_rbl" || names[i] == "maps_rbl_domains") {
                zone = names[i] == "maps_rbl_domains" ? w[k] : w[++k]
                if (zone == "") continue
                bare = tolower(zone); codes = ""
                if (index(bare, "=")) { codes = substr(bare, index(bare, "=")); bare = substr(bare, 1, index(bare, "=") - 1) }
                sub(/\.$/, "", bare)
                if (bare in asked) continue
                asked[bare] = 1
                if (closed(bare) != "") { gone[++n_gone] = bare; continue }
                # The parts of Spamhaus' list, and the CBL, are all in one.
                if (bare ~ /^(sbl|xbl|pbl|sbl-xbl)\.spamhaus\.org$/ || bare == "cbl.abuseat.org") {
                    merged = merged (merged == "" ? "" : ", ") bare
                    bare = "zen.spamhaus.org"; codes = ""
                    if (bare in asked) continue
                    asked[bare] = 1
                }
                if (bare == "zen.spamhaus.org" && (bare in listed)) continue
                listed[bare] = 1
                lists = lists (lists == "" ? "" : " ") bare codes
            } else if (w[k] ~ /^reject_rhsbl_/) {
                rhsbl[++n_rhsbl] = w[k] " " w[k + 1]; k++
            } else if (w[k] == "check_policy_service") {
                policy[++n_policy] = w[k + 1]; k++
            } else if (w[k] ~ /^check_[a-z_]*access$/) {
                access(w[k], w[k + 1], names[i]); k++
            }
        }
    }
}
function access(check, map, where) {
    if ((check, map) in seen_access) return
    seen_access[check, map] = 1
    n_access++
    access_check[n_access] = check
    access_map[n_access] = map
    access_where[n_access] = where
}

# --- the answers that do the same ---------------------------------------------------------------
function answers(    i, d, r, h, best, n, size, main) {
    if (myname ~ /\./ && myname !~ /(^|\.)localdomain$/ && myname ~ /^[a-z0-9.-]+$/) give("MAIA_MX_HOSTNAME", myname, "myhostname")
    main = tolower(main_domain)
    if (main == "" || !(main in class_of)) {
        # The first domain that went to another server
        for (i = 1; i <= n_domains && main == ""; i++) if (host_of(went[domain[i]]) != "") main = domain[i]
    }
    if (main_domain == "" && main != "") give("MAIA_MAIL_DOMAIN", main, "first domain")
    # Where the mail of that domain went; if nowhere, where most went
    r = (main in went) ? went[main] : ""
    if (host_of(r) == "") {
        for (i = 1; i <= n_domains; i++) {
            d = went[domain[i]]
            if (host_of(d) == "") continue
            n_of[d]++
            if (n_of[d] > best) { best = n_of[d]; r = d }
        }
    }
    if (host_of(r) != "") {
        default_route = r
        give("MAIA_DELIVER_HOST", host_of(r), "transport_maps" (("relayhost" in set) && value("transport_maps") == "" ? " (relayhost)" : ""))
        if (port_of(r) != "" && port_of(r) != "25") give("MAIA_DELIVER_PORT", port_of(r), "transport_maps")
    }
    size = value("message_size_limit")
    if (size ~ /^[0-9]+$/ && size + 0 > 0) {
        if (size % 1048576 == 0) size = (size / 1048576) "M"
        give("MAIA_MESSAGE_SIZE_LIMIT", size, "message_size_limit")
    }
    if (lists != "") give("MAIA_MX_RBLS", lists, "reject_rbl_client")
}
function give(name, v, where) { print name "\t" v "\t" "Postfix's " where > (out "/answers") }

# --- settings of its own, for main.local.cf ----------------------------------------------------------
# own_map WORD: how that map is written there, the file being copied beside
# main.local.cf; "" when it was not packed, "-" when there is nothing in it.
function own_map(word,    at, type, path, name, line, some, n) {
    if (word ~ /^proxy:/) word = substr(word, 7)
    at = index(word, ":")
    if (!at) return ""
    type = substr(word, 1, at - 1); path = substr(word, at + 1)
    if (path !~ /^\//) return ""
    if (type ~ /^(mysql|pgsql|ldap|sqlite)$/ || !there(base "/files" path)) return ""
    some = 0
    while ((getline line < (base "/files" path)) > 0) if (line !~ /^[ \t\r]*(#|$)/) { some = 1; break }
    close(base "/files" path)
    if (!some) return "-"
    if (!(path in copied)) {
        name = path; sub(/^.*\//, "", name)
        gsub(/[^A-Za-z0-9._-]/, "_", name)
        while (name in taken_name) name = "x" name
        taken_name[name] = 1
        copied[path] = name
        print path "\t" name > (out "/maps")
    }
    if (type ~ /^(hash|btree|dbm|cdb|lmdb|sdbm)$/) type = "texthash"
    if (type == "pcre") { type = "regexp"; was_pcre = 1 }
    return type ":/etc/maia/mx/imported/" host "/" copied[path]
}
function suggest(line) { print line > (out "/settings"); n_suggested++ }
function own_settings(    names, n, i, name, v, w, m, k, s, one, whole) {
    n = split("smtpd_banner header_checks mime_header_checks nested_header_checks body_checks virtual_alias_domains virtual_alias_maps canonical_maps sender_canonical_maps recipient_canonical_maps always_bcc sender_bcc_maps recipient_bcc_maps recipient_delimiter maximal_queue_lifetime bounce_queue_lifetime delay_warning_time smtp_bind_address smtpd_recipient_limit smtpd_client_connection_count_limit smtpd_client_connection_rate_limit", names, " ")
    for (i = 1; i <= n; i++) {
        name = names[i]
        if (!(name in set)) continue
        own[name] = 1
        v = set[name]
        if (name == "smtpd_banner" && v == "$myhostname ESMTP") continue
        if (name ~ /(_checks|_maps)$/) {
            m = split(expand(v), w, /[ \t,]+/)
            s = ""; whole = 1
            for (k = 1; k <= m; k++) {
                if (w[k] == "") continue
                one = own_map(w[k])
                if (one == "-") continue
                if (one == "") { whole = 0; not_read(name, w[k]); continue }
                s = s (s == "" ? "" : ", ") one
            }
            if (s == "") continue
            if (name == "virtual_alias_maps") s = "texthash:$config_directory/maia-virtual, " s
            v = s
        }
        suggested = suggested (suggested == "" ? "" : ", ") name
        suggest("#" name " = " v)
    }
    for (i = 1; i <= n_access; i++) {
        one = own_map(access_map[i])
        if (one == "-") continue
        suggested = suggested (suggested == "" ? "" : ", ") access_check[i]
        suggest(folded("# ", access_check[i] " " access_map[i] ", which " access_where[i] " had. To use it, set that whole setting here, with the values that \"docker compose exec maia-mx postconf -n\" shows for it, and this at its start:", "# "))
        suggest("#   " access_check[i] " " (one != "" ? one : access_map[i] " (not in the export)"))
    }
}

# --- the list for people --------------------------------------------------------------------------------
function p(s) { print s > (out "/text") }
# wrap START TEXT REST: START before the first line, REST before the others.
# folded() gives the lines, one to a line of its own.
function folded(start, s, rest,    f, n, i, line, all, empty) {
    n = split(s, f, " "); line = start; empty = 1; all = ""
    for (i = 1; i <= n; i++) {
        if (!empty && length(line) + length(f[i]) + 1 > 78) { all = all line "\n"; line = rest; empty = 1 }
        line = line (empty ? "" : " ") f[i]
        empty = 0
    }
    return all line
}
function item(s) { p(folded("  - ", s, "    ")) }
function para(s) { p(folded("  ", s, "  ")) }
# filter_text: where its filter was, unless that was on the host itself
function filter_text(    filter, name, short, i, n, others, list, same, own) {
    filter = value("content_filter")
    if (filter == "" && n_fh) filter = fh_filter[1]
    name = filter; sub(/^[^:]*:/, "", name)
    short = name; sub(/^\[/, "", short); sub(/\]?(:[0-9a-z]+)?$/, "", short)
    own = "maia-mx hands mail to the maia-scan beside it, or to the hosts that MAIA_SCAN_HOST names, tried in that order"
    for (i = 1; i <= n_fh; i++) {
        if (fh_filter[i] != filter) continue
        n++
        if (fh_is[i] != "here") others++
        list = list (list == "" ? "" : ", ") fh_host[i] (fh_is[i] == "here" ? " (this host)" : "")
        same = same (same == "" ? "" : " ") (fh_is[i] == "here" ? "maia-scan" : fh_host[i])
    }
    # (On the host itself, the filter needs no word.)
    if (n && !others) return
    if (n > 1)
        item("Its filter, " name ", is a name for several hosts: " list ". " own ". As before, with maia-scan for this host\047s own: MAIA_SCAN_HOST=\"" same "\" in .env. Each of them has to let this host in.")
    else if (short != "" && short != "localhost" && short !~ /^127\./ && short != "::1" && tolower(short) != myname)
        item("Its filter was on another host, " name ". " own ".")
}
function text(    i, d, r, shown, n, w, k, nets, certs, left, name, one) {
    p("Postfix on " host ":")
    para("Its main.cf and master.cf are not copied. maia-mx writes its own, for a server that takes mail from the Internet for Maia's domains: the way to the filter and back, STARTTLS, and the question to your mail server whether a recipient exists. What this host had beyond that:")
    if (n_domains) {
        item("Domains, and where their mail went. maia-mx has both from Maia's database (Admin, Domains; each one's Domain Transport), not from relay_domains and transport_maps:")
        for (i = 1; i <= n_domains; i++) {
            d = domain[i]; r = went[d]
            if (r == "here") r = "(mailboxes on this host itself)"
            else if (r == "") r = class_of[d] == "alias" ? "(addresses passed on to others)" : "(by its MX record)"
            p((i > 12 ? "+" : "") "    " d sprintf("%" (length(d) < 30 ? 30 - length(d) : 1) "s", "") " " r)
        }
        if (n_domains > 12) p("-    ... and " (n_domains - 12) " more")
    }
    # (maia-setup hands these on with that route: "by its MX record" in the list)
    if (n_by_mx) {
        one = n_by_mx == 1
        item((n_domains == 1 ? "It had no route there" : n_by_mx == n_domains ? "None of them had a route there" : n_by_mx " of them had no route there") ": Postfix sent " (one ? "its" : "their") " mail to the host that " (one ? "the" : "each") " domain\047s MX record names. maia-mx sends a domain without a Domain Transport to MAIA_DELIVER_HOST, whose server may not know " (one ? "it" : "them") ". So that " (one ? "it goes" : "they go") " on as before, maia-setup offers the Domain Transport smtp:DOMAIN" (one ? "" : " for each") ", which asks for the MX record. Where that record names this host now, the mail would come back: give such a domain a route to its mailboxes, or leave its Transport empty if MAIA_DELIVER_HOST has them." (n_by_mx < n_domains ? " " (one ? "It is" : "They are") ": " by_mx "." : ""))
    }
    if (sql_maps != "" && n_domains) item("Those lists were in a database that Postfix asked (" sql_maps "). maia-mx asks Maia's own, and needs that one no more.")
    filter_text()
    if (dotted_list != "") item("Whole branches of names (" dotted_list "): maia-mx takes the exact names in Maia's list only. Add the ones in use, each as a domain.")
    if (per_address != "") item("Routes for single addresses (" per_address "): Maia has one for a domain only. Your mail server can pass these on.")
    if (value("relay_recipient_maps") != "" || value("smtpd_recipient_restrictions") ~ /reject_unverified_recipient/)
        item("Lists of recipients (relay_recipient_maps, reject_unverified_recipient): not needed. maia-mx asks your mail server whether an address exists (MAIA_MX_VERIFY_RECIPIENTS).")
    if (merged != "") item("Blocklists: " merged " " (merged ~ /,/ ? "are" : "is") " part of zen.spamhaus.org, which is asked instead.")
    for (i = 1; i <= n_gone; i++) item("Blocklist " gone[i] ": left out. It is " closed(gone[i]) ".")
    for (i = 1; i <= n_rhsbl; i++) item(rhsbl[i] ": left out; SpamAssassin looks up the names in a message itself.")
    n = split(value("mynetworks"), w, /[ \t,]+/)
    for (i = 1; i <= n; i++) if (w[i] != "" && w[i] !~ /^(127\.|\[?::1)/) nets = nets (nets == "" ? "" : ", ") w[i]
    if (nets != "") item("mynetworks: " nets " could send mail out through this host. maia-mx takes incoming mail only: let these use your own mail server.")
    if (logins != "" || value("smtpd_sasl_auth_enable") == "yes")
        item("Logins for sending mail" (logins != "" ? " (" logins ")" : "") ": maia-mx has none. People send through your own mail server, not through the one that MX records name.")
    if (value("relayhost") != "" ) item("relayhost " value("relayhost") ": maia-mx hands each domain's mail to its own server. For mail that Maia itself sends, maia-setup asks for the outgoing server.")
    if (value("smtpd_tls_cert_file") != "")
        item("Certificate for incoming mail: copy " value("smtpd_tls_cert_file") (value("smtpd_tls_key_file") != "" ? " and " value("smtpd_tls_key_file") : "") " from that host as fullchain.pem and privkey.pem into the tls folder, if they are still good.")
    for (i = 1; i <= n_policy; i++) item("Policy server " policy[i] (policy[i] ~ /10023|postgrey/ ? " (greylisting, by its name or port)" : policy[i] ~ /spf/ ? " (SPF; SpamAssassin checks that itself)" : "") ": not part of these images.")
    if (value("smtpd_milters") != "") item("Milters (" value("smtpd_milters") "): not part of these images.")
    if (listeners != "") item("More ports that took mail (" listeners "): add them to mx/master.local.cf if they are still needed.")
    if (pipes != "") item("Services of its own in master.cf (" pipes "): not taken.")
    for (i = 1; i <= n_unread; i++) item(unread[i])
    if (n_suggested) {
        item("Settings that maia-mx can have too: " suggested ". They are in mx/main.local.cf.imported, each switched off, with the maps they name in mx/imported/" host ".")
        if (was_pcre) item("(pcre: maps are written as regexp: there, as the Linux image's Postfix has no pcre. It reads most of the same.)")
    }
    # Everything else, in the whole list only
    for (i = 1; i <= count; i++) {
        name = order[i]
        if (name in own || known(name)) continue
        p((left++ ? "" : "+\n+  Its other settings, not taken:\n") "+    " name " = " substr(set[name], 1, 200))
    }
}
# Settings said above, or that maia-mx has a value of its own for, or that are
# about where this host kept things
function known(name) {
    return name ~ /_(directory|path|command|owner|group)$/ \
        || name ~ /^(myhostname|mydomain|myorigin|mydestination|mynetworks|mynetworks_style|relay_domains|relayhost|transport_maps|virtual_mailbox_domains|message_size_limit|mailbox_size_limit|content_filter|alias_maps|alias_database|biff|append_dot_mydomain|inet_interfaces|inet_protocols|compatibility_level|default_privs|debug_peer_level|debug_peer_list|debugger_command|relay_recipient_maps|local_recipient_maps|smtpd_banner|smtpd_milters|non_smtpd_milters|unknown_local_recipient_reject_code|smtpd_restriction_classes|maps_rbl_domains|smtpd_helo_required|disable_vrfy_command)$/ \
        || name ~ /^(smtpd_(client|helo|sender|relay|recipient|data)_restrictions|smtpd?_sasl_|smtpd?_tls_|address_verify_|unverified_|tls_)/
}
