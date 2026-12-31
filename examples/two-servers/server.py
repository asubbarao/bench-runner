"""Counts primes, for the example: `plain` counts again for every request, and `cache` remembers what it counted. Only Python's standard library."""

import json
import sys
from functools import lru_cache
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def primes_below(limit):
    return sum(all(n % d for d in range(2, int(n**0.5) + 1)) for n in range(2, limit))


count = lru_cache(maxsize=None)(primes_below) if sys.argv[1] == "cache" else primes_below


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    disable_nagle_algorithm = True

    def do_GET(self):
        path, _, limit = self.path.rpartition("/")
        found = path == "/primes" and limit.isdigit() and len(limit) < 5
        body = json.dumps({"below": int(limit), "primes": count(int(limit))} if found else {"detail": "Not Found"}).encode()
        self.send_response(200 if found or self.path == "/" else 404)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


ThreadingHTTPServer.request_queue_size = 128
ThreadingHTTPServer(("127.0.0.1", int(sys.argv[2])), Handler).serve_forever()
