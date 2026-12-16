"""Overnight app soak in the iOS Simulator (never a physical device): loops simulated drives (LB-092 launch args) over a list of
NC routes, relaunching the app per route, sampling its memory and counting reroutes, crashes and exits.

  python3 scripts/night/soak.py --udid <SIM UDID> --hours 6 --out data/night/soak [--routes scripts/night/soak_routes.json]

Per launch: `simctl launch --stdout/--stderr` into <out>/logs/, RSS (ps) and physical footprint (`footprint`) every 30 s of the app's
process, a screenshot at the end, new Lowbridge crash reports in ~/Library/Logs/DiagnosticReports. The summary (summary.md,
samples.csv, launches.csv) is rewritten after every launch, so a killed run still leaves results. The app must be installed and the
region data copied (app/scripts/sim_data.sh); the script only terminates/launches app.lowbridge.Lowbridge on the one UDID.
"""
from __future__ import annotations

import argparse
import csv
import glob
import json
import os
import re
import subprocess
import time
from pathlib import Path

BUNDLE = "app.lowbridge.Lowbridge"
REPORTS = Path.home() / "Library/Logs/DiagnosticReports"


def sh(*a, timeout=60):
    try:
        return subprocess.run(a, capture_output=True, text=True, timeout=timeout).stdout
    except Exception:
        return ""


def app_pid(udid):
    for line in sh("ps", "-axo", "pid=,rss=,command=").splitlines():
        p = line.split(None, 2)
        if len(p) == 3 and p[2].startswith("/") and f"CoreSimulator/Devices/{udid}/" in p[2].split(" ")[0] and p[2].split(" ")[0].endswith("Lowbridge.app/Lowbridge"):
            return int(p[0]), int(p[1])
    return None, None


def footprint_mb(pid):
    out = sh("footprint", str(pid), timeout=30)
    m = re.search(r"Footprint:\s*([\d.]+)\s*([KMG])B", out) or re.search(r"phys_footprint:\s*([\d.]+)\s*([KMG])B", out)
    if not m:
        return None
    return float(m.group(1)) * {"K": 1 / 1024, "M": 1, "G": 1024}[m.group(2)]


def crash_reports(since):
    return sorted(p for p in glob.glob(str(REPORTS / "Lowbridge*")) if os.path.getmtime(p) >= since)


