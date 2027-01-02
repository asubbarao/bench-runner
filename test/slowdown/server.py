"""Does a fixed amount of work for every request: `server.py 20 PORT` is a server that is 20% slower than `server.py 0 PORT`. Only Python's standard library."""

import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

rounds = round(100000 / (1 - int(sys.argv[1]) / 100))


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    disable_nagle_algorithm = True

    def do_GET(self):
        total = 0
        for n in range(rounds):
            total += n
        self.send_response(200)
        self.send_header("Content-Length", "4")
        self.end_headers()
        self.wfile.write(b"done")

    def log_message(self, *args):
        pass


ThreadingHTTPServer(("127.0.0.1", int(sys.argv[2])), Handler).serve_forever()
