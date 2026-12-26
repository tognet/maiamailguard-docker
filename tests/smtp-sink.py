#!/usr/bin/env python3
"""A small SMTP server for the tests: accepts mail and reports what it saw.

It listens on three ports at once:

  --plain-port     no encryption, no login   (stands in for a re-injection port)
  --alt-port       the same on another port  (stands in for a second mail server)
  --starttls-port  STARTTLS, then login      (stands in for port 587)
  --ssl-port       TLS from the start, login (stands in for port 465)

Recipients whose address starts with --unknown-prefix (default "nouser") do
not exist here: they are refused with 550, as a real mail server refuses
unknown users.

On the two encrypted ports nothing is accepted before TLS is up and the client
has logged in with --user / --password. Every message received is printed as
one JSON line on standard output: the port's mode, whether TLS was in use, the
login name, the envelope and the Subject header.

Python standard library only.
"""
import argparse
import base64
import json
import socketserver
import ssl
import sys
import threading

ARGS = None
TLS_CONTEXT = None
PRINT_LOCK = threading.Lock()


class Handler(socketserver.StreamRequestHandler):
    mode = "plain"

    def reply(self, text):
        self.wfile.write(text.encode("utf-8") + b"\r\n")
        self.wfile.flush()

    def readline(self):
        line = self.rfile.readline()
        if not line:
            raise ConnectionError("client went away")
        return line.rstrip(b"\r\n").decode("utf-8", "replace")

    def start_tls(self):
        self.connection = TLS_CONTEXT.wrap_socket(self.connection, server_side=True)
        self.rfile = self.connection.makefile("rb")
        self.wfile = self.connection.makefile("wb")
        self.tls = True

    def check_login(self, user, password):
        if user == ARGS.user and password == ARGS.password:
            self.user = user
            self.reply("235 2.7.0 Authentication successful")
        else:
            self.reply("535 5.7.8 Authentication credentials invalid")

    def handle(self):
        self.tls = False
        self.user = None
        try:
            if self.mode == "ssl":
                self.start_tls()
            self.session()
        except (ConnectionError, ssl.SSLError, OSError) as error:
            print(f"# {self.mode}: connection ended: {error}", file=sys.stderr, flush=True)

    def may_send(self):
        if self.mode in ("plain", "alt"):
            return True
        if not self.tls:
            self.reply("530 5.7.0 Must issue a STARTTLS command first")
            return False
        if self.user is None:
            self.reply("530 5.7.0 Authentication required")
            return False
        return True

    def session(self):
        sender = None
        recipients = []
        self.reply("220 smtp.test ESMTP test sink")
        while True:
            line = self.readline()
            verb = line.split(" ", 1)[0].upper()
            rest = line[len(verb):].strip()

            if verb in ("EHLO", "HELO"):
                self.helo = rest
                if verb == "HELO":
                    self.reply("250 smtp.test")
                    continue
                features = ["smtp.test", "8BITMIME", "SIZE 10485760"]
                if self.mode == "starttls" and not self.tls:
                    features.append("STARTTLS")
                if self.mode not in ("plain", "alt") and self.tls:
                    features.append("AUTH PLAIN LOGIN")
                for feature in features[:-1]:
                    self.reply("250-" + feature)
                self.reply("250 " + features[-1])
            elif verb == "STARTTLS":
                if self.mode != "starttls" or self.tls:
                    self.reply("503 5.5.1 STARTTLS not available")
                    continue
                self.reply("220 2.0.0 Ready to start TLS")
                self.start_tls()
            elif verb == "AUTH":
                if self.mode in ("plain", "alt") or not self.tls:
                    self.reply("530 5.7.0 Must issue a STARTTLS command first")
                    continue
                parts = rest.split(" ", 1)
                mechanism = parts[0].upper()
                if mechanism == "PLAIN":
                    blob = parts[1] if len(parts) > 1 else None
                    if blob is None:
                        self.reply("334 ")
                        blob = self.readline()
                    fields = base64.b64decode(blob).split(b"\0")
                    self.check_login(fields[-2].decode(), fields[-1].decode())
                elif mechanism == "LOGIN":
                    self.reply("334 " + base64.b64encode(b"Username:").decode())
                    user = base64.b64decode(self.readline()).decode()
                    self.reply("334 " + base64.b64encode(b"Password:").decode())
                    password = base64.b64decode(self.readline()).decode()
                    self.check_login(user, password)
                else:
                    self.reply("504 5.5.4 Unrecognized authentication type")
            elif verb == "MAIL":
                if self.may_send():
                    sender = rest.split(":", 1)[1].strip().split(" ")[0].strip("<>")
                    recipients = []
                    self.reply("250 2.1.0 Ok")
            elif verb == "RCPT":
                if self.may_send():
                    recipient = rest.split(":", 1)[1].strip().split(" ")[0].strip("<>")
                    if recipient.lower().startswith(ARGS.unknown_prefix):
                        self.reply("550 5.1.1 User unknown")
                    else:
                        recipients.append(recipient)
                        self.reply("250 2.1.5 Ok")
            elif verb == "DATA":
                if not self.may_send():
                    continue
                self.reply("354 End data with <CR><LF>.<CR><LF>")
                lines = []
                while True:
                    data_line = self.readline()
                    if data_line == ".":
                        break
                    lines.append(data_line[1:] if data_line.startswith("..") else data_line)
                subject = ""
                for header in lines:
                    if header == "":
                        break
                    if header.lower().startswith("subject:"):
                        subject = header.split(":", 1)[1].strip()
                record = {
                    "mode": self.mode,
                    "tls": self.tls,
                    # the name the client greeted with (EHLO or HELO)
                    "helo": getattr(self, "helo", None),
                    "login": self.user,
                    "from": sender,
                    "to": recipients,
                    "subject": subject,
                    "lines": len(lines),
                    # lines of a test message whose bytes must arrive unchanged
                    "marked": [line for line in lines if line.startswith("MAIA-BYTES")],
                    # the header, as it came, folded lines and all; base64-encoded,
                    # so that a search of the record for an address or a
                    # subject does not find it in there
                    "header_b64": base64.b64encode("\n".join(lines[:lines.index("")] if "" in lines else lines)
                                                   .encode("utf-8")).decode("ascii"),
                }
                # the MIME parts, and the links in a plain-text part
                try:
                    import email, re
                    parsed = email.message_from_string("\n".join(lines))
                    record["type"] = parsed.get_content_type()
                    record["parts"] = [part.get_content_type() for part in parsed.walk() if not part.is_multipart()]
                    links = []
                    for part in parsed.walk():
                        if part.get_content_type() == "text/plain" and parsed.is_multipart():
                            text = part.get_payload(decode=True).decode(part.get_content_charset() or "utf-8", "replace")
                            links += re.findall(r"https?://\S+", text)
                    record["text_links"] = links
                    # the text of the plain-text and HTML parts, decoded, then
                    # base64-encoded, so that a search of the record for a
                    # link or a word does not find it in there
                    for kind, name in (("plain", "text_b64"), ("html", "html_b64")):
                        texts = [part.get_payload(decode=True).decode(part.get_content_charset() or "utf-8", "replace")
                                 for part in parsed.walk() if part.get_content_type() == "text/" + kind]
                        if texts:
                            record[name] = base64.b64encode("\n".join(texts)[:20000].encode("utf-8")).decode("ascii")
                except Exception as error:  # the record is still worth having
                    record["parts_error"] = str(error)
                with PRINT_LOCK:
                    print(json.dumps(record), flush=True)
                self.reply("250 2.0.0 Ok: queued")
                sender, recipients = None, []
            elif verb == "RSET":
                sender, recipients = None, []
                self.reply("250 2.0.0 Ok")
            elif verb == "NOOP":
                self.reply("250 2.0.0 Ok")
            elif verb == "QUIT":
                self.reply("221 2.0.0 Bye")
                return
            else:
                self.reply("502 5.5.2 Command not recognized")


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def main():
    global ARGS, TLS_CONTEXT
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--plain-port", type=int, default=2525)
    parser.add_argument("--starttls-port", type=int, default=2587)
    parser.add_argument("--ssl-port", type=int, default=2465)
    parser.add_argument("--alt-port", type=int, default=2526)
    parser.add_argument("--unknown-prefix", default="nouser")
    parser.add_argument("--cert", required=True)
    parser.add_argument("--key", required=True)
    parser.add_argument("--user", default="maia")
    parser.add_argument("--password", default="sink-password")
    parser.add_argument("--bind", default="0.0.0.0")
    ARGS = parser.parse_args()

    TLS_CONTEXT = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    TLS_CONTEXT.load_cert_chain(ARGS.cert, ARGS.key)

    servers = []
    for mode, port in (("plain", ARGS.plain_port), ("starttls", ARGS.starttls_port),
                       ("ssl", ARGS.ssl_port), ("alt", ARGS.alt_port)):
        handler = type("Handler_" + mode, (Handler,), {"mode": mode})
        server = Server((ARGS.bind, port), handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        servers.append(server)
    print(f"# listening: plain {ARGS.plain_port}, starttls {ARGS.starttls_port}, ssl {ARGS.ssl_port}, "
          f"alt {ARGS.alt_port}",
          file=sys.stderr, flush=True)
    threading.Event().wait()


if __name__ == "__main__":
    main()
