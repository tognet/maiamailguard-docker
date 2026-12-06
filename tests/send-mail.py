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

Prints the answer as "answer: CODE text", CODE being the server's reply code
(250 when the message was accepted). Exits non-zero only if the server could
not be talked to at all; a refused message is an answer, not an error.

Python standard library only.
"""
import argparse
import lzma
import smtplib
import ssl
import sys
import time
from email.message import EmailMessage
from email.utils import formatdate, make_msgid

# Both test strings are split so that this file itself does not look like spam
# or a virus to anything that scans the repository.
GTUBE = "XJS*C4JDBQADN1.NSBN3*2IDNEN*" + "GTUBE-STANDARD-ANTI-UBE-TEST-EMAIL*C.34X"
EICAR = "X5O!P%@AP[4\\PZX54(P^)7CC)7}$" + "EICAR-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*"


# Backslashes that start no valid escape in PostgreSQL's notation for bytea,
# and characters beyond ASCII, which go out as raw UTF-8.
BYTES_LINE = "MAIA-BYTES C:\\Users\\tog let\u2019s caf\u00e9"


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--host", required=True)
    parser.add_argument("--port", type=int, default=None)
    parser.add_argument("--from", dest="sender", default="sender@example.net")
    parser.add_argument("--to", required=True)
    parser.add_argument("--kind", choices=("clean", "spam", "virus", "lzma-virus", "8bit-virus"), default="clean")
    parser.add_argument("--subject", default="Maia filter test")
    parser.add_argument("--protocol", choices=("lmtp", "smtp"), default="lmtp")
    parser.add_argument("--starttls", action="store_true",
                        help="SMTP only: encrypt first (the certificate is not checked)")
    parser.add_argument("--pad-kb", type=int, default=0,
                        help="make the message this many kilobytes bigger")
    parser.add_argument("--retries", type=int, default=0,
                        help="try again this many times while the server answers 4xx")
    args = parser.parse_args()

    message = EmailMessage()
    message["From"] = args.sender
    message["To"] = args.to
    message["Subject"] = args.subject
    message["Date"] = formatdate(localtime=False)
    message["Message-ID"] = make_msgid(domain="example.net")
    body = "Hello,\n\nthis is a test message for the Maia mail filter.\n"
    if args.kind == "spam":
        body += "\n" + GTUBE + "\n"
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
                client.sendmail(args.sender, [args.to], message.as_bytes())
                return 250, "accepted" + (", encrypted" if args.starttls else "")
        except smtplib.SMTPRecipientsRefused as error:
            code, text = error.recipients[args.to]
        except smtplib.SMTPResponseException as error:
            code, text = error.smtp_code, error.smtp_error
        if isinstance(text, bytes):
            text = text.decode("utf-8", "replace")
        return code, " ".join(str(text).split())

    try:
        code, text = attempt()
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
