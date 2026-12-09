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

Messages that carry the test marker (MARKER below; tests/run.sh gives clamd a
signature for it) where only a scanner that is handed the right file sees it:

  --kind attachment --attach FILE  FILE as an attachment, base64-encoded
                         (--filename names it)
  --kind joined-zip      two ZIP archives joined into one file: the marker is
                         stored in the first, which ZIP readers that start at
                         the end of the file do not see
  --kind tar-escape      a tar archive whose members are named ../../.. and
                         /tmp/..., to step out of the directory it is unpacked
                         in; one holds the marker
  --kind cpio-escape     the same as a cpio archive (SVR4 "newc" format)
  --kind tnef            a TNEF attachment (winmail.dat) of two attachments:
                         one in the usual AttachData attribute, and one whose
                         data, with the marker, is only in its Attachment
                         attribute
  --kind parts-marker    a message of 300 MIME parts, the last of them holding
                         the marker, base64-encoded: a scanner that is given
                         the file names in batches finds it in the last
  --kind scanner-error   an attachment holding MAIA-TEST-ERROR, which the
                         stand-in scanners of tests/regression-filter cannot
                         scan
  --kind scanner-hang    an attachment holding MAIA-TEST-HANG, for which the
                         stand-in command-line scanner never answers
  --kind plain-attachment  a text attachment, the same every time
  --kind utf8-subject    a subject in UTF-8 as it is, not encoded as RFC 2047
                         asks (as much mail is sent), and the GTUBE line, so
                         that the message is kept in the quarantine
  --kind clean           a short plain message
  --kind gtube           the same with the GTUBE line
  --kind script          a Python script as an attachment, starting with #!
  --kind cab             a Microsoft Cabinet archive as an attachment
  --kind marker-file     no message: the text of a file with the marker in it,
                         forty times over, to be packed by another program
  --kind preamble        a multipart message with the marker in its preamble,
                         the text before the first part, which a MIME parser
                         keeps out of every part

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
GTUBE = "XJS*C4JDBQADN1.NSBN3*2IDNEN*" + "GTUBE-STANDARD-ANTI-UBE-TEST-EMAIL*C.34X"

# The test marker: tests/run.sh gives clamd a signature for this text, which
# it reports as Maia-Test-Marker. Written out only where it is to be found.
MARKER = "MAIA-REGRESSION-" + "MARKER-5f1c9e07d2a4"
MARKER_FILE = ("A file for the Maia regression tests. The line below is what the test\n"
               "signature looks for.\n" + MARKER + "\n")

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


def zip_stored(members):
    """A ZIP archive with MEMBERS {name: text} stored uncompressed."""
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", zipfile.ZIP_STORED) as archive:
        for name, text in members.items():
            archive.writestr(name, text)
    return buffer.getvalue()


def joined_zip():
    return (zip_stored({"marker.txt": MARKER_FILE})
            + zip_stored({"harmless.txt": "Nothing to see in this one.\n"}))


ESCAPING_NAMES = ("../../../../../../../../tmp/maia-escape-relative.txt",
                  "/tmp/maia-escape-absolute.txt")


def tar_escape():
    import tarfile
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w", format=tarfile.USTAR_FORMAT) as archive:
        for number, name in enumerate(ESCAPING_NAMES):
            data = (MARKER_FILE if number == 0 else "A second file.\n").encode("ascii")
            info = tarfile.TarInfo(name)
            info.size = len(data)
            info.mode = 0o644
            archive.addfile(info, io.BytesIO(data))
    return buffer.getvalue()


