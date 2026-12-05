#!/usr/bin/env python3
"""tests/setup-menus.py MAIA-SETUP WORK-FOLDER

maia-setup's menus (whiptail), used the way a person at a terminal uses them:
the tool runs on a pseudo-terminal, and for each screen this waits until the
screen's title has been drawn and then presses keys.

  1. A first setup of everything on one host, with the time zone picked from
     the region and city lists, and "yes" to building and starting.
  2. A second run that keeps every answer, and "no" to building and starting.
  3. Esc at the first question: nothing is written.

"docker" on PATH must be the stand-in from tests/setup.sh, which only notes
what it is asked to do (in the file named by DOCKER_LOG).
"""
import fcntl
import os
import pty
import select
import shutil
import struct
import sys
import termios
import time

ENTER, TAB, ESC = "\r", "\t", "\x1b"
failures = 0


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
        os.execvp(command[0], command)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 100, 0, 0))
    drawn = ""
    seen = 0
    open_ = True

    def read_some(wait):
        nonlocal drawn, open_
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
        drawn += data.decode("utf-8", "replace")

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
        # Esc alone is told from the start of a key sequence by the pause
        # after it, so it is sent by itself.
        time.sleep(0.2)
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
    command = [setup, "--dir", host, f"MAIA_DIR={host}/opt"]
    env_file = os.path.join(host, ".env")

    # --- 1. a first setup ------------------------------------------------------
    first = [
        ("Maia Mailguard setup", ""),                       # the screen is up
        ("<Ok>", ENTER),                                    # the opening note
        ("What runs on this host", ENTER),                  # everything
        ("Name of this mail server", "mx.example.net" + ENTER),
        ("Your mail domain", ENTER),
        ("Where filtered mail goes", ENTER),
        ("Port on that server", ENTER),
        ("Memory ceiling for the mail filter", ENTER),
        ("Messages filtered at the same time", ENTER),
        ("Public name of the web interface", "mailcp.example.net" + ENTER),
        ("The web interface on port 6141", ENTER),          # open, for a new installation
        ("How people log in", ENTER),
        ("IMAP server", ENTER),
        ("Login name", ENTER),
        ("Outgoing mail server", ENTER),
        ("Encryption for outgoing mail", ENTER),
        ("Port for outgoing mail", ENTER),
        ("Login for outgoing mail", ENTER),
        ("Sender of Maia", ENTER),
        ("Choose from a list", "C" + ENTER),                # a letter jumps to the line
        ("Time zone: region", "E" + ENTER),                 # Europe
        ("Time zone: Europe", "B" + ENTER),                 # the first city with B
        ("Write these answers?", ENTER),
        ("Build the images and start Maia now?", ENTER),
    ]
    status, drawn, missing = drive(command, first)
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

    # --- 2. again, keeping everything --------------------------------------------
    before = open(env_file).read() if os.path.exists(env_file) else ""
    again = [
        ("Maia Mailguard setup", ""),
        ("<Ok>", ENTER),
        ("What runs on this host", ENTER),
        ("Name of this mail server", ENTER),
        ("Your mail domain", ENTER),
        ("Where filtered mail goes", ENTER),
        ("Port on that server", ENTER),
        ("Memory ceiling for the mail filter", ENTER),
        ("Messages filtered at the same time", ENTER),
        ("Public name of the web interface", ENTER),
        ("The web interface on port 6141", ENTER),
        ("How people log in", ENTER),
        ("IMAP server", ENTER),
        ("Login name", ENTER),
        ("Outgoing mail server", ENTER),
        ("Encryption for outgoing mail", ENTER),
        ("Port for outgoing mail", ENTER),
        ("Login for outgoing mail", ENTER),
        ("Sender of Maia", ENTER),
        (f"Keep {zone}", ENTER),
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

    # --- 3. leaving ---------------------------------------------------------------
    fresh = os.path.join(work, "menus-left")
    shutil.rmtree(fresh, ignore_errors=True)
    os.makedirs(fresh)
    shutil.copy(os.path.join(root, "compose.yaml"), fresh)
    status, drawn, missing = drive([setup, "--dir", fresh, f"MAIA_DIR={fresh}/opt"], [
        ("Maia Mailguard setup", ""),
        ("<Ok>", ENTER),
        ("What runs on this host", ESC),
    ])
    if not missing and status == 1 and "Nothing was written" in drawn and not os.path.exists(os.path.join(fresh, ".env")) \
            and not os.path.exists(os.path.join(fresh, "opt")):
        ok("Esc leaves the setup, says so, and nothing is written")
    else:
        fail(f"Esc at the first question: status {status}, missing screen: {missing}")
        print(drawn[-800:])


main()
sys.exit(1 if failures else 0)
