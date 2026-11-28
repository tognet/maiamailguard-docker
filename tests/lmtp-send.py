#!/usr/bin/env python3
"""Hands one test message to the mail filter over LMTP, as a mail server would.

  --kind clean   an ordinary message
  --kind spam    the same with the GTUBE line, which SpamAssassin always
                 scores as spam
  --kind virus   the same with the EICAR test file attached, which every virus
                 scanner reports

Prints the filter's answer. Exits non-zero only if the filter could not be
talked to at all; a refused or quarantined message is an answer, not an error.

Python standard library only.
"""
import argparse
import smtplib
import sys
from email.message import EmailMessage
from email.utils import formatdate, make_msgid

# Both test strings are split so that this file itself does not look like spam
# or a virus to anything that scans the repository.
GTUBE = "XJS*C4JDBQADN1.NSBN3*2IDNEN*" + "GTUBE-STANDARD-ANTI-UBE-TEST-EMAIL*C.34X"
EICAR = "X5O!P%@AP[4\\PZX54(P^)7CC)7}$" + "EICAR-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*"


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--host", required=True)
    parser.add_argument("--port", type=int, default=10024)
    parser.add_argument("--from", dest="sender", default="sender@example.net")
    parser.add_argument("--to", required=True)
    parser.add_argument("--kind", choices=("clean", "spam", "virus"), default="clean")
    parser.add_argument("--subject", default="Maia filter test")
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

    try:
        with smtplib.LMTP(args.host, args.port, timeout=180) as lmtp:
            try:
                refused = lmtp.sendmail(args.sender, [args.to], message.as_bytes())
                print(f"{args.kind}: accepted by the filter" + (f", refused for {refused}" if refused else ""))
            except smtplib.SMTPRecipientsRefused as error:
                print(f"{args.kind}: recipient refused: {error.recipients}")
            except smtplib.SMTPResponseException as error:
                print(f"{args.kind}: answered {error.smtp_code} {error.smtp_error!r}")
    except (OSError, smtplib.SMTPException) as error:
        print(f"{args.kind}: could not talk to the filter at {args.host}:{args.port}: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
