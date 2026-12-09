#!/usr/bin/env python3
"""Writes one test message for the regression tests (tests/regressions.sh) to
standard output, ready for send-mail.py --raw.

  --kind nested-zip      a text file in a ZIP archive, in a ZIP archive, ...
                         twenty levels deep: past maiad's $MAXLEVELS (14), so
                         it cannot be unpacked in full
  --kind zip-many-files  a ZIP archive of 1,600 small files: past maiad's
                         $MAXFILES (1,500)
  --kind many-parts      a message of 1,600 MIME parts: past $MAXFILES too
  --kind ambiguous-mime  a message with two Content-Type header fields, which
                         mail programs read in different ways
                         (CVE-2024-28054 in amavis)
  --kind ambiguous-boundary  a multipart message whose Content-Type has its
                         boundary parameter twice, with two different values
  --kind ambiguous-mime-virus  the EICAR test file as an attachment, and
                         one more part with two Content-Disposition fields

Python standard library only. Nothing here is harmful: the EICAR test file is
the string every virus scanner reports by agreement.
"""
import argparse
import io
import sys
import zipfile
from email.utils import formatdate, make_msgid

# Split, so that this file itself does not look like a virus to anything that
# scans the repository.
EICAR = "X5O!P%@AP[4\\PZX54(P^)7CC)7}$" + "EICAR-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*"

NESTING = 20
MANY = 1600


def zipped(name, data):
    """DATA as the only member NAME of a ZIP archive."""
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as archive:
        archive.writestr(name, data)
    return buffer.getvalue()


def nested_zip():
    data = b"Maia regression test: the innermost file of a deeply nested archive.\n"
    name = "innermost.txt"
    for level in range(NESTING, 0, -1):
        data = zipped(name, data)
        name = "level-%02d.zip" % level
    return data


def zip_many_files():
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as archive:
        for number in range(MANY):
            archive.writestr("file-%04d.txt" % number, "file %d\n" % number)
    return buffer.getvalue()


def base64_lines(data):
    import base64
    return base64.encodebytes(data).decode("ascii")


def headers(args, content_type_lines):
    lines = ["From: " + args.sender, "To: " + args.to, "Subject: " + args.subject,
             "Date: " + formatdate(localtime=False), "Message-ID: " + make_msgid(domain="example.net"),
             "MIME-Version: 1.0"]
    return "\n".join(lines + content_type_lines) + "\n\n"


def with_attachment(args, filename, data):
    boundary = "maia-regression-boundary"
    return (headers(args, ['Content-Type: multipart/mixed; boundary="%s"' % boundary])
            + "--%s\nContent-Type: text/plain; charset=us-ascii\n\n" % boundary
            + "A test message for the Maia mail filter, with an attachment.\n\n"
            + "--%s\nContent-Type: application/zip; name=\"%s\"\n" % (boundary, filename)
            + "Content-Disposition: attachment; filename=\"%s\"\n" % filename
            + "Content-Transfer-Encoding: base64\n\n"
            + base64_lines(data)
            + "--%s--\n" % boundary)


def many_parts(args):
    boundary = "maia-regression-boundary"
    parts = ["--%s\nContent-Type: text/plain; charset=us-ascii\n\npart %d\n" % (boundary, number)
             for number in range(MANY)]
    return (headers(args, ['Content-Type: multipart/mixed; boundary="%s"' % boundary])
            + "".join(parts) + "--%s--\n" % boundary)


def ambiguous_mime(args):
    # One reader takes the first Content-Type, and sees a plain text; another
    # takes the last, and sees a multipart message with an attachment.
    boundary = "maia-regression-boundary"
    return (headers(args, ["Content-Type: text/plain; charset=us-ascii",
                           'Content-Type: multipart/mixed; boundary="%s"' % boundary])
            + "--%s\nContent-Type: text/plain; charset=us-ascii\n\nThe visible text.\n\n" % boundary
            + "--%s\nContent-Type: application/octet-stream; name=\"test-file.bin\"\n" % boundary
            + "Content-Disposition: attachment; filename=\"test-file.bin\"\n\n"
            + "An attachment only some readers see.\n"
            + "--%s--\n" % boundary)


def ambiguous_mime_virus(args):
    # A plain multipart message with the EICAR test file as an attachment of
    # its own, and one more part whose Content-Disposition is given twice.
    boundary = "maia-regression-boundary"
    return (headers(args, ['Content-Type: multipart/mixed; boundary="%s"' % boundary])
            + "--%s\nContent-Type: text/plain; charset=us-ascii\n\nThe visible text.\n\n" % boundary
            + "--%s\nContent-Type: application/octet-stream; name=\"test-file.bin\"\n" % boundary
            + "Content-Disposition: attachment; filename=\"test-file.bin\"\n\n"
            + EICAR + "\n"
            + "--%s\nContent-Type: text/plain; charset=us-ascii\n" % boundary
            + "Content-Disposition: inline\nContent-Disposition: attachment; filename=\"other.txt\"\n\n"
            + "A part shown inline by one reader and as an attachment by another.\n"
            + "--%s--\n" % boundary)


def ambiguous_boundary(args):
    return (headers(args, ['Content-Type: multipart/mixed; boundary="maia-one"; boundary="maia-two"'])
            + "--maia-one\nContent-Type: text/plain; charset=us-ascii\n\nPart of the first reading.\n\n"
            + "--maia-two\nContent-Type: text/plain; charset=us-ascii\n\nPart of the second reading.\n\n"
            + "--maia-one--\n--maia-two--\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--kind", required=True,
                        choices=("nested-zip", "zip-many-files", "many-parts", "ambiguous-mime",
                                 "ambiguous-boundary", "ambiguous-mime-virus"))
    parser.add_argument("--from", dest="sender", default="sender@example.net")
    parser.add_argument("--to", required=True)
    parser.add_argument("--subject", default="Maia regression test")
    args = parser.parse_args()

    if args.kind == "nested-zip":
        message = with_attachment(args, "level-00.zip", nested_zip())
    elif args.kind == "zip-many-files":
        message = with_attachment(args, "many-files.zip", zip_many_files())
    elif args.kind == "many-parts":
        message = many_parts(args)
    elif args.kind == "ambiguous-mime":
        message = ambiguous_mime(args)
    elif args.kind == "ambiguous-mime-virus":
        message = ambiguous_mime_virus(args)
    else:
        message = ambiguous_boundary(args)
    sys.stdout.write(message)
    return 0


if __name__ == "__main__":
    sys.exit(main())