def cpio_escape():
    def entry(number, name, data, mode=0o100644):
        name_bytes = name.encode("ascii") + b"\0"
        fields = (number, mode, 0, 0, 1, 0, len(data), 0, 0, 0, 0, len(name_bytes), 0)
        header = b"070701" + b"".join(b"%08X" % value for value in fields)
        out = header + name_bytes
        out += b"\0" * (-len(out) % 4)
        out += data
        out += b"\0" * (-len(out) % 4)
        return out
    archive = b""
    for number, name in enumerate(ESCAPING_NAMES, start=1):
        data = (MARKER_FILE if number == 1 else "A second file.\n").encode("ascii")
        archive += entry(number, name, data)
    archive += entry(0, "TRAILER!!!", b"", mode=0)
    return archive + b"\0" * (-len(archive) % 512)


def tnef():
    import struct

    def attribute(level, attribute_id, data):
        return (struct.pack("<BII", level, attribute_id, len(data)) + data
                + struct.pack("<H", sum(data) % 65536))
    renddata = b"\0" * 14
    attach_renddata, attach_data, attachment = 0x00069002, 0x0006800F, 0x00069005
    stream = struct.pack("<IH", 0x223E9F78, 0x0001)
    # the first attachment, in the usual attribute
    stream += attribute(2, attach_renddata, renddata)
    stream += attribute(2, attach_data, b"An ordinary attachment.\n")
    # the second, only in the Attachment attribute
    stream += attribute(2, attach_renddata, renddata)
    stream += attribute(2, attachment, MARKER_FILE.encode("ascii"))
    return stream


def preamble(args):
    boundary = "maia-regression-boundary"
    return (headers(args, ['Content-Type: multipart/mixed; boundary="%s"' % boundary])
            + "This text comes before the first part.\n" + MARKER + "\n\n"
            + "--%s\nContent-Type: text/plain; charset=us-ascii\n\nThe only part.\n\n" % boundary
            + "--%s--\n" % boundary)


def base64_lines(data):
    import base64
    return base64.encodebytes(data).decode("ascii")


def headers(args, content_type_lines):
    lines = ["From: " + args.sender, "To: " + args.to, "Subject: " + args.subject,
             "Date: " + formatdate(localtime=False), "Message-ID: " + make_msgid(domain="example.net"),
             "MIME-Version: 1.0"]
    return "\n".join(lines + content_type_lines) + "\n\n"


def with_attachment(args, filename, data, content_type="application/octet-stream"):
    boundary = "maia-regression-boundary"
    if isinstance(data, str):
        data = data.encode("ascii")
    return (headers(args, ['Content-Type: multipart/mixed; boundary="%s"' % boundary])
            + "--%s\nContent-Type: text/plain; charset=us-ascii\n\n" % boundary
            + "A test message for the Maia mail filter, with an attachment.\n\n"
            + "--%s\nContent-Type: %s; name=\"%s\"\n" % (boundary, content_type, filename)
            + "Content-Disposition: attachment; filename=\"%s\"\n" % filename
            + "Content-Transfer-Encoding: base64\n\n"
            + base64_lines(data)
            + "--%s--\n" % boundary)


def cab(name, data):
    """A Microsoft Cabinet archive of one file, stored uncompressed."""
    import struct
    name_bytes = name.encode("ascii") + b"\0"
    cffile = struct.pack("<IIHHHH", len(data), 0, 0, 0x5921, 0x6000, 0x20) + name_bytes
    files_at = 36 + 8
    data_at = files_at + len(cffile)
    cfdata = struct.pack("<IHH", 0, len(data), len(data)) + data
    header = struct.pack("<4sIIIIIBBHHHHH", b"MSCF", 0, data_at + len(cfdata), 0, files_at, 0, 3, 1, 1, 1, 0, 0, 0)
    folder = struct.pack("<IHH", data_at, 1, 0)
    return header + folder + cffile + cfdata


