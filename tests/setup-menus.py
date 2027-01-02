#!/usr/bin/env python3
"""tests/setup-menus.py MAIA-SETUP WORK-FOLDER

maia-setup's menus (whiptail), used the way a person at a terminal uses them:
the tool runs on a pseudo-terminal, and for each screen this waits until the
screen's title has been drawn and then presses keys.

  1. A first setup of everything on one host, with the time zone picked from
     the region and city lists, "yes" to building and starting, and to
     checking it all once the containers are up.
  2. A second run that keeps every answer, and "no" to building and starting.
     2b. A run that changes a few on the screens, and goes back between them.
  3. Esc at the first question: nothing is written.
     3a. Importing two old hosts from maia-export's files: they differ, and
     the second is chosen. Then --import-db, with another server typed in.
     3b. Joining a Maia that works, through the menus; 3c. then --sync on
     that host: the differences in a box to scroll, chosen one by one.
  4. An .env that is a plain file in the checkout, readable by everyone: "yes"
     to moving it to the folder for your own files.
  5. Two .env files that differ: the one in the folder is chosen.
  6. FreeBSD, every other answer given: Enter at the offer to prepare the
     host runs host-setup.sh after .env is written, before Maia starts.
  7. FreeBSD where host-setup.sh would stop at pf, with ipfw loaded: only
     showing the commands and skipping are offered, and Enter shows them.
  8. Linux without Docker, as root (whiptail only): Enter at the offer to
     install Docker runs linux/host-setup.sh after .env is written, before
     Maia starts.

"docker" on PATH must be the stand-in from tests/setup.sh, which only notes
what it is asked to do (in the file named by DOCKER_LOG); so must "podman",
"pfctl" and "kldstat", and HOST_SETUP_STANDIN must name its stand-in for
freebsd/host-setup.sh, or 6 and 7 are left out.

MENU_PROGRAM names the program expected to draw the menus: whiptail (the
default), or bsddialog, which maia-setup uses on FreeBSD. With bsddialog,
every run is one on FreeBSD (MAIA_SETUP_OS), and 1 to 5 on a host that is
prepared for Podman already, so that they ask the same questions as on
Linux. The two programs label their buttons differently, which tells which
one drew a screen.
"""
import fcntl
import os
import pty
import re
import select
import signal
import shutil
import struct
import subprocess
import sys
import termios
import time

ENTER, TAB, ESC, BACKSPACE = "\r", "\t", "\x1b", "\x7f"
PROGRAM = os.environ.get("MENU_PROGRAM", "whiptail")
OK = "[  OK  ]" if PROGRAM == "bsddialog" else "<Ok>"
# The arrow keys as a terminal sends them. bsddialog (ncurses) puts an xterm
# into its application mode, where they are ESC O and a letter.
if PROGRAM == "bsddialog":
    LEFT, DOWN, UP = "\x1bOD", "\x1bOB", "\x1bOA"
else:
    LEFT, DOWN, UP = "\x1b[D", "\x1b[B", "\x1b[A"
# A box of text to scroll: whiptail's arrow keys scroll it, and Tab reaches
# its button; bsddialog's Enter leaves it.
TEXT_DONE = ENTER if PROGRAM == "bsddialog" else TAB + ENTER
# The button beside Ok: bsddialog's Tab goes from one button to the next,
# whiptail's from the list to the first button and then on.
BACK = TAB + ENTER if PROGRAM == "bsddialog" else TAB + TAB + ENTER
failures = 0


def plain(raw):
    """The text of what was drawn: colors and character sets left out, and
    every other control sequence (a cursor move, mostly) a space. bsddialog
    colors the first letter of each button and item, which otherwise splits
    them."""
    text = re.sub(r"\x1b\[[0-9;?]*m|\x1b[()][0-9A-Za-z]", "", raw)
    return re.sub(r"\x1b\[[0-9;?]*[A-Za-z]|\x1b[=>78]", " ", text)


def ok(text):
    print(f"ok   - {text}")


def fail(text):
    global failures
    failures += 1
    print(f"FAIL - {text}")


def drive(command, steps, seconds=20):
    """Runs command on a pseudo-terminal. steps: (text to wait for, keys to
    send once it has been drawn). Returns (exit status or None, what was
    drawn, the text that never came or None)."""
    pid, fd = pty.fork()
    if pid == 0:
        os.environ["TERM"] = "xterm"
        # As a shell at a terminal has it: Python ignores SIGPIPE, and a
        # program it starts this way would too.
        signal.signal(signal.SIGPIPE, signal.SIG_DFL)
        os.execvp(command[0], command)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 100, 0, 0))
    stream = ""
    drawn = ""
    seen = 0
    open_ = True

    def read_some(wait):
        nonlocal stream, drawn, open_
        ready, _, _ = select.select([fd], [], [], wait)
        if not ready:
            return
        try:
            data = os.read(fd, 65536)
        except OSError:
            data = b""
        if not data:
            open_ = False
            return
        stream += data.decode("utf-8", "replace")
        drawn = plain(stream)

    missing = None
    for text, keys in steps:
        end = time.time() + seconds
        while open_ and text not in drawn[seen:] and time.time() < end:
            read_some(0.2)
        at = drawn.find(text, seen)
        if at < 0:
            missing = text
            break
        seen = at + len(text)
        # The box may still be drawing, and not yet reading keys, when its
        # title is there: wait until the screen has been still for a moment.
        # (Esc alone is also told from the start of a key sequence by the
        # pause after it.)
        settle = time.time() + 5
        while open_ and time.time() < settle:
            before = len(stream)
            read_some(0.3)
            if len(stream) == before:
                break
        os.write(fd, keys.encode())
    end = time.time() + seconds
    status = None
    while time.time() < end:
        if open_:
            read_some(0.2)
        done, raw = os.waitpid(pid, os.WNOHANG)
        if done:
            status = os.waitstatus_to_exitcode(raw)
            # What it wrote last may still be on its way.
            quiet = time.time() + 1
            while open_ and time.time() < quiet:
                read_some(0.2)
            break
        if not open_:
            time.sleep(0.1)
    if status is None:
        if missing:
            # What is still running, and the last of what was written as it
            # came, for a screen that never came.
            os.system("ps -ax -o pid,ppid,stat,args | grep -e maia-setup -e bsddialog -e whiptail | grep -v grep")
            print("raw output, last part:", repr(stream[-1200:]))
        os.kill(pid, 9)
        os.waitpid(pid, 0)
    os.close(fd)
    return status, drawn, missing


