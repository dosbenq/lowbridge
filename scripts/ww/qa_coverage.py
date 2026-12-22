"""NAV-8: data QA per state: roads, turn restrictions, lane tags, speed tags and search places, with thin states flagged.

  uv run python scripts/ww/qa_coverage.py scan  --filt data/ww20/filt --out data/nav8/qa [--jobs 3] [--states a,b]
  python3 -I scripts/ww/qa_coverage.py table --qa data/nav8/qa --search-states data/ussearch/out-us/shards.json --out results/nav/NAV-8-coverage.md

`scan` reads the filtered extracts (the car roads and restriction relations that engine.build reads) and counts, per state, ways by
class, ways with a lanes tag, with maxspeed, and restriction relations. `table` joins those with the search build's per-state place
counts and the 2020 census population, and flags a state when a ratio is under half the median of all states.
Counts here are OSM ways and relations of the 2026-12-15 extracts, not kilometres: the filtered extracts hold no node locations here.
"""
import argparse, json, statistics, subprocess, sys
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

# 2020 census resident population, thousands (state and DC; PR 2020 census).
POP = {"alabama": 5024, "alaska": 733, "arizona": 7152, "arkansas": 3012, "california": 39538, "colorado": 5774, "connecticut": 3606, "delaware": 990,
       "district-of-columbia": 690, "florida": 21538, "georgia": 10712, "hawaii": 1455, "idaho": 1839, "illinois": 12812, "indiana": 6785, "iowa": 3190,
       "kansas": 2938, "kentucky": 4506, "louisiana": 4658, "maine": 1362, "maryland": 6177, "massachusetts": 7030, "michigan": 10077, "minnesota": 5706,
       "mississippi": 2961, "missouri": 6155, "montana": 1084, "nebraska": 1961, "nevada": 3105, "new-hampshire": 1377, "new-jersey": 9289,
       "new-mexico": 2118, "new-york": 20201, "north-carolina": 10439, "north-dakota": 779, "ohio": 11799, "oklahoma": 3959, "oregon": 4237,
       "pennsylvania": 13003, "rhode-island": 1097, "south-carolina": 5119, "south-dakota": 887, "tennessee": 6911, "texas": 29146, "utah": 3272,
       "vermont": 643, "virginia": 8631, "washington": 7705, "west-virginia": 1794, "wisconsin": 5894, "wyoming": 577, "puerto-rico": 3286,
       "us-virgin-islands": 87}
MAJOR = {"motorway", "trunk", "primary", "secondary", "motorway_link", "trunk_link", "primary_link", "secondary_link"}
GROUPS = {"motorway": "motorway", "trunk": "trunk", "primary": "primary", "secondary": "secondary", "tertiary": "tertiary", "residential": "residential"}


def scan_one(src, dst):
    import osmium
    c = Counter()
    fp = osmium.FileProcessor(str(src), osmium.osm.WAY | osmium.osm.RELATION)
    for o in fp:
        if o.is_way():
            t = o.tags
            hw = t.get("highway")
            if hw is None:
                c["ferry"] += 1
                continue
            c["ways"] += 1
            base = hw.replace("_link", "")
            c["hw_" + GROUPS.get(base, "other")] += 1
            if hw in MAJOR:
                c["major"] += 1
                if "lanes" in t:
                    c["major_lanes"] += 1
                if "maxspeed" in t:
                    c["major_maxspeed"] += 1
            if "lanes" in t:
                c["lanes"] += 1
            if "maxspeed" in t:
                c["maxspeed"] += 1
            if "turn" in t or "turn:lanes" in t:
                c["turn_tag"] += 1
        elif o.tags.get("type") == "restriction":
            c["restrictions"] += 1
        elif o.tags.get("type") == "enforcement":
            c["enforcement"] += 1
    Path(dst).write_text(json.dumps(c))


