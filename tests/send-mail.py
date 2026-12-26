#!/usr/bin/env python3
"""Sends one test message, the way a mail server would.

  --protocol lmtp   to the mail filter (maia-scan, port 10024); the default
  --protocol smtp   to the inbound mail server (maia-mx, port 25)

  --kind clean   an ordinary message
  --kind spam    the same with the GTUBE line, which SpamAssassin always
                 scores as spam
  --kind virus   the same with the EICAR test file attached, which every virus
                 scanner reports
  --kind 8bit-virus  the EICAR test file, and a text part sent as raw 8-bit
                 UTF-8 with a line of backslashes and accented characters
                 (the line starts with MAIA-BYTES): a message whose bytes a
                 database has to keep exactly
  --kind lzma-virus  the EICAR test file compressed into an .lzma file, which
                 ClamAV does not open by itself: it is only reported if the
                 filter unpacks the attachment first
  --kind gb18030-spam  the GTUBE line in a text written in GB18030, with the
                 subject in GB18030 too. Both hold the euro sign and U+3400, a
                 rarer ideograph that GBK lacks: they come out right only with
                 a full GB18030 decoder (Encode::HanExtra in Perl)

  --raw FILE     sends the message in FILE as it is (made by make-mail.py,
                 for instance); --kind and --subject are then not used

  --print        writes the message to standard output instead of sending it

  --xforward "ADDR=192.0.2.7 HELO=client.example"
                 tells the server first, with Postfix's XFORWARD command, which
                 client the message came from, as a mail server does that
                 hands mail on to a filter

Prints the answer as "answer: CODE text", CODE being the server's reply code
(250 when the message was accepted). Exits non-zero only if the server could
not be talked to at all; a refused message is an answer, not an error.

When nothing listens on the port, or the connection drops and then nothing
listens, the server is being started again: a maia-scan container restarts
maiad every night, at a time it picks between 02:00 and 05:00 UTC, and when
its rules change. The message is then sent once more as soon as the
port takes connections again (for up to --restart-wait seconds), and a line
saying so goes to standard error and to /tmp/send-mail-notes, which
tests/run.sh lists with its result. A server that takes the connection and
hangs up is not tried again: that is how maiad turns away a host it does not
serve.

Python standard library only.
"""
import argparse
import base64
import lzma
import smtplib
import socket
import ssl
import sys
import time
from email.message import EmailMessage
from email.parser import BytesHeaderParser
from email.utils import formatdate, make_msgid

# Both test strings are split so that this file itself does not look like spam
# or a virus to anything that scans the repository.
GTUBE = "XJS*C4JDBQADN1.NSBN3*2IDNEN*" + "GTUBE-STANDARD-ANTI-UBE-TEST-EMAIL*C.34X"
EICAR = "X5O!P%@AP[4\\PZX54(P^)7CC)7}$" + "EICAR-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*"


# Backslashes that start no valid escape in PostgreSQL's notation for bytea,
# and characters beyond ASCII, which go out as raw UTF-8.
# Words a Bayes database is taught in the test of a Bayes database for each
# account (tests/run.sh has the same list).
NEWSLETTER = ("The gardenia quarterly brochure is here: petunia trellis mulch "
              "seedling greenhouse perennial compost offers")

