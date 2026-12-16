"""WW-0 (#245): summary table of the -streambench runs copied back by ww0_device_runs.sh.

    python3 app/scripts/ww0_summary.py data/ww0/device      # writes data/ww0/device/summary.md and prints it
"""
import json
import statistics
import sys
from pathlib import Path

COLS = [
    ("cold start s", lambda d: d["cold_start"]["launch_to_drawn_s"], "{:.2f}"),
    ("pan worst ms", lambda d: d["pan_raleigh_durham_z13"]["worst_stall_ms"], "{:.0f}"),
    ("pan no-tile ms", lambda d: d["pan_raleigh_durham_z13"]["no_detail_any_ms_longest"], "{:.0f}"),
    ("pan drawn +s", lambda d: d["pan_raleigh_durham_z13"]["drawn_after_gesture_s"], "{:.2f}"),
    ("pinch median ms", lambda d: d["pinch_durham_z16_z8"]["frame_ms_median"], "{:.1f}"),
    ("pinch worst ms", lambda d: d["pinch_durham_z16_z8"]["worst_stall_ms"], "{:.0f}"),
    ("pinch no-tile ms", lambda d: d["pinch_durham_z16_z8"]["no_detail_any_ms_longest"], "{:.0f}"),
    ("pinch drawn +s", lambda d: d["pinch_durham_z16_z8"]["drawn_after_gesture_s"], "{:.2f}"),
    ("MB fetched", lambda d: d["total"]["bytes"] / 1e6, "{:.1f}"),
    ("requests", lambda d: d["total"]["requests"], "{:.0f}"),
    ("redirected", lambda d: d["total"]["redirected"], "{:.0f}"),
    ("req median ms", lambda d: d["total"]["request_ms_median"], "{:.0f}"),
    ("req p95 ms", lambda d: d["total"]["request_ms_p95"], "{:.0f}"),
    ("req max ms", lambda d: d["total"]["request_ms_max"], "{:.0f}"),
]


def kind(d):
    return "local" if not d["stream"] else d["network"]


def val(f, d):
    try:
        return float(f(d))
    except (KeyError, TypeError):
        return None


def main(out: Path) -> str:
    runs = [json.loads(p.read_text()) for p in sorted(out.glob("ww0-*.json"))]
    head = "| run | source | " + " | ".join(c[0] for c in COLS) + " |"
    rule = "|" + "---|" * (len(COLS) + 2)
    rows = [head, rule]
    for d in runs:
        cells = [(fmt.format(v) if (v := val(f, d)) is not None else "–") for _, f, fmt in COLS]
        rows.append(f"| {d['label']} | {kind(d)} | " + " | ".join(cells) + " |")
    med = [head.replace("| run |", "| median of |"), rule]
    for k in ("local", "wifi", "cellular"):
        group = [d for d in runs if kind(d) == k]
        if not group:
            continue
        cells = []
        for _, f, fmt in COLS:
            vs = [v for d in group if (v := val(f, d)) is not None]
            cells.append(fmt.format(statistics.median(vs)) if vs else "–")
        med.append(f"| {len(group)} runs | {k} | " + " | ".join(cells) + " |")
    worst = [d for d in runs if d["stream"]]
    gate = []
    for d in worst:
        for g in ("pan_raleigh_durham_z13", "pinch_durham_z16_z8"):
            s = d.get(g, {})
            if s.get("stalls_over_250ms", 0) > 0:
                gate.append(f"{d['label']} {g}: {s['stalls_over_250ms']} frame/main-thread gaps over 250 ms (worst {s['worst_stall_ms']:.0f} ms)")
    text = "\n".join(["# WW-0 device runs", "", "Per run:", "", *rows, "", "Medians:", "", *med, "",
                      "Streamed runs with a stall over 250 ms: " + ("none" if not gate else ""), *[f"- {g}" for g in gate], ""])
    (out / "summary.md").write_text(text)
    return text


if __name__ == "__main__":
    print(main(Path(sys.argv[1] if len(sys.argv) > 1 else "data/ww0/device")))
