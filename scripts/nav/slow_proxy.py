#!/usr/bin/env python3
"""A local proxy that lets a mobile-like share of a fast line through, for measuring cold starts (results/nav/NAV-1b.md).

  python3 -I scripts/nav/slow_proxy.py <https base url> [--port 8765] [--mbit 20] [--rtt-ms 60]

GET and range requests to http://127.0.0.1:<port>/<path> go to <base>/<path>. All responses together share `--mbit` megabits a second, and each request waits
`--rtt-ms` before its first byte. Only for this Mac: it listens on 127.0.0.1. The app reads cells through it with `-cellbase http://127.0.0.1:<port>`.
It is a rate limit, not a model of LTE: no loss, no changing signal.
"""
import argparse
import http.client
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse

p = argparse.ArgumentParser()
p.add_argument("base")
p.add_argument("--port", type=int, default=8765)
p.add_argument("--mbit", type=float, default=20)
p.add_argument("--rtt-ms", type=float, default=60)
a = p.parse_args()
base = urlparse(a.base)
rate, lock, free_at, sent, local = a.mbit * 1e6 / 8, threading.Lock(), [0.0], [0], threading.local()


def pay(n):
    """Waits until n more bytes fit in the shared rate."""
    with lock:
        now = time.monotonic()
        free_at[0] = max(free_at[0], now) + n / rate
        sent[0] += n
        wait = free_at[0] - now
    time.sleep(max(0, wait))


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        if self.path == "/_sent":
            body = str(sent[0]).encode()
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        time.sleep(a.rtt_ms / 1000)
        h = {k: v for k, v in self.headers.items() if k.lower() in ("range", "if-none-match", "if-match")}
        for attempt in (0, 1):
            c = getattr(local, "c", None) or http.client.HTTPSConnection(base.netloc, timeout=60)
            local.c = c
            try:
                c.request("GET", base.path.rstrip("/") + self.path, headers=h)
                r = c.getresponse()
                body = r.read()
                break
            except (http.client.HTTPException, OSError):
                local.c = None
                if attempt:
                    self.send_error(502)
                    return
        self.send_response(r.status)
        for k, v in r.getheaders():
            if k.lower() in ("content-type", "content-range", "accept-ranges", "etag", "cache-control", "last-modified"):
                self.send_header(k, v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            for i in range(0, len(body), 16384):
                pay(len(body[i:i + 16384]))
                self.wfile.write(body[i:i + 16384])
        except OSError:  # the app no longer wants it
            self.close_connection = True

    def log_message(self, *_):
        pass


ThreadingHTTPServer(("127.0.0.1", a.port), Handler).serve_forever()
