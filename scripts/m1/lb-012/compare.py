"""Compare `bench --full` runs without and with a vehicle: route time and travel time impact.
usage: python -I compare.py base.csv veh.csv"""
import csv, statistics as st, sys
b, v = (list(csv.DictReader(open(p))) for p in sys.argv[1:3])
ok = [(x, y) for x, y in zip(b, v) if x["status"] == y["status"] == "ok"]
dur = [(int(y["duration_ms"]) - int(x["duration_ms"])) / 1000 for x, y in ok]
det = [(x, y) for (x, y), d in zip(ok, dur) if d > 0.5]
t = lambda rows, k: st.median(int(r["compute_ns"]) for r in rows) / 1e6
print(f"trips ok {len(ok)}/{len(b)}; with warning {sum(int(y['warnings']) > 0 for _, y in ok)}; slower by >0.5 s {len(det)}")
print(f"route time median: base {t(b, 0):.1f} ms, vehicle {t(v, 0):.1f} ms; detoured trips {t([y for _, y in det], 0):.1f} ms")
print(f"travel time change: median all {st.median(dur):.1f} s, mean {st.mean(dur):.1f} s, median detoured {st.median(d for d in dur if d > 0.5):.1f} s, max {max(dur):.1f} s")
print(f"relative change of detoured trips: median {st.median(int(y['duration_ms']) / int(x['duration_ms']) - 1 for x, y in det) * 100:.2f}%")
