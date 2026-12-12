#!/usr/bin/env python3
"""A stand-in for rspamd, for the tests of maiad asking rspamd about each
message as well as SpamAssassin ($rspamd_url), and of process-quarantine.pl
teaching it what users confirmed ($rspamd_controller_url; tests/regressions.sh).

It answers POST /checkv2 as rspamd's scan worker does, and POST /learnspam and
/learnham as its controller does, with JSON of the same shape, on both ports
(--port, 11333, and --controller-port, 11334). The answer is chosen by the
message's own Subject, so that a test decides it with the message it sends:

  score=N      a score of N in place of 1.5, with the action rspamd's default
               thresholds give it: reject from 15, add header from 6,
               greylist from 4, no action below
  status=N     HTTP status N, and no answer
  garbage      status 200, and text that is not JSON
  no-score     status 200, and a JSON object without a score
  sleep=N      waits N seconds before it answers
  already      (learning) status 208: learned already, as rspamd answers for
               a message it learned as that before

Every request is printed as one JSON line on standard output: the port and
path, what the request said about the SMTP session (IP, Helo, Hostname, From,
each Rcpt, Queue-Id), the Password it gave, and of the message its size, its
Subject and the names of its header fields.

Python standard library only.
"""
import argparse
import email
import json
import re
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def action_for(score):
    """The action of rspamd's default thresholds for a score."""
    if score >= 15:
        return "reject"
    if score >= 6:
        return "add header"
    if score >= 4:
        return "greylist"
    return "no action"


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format, *args):  # noqa: A002 (the base class's name)
        pass

    def reply(self, status, body, content_type="application/json"):
        data = body.encode("utf-8")
        try:
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(data)
        except OSError:
            pass  # the client stopped waiting
        self.close_connection = True

    def do_POST(self):  # noqa: N802 (the base class's name)
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length)
        message = email.message_from_bytes(body)
        subject = str(message.get("Subject", ""))
        record = {
            "port": self.server.server_address[1],
            "path": self.path,
            "password": self.headers.get("Password"),
            "ip": self.headers.get("IP"),
            "helo": self.headers.get("Helo"),
            "hostname": self.headers.get("Hostname"),
            "from": self.headers.get("From"),
            "rcpt": self.headers.get_all("Rcpt") or [],
            "queue_id": self.headers.get("Queue-Id"),
            "user_agent": self.headers.get("User-Agent"),
            "size": len(body),
            "subject": subject,
            "header_names": [name for name, _ in message.items()],
        }
        print(json.dumps(record), flush=True)

        if self.path not in ("/checkv2", "/learnspam", "/learnham"):
            self.reply(404, '{"error":"unknown command"}')
            return
        wait = re.search(r"\bsleep=(\d+)", subject)
        if wait:
            time.sleep(int(wait.group(1)))
        status = re.search(r"\bstatus=(\d{3})\b", subject)
        if status:
            self.reply(int(status.group(1)), '{"error":"the stand-in was asked for this status"}')
            return
        if self.path != "/checkv2":
            if re.search(r"\balready\b", subject):
                self.reply(208, json.dumps({"error": "<%s> has been already learned as %s, ignore it"
                                            % (str(message.get("Message-ID", "")).strip("<>"),
                                               self.path[len("/learn"):])}))
            else:
                self.reply(200, '{"success":true}')
            return
        if re.search(r"\bgarbage\b", subject):
            self.reply(200, "this is not JSON\n", "text/plain")
            return
        wanted = re.search(r"\bscore=(-?\d+(?:\.\d+)?)", subject)
        score = float(wanted.group(1)) if wanted else 1.5
        answer = {
            "is_skipped": False,
            "score": score,
            "required_score": 15.0,
            "action": action_for(score),
            "thresholds": {"reject": 15.0, "add header": 6.0, "greylist": 4.0},
            "symbols": {
                "STAND_IN_SCORE": {
                    "name": "STAND_IN_SCORE", "score": score + 0.1, "metric_score": score + 0.1,
                    "description": "What the test asked for", "options": [subject],
                },
                "MIME_GOOD": {
                    "name": "MIME_GOOD", "score": -0.1, "metric_score": -0.1,
                    "description": "Known content-type", "options": ["text/plain"],
                },
            },
            "message-id": str(message.get("Message-ID", "undef")).strip("<>"),
            "time_real": 0.001,
        }
        if re.search(r"\bno-score\b", subject):
            del answer["score"]
        self.reply(200, json.dumps(answer))


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--bind", default="0.0.0.0")
    parser.add_argument("--port", type=int, default=11333)
    parser.add_argument("--controller-port", type=int, default=11334)
    args = parser.parse_args()
    servers = []
    for port in (args.port, args.controller_port):
        server = ThreadingHTTPServer((args.bind, port), Handler)
        server.daemon_threads = True
        servers.append(server)
    print(f"# listening: {args.bind} {args.port} {args.controller_port}", flush=True)
    threading.Thread(target=servers[1].serve_forever, daemon=True).start()
    try:
        servers[0].serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
