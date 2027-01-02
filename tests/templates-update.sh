#!/bin/sh
# tests/templates-update.sh
#
# What maia-install-templates does with a folder of mail templates that an
# earlier image filled: a copy nobody edited becomes Maia's current one, and
# an edited one stays. With templates and a list of checksums made up here, so
# that it does not depend on what Maia has shipped so far.
#
# Runs inside maia-cron (tests/run.sh, which FreeBSD's suite runs as well):
#   docker run --rm -i --entrypoint sh maia-cron:ci -s <tests/templates-update.sh
# Prints a line for each check, and ends with status 1 when one failed.
set -u
failures=0
ok()   { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; failures=1; }
sum()  { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else sha256 -q; fi | cut -d ' ' -f 1; }

work=$(mktemp -d)
mkdir -p "$work/stock" "$work/etc/templates" "$work/live"
for t in digest newuser reminder; do echo "$t, the third version" >"$work/stock/$t.tpl"; done
{
    for t in digest newuser reminder; do
        for v in first second third; do echo "$(echo "$t, the $v version" | sum) $t.tpl"; done
    done
} >"$work/list"
export MAIA_STOCK_TEMPLATES="$work/stock" MAIA_LIVE_TEMPLATES="$work/live" MAIA_ETC_DIR="$work/etc" \
    MAIA_TEMPLATE_CHECKSUMS="$work/list" MAIA_DIR=/opt/maia
own=$work/etc/templates

echo "digest, the first version" >"$own/digest.tpl"
chmod 0640 "$own/digest.tpl"
{ echo "newuser, the first version"; echo "and a line of this site's"; } >"$own/newuser.tpl"
echo "reminder, the third version" >"$own/reminder.tpl"
said=$(maia-install-templates 2>&1)
if cmp -s "$own/digest.tpl" "$work/stock/digest.tpl" && cmp -s "$work/live/digest.tpl" "$work/stock/digest.tpl" \
        && echo "$said" | grep -q '^maia: /opt/maia/templates/digest.tpl was an earlier version of Maia.s own, never edited'; then
    ok "an old template that nobody edited becomes Maia's current one, and the log says so"
else
    fail "an old template that nobody edited: '$(cat "$own/digest.tpl")', in use '$(cat "$work/live/digest.tpl")', said: $said"
fi
case "$(ls -l "$own/digest.tpl")" in
    -rw-r-----*) ok "it keeps the mode the file had" ;;
    *) fail "its mode is now $(ls -l "$own/digest.tpl")" ;;
esac
if grep -q "a line of this site's" "$own/newuser.tpl" && cmp -s "$own/newuser.tpl" "$work/live/newuser.tpl" \
        && echo "$said" | grep -q '^maia: using your /opt/maia/templates/newuser.tpl'; then
    ok "one that was edited stays, and is the one in use"
else
    fail "an edited template: '$(cat "$own/newuser.tpl")', in use '$(cat "$work/live/newuser.tpl")'"
fi
said=$(maia-install-templates 2>&1)
if ! echo "$said" | grep -q -e digest -e reminder && [ -z "$(find "$own" -name '.*.tpl.*')" ]; then
    ok "the next start has nothing to say of the current ones, and nothing is left over"
else
    fail "at the next start: $said; in the folder: $(ls -A "$own" | tr '\n' ' ')"
fi

# A link is not replaced; what it points to is old, so Maia's own is used.
echo "digest, the second version" >"$work/elsewhere.tpl"
rm "$own/digest.tpl"
ln -s "$work/elsewhere.tpl" "$own/digest.tpl"
said=$(maia-install-templates 2>&1)
if [ -L "$own/digest.tpl" ] && grep -q 'second' "$work/elsewhere.tpl" && cmp -s "$work/live/digest.tpl" "$work/stock/digest.tpl" \
        && echo "$said" | grep -q 'is an earlier version of Maia.s own, never edited: Maia.s current one is used'; then
    ok "a link to an old one is left as it is, and Maia's current template is used"
else
    fail "a link to an old template: $said"
fi

# Without the list (a Maia source that has none), an old one counts as edited.
: >"$work/list"
rm "$own/digest.tpl"
echo "digest, the first version" >"$own/digest.tpl"
said=$(maia-install-templates 2>&1)
if grep -q first "$own/digest.tpl" && grep -q first "$work/live/digest.tpl" && echo "$said" | grep -q 'using your'; then
    ok "without the list of checksums, no file is replaced"
else
    fail "without the list of checksums: '$(cat "$own/digest.tpl")'; $said"
fi
rm -rf "$work"
exit "$failures"