def write_summary(out, hours, udid, launches, samples, t0):
    with open(out / "launches.csv", "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=["n", "start", "route_id", "stratum", "miss", "dwell_s", "died_at_s", "reroutes", "reroute_ms", "crash_reports", "stdout_lines", "rss_start_mb", "rss_end_mb", "rss_max_mb", "fp_max_mb"])
        w.writeheader(); w.writerows(launches)
    with open(out / "samples.csv", "w", newline="") as f:
        w = csv.writer(f); w.writerow(["t_s", "launch", "route_id", "pid", "rss_mb", "footprint_mb"]); w.writerows(samples)
    crashes = [x for l in launches for x in l["crash_reports"].split(";") if x]
    died = [l for l in launches if l["died_at_s"] != ""]
    rr = [l["reroutes"] for l in launches]
    miss_l = [l for l in launches if l["miss"]]
    rss = [s[4] for s in samples if s[4] is not None]
    fp = [s[5] for s in samples if s[5] is not None]
    # memory trend: per-launch end RSS over time (a leak shows as a rising line across relaunches only if state persists; within a
    # launch it shows as rss_end >> rss_start on the long routes)
    growth = [(l["n"], l["route_id"], round(l["rss_end_mb"] - l["rss_start_mb"], 1)) for l in launches if l["rss_end_mb"] and l["rss_start_mb"]]
    top = sorted(growth, key=lambda g: -g[2])[:5]
    lines = ["# App soak (iOS Simulator, simulated drives)", "",
             f"Simulator {udid}; started {time.strftime('%F %T', time.localtime(t0))}, target {hours} h; elapsed {(time.time() - t0) / 3600:.2f} h.",
             f"Launches: {len(launches)} over {len(set(l['route_id'] for l in launches))} routes ({len(miss_l)} with -simMiss).",
             f"Crashes: {len(crashes)} Lowbridge crash report(s); {len(died)} launch(es) where the app process was gone before the dwell ended.",
             f"Reroutes (REROUTE lines in app stdout): {sum(rr)} total; on -simMiss launches {sum(l['reroutes'] for l in miss_l)} over {len(miss_l)} launches; "
             f"on launches without a miss {sum(l['reroutes'] for l in launches if not l['miss'])} (these are unexpected reroutes).",
             f"Memory: RSS median {sorted(rss)[len(rss) // 2] if rss else '-'} MB, max {max(rss) if rss else '-'} MB; "
             f"footprint max {max(fp) if fp else '-'} MB ({len(fp)} footprint samples, {len(rss)} RSS samples).",
             f"Largest RSS growth within one launch: {top}", ""]
    if crashes:
        lines += ["## Crash reports", ""] + [f"- {c}" for c in crashes] + [""]
    if died:
        lines += ["## Launches that ended early", ""] + [f"- launch {l['n']} route {l['route_id']} gone after {l['died_at_s']} s" for l in died] + [""]
    lines += ["## Per launch", "", "| n | route | stratum | miss | dwell s | reroutes | RSS start/end/max MB | footprint max MB | crash |", "|---|---|---|---|---|---|---|---|---|"]
    for l in launches:
        lines.append(f"| {l['n']} | {l['route_id']} | {l['stratum']} | {l['miss'] or '-'} | {l['dwell_s']} | {l['reroutes']} | {l['rss_start_mb']}/{l['rss_end_mb']}/{l['rss_max_mb']} | {l['fp_max_mb']} | {'yes' if l['crash_reports'] else '-'} |")
    (out / "summary.md").write_text("\n".join(lines) + "\n")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--udid", required=True)
    ap.add_argument("--hours", type=float, default=6)
    ap.add_argument("--out", required=True)
    ap.add_argument("--routes", default=str(Path(__file__).with_name("soak_routes.json")))
    ap.add_argument("--speed", type=int, default=8)
    ap.add_argument("--max-dwell", type=int, default=900)
    a = ap.parse_args()
    if a.udid.upper().startswith("2C2F45A0"):
        raise SystemExit("refusing: that is the user's iPhone 18 Pro simulator")
    out = Path(a.out); (out / "logs").mkdir(parents=True, exist_ok=True)
    routes = json.load(open(a.routes))["routes"]
    t0 = time.time(); deadline = t0 + a.hours * 3600
    launches, samples, n = [], [], 0
    while time.time() < deadline:
        r = routes[n % len(routes)]; n += 1
        # est_s is the typical-speed time; at 8x it takes est/8 wall seconds, plus engine/route startup (up to ~60 s) and a margin
        dwell = int(min(a.max_dwell, r["est_s"] / a.speed + 90))
        sh("xcrun", "simctl", "terminate", a.udid, BUNDLE)
        stamp = time.time()
        stdout = out / "logs" / f"{n:03d}-{r['id']}.out"
        args = ["xcrun", "simctl", "launch", f"--stdout={stdout}", f"--stderr={stdout.with_suffix('.err')}", "--terminate-running-process",
                a.udid, BUNDLE, "-route", r["route"], "-simDrive", "1", "-simSpeed", str(a.speed), "-voiceMuted", "YES"]
        if r["miss"]:
            args += ["-simMiss", str(r["miss"])]
        sh(*args)
        rec = {"n": n, "start": time.strftime("%F %T"), "route_id": r["id"], "stratum": r["stratum"], "miss": r["miss"] or "", "dwell_s": dwell,
               "died_at_s": "", "reroutes": 0, "reroute_ms": "", "crash_reports": "", "stdout_lines": 0,
               "rss_start_mb": None, "rss_end_mb": None, "rss_max_mb": None, "fp_max_mb": None}
        rss_l, fp_l = [], []
        while time.time() - stamp < dwell and time.time() < deadline + 600:
            time.sleep(30)
            pid, rss = app_pid(a.udid)
            if pid is None:
                if time.time() - stamp > 45 and rec["died_at_s"] == "":
                    rec["died_at_s"] = int(time.time() - stamp)
                    break
                continue
            fp = footprint_mb(pid)
            rss_mb = round(rss / 1024, 1)
            rss_l.append(rss_mb); fp_l += [fp] if fp else []
            samples.append([int(time.time() - t0), n, r["id"], pid, rss_mb, round(fp, 1) if fp else None])
        if rss_l:
            rec.update(rss_start_mb=rss_l[0], rss_end_mb=rss_l[-1], rss_max_mb=max(rss_l), fp_max_mb=round(max(fp_l), 1) if fp_l else None)
        sh("xcrun", "simctl", "io", a.udid, "screenshot", "--type=jpeg", str(out / "logs" / f"{n:03d}-{r['id']}.jpg"))
        txt = stdout.read_text(errors="replace") if stdout.exists() else ""
        rr = re.findall(r"REROUTE reroute (\d+) ms", txt)
        rec["reroutes"] = len(rr); rec["reroute_ms"] = ";".join(rr); rec["stdout_lines"] = txt.count("\n")
        rec["crash_reports"] = ";".join(crash_reports(stamp))
        launches.append(rec)
        write_summary(out, a.hours, a.udid, launches, samples, t0)
    sh("xcrun", "simctl", "terminate", a.udid, BUNDLE)
    write_summary(out, a.hours, a.udid, launches, samples, t0)
    (out / "DONE").write_text(time.strftime("%F %T") + "\n")


if __name__ == "__main__":
    main()
