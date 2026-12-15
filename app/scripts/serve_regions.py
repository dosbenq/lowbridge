#!/usr/bin/env python3
"""Development server for region manifests: python's http.server on 127.0.0.1 plus HTTP Range (resume) and --rate.

  app/scripts/serve_regions.py data/lb055/serve [--port 8000] [--rate MB_PER_S]

The simulator reaches it at http://localhost:8000/manifest.json. Bound to loopback only. Not for production.
"""
import argparse, os, re, time
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer


class Handler(SimpleHTTPRequestHandler):
    rate = 0.0  # MB/s, 0 = unlimited

    def do_GET(self):
        path = self.translate_path(self.path)
        m = re.match(r"bytes=(\d+)-(\d*)$", self.headers.get("Range", ""))
        if not (m and os.path.isfile(path)):
            return super().do_GET()
        size = os.path.getsize(path)
        start = int(m[1]); end = min(int(m[2]) if m[2] else size - 1, size - 1)
        if start >= size:
            self.send_error(416); return
        print(f"range {self.path} bytes {start}-{end}/{size}", flush=True)  # a resumed download shows here
        self.send_response(206)
        self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.send_header("Content-Length", str(end - start + 1))
        self.send_header("Accept-Ranges", "bytes")
        self.end_headers()
        self.copy(path, start, end - start + 1)

    def end_headers(self):
        self.send_header("Accept-Ranges", "bytes")
        super().end_headers()

    def copy(self, path, start, n):
        chunk = 256 * 1024
        with open(path, "rb") as f:
            f.seek(start)
            try:
                while n > 0:
                    data = f.read(min(chunk, n)); n -= len(data)
                    self.wfile.write(data)
                    if self.rate: time.sleep(len(data) / (self.rate * 1e6))
            except (BrokenPipeError, ConnectionResetError):
                pass

    def copyfile(self, source, outputfile):  # full GET, throttled
        try:
            while data := source.read(256 * 1024):
                outputfile.write(data)
                if self.rate: time.sleep(len(data) / (self.rate * 1e6))
        except (BrokenPipeError, ConnectionResetError):
            pass


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("dir"); ap.add_argument("--port", type=int, default=8000); ap.add_argument("--rate", type=float, default=0)
    a = ap.parse_args()
    Handler.rate = a.rate
    print(f"serving {a.dir} on http://127.0.0.1:{a.port}/", flush=True)
    ThreadingHTTPServer(("127.0.0.1", a.port), partial(Handler, directory=a.dir)).serve_forever()
