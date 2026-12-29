# setup/import-cron.awk: when an old host ran Maia's scripts, for maia-setup
# --import, beside what maia-cron does.
#
#   awk -f setup/import-cron.awk -v base=opt-maia/cron/crontab -v out=DIR
#       -v host=NAME EXPORT/cron
#
# EXPORT/cron is maia-export's: "on" or "off", the file, the line of it.
#
#   DIR/crontab   maia-cron's schedule with the old host's choice on the mail
#                 that people get: when the reminders go out, and whether
#                 reminders and digests do at all. Upkeep keeps maia-cron's
#                 times. Only written where that makes a difference.
#   DIR/text      the part of the list on it, for people
BEGIN {
    FS = "\t"
    # What each script is for here. mail: people get mail from it.
    about["process-quarantine"] = "work"; about["expire-quarantine-cache"] = "work"; about["stats-snapshot"] = "work"
    about["send-quarantine-reminders"] = "mail"; about["send-quarantine-digests"] = "mail"
    about["maiadbtool"] = "work"
    n_names = split("process-quarantine expire-quarantine-cache stats-snapshot send-quarantine-reminders send-quarantine-digests load-sa-rules maiadbtool", names, " ")
}
# script_of LINE: the script of Maia's that it runs (1.0.0 wrote _ for -)
function script_of(line,    i) {
    gsub(/_/, "-", line)
    for (i = 1; i <= n_names; i++) if (index(line, names[i])) return names[i]
    return ""
}
# time_of LINE: its first five fields, or @daily and the like; "" when none
function time_of(line,    f, n, i, t) {
    n = split(line, f, /[ \t]+/)
    if (f[1] ~ /^@(hourly|daily|midnight|weekly|monthly|yearly|annually)$/) return f[1]
    if (n < 6) return ""
    for (i = 1; i <= 5; i++) {
        if (f[i] !~ /^[0-9*]/ && !(i >= 4 && f[i] ~ /^[A-Za-z]/)) return ""
        if (f[i] !~ /^[A-Za-z0-9*,\/-]+$/) return ""
        t = t (i > 1 ? " " : "") f[i]
    }
    return t
}
{
    line = $0; sub(/^[^\t]*\t[^\t]*\t/, "", line)
    # A script of the site's own: the line before this one started it.
    inner = ($2 ~ /, which it runs$/)
    if (!inner) outer = time_of(line)
    s = script_of(line)
    if (s == "") next
    if (s == "maiadbtool" && line !~ /expire-bayes/) next
    t = inner ? outer : time_of(line)
    if (t == "") t = "?"
    if ($2 ~ /cron\.hourly\//) t = "@hourly"
    if ($2 ~ /cron\.daily\//) t = "@daily"
    if ($2 ~ /cron\.weekly\//) t = "@weekly"
    if ($1 == "on") { if (!(s in on)) { on[s] = t; seen[++n_seen] = s } }
    else if (!(s in off)) off[s] = t
}
END {
    if (!n_seen) exit
    # maia-cron's own schedule
    while ((getline line < base) > 0) {
        s = (line ~ /^[ \t]*[0-9*@]/) ? script_of(line) : ""
        changed_line = ""
        if (s != "" && about[s] == "mail") {
            here_time[s] = time_of(line)
            if (!(s in on)) {
                changed_line = "# (The old host " host " did not run this one. Remove the # to have it run.)\n#" line
                how[s] = "off"
            } else if (s == "send-quarantine-reminders" && on[s] != "?" && on[s] != here_time[s]) {
                rest = line
                sub(/^[ \t]*/, "", rest)
                if (rest ~ /^@/) sub(/^[^ \t]+[ \t]+/, "", rest); else for (i = 1; i <= 5; i++) sub(/^[^ \t]+[ \t]+/, "", rest)
                changed_line = "# (At the time of the old host " host ")\n" on[s] "  " rest
                how[s] = "time"
            }
        }
        if (changed_line != "") changes++
        all = all (changed_line != "" ? changed_line : line) "\n"
    }
    close(base)
    if (changes) printf "%s", all > (out "/crontab")
    text = out "/text"
    print "Maintenance scripts on " host ":" > text
    s = "send-quarantine-reminders"
    if (how[s] == "off") print "  Reminders of what waits in the quarantine: " (s in off ? "switched off there" : "it sent none") ", so maia-cron sends none" > text
    else if (how[s] == "time") print "  Reminders of what waits in the quarantine: sent when that host did, " on[s] > text
    else if (s in on) print "  Reminders of what waits in the quarantine: sent, " here_time[s] > text
    s = "send-quarantine-digests"
    if (how[s] == "off") print "  Digests of the quarantine: " (s in off ? "switched off there" : "it sent none") ", so maia-cron sends none" > text
    else if (s in on) print "  Digests of the quarantine: sent, as often as each account asks for" > text
    line = ""
    for (i = 1; i <= n_seen; i++) if (about[seen[i]] == "work") line = line (line == "" ? "" : ", ") seen[i] " (" on[seen[i]] " there)"
    if (line != "") print "  Upkeep runs at maia-cron's own times: " line > text
}
