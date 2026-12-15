"""Summarise `lowbridge-route compare` CSVs: route change rate and ETA change, learned vs speed-limit costs."""
import csv, glob, statistics as st, sys

for f in sorted(glob.glob(sys.argv[1] + "/compare_*.csv")):
    r = list(csv.DictReader(open(f)))
    n = len(r)
    num = lambda k: [float(x[k]) for x in r]
    b, l, bl = num("base_eta_s"), num("learned_eta_s"), num("base_route_learned_eta_s")
    changed = [x for x in r if x["changed"] == "1"]
    d = [(l[i] - b[i]) / b[i] * 100 for i in range(n)]
    gain = [(bl[i] - l[i]) / bl[i] * 100 for i in range(n)]
    print(f"{r[0]['band']}: n={n} changed={len(changed)} ({len(changed) / n:.1%})")
    print(f"  eta change learned vs speed limit: median {st.median(d):+.1f}% ({st.median(l[i] - b[i] for i in range(n)):+.0f} s), "
          f"p10 {sorted(d)[n // 10]:+.1f}% p90 {sorted(d)[9 * n // 10]:+.1f}%; median eta {st.median(b):.0f} -> {st.median(l):.0f} s")
    print(f"  learned eta of new route vs of speed-limit route: median {st.median(gain):.2f}% mean {st.mean(gain):.2f}% max {max(gain):.1f}% faster")
    if changed:
        print(f"  changed routes: median shared length {st.median(float(x['shared_frac']) for x in changed):.2f}, "
              f"median distance change {st.median((float(x['learned_km']) / float(x['base_km']) - 1) * 100 for x in changed):+.1f}%")
    sh = [float(x["shared_frac"]) for x in r]
    print(f"  material change (< 90% of the new route's length shared with the old): {sum(v < 0.9 for v in sh)} ({sum(v < 0.9 for v in sh) / n:.1%})")
    for lo, hi in [(0, 100), (100, 250), (250, 1e9)]:
        s = [x for x in r if lo <= float(x["base_km"]) < hi]
        if s:
            print(f"  base route {lo}-{hi if hi < 1e9 else 'inf'} km: n={len(s)}, changed {sum(x['changed'] == '1' for x in s) / len(s):.0%}")
