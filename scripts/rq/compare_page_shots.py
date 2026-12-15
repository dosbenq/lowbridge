"""Screenshots of the compare page for a few trips (LB-194). Needs the page running and Google Chrome installed.

  uv run --with playwright --with pillow scripts/rq/compare_page_shots.py results/rq/LB-194 [--url http://127.0.0.1:8194]

Drives the installed Chrome (headless, over its debugging port) with Playwright, so no browser download. Trips are the
three Durham trips in TRIPS: A and B as lat,lon.
"""
import argparse
import subprocess
import sys
import time
from pathlib import Path

from PIL import Image
from playwright.sync_api import sync_playwright

CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
TRIPS = {
    "durham-1-city": ("35.9972,-78.9392", "36.0236,-78.9137"),       # Duke West Campus to Northgate Mall
    "durham-2-suburban": ("35.9940,-78.8986", "35.9000,-78.8630"),   # downtown Durham to Research Triangle Park
    "durham-3-highway": ("35.9940,-78.8986", "35.7796,-78.6382"),    # downtown Durham to downtown Raleigh
}

ap = argparse.ArgumentParser()
ap.add_argument("out")
ap.add_argument("--url", default="http://127.0.0.1:8194")
ap.add_argument("--only", default="")
ap.add_argument("--tomtom", action="store_true", help="press TomTom on each trip (2 API calls per trip; the server must run with --tomtom)")
a = ap.parse_args()
out = Path(a.out)
out.mkdir(parents=True, exist_ok=True)
port = 9333
chrome = subprocess.Popen([CHROME, "--headless=new", f"--remote-debugging-port={port}", "--use-angle=swiftshader", "--enable-unsafe-swiftshader",
                           "--ignore-gpu-blocklist", "--user-data-dir=/tmp/lb194-chrome-profile", "--no-first-run"],
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    time.sleep(3)
    with sync_playwright() as p:
        b = p.chromium.connect_over_cdp(f"http://127.0.0.1:{port}")
        page = b.contexts[0].new_page()
        page.set_viewport_size({"width": 1200, "height": 760})
        for name, (o, d) in TRIPS.items():
            if a.only and a.only != name:
                continue
            page.goto(f"{a.url}/#o={o}&d={d}" + ("&tt=1" if a.tomtom else ""))
            page.reload()
            page.wait_for_function("window.__ready === true", timeout=120000)
            page.evaluate("new Promise(r => { const m = window.__map; if (m.loaded() && !m.isMoving()) { m.triggerRepaint(); } m.once('idle', r); })")
            f = out / f"{name}.png"
            page.screenshot(path=str(f))
            Image.open(f).convert("RGB").quantize(200, method=Image.Quantize.MEDIANCUT).save(f, optimize=True)  # keeps the PNG under 300 KB
            print("wrote", out / f"{name}.png")
        b.close()
finally:
    chrome.terminate()
