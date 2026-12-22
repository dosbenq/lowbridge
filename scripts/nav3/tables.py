"""NAV-3: the before / after tables of results/nav/NAV-3.md from two saved yardstick aggregates.

  python3 scripts/nav3/tables.py data/nav3/yard/us_heldout/before.json data/nav3/yard/us_heldout/after.json
"""
import json
import sys

b, a = (json.load(open(p))["groups"] for p in sys.argv[1:3])
print("| Group | n | ratio before | ratio after | median error before | after | within 10% before | after | within 20% after | same roads before | after |")
print("|---|---|---|---|---|---|---|---|---|---|---|")
for k in a:
    if k in b:
        x, y = b[k], a[k]
        r = lambda g: f"{g['p10_p50_p90'][1]:.2f} ({g['p10_p50_p90'][0]:.2f} to {g['p10_p50_p90'][2]:.2f})"  # noqa: E731
        print(f"| {k.replace('midday / ', '')} | {y['n']}{'' if y['n'] == x['n'] else ' / ' + str(x['n'])} | {r(x)} | {r(y)} | {x['median_abs_err']:.1%} | {y['median_abs_err']:.1%} "
              f"| {x['within10']:.0%} | {y['within10']:.0%} | {y['within20']:.0%} | {x['same_road_80']:.0%} | {y['same_road_80']:.0%} |")