BYTES_LINE = "MAIA-BYTES C:\\Users\\tog let\u2019s caf\u00e9"


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--host", required=True)
    parser.add_argument("--port", type=int, default=None)
    parser.add_argument("--from", dest="sender", default="sender@example.net")
    parser.add_argument("--to", required=True)
    parser.add_argument("--kind", choices=("clean", "spam", "virus", "lzma-virus", "8bit-virus", "gb18030-spam",
                                           "newsletter", "clear-spam"), default="clean")
    parser.add_argument("--raw", metavar="FILE",
                        help="send the message in FILE as it is")
    parser.add_argument("--print", dest="print_only", action="store_true",
                        help="write the message to standard output instead of sending it")
    parser.add_argument("--subject", default="Maia filter test")
    parser.add_argument("--protocol", choices=("lmtp", "smtp"), default="lmtp")
    parser.add_argument("--starttls", action="store_true",
                        help="SMTP only: encrypt first (the certificate is not checked)")
    parser.add_argument("--pad-kb", type=int, default=0,
                        help="make the message this many kilobytes bigger")
    parser.add_argument("--retries", type=int, default=0,
                        help="try again this many times while the server answers 4xx")
    parser.add_argument("--xforward", metavar="ATTRIBUTES", default=None,
                        help="send XFORWARD with these attributes before the message")
    parser.add_argument("--restart-wait", type=int, default=180, metavar="SECONDS",
                        help="how long to wait for a server that is being started again (0: not at all)")
    args = parser.parse_args()
    # --to takes one address, or several separated by commas.
    recipients = [address.strip() for address in args.to.split(",") if address.strip()]

    message = EmailMessage()
    message["From"] = args.sender
    message["To"] = ", ".join(recipients)
    message["Subject"] = args.subject
    message["Date"] = formatdate(localtime=False)
    message["Message-ID"] = make_msgid(domain="example.net")
    body = "Hello,\n\nthis is a test message for the Maia mail filter.\n"
    if args.kind == "spam":
        body += "\n" + GTUBE + "\n"
    if args.kind == "newsletter":
        body = NEWSLETTER + "\n"
    if args.kind == "clear-spam":
        # tests/run.sh gives one filter a rule for this word, and one for the subject
        body += "\nmaiabayesclearspam\n"
    message.set_content(body)
    if args.kind == "virus":
        message.add_attachment(EICAR.encode("ascii"), maintype="application",
                               subtype="octet-stream", filename="test-file.bin")
    if args.kind == "8bit-virus":
        message.set_content("A test message whose bytes must be kept.\n"
                            + BYTES_LINE + "\n", charset="utf-8", cte="8bit")
        message.add_attachment(EICAR.encode("ascii"), maintype="application",
                               subtype="octet-stream", filename="test-file.bin")
    if args.kind == "lzma-virus":
        packed = lzma.compress(EICAR.encode("ascii"), format=lzma.FORMAT_ALONE)
        message.add_attachment(packed, maintype="application",
                               subtype="octet-stream", filename="test-file.lzma")

    if args.pad_kb:
        message.add_attachment(b"x" * (args.pad_kb * 1024), maintype="application",
                               subtype="octet-stream", filename="padding.bin")
    payload = message.as_bytes()
    if args.kind == "gb18030-spam":
        # Written out by hand: Python's email package would re-encode a GB18030
        # subject as UTF-8.
        subject = "=?GB18030?B?" + base64.b64encode(args.subject.encode("gb18030")).decode("ascii") + "?="
        text = "价格优惠 € 㐀 立即购买\n\n" + GTUBE + "\n"
        payload = ("From: " + args.sender + "\r\nTo: " + args.to + "\r\nSubject: " + subject
                   + "\r\nDate: " + formatdate(localtime=False) + "\r\nMessage-ID: " + make_msgid(domain="example.net")
                   + "\r\nMIME-Version: 1.0\r\nContent-Type: text/plain; charset=GB18030"
                   + "\r\nContent-Transfer-Encoding: base64\r\n\r\n").encode("ascii") \
            + base64.encodebytes(text.encode("gb18030")).replace(b"\n", b"\r\n")
    if args.raw:
        with open(args.raw, "rb") as handle:
            payload = handle.read()
    if args.print_only:
        sys.stdout.buffer.write(payload.replace(b"\r\n", b"\n"))
        return 0
    port = args.port or (25 if args.protocol == "smtp" else 10024)

    def attempt():
        """One delivery attempt: (reply code, reply text)."""
        client_class = smtplib.SMTP if args.protocol == "smtp" else smtplib.LMTP
        try:
            # A server may refuse in its very first line, which smtplib reports
            # while connecting.
            with client_class(args.host, port, timeout=180) as client:
                if args.starttls:
                    client.ehlo()
                    if not client.has_extn("starttls"):
                        return 0, "the server does not offer STARTTLS"
                    client.starttls(context=ssl._create_unverified_context())
                    client.ehlo()
                if args.xforward:
                    client.ehlo_or_helo_if_needed()
                    code, text = client.docmd("XFORWARD", args.xforward)
                    if code != 250:
                        return code, "XFORWARD: " + text.decode("utf-8", "replace")
                client.sendmail(args.sender, recipients, payload)
                return 250, "accepted" + (", encrypted" if args.starttls else "")
        except smtplib.SMTPRecipientsRefused as error:
            code, text = next(iter(error.recipients.values()))
        except smtplib.SMTPResponseException as error:
            code, text = error.smtp_code, error.smtp_error
        if isinstance(text, bytes):
            text = text.decode("utf-8", "replace")
        return code, " ".join(str(text).split())

    def listening():
        """Whether the port takes a connection now."""
        try:
            socket.create_connection((args.host, port), timeout=5).close()
            return True
        except OSError:
            return False

    def after_restart(error):
        """The server was not there (error): wait for it to listen again and send once more."""
        started = time.monotonic()
        while time.monotonic() - started < args.restart_wait:
            time.sleep(2)
            if listening():
                break
        else:
            raise error
        waited = round(time.monotonic() - started)
        code, text = attempt()
        subject = BytesHeaderParser().parsebytes(payload).get("Subject", "")
        note = (f"{time.strftime('%H:%M:%S', time.gmtime())} {args.host}:{port}, \"{subject}\": {error}; "
                f"it took connections again after {waited} s, and the message was sent once more: {code} {text}")
        print(f"note - {note}", file=sys.stderr)
        try:
            with open("/tmp/send-mail-notes", "a", encoding="utf-8") as notes:
                notes.write(note + "\n")
        except OSError:
            pass
        return code, text

    try:
        try:
            code, text = attempt()
        except ConnectionRefusedError as error:
            # Nothing listens: the server is being started again.
            code, text = after_restart(error)
        except (ConnectionResetError, smtplib.SMTPServerDisconnected) as error:
            # Hung up. If it still listens, that was its answer; if not, it
            # went away while it had the message.
            if listening():
                raise
            code, text = after_restart(error)
        for _ in range(args.retries):
            if not 400 <= code < 500:
                break
            time.sleep(3)
            code, text = attempt()
    except (OSError, smtplib.SMTPException) as error:
        print(f"{args.kind}: could not talk to {args.host}:{port}: {error}", file=sys.stderr)
        return 1
    print(f"answer: {code} {text}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
