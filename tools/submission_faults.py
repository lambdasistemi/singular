"""Forward a provider's requests and break one submission.

The recovery drill of a vault run needs to lose one submission: the wallet
library sends such a run itself, past the drill's holds. This forwarder sits
at the provider's address, counts every submission it is handed, and either
drops one (it never reaches the node) or loses its answer (the node takes it).
Every other request passes unchanged. It never reads a key: what it sees is
what the node would see.

usage: submission_faults.py UPSTREAM PORTFILE LOG (drop|lose|none) NUMBER

UPSTREAM is the provider's base address. The forwarder writes its own port to
PORTFILE and one line per submission to LOG:
{"number": N, "sha256": "...", "fate": "forwarded" | "dropped" | "answer-lost"}
"""

import hashlib
import http.server
import json
import sys
import threading
import urllib.error
import urllib.parse
import urllib.request

HOP_BY_HOP = {"connection", "content-length", "host", "transfer-encoding"}


def main() -> None:
    if len(sys.argv) != 6 or sys.argv[4] not in ("drop", "lose", "none"):
        sys.exit(__doc__)
    upstream, port_file, log_file, fault, number = sys.argv[1:]
    broken = int(number)
    origin = urllib.parse.urlsplit(upstream)
    lock = threading.Lock()
    seen = [0]

    class Forwarder(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def do_GET(self) -> None:
            self.forward()

        def do_POST(self) -> None:
            self.forward()

        def forward(self) -> None:
            length = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(length) if length else None
            fate = self.fate_of(body) if self.path.endswith("/submittx") else None
            if fate == "dropped":
                self.close_connection = True
                return
            request = urllib.request.Request(
                f"{origin.scheme}://{origin.netloc}{self.path}",
                data=body,
                method=self.command,
                headers={
                    name: value
                    for name, value in self.headers.items()
                    if name.lower() not in HOP_BY_HOP
                },
            )
            try:
                with urllib.request.urlopen(request, timeout=120) as answer:
                    status, headers, content = (
                        answer.status,
                        answer.headers,
                        answer.read(),
                    )
            except urllib.error.HTTPError as refused:
                status, headers, content = refused.code, refused.headers, refused.read()
            if fate == "answer-lost":
                self.close_connection = True
                return
            self.send_response(status)
            for name, value in headers.items():
                if name.lower() not in HOP_BY_HOP:
                    self.send_header(name, value)
            self.send_header("Content-Length", str(len(content)))
            self.end_headers()
            self.wfile.write(content)

        def fate_of(self, body: bytes | None) -> str:
            with lock:
                seen[0] += 1
                fate = "forwarded"
                if seen[0] == broken and fault != "none":
                    fate = "dropped" if fault == "drop" else "answer-lost"
                line = {
                    "number": seen[0],
                    "sha256": hashlib.sha256(body or b"").hexdigest(),
                    "fate": fate,
                }
                with open(log_file, "a", encoding="utf-8") as log:
                    log.write(json.dumps(line) + "\n")
            return fate

        def log_message(self, format: str, *args: object) -> None:
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Forwarder)
    with open(port_file, "w", encoding="utf-8") as out:
        out.write(f"{server.server_address[1]}\n")
    server.serve_forever()


if __name__ == "__main__":
    main()