def parts_marker(args):
    boundary = "maia-regression-boundary"
    parts = ["--%s\nContent-Type: text/plain; charset=us-ascii\n\npart %d\n" % (boundary, number)
             for number in range(299)]
    parts.append("--%s\nContent-Type: text/plain; charset=us-ascii\nContent-Transfer-Encoding: base64\n\n%s"
                 % (boundary, base64_lines(MARKER_FILE.encode("ascii"))))
    return (headers(args, ['Content-Type: multipart/mixed; boundary="%s"' % boundary])
            + "".join(parts) + "--%s--\n" % boundary)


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
                                 "ambiguous-boundary", "ambiguous-mime-virus", "attachment", "joined-zip",
                                 "tar-escape", "cpio-escape", "tnef", "preamble", "marker-file", "parts-marker",
                                 "scanner-error", "scanner-hang", "plain-attachment", "utf8-subject", "script", "cab", "clean", "gtube"))
    parser.add_argument("--attach", metavar="FILE", help="--kind attachment: the file to attach")
    parser.add_argument("--filename", help="--kind attachment: the name it is attached under")
    parser.add_argument("--from", dest="sender", default="sender@example.net")
    parser.add_argument("--to", required=True)
    parser.add_argument("--subject", default="Maia regression test")
    args = parser.parse_args()

    if args.kind == "nested-zip":
        message = with_attachment(args, "level-00.zip", nested_zip(), "application/zip")
    elif args.kind == "attachment":
        with open(args.attach, "rb") as handle:
            message = with_attachment(args, args.filename or args.attach.rsplit("/", 1)[-1], handle.read())
    elif args.kind == "joined-zip":
        message = with_attachment(args, "joined.zip", joined_zip(), "application/zip")
    elif args.kind == "tar-escape":
        message = with_attachment(args, "escape.tar", tar_escape(), "application/x-tar")
    elif args.kind == "cpio-escape":
        message = with_attachment(args, "escape.cpio", cpio_escape(), "application/x-cpio")
    elif args.kind == "tnef":
        message = with_attachment(args, "winmail.dat", tnef(), "application/ms-tnef")
    elif args.kind == "preamble":
        message = preamble(args)
    elif args.kind == "parts-marker":
        message = parts_marker(args)
    elif args.kind == "scanner-error":
        message = with_attachment(args, "error.txt", "This file cannot be scanned: MAIA-TEST-ERROR\n", "text/plain")
    elif args.kind == "scanner-hang":
        message = with_attachment(args, "hang.txt", "The scanner never answers: MAIA-TEST-HANG\n", "text/plain")
    elif args.kind == "plain-attachment":
        message = with_attachment(args, "notes.txt", "An ordinary text attachment.\n", "text/plain")
    elif args.kind == "utf8-subject":
        message = headers(args, ["Content-Type: text/plain; charset=utf-8", "Content-Transfer-Encoding: 8bit"]) \
            + "A message whose subject is UTF-8 as it is.\n\n" + GTUBE + "\n"
    elif args.kind in ("clean", "gtube"):
        message = headers(args, ["Content-Type: text/plain; charset=us-ascii"]) \
            + "A test message for the Maia mail filter.\n" + ("\n" + GTUBE + "\n" if args.kind == "gtube" else "")
    elif args.kind == "script":
        message = with_attachment(args, "tool.py", "#!/usr/bin/env python3\nprint('Hello from a script')\n",
                                  "text/x-python")
    elif args.kind == "cab":
        message = with_attachment(args, "files.cab", cab("readme.txt", b"A file in a cabinet.\n"),
                                  "application/vnd.ms-cab-compressed")
    elif args.kind == "marker-file":
        # Repeated, so that a packer compresses it and the marker cannot be
        # read from the archive itself.
        message = MARKER_FILE * 40
    elif args.kind == "zip-many-files":
        message = with_attachment(args, "many-files.zip", zip_many_files(), "application/zip")
    elif args.kind == "many-parts":
        message = many_parts(args)
    elif args.kind == "ambiguous-mime":
        message = ambiguous_mime(args)
    elif args.kind == "ambiguous-mime-virus":
        message = ambiguous_mime_virus(args)
    else:
        message = ambiguous_boundary(args)
    sys.stdout.buffer.write(message.encode("utf-8"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
