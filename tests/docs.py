#!/usr/bin/env python3
"""tests/docs.py

Compares the documentation with the code, so that they stay in step:

  - links within and between README.md, ARCHITECTURE.md, docs/ and the others lead
    somewhere, and so do the sections that messages and comments point to
    ("Message size" in docs/mail.md), on the page they name;
  - every setting named in the documentation is read by something, and every
    one that Docker Compose or an image reads is documented, or is in INTERNAL;
  - every option of maia-setup and maia-export is in their help, and every one
    that the documentation gives them is known to them;
  - every page is in the README's list of pages;
  - every file and program of this repository that is named is there.

Needs only Python 3 and Git.
"""
import os
import re
import subprocess
import sys

# Settings for the tests, for the images among themselves, or for whoever
# changes them; not for .env.
INTERNAL = """
MAIA_APACHE_BIN MAIA_APACHE_ETC MAIA_BACKUP_HOST_DIR MAIA_CA_BUNDLE MAIA_CLAMAV_ETC
MAIA_CLAMD_START_TIMEOUT MAIA_CONF MAIA_CRON_FOREGROUND MAIA_DB_SOCKET
MAIA_DB_START_TIMEOUT MAIA_ETC_DIR MAIA_EXPORT_ASK MAIA_EXPORT_HOST MAIA_EXPORT_NO_DB MAIA_EXPORT_PS
MAIA_EXPORT_ROOT MAIA_FIX_LIB MAIA_INSTALL_UNATTENDED MAIA_LIB_DIR MAIA_LIVE_TEMPLATES MAIA_LOCAL_DIR
MAIA_LOG_PIPE MAIA_MAIL_CHECK_NO_SETPRIV MAIA_MARIADB_ETC MAIA_MARIADB_INSTALL_DB_OPTS
MAIA_OS MAIA_PF_SAMPLE MAIA_PKG_SYSTEM_CONF MAIA_POSTFIX_DATA MAIA_POSTFIX_DIR
MAIA_POSTFIX_ETC MAIA_POSTFIX_MAILLOG MAIA_POSTFIX_MASTER MAIA_PURIFIER MAIA_ROOT
MAIA_RUN_DIR MAIA_SA_CHANNEL_WORK MAIA_SCAN_CHECK_SECONDS MAIA_SETUP_AFTER_IMPORT_DB
MAIA_SMOKE_THEMES MAIA_SPAMASSASSIN_ETC MAIA_STOCK_TEMPLATES MAIA_TEMPLATE_CHECKSUMS
MAIA_USER_PATH MAIA_WEB_ROOT MAIA_WEB_TLS_LIVE MAIA_WEB_USER
""".split()
# Not yet of use to anyone: the images are not published.
PLANNED = "MAIA_CRON_IMAGE MAIA_DATABASE_IMAGE MAIA_MX_IMAGE MAIA_SCAN_IMAGE MAIA_WEB_IMAGE".split()
# In the documentation, and read by the tests alone or made up from a name.
ELSEWHERE = "MAIA_TESTS_STRICT MAIA_INSTANCE_HOSTEDMAIL_AUTH_METHOD".split()

os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
files = [f for f in subprocess.check_output(["git", "ls-files"], text=True).split("\n") if f and os.path.isfile(f)]
text = {}
for name in files:
    if name.startswith(("perl/spamassassin/", "LICENSE")):
        continue
    try:
        with open(name, encoding="utf-8") as handle:
            text[name] = handle.read()
    except UnicodeDecodeError:
        pass
pages = [f for f in text if f.endswith(".md")]
documents = pages + [".env.example", "setup/help.txt", "examples/compose.override.yaml"]
code = [f for f in text if f not in documents and not f.startswith(("tests/", ".github/"))]
failures = 0


def report(what, wrong):
    global failures
    if wrong:
        failures += 1
        print(f"FAIL - {what}:")
        for line in sorted(set(wrong)):
            print(f"     {line}")
    else:
        print(f"ok   - {what}")


# --- links and sections --------------------------------------------------------
def without_code(page):
    return re.sub(r"(?ms)^[ ]*```.*?^[ ]*```[ ]*$", "", text[page])


def anchor(heading):
    heading = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", heading).replace("`", "").strip().lower()
    return re.sub(r"[^\w\- ]", "", heading).replace(" ", "-")


headings, anchors = {}, {}
for page in pages:
    headings[page] = [h.strip() for h in re.findall(r"(?m)^#{1,6} (.*)$", without_code(page))]
    anchors[page], seen = set(), {}
    for heading in headings[page]:
        key = anchor(heading)
        count = seen.get(key, 0)
        seen[key] = count + 1
        anchors[page].add(f"{key}-{count}" if count else key)

wrong = []
for page in pages:
    for target in re.findall(r"\[[^\]]+\]\(([^)\s]+)\)", without_code(page)):
        if re.match(r"[a-z]+:", target):
            continue
        path, _, part = target.partition("#")
        path = os.path.normpath(os.path.join(os.path.dirname(page), path)) if path else page
        if not os.path.exists(path) or (part and part not in anchors.get(path, ())):
            wrong.append(f"{page}: {target}")
report("links lead somewhere", wrong)

def plain(heading):
    return re.sub(r"\s+", " ", heading.replace("`", "").replace("\\", "")).strip().rstrip(".,").lower()


