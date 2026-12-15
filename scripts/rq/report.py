"""Turn a compare.py run (<prefix>.json) into the tables and outlier list of results/rq/LB-192.md.

  python scripts/rq/report.py data/lb192/run1.json results/rq/LB-192.md

Only the text between the auto markers is rewritten; the hand-written findings around it are kept.
"""
import json
import sys
from pathlib import Path

START, END = "<!-- auto:start -->", "<!-- auto:end -->"
NAMES = {"osrm": "OSRM car", "valhalla": "Valhalla"}


def fmt(s, key, pct=False):
    d = s[key]
    if not d["n"]:
        return "n/a"
    f = (lambda x: f"{100 * x:.0f}%") if pct else (lambda x: f"{x:.2f}")
    return f"{f(d['median'])} ({f(d['p10'])} to {f(d['p90'])})"


def outliers(rows, refs):
    out = []
    for r in rows:
        bad, why, lows = 0, [], []
        for ref in refs:
            tr, ov = r.get(f"{ref}_time_ratio"), r.get(f"{ref}_overlap")
            if tr is None:
                continue
            b = abs(tr - 1) > 0.2 or ov < 0.6
            bad += b
            why.append(f"{ref} {tr:.2f}x / {100 * ov:.0f}%")
            lows.append(ov < 0.6)
        if bad and bad == sum(r.get(f"{x}_time_ratio") is not None for x in refs):
            kind = "route" if all(lows) else "time" if not any(lows) else "mixed"
            out.append((r, why, kind))
    return out


def main():
    src, dst = Path(sys.argv[1]), Path(sys.argv[2])
    d = json.load(open(src))
    rows, refs, summ = d["rows"], d["refs"], d["summary"]
    L = [START, "", f"Departure instant for every router: {d['depart']}. Overlap: share of the Lowbridge route's length within {d['overlap_m']:.0f} m of the reference route.", ""]
    for mode, title in (("car", "Car trips (450)"), ("truck", "Truck trips (50): Lowbridge hgv profile vs Valhalla truck costing, and OSRM car as a reference without truck rules")):
        L += [f"### {title}", "", "Median (p10 to p90). Time ratio is Lowbridge time over reference time; below 1.00 means Lowbridge is faster.", "",
              "| Stratum | n | " + " | ".join(f"{NAMES[r]} time ratio | {NAMES[r]} dist ratio | {NAMES[r]} overlap" for r in refs) + " |",
              "|---|---|" + "---|---|---|" * len(refs)]
        for key, s in summ.items():
            st, m = key.split("/")
            if m != mode:
                continue
            L.append(f"| {st} | {s['n']} | " + " | ".join(f"{fmt(s, f'{r}_time_ratio')} | {fmt(s, f'{r}_dist_ratio')} | {fmt(s, f'{r}_overlap', True)}" for r in refs) + " |")
        L.append("")
    # pass bar: 90% of trips share >= 80% of length with a reference
    ok = [r for r in rows if any((r.get(f"{x}_overlap") or 0) >= 0.8 for x in refs)]
    L += ["### Pass-bar check (plan)", "",
          f"- Trips sharing at least 80% of length with at least one reference: {len(ok)} of {len(rows)} ({100 * len(ok) / len(rows):.1f}%); the bar is 90%.",
          f"- Median time ratio over all car trips: " + ", ".join(f"{NAMES[r]} {summ['all/car'][f'{r}_time_ratio']['median']:.3f}" for r in refs) + " (the bar compares with TomTom, a later story).", ""]
    bad = outliers(rows, refs)
    kinds = {k: sum(1 for *_, kk in bad if kk == k) for k in ("route", "mixed", "time")}
    L += [f"### Trips differing from both references by more than 20% in time or with under 60% overlap: {len(bad)}", "",
          f"A trip is listed when, against every reference, it is more than 20% off in time or shares under 60% of its length. Kind `route`: under 60% overlap with every reference "
          f"({kinds['route']}); `mixed`: under 60% with one reference ({kinds['mixed']}); `time`: the route agrees but the time is off, which is the systematic cost difference described below ({kinds['time']}).", "",
          "| Trip | Kind | Stratum | Mode | Origin | Destination | Lowbridge min / km | Per reference: time ratio / overlap |", "|---|---|---|---|---|---|---|---|"]
    for r, why, kind in sorted(bad, key=lambda x: ("route", "mixed", "time").index(x[2])):
        L.append(f"| {r['id']} | {kind} | {r['stratum']} | {r['mode']} | {r['s_lat']:.4f},{r['s_lon']:.4f} | {r['t_lat']:.4f},{r['t_lon']:.4f} | "
                 f"{r['lb_time_s'] / 60:.0f} / {r['lb_km']:.0f} | " + "; ".join(why) + " |")
    L += ["", f"Trips Lowbridge could not route: {sum(1 for r in rows if r['lb_time_s'] is None)}. Trips a reference could not route: "
          + ", ".join(f"{NAMES[x]} {sum(1 for r in rows if r['lb_time_s'] is not None and r.get(f'{x}_time_s') is None)}" for x in refs) + ".", "", END]
    auto = "\n".join(L)
    old = dst.read_text() if dst.exists() else "# LB-192 route quality\n\n" + START + END + "\n"
    if START in old:
        a, b = old.index(START), old.index(END) + len(END)
        old = old[:a] + auto + old[b:]
    else:
        old += "\n" + auto + "\n"
    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_text(old)


if __name__ == "__main__":
    main()
