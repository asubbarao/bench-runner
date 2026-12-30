"""Two small web servers from Python's standard library, for the example: `threads` answers each connection in its own thread, `one` answers one at a time."""

import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    disable_nagle_algorithm = True

    def do_GET(self):
        path, _, number = self.path.rpartition("/")
        found = path == "/square" and number.isdigit()
        body = json.dumps({"number": int(number), "square": int(number) ** 2} if found else {"detail": "Not Found"}).encode()
        self.send_response(200 if found or self.path == "/" else 404)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        if sys.argv[1] == "one":
            self.send_header("Connection", "close")  # or its first client would keep it for itself
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


kind = {"threads": ThreadingHTTPServer, "one": HTTPServer}[sys.argv[1]]
kind.request_queue_size = 128
kind(("127.0.0.1", int(sys.argv[2])), Handler).serve_forever()