def cmd_scan(a):
    filt, out = Path(a.filt), Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    states = a.states.split(",") if a.states else sorted(p.name[:-8] for p in filt.glob("*.osm.pbf") if ".part" not in p.name)
    todo = [s for s in states if not (out / f"{s}.json").exists()]
    todo.sort(key=lambda s: -(filt / f"{s}.osm.pbf").stat().st_size)

    def one(s):
        r = subprocess.run(["nice", sys.executable, __file__, "scan-one", str(filt / f"{s}.osm.pbf"), str(out / f"{s}.json")])
        print(s, "ok" if r.returncode == 0 else "FAILED", flush=True)

    with ThreadPoolExecutor(a.jobs) as ex:
        list(ex.map(one, todo))


def cmd_table(a):
    qa = {p.stem: json.loads(p.read_text()) for p in Path(a.qa).glob("*.json")}
    sh = json.loads(Path(a.search_states).read_text())["states"] if a.search_states else {}
    rows = []
    for s, c in sorted(qa.items()):
        pop = POP.get(s)
        pl = sh.get(s, {}).get("counts", {})
        places = pl.get("places")
        rows.append({"state": s, "ways": c["ways"], "major": c.get("major", 0), "restr": c.get("restrictions", 0),
                     "restr_per_1k_ways": 1000 * c.get("restrictions", 0) / max(c["ways"], 1),
                     "lanes_share_major": c.get("major_lanes", 0) / max(c.get("major", 0), 1),
                     "maxspeed_share_major": c.get("major_maxspeed", 0) / max(c.get("major", 0), 1),
                     "ways_per_1k_people": c["ways"] / pop if pop else None, "places": places,
                     "places_per_1k_people": places / pop if (places and pop) else None,
                     "overture": pl.get("overture_places"), "addresses": (pl.get("address_points") or 0) + (pl.get("osm_addresses") or 0) if pl else None})
    land = [r for r in rows if r["state"] not in ("district-of-columbia",)]
    metrics = ("restr_per_1k_ways", "lanes_share_major", "maxspeed_share_major", "places_per_1k_people")
    med = {m: statistics.median([r[m] for r in land if r[m] is not None]) for m in metrics}
    for r in rows:
        r["flags"] = [f"{m} {r[m]:.3g} < half of median {med[m]:.3g}" for m in metrics if r[m] is not None and r[m] < 0.5 * med[m]]
    out = ["| State | Road ways | Major | Restrictions | per 1k ways | Lanes tag, major roads | Maxspeed, major | Search places | per 1k people | Flags |", "|---|--:|--:|--:|--:|--:|--:|--:|--:|---|"]
    for r in rows:
        f = lambda v, p=".0f": "" if v is None else format(v, p)
        out.append(f"| {r['state']} | {r['ways']:,} | {r['major']:,} | {r['restr']:,} | {r['restr_per_1k_ways']:.1f} | {100 * r['lanes_share_major']:.0f} % | "
                   f"{100 * r['maxspeed_share_major']:.0f} % | {f(r['places'], ',')} | {f(r['places_per_1k_people'])} | {'; '.join(r['flags'])} |")
    out.append("")
    out.append("Medians over states except DC: " + ", ".join(f"{m} {v:.3g}" for m, v in med.items()))
    Path(a.out).write_text("\n".join(out) + "\n")
    Path(a.out).with_suffix(".json").write_text(json.dumps({"median": med, "rows": rows}, indent=1))
    print(f"{len(rows)} states, {sum(1 for r in rows if r['flags'])} flagged")


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = p.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("scan"); s.add_argument("--filt", required=True); s.add_argument("--out", required=True); s.add_argument("--jobs", type=int, default=3); s.add_argument("--states")
    s = sub.add_parser("scan-one"); s.add_argument("src"); s.add_argument("dst")
    s = sub.add_parser("table"); s.add_argument("--qa", required=True); s.add_argument("--search-states"); s.add_argument("--out", required=True)
    a = p.parse_args()
    if a.cmd == "scan-one":
        scan_one(a.src, a.dst)
    elif a.cmd == "scan":
        cmd_scan(a)
    else:
        cmd_table(a)


if __name__ == "__main__":
    main()