# "SECTION" in PAGE, and PAGE, "SECTION". Either can go over two lines, with a
# comment's mark between, so a look around each page's name has to do.
known = {page: {plain(h) for h in headings[page]} for page in pages}
wrong = []
for name, content in text.items():
    if name in ("tests/docs.py", "tests/env-comments.txt"):
        continue
    # (Comments that maia-setup wrote into .env in earlier versions, as they were.)
    content = re.sub(r"(?s)\nown_comments\(\) \{.*?\n\}", "", content)
    flat = re.sub(r"\n[ \t]*(?:#|//|;|\*|echo \")?[ \t]*", " ", content).replace('\\"', '"')
    for found in re.finditer(r"(?<![\w/.-])(?<!\]\()(README|ARCHITECTURE|(?:docs|tests|examples)/[a-zA-Z-]+)(\.md)?(?![\w/])", flat):
        page = found.group(1) + ".md"
        if found.group(1) not in ("README", "ARCHITECTURE") and not found.group(2):
            continue
        before, after = flat[max(0, found.start() - 120):found.start()], flat[found.end():found.end() + 120]
        section = re.search(r'"([^"]{3,90})" (?:in|of) (?:the )?$', before) or re.match(r"""(?:'s|,|:)? \(?"([^"]{3,90})\"""", after)
        if page not in known:
            wrong.append(f"{name}: {page} is not there")
        elif section and plain(section.group(1)) not in known[page]:
            wrong.append(f'{name}: "{section.group(1)}" in {page}')
report("pages and sections that messages and comments name are there", wrong)

# --- settings ------------------------------------------------------------------
setting = re.compile(r"\bMAIA_[A-Z0-9_]*[A-Z0-9]\b")
named = {}
for name in documents:
    for found in setting.findall(text[name]):
        named.setdefault(found, name)
read = {}
for name in code:
    for found in setting.findall(text[name]):
        read.setdefault(found, name)
report("settings in the documentation are read by something",
       [f"{s} ({named[s]})" for s in named if s not in read and s not in ELSEWHERE])
report("settings that something reads are documented",
       [f"{s} ({read[s]})" for s in read
        if s not in named and s not in INTERNAL and s not in PLANNED and not s.startswith(("MAIA_SETUP_", "MAIA_OLD_DB_"))])
report("the lists of settings in this file are not out of date",
       [s for s in INTERNAL + PLANNED if s not in read or s in named] + [s for s in ELSEWHERE if s not in named])
everywhere = "".join(text[p] for p in ("docs/settings.md", "docs/building.md", "docs/mail.md"))
report("settings in .env.example are in docs/settings.md, docs/building.md or docs/mail.md",
       [s for s in set(setting.findall(text[".env.example"])) if s not in everywhere])

# --- options -------------------------------------------------------------------
for program, manual in (("maia-setup", text["setup/help.txt"]), ("maia-export", text["maia-export"].split("\n\n", 1)[0])):
    # The labels of the case that reads the command line
    labels = {o for line in re.findall(r"(?m)^ *(-[-a-z| ]*)\)", text[program]) for o in re.findall(r"--[a-z][a-z-]*", line)}
    labels -= {"--non-interactive", "--help"}
    options = set(re.findall(r"--[a-z][a-z-]*", manual))
    report(f"{program}: every option is in its help", [o for o in labels if o not in options])
    given = set()
    for name in documents:
        for command in re.findall(rf"{program}((?:[^`\n]|\\\n)*)", text[name]):
            given.update(re.findall(r"(?<![\w-])--[a-z][a-z-]*", re.split(r"[|;)]", command)[0]))
    report(f"{program}: every option the documentation gives it exists",
           [o for o in given if o not in labels and o not in ("--help",) and program == "maia-setup"
            or program == "maia-export" and o not in labels and o != "--help"])

# --- the README's list of pages ------------------------------------------------
listed = re.findall(r"\]\(([^)#\s]+\.md)\)", text["README.md"].split("## 3. All pages", 1)[1])
report("the README lists every page", [p for p in pages if p != "README.md" and p not in listed])

# --- files and programs --------------------------------------------------------
wrong = []
folders = {f.split("/")[0] for f in files if "/" in f} - {"scan", "web", "cron", "mx", "common"}
for page in pages:
    for path in re.findall(r"`((?:%s)/[A-Za-z0-9_./-]+)`" % "|".join(sorted(folders)), text[page]):
        # (docs/*.txt are Maia's own.)
        if not os.path.exists(path) and not re.match(r"docs/.*\.txt$", path):
            wrong.append(f"{page}: {path}")
report("files that are named are there", wrong)

print()
print("all checks passed" if not failures else f"{failures} checks failed")
sys.exit(1 if failures else 0)