def settings(path):
    values = {}
    with open(path) as handle:
        for line in handle:
            line = line.rstrip("\n")
            if line and not line.startswith("#") and "=" in line:
                name, value = line.split("=", 1)
                values[name] = value.strip("'")
    return values


def started(log):
    try:
        with open(log) as handle:
            return sum("compose up -d --build" in line for line in handle)
    except FileNotFoundError:
        return 0


def main():
    setup, work = sys.argv[1], sys.argv[2]
    host = os.path.join(work, "menus")
    shutil.rmtree(host, ignore_errors=True)
    os.makedirs(host)
    root = os.path.dirname(os.path.abspath(setup))
    for name in ("compose.yaml", "compose.multihost.yaml"):
        shutil.copy(os.path.join(root, name), host)
    log = os.environ.get("DOCKER_LOG", os.path.join(host, "docker.log"))
    os.environ["DOCKER_LOG"] = log
    # Never this machine's real /opt/maia.
    os.environ.setdefault("MAIA_SETUP_DEFAULT_DIR", os.path.join(work, "default-folder"))
    # Nor its DNS resolvers: how many it has, and of what kind, changes what the
    # questions say, and a longer text can take a screen more.
    os.environ["MAIA_SETUP_RESOLV_CONF"] = os.path.join(work, "resolv.conf")
    with open(os.environ["MAIA_SETUP_RESOLV_CONF"], "w") as handle:
        handle.write("nameserver 192.0.2.53\n")
    if PROGRAM == "bsddialog":
        if not os.environ.get("HOST_SETUP_STANDIN"):
            fail("MENU_PROGRAM=bsddialog needs HOST_SETUP_STANDIN")
            return
        os.environ.update(MAIA_SETUP_OS="FreeBSD", MAIA_SETUP_FREEBSD_RELEASE="15.2-RELEASE",
                          MAIA_SETUP_UID="0", HOST_STATE="prepared",
                          MAIA_SETUP_HOST_SETUP=os.environ["HOST_SETUP_STANDIN"])
    command = [setup, "--dir", host, f"MAIA_DIR={host}/opt"]
    env_file = os.path.join(host, ".env")

    # --- 1. a first setup ------------------------------------------------------
    first = [
        ("Maia Mailguard setup", ""),                       # the screen is up
        (OK, ENTER),                                    # the opening note
        ("How this host begins", ENTER),                    # a new Maia
        ("What runs on this host", ENTER),                  # everything
        ("Mail server and filter", ENTER),                  # the cursor is on what is needed
        ("The name your MX record points to", "mx.example.net" + ENTER),
        ("Mail server and filter", ENTER),                  # the rest follows from it: Continue
        ("Web interface and logins", UP * 9 + ENTER),       # Continue, though the name is missing
        ("The host name people will open", "mailcp.example.net" + ENTER),
        ("Web interface and logins", ENTER),
        ("Outgoing mail and time zone", "T" + ENTER),       # a letter jumps to the line
        ("Choose from a list", "C" + ENTER),
        ("Time zone: region", "E" + ENTER),                 # Europe
        ("Time zone: Europe", "B" + ENTER),                 # the first city with B
        ("Outgoing mail and time zone", ENTER),
        ("Write these answers?", ENTER),
        ("Build the images and start Maia now?", ENTER),
        ("Check this Maia now?", ENTER),                    # with messages to the address offered
    ]
    os.environ["CONTAINERS_UP"] = "1"
    status, drawn, missing = drive(command, first, seconds=40)
    del os.environ["CONTAINERS_UP"]
    if missing:
        fail(f"first setup: the screen '{missing}' never came")
        print(drawn[-1500:])
        return
    if status == 0:
        ok("a first setup, every screen in turn, ends well")
    else:
        fail(f"first setup ended with status {status}")
        print(drawn[-1500:])
    got = settings(env_file) if os.path.exists(env_file) else {}
    if got.get("MAIA_MX_HOSTNAME") == "mx.example.net" and got.get("MAIA_MAIL_DOMAIN") == "example.net":
        ok("a typed answer is kept, and what follows from it is offered and taken")
    else:
        fail(f"typed answers: {got.get('MAIA_MX_HOSTNAME')}, {got.get('MAIA_MAIL_DOMAIN')}")
    if got.get("MAIA_SCAN_MEMORY") == "5700M" and got.get("MAIA_SCAN_PROCESSES") == "14":
        ok("the ceiling and process count proposed for a host with 8 GB are taken with Enter")
    else:
        fail(f"filter memory: {got.get('MAIA_SCAN_MEMORY')}, processes: {got.get('MAIA_SCAN_PROCESSES')}")
    if got.get("MAIA_BASE_URL") == "https://mailcp.example.net/maia":
        ok("the web interface's host name becomes its full address")
    else:
        fail(f"MAIA_BASE_URL is {got.get('MAIA_BASE_URL')}")
    if got.get("MAIA_WEB_HTTPS_LISTEN") == "0.0.0.0:6141" and "https://mailcp.example.net:6141/maia/login.php?super=register" in drawn:
        ok("Enter at the question about port 6141 opens it, and the next steps give the address there")
    else:
        fail(f"MAIA_WEB_HTTPS_LISTEN is {got.get('MAIA_WEB_HTTPS_LISTEN')}, or the next steps lack the address on port 6141")
    zone = got.get("TZ", "")
    if zone.startswith("Europe/B"):
        ok(f"the time zone picked from the region and city lists is written: {zone}")
    else:
        fail(f"TZ is '{zone}', expected a city in Europe that starts with B")
    if started(log) == 1:
        ok("\"yes\" at the last screen builds and starts")
    else:
        fail(f"docker compose up -d --build was run {started(log)} times, expected once")
    if "What comes next:" in drawn and "login.php?super=register" in drawn:
        ok("after the menus, the next steps are on an ordinary screen")
    else:
        fail("the next steps were not shown after the menus")
    if "Three messages to postmaster@example.net" in drawn and "maia-scan is ready" in drawn \
            and drawn.index("maia-scan is ready") < drawn.index("Three messages to") < drawn.index("What comes next:"):
        ok("Enter after the start waits for the containers and checks them, with test messages to the address offered")
    else:
        fail("the check after the start")
        print(drawn[-3000:])

    # --- 2. again, keeping everything --------------------------------------------
    before = open(env_file).read() if os.path.exists(env_file) else ""
    again = [
        ("Maia Mailguard setup", ""),
        (OK, ENTER),
        ("What runs on this host", ENTER),
        ("Mail server and filter", ENTER),
        ("Web interface and logins", ENTER),
        ("Outgoing mail and time zone", ENTER),
        ("Build the images and start Maia now?", TAB + ENTER),   # No
    ]
    status, drawn, missing = drive(command, again)
    if missing:
        fail(f"second run: the screen '{missing}' never came")
        print(drawn[-1500:])
    elif status == 0 and os.path.exists(env_file) and open(env_file).read() == before and "left as it is" in drawn:
        ok("a second run offers every current answer, and Enter throughout changes nothing")
    else:
        fail(f"second run: status {status}, .env changed: {open(env_file).read() != before}")
        print(drawn[-1500:])
    if "mailcp.example.net" in drawn and "https://mailcp.example.net/maia_" not in drawn:
        ok("the web interface is offered again as the host name")
    else:
        fail("the web interface was not offered as its host name")
    if started(log) == 1:
        ok("\"no\" at the last screen starts nothing")
    else:
        fail(f"after \"no\", docker compose up -d --build has been run {started(log)} times")

    # --- 2b. changing answers on the screens ---------------------------------------
    def host_like_first(name):
        """A checkout whose .env has the first host's answers."""
        path = os.path.join(work, name)
        shutil.rmtree(path, ignore_errors=True)
        os.makedirs(os.path.join(path, "opt"))
        for file in ("compose.yaml", "compose.multihost.yaml"):
            shutil.copy(os.path.join(root, file), path)
        with open(os.path.join(path, "opt", ".env"), "w") as handle:
            handle.write(open(env_file).read().replace(f"{host}/opt", f"{path}/opt"))
        os.symlink(os.path.join(path, "opt", ".env"), os.path.join(path, ".env"))
        return path

    changing = host_like_first("menus-change")
    status, drawn, missing = drive([setup, "--dir", changing, "--no-up"], again[:3] + [
        ("Mail server and filter", ENTER),
        ("Web interface and logins", ENTER),
        ("Outgoing mail and time zone", "E" + ENTER),       # encryption
        ("How Maia connects to mail.example.net", DOWN + ENTER),
        ("TLS from the first byte", BACK),     # port 465 now; Back
        ("Web interface and logins", "I" + ENTER),          # the IMAP server
        ("The mail server that checks the logins", ESC),    # stays as it is
        ("Web interface and logins", BACK),    # Back
        ("Mail server and filter", DOWN * 6 + ENTER),       # the memory ceiling
        ("The most memory", BACKSPACE * 6 + "3G" + ENTER),
        ("Mail server and filter", ENTER),
        ("Web interface and logins", ENTER),
        ("TLS from the first byte", ENTER),                 # still as chosen
        ("Write these answers?", ENTER),
    ])
    got = settings(os.path.join(changing, "opt", ".env"))
    if missing:
        fail(f"changing answers: the screen '{missing}' never came")
        print(drawn[-3000:])
    elif status == 0 and (got.get("MAIA_SMTP_SECURITY"), got.get("MAIA_SMTP_PORT")) == ("ssl", "465") \
            and (got.get("MAIA_SCAN_MEMORY"), got.get("MAIA_SCAN_PROCESSES")) == ("3G", "5") and "(14 so far)" in drawn:
        ok("a line that is chosen is asked and what follows from it changes along; Back leads to the screens before, and answers stay")
    else:
        fail(f"changing answers: status {status}, {[got.get(n) for n in ('MAIA_SMTP_SECURITY', 'MAIA_SMTP_PORT', 'MAIA_SCAN_MEMORY', 'MAIA_SCAN_PROCESSES')]}")
        print(drawn[-3000:])
    others = {name: value for name, value in settings(env_file).items()
              if name not in ("MAIA_SMTP_SECURITY", "MAIA_SMTP_PORT", "MAIA_SCAN_MEMORY", "MAIA_SCAN_PROCESSES", "MAIA_DIR")}
    if all(got.get(name) == value for name, value in others.items()):
        ok("and every other answer stays as it was")
    else:
        fail(f"other answers changed: {[name for name, value in others.items() if got.get(name) != value]}")

    # --- 3. leaving ---------------------------------------------------------------
    fresh = os.path.join(work, "menus-left")
    shutil.rmtree(fresh, ignore_errors=True)
    os.makedirs(fresh)
    shutil.copy(os.path.join(root, "compose.yaml"), fresh)
    status, drawn, missing = drive([setup, "--dir", fresh, f"MAIA_DIR={fresh}/opt"], [
        ("Maia Mailguard setup", ""),
        (OK, ENTER),
        ("How this host begins", ESC),
    ])
    if not missing and status == 1 and "Nothing was written" in drawn and not os.path.exists(os.path.join(fresh, ".env")) \
            and not os.path.exists(os.path.join(fresh, "opt")):
        ok("Esc leaves the setup, says so, and nothing is written")
    else:
        fail(f"Esc at the first question: status {status}, missing screen: {missing}")
        print(drawn[-800:])

    # --- 3a. importing two old hosts ---------------------------------------------
    imported = os.path.join(work, "menus-import")
    shutil.rmtree(imported, ignore_errors=True)
    os.makedirs(os.path.join(imported, "files"))
    shutil.copy(os.path.join(root, "compose.yaml"), imported)
    for kind, name in (("debian-all", "mail.example.org"), ("freebsd-mxscan", "mx2.example.net")):
        old = os.path.join(imported, kind)
        subprocess.run(["sh", os.path.join(root, "tests", "old-host.sh"), old, kind], check=True)
        subprocess.run([os.path.join(root, "maia-export"), "--yes", "--out", os.path.join(imported, "files")], check=True,
                       stdout=subprocess.DEVNULL, env=dict(os.environ, MAIA_EXPORT_ROOT=old, MAIA_EXPORT_HOST=name,
                                                           MAIA_EXPORT_PS=os.path.join(old, "ps")))
    # What maia-db-check finds of the domains, from the stand-in
    os.environ["DB_DOMAINS"] = os.path.join(imported, "domains")
    with open(os.environ["DB_DOMAINS"], "w") as handle:
        handle.write("add\texample.net\tsmtp:[mail.example.net]\nroute\texample.org\tsmtp:[10.0.0.9]\tmail.example.org\n")
    status, drawn, missing = drive([setup, "--dir", imported, f"MAIA_DIR={imported}/opt"], [
        ("Maia Mailguard setup", ""),
        (OK, ENTER),
        ("How this host begins", DOWN + ENTER),             # import
        ("The earlier installation's files", imported + "/no-such-folder" + ENTER),
        ("There is no file or folder", ENTER),
        ("The earlier installation's files", imported + "/files" + ENTER),
        ("Which old host counts?", DOWN + ENTER),           # mx2
        ("An earlier installation", ENTER),
        ("What runs on this host", ENTER),                  # everything but the database
        ("The database", ENTER),
        ("Mail server and filter", ENTER),
        ("Web interface and logins", ENTER),
        ("Outgoing mail and time zone", ENTER),
        ("Write these answers?", ENTER),
        ("Build the images and start Maia now?", ENTER),
        ("The old host's SpamAssassin files", ENTER),       # use them
        ("The old mail server's domains", DOWN + ENTER),    # show them first
        ("sent to smtp:[10.0.0.9] there", TEXT_DONE),
        ("The old mail server's domains", ENTER),           # add them
        ("Check this Maia now?", ESC),
    ], seconds=30)
    del os.environ["DB_DOMAINS"]
    got = settings(os.path.join(imported, "opt", ".env")) if os.path.exists(os.path.join(imported, "opt", ".env")) else {}
    if missing:
        fail(f"importing: the screen '{missing}' never came")
        print(drawn[-1500:])
    elif status == 0 and got.get("MAIA_MX_HOSTNAME") == "mx2.example.net" and got.get("MAIA_DB_HOST") == "sql1.example.net" \
            and got.get("MAIA_BASE_URL") == "http://mail.example.org/maia" \
            and os.path.exists(os.path.join(imported, "opt", "import", "mail.example.org", "amavisd.conf")) \
            and "The old hosts differ" in drawn and "Added: 1 domains, and 1 routes" in drawn \
            and os.path.exists(os.path.join(imported, "opt", "spamassassin", "local.cf")):
        ok("importing two old hosts through the menus: the one chosen counts, what the other has otherwise is listed, "
           "SpamAssassin's files are made ready, and the domains added")
    else:
        fail(f"importing through the menus: status {status}, .env {got}")
        print(drawn[-1500:])

    # Then --import-db there: the old database, as the old host's file says it,
    # with another server typed in, and the copy.
    log_before = open(log).read() if os.path.exists(log) else ""
    os.environ["OLD_DB_ROUTES"] = "2"
    # (These old hosts sent no digests, and then there is no question about them.)
    schedule = os.path.join(imported, "opt", "cron", "crontab")
    os.makedirs(os.path.dirname(schedule), exist_ok=True)
    shutil.copy(os.path.join(root, "opt-maia", "cron", "crontab"), schedule)
    status, drawn, missing = drive([setup, "--import-db", "--dir", imported], [
        ("The old database", DOWN + DOWN + ENTER),          # the server
        ("Its name or address", BACKSPACE * 30 + "10.2.2.2" + ENTER),
        ("The old database", ENTER),
        ("Copy the old database?", ENTER),
        ("Where the domains' mail goes", ENTER),            # keep the routes
        ("Does this host take over now?", ENTER),           # not yet
        ("Check this Maia now?", ESC),
    ], seconds=30)
    asked = open(log).read()[len(log_before):] if os.path.exists(log) else ""
    if missing:
        fail(f"--import-db: the screen '{missing}' never came")
        print(drawn[-1500:])
    elif status == 0 and "old database: host\t10.2.2.2" in asked and "maia-db-import --copy --keep-routes" in asked \
            and asked.index("compose stop") < asked.index("maia-db-import --copy") < asked.index("maia-db-check --report") < asked.index("compose up -d (") \
            and "The old Maia, whose database was copied" in drawn and open(schedule).read().count("\n#held: ") == 2:
        ok("--import-db through the menus: the old server as the file says it, another one typed in, the copy, digests that wait, and the start")
    else:
        fail(f"--import-db through the menus: status {status}")
        print(asked[-1500:], drawn[-1500:])

    # --- 3b. joining a Maia that works -------------------------------------------
    # What the stand-in for maia-share hands over: a setting asked about, one
    # that is not, the time zone, and a file for the filter.
    shared = os.path.join(work, "menus-shared")
    shutil.rmtree(shared, ignore_errors=True)
    os.makedirs(os.path.join(shared, "files", "spamassassin"))
    with open(os.path.join(shared, "info"), "w") as handle:
        handle.write("format=1\npublished=2026-12-17T21:00:00Z\nhost=cron1.example.net\n")
    with open(os.path.join(shared, "env"), "w") as handle:
        handle.write("MAIA_MAIL_DOMAIN\texample.net\nMAIA_DELIVER_HOST\tmail.example.net\nTZ\tEurope/Berlin\nMAIA_SA_CHANNELS\tkam\n")
    with open(os.path.join(shared, "files", "spamassassin", "local.cf"), "w") as handle:
        handle.write("score MAIA_SHARED_RULE 1.0\n")
    with open(os.path.join(shared, "files.list"), "w") as handle:
        handle.write("0644\tspamassassin/local.cf\n")
    joined = os.path.join(work, "menus-join")
    shutil.rmtree(joined, ignore_errors=True)
    os.makedirs(joined)
    for file in ("compose.yaml", "compose.multihost.yaml"):
        shutil.copy(os.path.join(root, file), joined)
    os.environ["SHARE_FIXTURE"] = shared
    status, drawn, missing = drive([setup, "--dir", joined, f"MAIA_DIR={joined}/opt"], [
        ("Maia Mailguard setup", ""),
        (OK, ENTER),
        ("How this host begins", DOWN + DOWN + ENTER),      # join
        ("What runs on this host", ENTER),                  # one more MX: mail server and filter
        ("The database", ENTER),                            # the server is needed
        ("The name or address of the database server", "db.example.net" + ENTER),
        ("The database", ENTER),                            # and then the password
        ("The password of that account", "dbpw" + ENTER),
        ("The database", ENTER),
        ("The passphrase", "not the passphrase" + ENTER),
        ("does not open", ENTER),                           # asked again
        ("The passphrase", "correct horse battery" + ENTER),
        ("What the other hosts share", ENTER),
        ("Mail server and filter", ENTER),
        ("The name your MX record points to", "mx2.example.net" + ENTER),
        ("Mail server and filter", ENTER),                  # with the domain that is shared
        ("Other hosts and time zone", ENTER),
        ("Parts of Maia on other hosts reach this one", "192.0.2.2" + ENTER),
        ("Other hosts and time zone", ENTER),               # who may connect, the filters, the zone shared
        ("Write these answers?", ENTER),
        ("Build the images and start Maia now?", ENTER),
        ("Check this Maia now?", ESC),                      # no
    ], seconds=30)
    del os.environ["SHARE_FIXTURE"]
    got = settings(os.path.join(joined, "opt", ".env")) if os.path.exists(os.path.join(joined, "opt", ".env")) else {}
    conf = os.path.join(joined, "opt", "keys", "maia-share.conf")
    if missing:
        fail(f"joining: the screen '{missing}' never came")
        print(drawn[-1500:])
    elif status == 0 and got.get("COMPOSE_PROFILES") == "mx,scan" and got.get("MAIA_MAIL_DOMAIN") == "example.net" \
            and got.get("MAIA_SA_CHANNELS") == "kam" and got.get("TZ") == "Europe/Berlin" \
            and os.path.exists(os.path.join(joined, "opt", "spamassassin", "local.cf")) \
            and os.path.exists(conf) and "passphrase=correct horse battery" in open(conf).read() \
            and "Joins the Maia whose settings cron1.example.net shares" in drawn \
            and "For this host to work with the others (192.0.2.2)" in drawn:
        ok("joining through the menus: a wrong passphrase is asked again, the shared answers are offered, the file and the passphrase are kept")
    else:
        fail(f"joining through the menus: status {status}, .env {got}")
        print(drawn[-1500:])

    # --- 3c. --sync on that host: what changed, one by one --------------------------
    with open(os.path.join(shared, "env"), "w") as handle:
        handle.write("MAIA_MAIL_DOMAIN\texample.net\nMAIA_DELIVER_HOST\tmail.example.net\nTZ\tEurope/Berlin\nMAIA_SA_CHANNELS\tkam sought\n")
    with open(os.path.join(shared, "files", "spamassassin", "local.cf"), "w") as handle:
        handle.write("score MAIA_SHARED_RULE 2.0\n")
    os.environ["SHARE_FIXTURE"] = shared
    status, drawn, missing = drive([setup, "--dir", joined, "--sync"], [
        ("What changed", TEXT_DONE),                        # the differences, in a box
        ("Take what is shared", DOWN + ENTER),              # one by one
        ("The settings", ENTER),                            # yes
        ("differs from this host", DOWN + DOWN + ENTER),    # the differences again
        ("What changed", TEXT_DONE),
        ("differs from this host", ENTER),                  # take it
    ], seconds=30)
    del os.environ["SHARE_FIXTURE"]
    got = settings(os.path.join(joined, "opt", ".env")) if os.path.exists(os.path.join(joined, "opt", ".env")) else {}
    backups = os.path.join(joined, "opt", "backups")
    if missing:
        fail(f"--sync: the screen '{missing}' never came")
        print(drawn[-1500:])
    elif status == 0 and got.get("MAIA_SA_CHANNELS") == "kam sought" \
            and "2.0" in open(os.path.join(joined, "opt", "spamassassin", "local.cf")).read() \
            and os.path.isdir(backups) and len(os.listdir(backups)) == 1 \
            and "+score MAIA_SHARED_RULE 2.0" in drawn:
        ok("--sync through the menus: the differences shown in a box, the settings and the file taken one by one, a backup kept")
    else:
        fail(f"--sync through the menus: status {status}, .env {got}")
        print(drawn[-1500:])

    # --- 4. an .env in the checkout, moved to the folder ---------------------------
    def host_with(name, checkout_env=None, folder_env=None):
        """A checkout with an .env made from the first host's, as a plain
        file in the checkout and/or in its folder for your own files."""
        path = os.path.join(work, name)
        shutil.rmtree(path, ignore_errors=True)
        os.makedirs(os.path.join(path, "opt"))
        for file in ("compose.yaml", "compose.multihost.yaml"):
            shutil.copy(os.path.join(root, file), path)
        text = open(env_file).read().replace(f"{host}/opt", f"{path}/opt")
        for target, port in ((os.path.join(path, ".env"), checkout_env), (os.path.join(path, "opt", ".env"), folder_env)):
            if port:
                with open(target, "w") as handle:
                    handle.write(text.replace("MAIA_DELIVER_PORT=25\n", f"MAIA_DELIVER_PORT={port}\n"))
        return path

    if "MAIA_DELIVER_PORT=25\n" not in open(env_file).read():
        fail("the first host's .env has no MAIA_DELIVER_PORT=25 to build the next two tests on")
    moved = host_with("menus-move", checkout_env="10025")
    os.chmod(os.path.join(moved, ".env"), 0o644)
    steps = again[:-1] + [("Where .env is kept", LEFT + ENTER), ("Write these answers?", ENTER), again[-1]]
    status, drawn, missing = drive([setup, "--dir", moved], steps)
    link, target = os.path.join(moved, ".env"), os.path.join(moved, "opt", ".env")
    if missing:
        fail(f"moving .env: the screen '{missing}' never came")
        print(drawn[-1500:])
    elif status == 0 and os.path.islink(link) and os.path.realpath(link) == os.path.realpath(target) \
            and settings(target).get("MAIA_DELIVER_PORT") == "10025" and "Moved .env to" in drawn:
        ok("\"yes\" to moving .env puts it into the folder for your own files and leaves a link in the checkout")
    else:
        fail(f"moving .env: status {status}, a link: {os.path.islink(link)}")
        print(drawn[-1500:])
    if os.path.exists(target) and (os.stat(target).st_mode & 0o077) == 0 and "could be read by other accounts" in drawn:
        ok("the file, which everyone could read, is now for its owner only, and the tool says so")
    else:
        fail("the moved .env is still readable by others, or nothing was said about it")

    # --- 5. two files that differ -------------------------------------------------
    two = host_with("menus-two", checkout_env="10025", folder_env="2525")
    steps = again[:2] + [("Two .env files", DOWN + ENTER)] + again[2:-1] + [("Write these answers?", ENTER), again[-1]]
    status, drawn, missing = drive([setup, "--dir", two], steps)
    link, target = os.path.join(two, ".env"), os.path.join(two, "opt", ".env")
    backups = [name for name in os.listdir(os.path.join(two, "opt")) if name.startswith(".env.bak-")]
    held = [settings(os.path.join(two, "opt", name)).get("MAIA_DELIVER_PORT") for name in backups]
    if missing:
        fail(f"two .env files: the screen '{missing}' never came")
        print(drawn[-1500:])
    elif status == 0 and os.path.islink(link) and os.path.realpath(link) == os.path.realpath(target) \
            and settings(target).get("MAIA_DELIVER_PORT") == "2525" and "10025" in held:
        ok("of two .env files, the one chosen is kept in the folder, with a link, and the other as a backup")
    else:
        fail(f"two .env files: status {status}, a link: {os.path.islink(link)}, backups hold {held}")
        print(drawn[-1500:])

    # --- 6 and 7. FreeBSD: preparing the host ------------------------------------
    standin = os.environ.get("HOST_SETUP_STANDIN")
    if not standin:
        print("(no HOST_SETUP_STANDIN: the FreeBSD screens are left out)")
        return
    answers = [
        "COMPOSE_PROFILES=database,mx,scan,web,cron", "MAIA_MX_HOSTNAME=mx.example.com",
        "MAIA_BASE_URL=https://mailcp.example.com/maia", "MAIA_MAIL_DOMAIN=example.com",
        "MAIA_DELIVER_HOST=mail.example.com", "MAIA_DELIVER_PORT=25", "MAIA_DNS_RESOLVERS=",
        "MAIA_SCAN_MEMORY=3G", "MAIA_SCAN_PROCESSES=4", "MAIA_WEB_HTTPS_LISTEN=127.0.0.1:6141",
        "MAIA_AUTH_METHOD=imap", "MAIA_IMAP_HOST=ssl://mail.example.com", "MAIA_ADDRESS_REWRITING_TYPE=4",
        "MAIA_SMTP_HOST=mail.example.com", "MAIA_SMTP_SECURITY=starttls", "MAIA_SMTP_PORT=587",
        "MAIA_SMTP_USER=", "MAIA_SMTP_PASSWORD=", "MAIA_ADMIN_EMAIL=postmaster@example.com", "TZ=UTC",
    ]
    choices = ("Prepare it now (freebsd/host-setup.sh)", "Show me its commands; change nothing on this host",
               "Skip; I will prepare it myself")

    def freebsd(name, extra, steps, system="FreeBSD", given=None):
        """maia-setup as on FreeBSD (or Linux), as root, in a new checkout,
        with the answers given on the command line; returns (status, drawn,
        missing, the stand-ins' calls)."""
        path = os.path.join(work, name)
        shutil.rmtree(path, ignore_errors=True)
        os.makedirs(path)
        for file in ("compose.yaml", "compose.multihost.yaml"):
            shutil.copy(os.path.join(root, file), path)
        calls = os.path.join(path, "log")
        saved = dict(os.environ)
        os.environ.update(MAIA_SETUP_UID="0", MAIA_SETUP_HOST_SETUP=standin,
                          HOST_ENV=os.path.join(path, "opt", ".env"), DOCKER_LOG=calls, **extra)
        if system == "FreeBSD":
            os.environ["MAIA_SETUP_OS"] = "FreeBSD"
            os.environ.setdefault("MAIA_SETUP_FREEBSD_RELEASE", "15.2-RELEASE")
        else:
            os.environ.pop("MAIA_SETUP_OS", None)
        try:
            result = drive([setup, "--dir", path, f"MAIA_DIR={path}/opt"] + (given or answers), steps)
        finally:
            os.environ.clear()
            os.environ.update(saved)
        try:
            with open(calls) as handle:
                lines = [line.rstrip("\n") for line in handle if "compose version" not in line]
        except FileNotFoundError:
            lines = []
        return result + (lines,)

    status, drawn, missing, calls = freebsd("menus-freebsd", {"HOST_STATE": "fresh"}, [
        ("Maia Mailguard setup", ""),
        (OK, ENTER),
        ("Write these answers?", ENTER),
        ("Prepare this host for Podman", ENTER),                # prepare it now
        ("Build the images and start Maia now?", ENTER),
        ("Check this Maia now?", ESC),                      # no
    ])
    want = ["host-setup --show (without .env)", "host-setup (with .env)"]
    if missing:
        fail(f"FreeBSD: the screen '{missing}' never came")
        print(drawn[-1500:])
    elif status == 0 and all(choice in drawn for choice in choices) and calls[:2] == want \
            and len(calls) == 3 and "compose up -d --build" in calls[2]:
        ok("FreeBSD: all three choices are drawn, and Enter prepares the host after .env is written, before Maia starts")
    else:
        fail(f"FreeBSD, preparing the host: status {status}, calls {calls}")
        print(drawn[-1500:])

    status, drawn, missing, calls = freebsd("menus-freebsd-stop", {"HOST_STATE": "stop", "IPFW_LOADED": "1"}, [
        ("Maia Mailguard setup", ""),
        (OK, ENTER),
        ("Write these answers?", ENTER),
        ("Prepare this host for Podman", ENTER),                # show the commands
    ])
    if missing:
        fail(f"FreeBSD, stopping at pf: the screen '{missing}' never came")
        print(drawn[-1500:])
    elif status == 0 and choices[0] not in drawn and all(choice in drawn for choice in choices[1:]) \
            and "MAIA_NETWORK_SUBNET" in drawn and "pf's included" in drawn and calls == want[:1] and "pfctl -nf /etc/pf.conf" in drawn \
            and "Build the images and start Maia now?" not in drawn:
        ok("FreeBSD, stopping at pf with ipfw loaded: the whole question fits, Enter shows the commands, and the host is left alone")
    else:
        fail(f"FreeBSD, stopping at pf: status {status}, calls {calls}")
        print(drawn[-1500:])

    # --- a text that is taller than its box ------------------------------------------
    # Three names of SpamAssassin's data in a database in use: the question
    # comes on two screens, and nothing of it is cut off.
    report = os.path.join(work, "menus-report")
    with open(report, "w") as handle:
        handle.write("".join(f"report {line}\n" for line in (
            "status=ok", "version=PostgreSQL 16.4", "size_mb=2300", "tables=all", "layout=current",
            "bayes_name=vscan 1234567", "bayes_name=maia 1200", "bayes_name=amavis 90000",
            "txrep_name=vscan 456789", "txrep_name=maia 900", "bayes_user=maia", "txrep_user=maia",
            "bayes_sql=1", "txrep_sql=1", "backup=yes")))
    status, drawn, missing, calls = freebsd("menus-tall", {"HOST_STATE": "prepared", "DB_REPORT": report}, [
        ("Maia Mailguard setup", ""),
        (OK, ENTER),
        ("Other hosts", ENTER),
        ("Write these answers?", ENTER),
        ("Build the images and start Maia now?", ENTER),
        ("SpamAssassin's data (1 of 2)", ENTER),            # the rest of it
        ("SpamAssassin's data (2 of 2)", UP + ENTER),       # keep the names
        ("Check this Maia now?", ESC),                      # no
    ], system="FreeBSD" if PROGRAM == "bsddialog" else "Linux", given=[
        "COMPOSE_PROFILES=cron,scan,web", "MAIA_DB_TYPE=pgsql", "MAIA_DB_HOST=db.example.com", "MAIA_DB_NAME=maia",
        "MAIA_DB_USER=maia", "MAIA_DB_PASSWORD=secret", "--database-in-use", "MAIA_MAIL_DOMAIN=example.com",
        "MAIA_BASE_URL=https://mailcp.example.com/maia", "MAIA_WEB_HTTPS_LISTEN=127.0.0.1:6141", "MAIA_AUTH_METHOD=internal",
        "MAIA_SMTP_HOST=mail.example.com", "MAIA_SMTP_SECURITY=starttls", "MAIA_SMTP_PORT=587", "MAIA_SMTP_USER=",
        "MAIA_SMTP_PASSWORD=", "MAIA_ADMIN_EMAIL=postmaster@example.com", "TZ=UTC", "MAIA_INTERNAL_ADDRESS=127.0.0.1",
        "MAIA_TRUSTED_HOSTS=10.0.0.0/8", "MAIA_DNS_RESOLVERS=", "MAIA_SCAN_MEMORY=3G", "MAIA_SCAN_PROCESSES=4"])
    got = settings(os.path.join(work, "menus-tall", "opt", ".env")) if not missing else {}
    if missing:
        fail(f"a tall text: the screen '{missing}' never came")
        print(drawn[-1500:])
    elif status == 0 and got.get("MAIA_BAYES_USER") == "vscan" and "(90,000 tokens)" in drawn and "More" in drawn \
            and "maia-setup offers this again." in drawn and "Stop here; nothing is started" in drawn:
        ok("a text taller than its box comes on two screens, whole, with the question under the second")
    else:
        fail(f"a tall text: status {status}, MAIA_BAYES_USER {got.get('MAIA_BAYES_USER')}, calls {calls}")
        print(drawn[-2500:])

    # --- 8. Linux: installing Docker -------------------------------------------------
    if PROGRAM != "whiptail":
        return
    status, drawn, missing, calls = freebsd("menus-linux", {"HOST_STATE": "fresh"}, [
        ("Maia Mailguard setup", ""),
        (OK, ENTER),
        ("Write these answers?", ENTER),
        ("Prepare this host for Docker", ENTER),                # prepare it now
        ("Build the images and start Maia now?", ENTER),
        ("Check this Maia now?", ESC),                      # no
    ], system="Linux")
    if missing:
        fail(f"Linux: the screen '{missing}' never came")
        print(drawn[-1500:])
    elif status == 0 and "Prepare it now (linux/host-setup.sh)" in drawn and "never removes a package" in drawn \
            and calls[:2] == want and len(calls) == 3 and "docker compose up -d --build" in calls[2]:
        ok("Linux: the offer to install Docker is drawn whole, and Enter runs linux/host-setup.sh after .env is written, before Maia starts")
    else:
        fail(f"Linux, installing Docker: status {status}, calls {calls}")
        print(drawn[-1500:])


main()
sys.exit(1 if failures else 0)
