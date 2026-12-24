"""The roads whose direction or access changes by the hour, as the list the engine keeps off (TimedRoads.swift).

The graph cells do not carry these schedules, so they ship as a list of OSM way ids beside the engine. Run on the same data as
the cells (the filtered state extracts of us_cells.py `fetch` keep every tag read here), after each new data date:

  uv run python scripts/ww/timed_roads.py data/ww20/filt/*.osm.pbf

Kinds: r reversible (`oneway=reversible`), o one-way at certain hours (`oneway:conditional` that takes a direction away),
c closed at certain hours (`vehicle:conditional`; the builder already reads `access`, `motor_vehicle` and `motorcar` rules).
"""
import argparse
import datetime
import re
import sys
from collections import Counter
from pathlib import Path

import osmium

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))

from engine.build import osm as O  # noqa: E402
from engine.build import tags as T  # noqa: E402

OUT = ROOT / "engine" / "swift" / "LowbridgeEngine" / "Sources" / "LowbridgeEngine" / "Resources" / "timed_roads.txt"
TIME = re.compile(r"\d{1,2}:\d{2}|\b(Mo|Tu|We|Th|Fr|Sa|Su|PH|SH|Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\b|sunrise|sunset|school", re.I)
DIRECTION = {"yes": 1, "true": 1, "1": 1, "-1": -1, "reverse": -1, "no": 0}


MONTHS = "jan feb mar apr may jun jul aug sep oct nov dec".split()


def ended(cond, day):
    """A dated rule (`2026 Sep 21-2026 Nov 30`, a road work) that was over before `day`."""
    years = [int(y) for y in re.findall(r"\b20\d\d\b", cond)]
    if not years or max(years) != day.year:
        return bool(years) and max(years) < day.year
    last = re.findall(r"\b(" + "|".join(MONTHS) + r")[a-z]*\.?\s*(\d{1,2}(?![:\d]))?", cond[cond.rfind(str(day.year)):], re.I)
    return bool(last) and (MONTHS.index(last[-1][0].lower()) + 1, int(last[-1][1] or 31)) < (day.month, day.day)


def timed_rules(value, day):
    """`a @ (times); b @ (times)` -> [value] of the rules that depend on the clock and are not over."""
    out = []
    for rule in T.split_rules(value):
        val, sep, cond = rule.partition("@")
        if sep and TIME.search(cond) and not ended(cond, day):
            out.append(val.strip().lower())
    return out


def kind(t, day=None):
    """Way tags -> "r", "o", "c" or None, for a way the graph keeps. `day`: the data date (default today)."""
    day = day or datetime.date.today()
    # The builder now drops `oneway=reversible`, but cells built before that still hold those roads: ask it about the rest of the tags.
    reversible = "reversible" in (t.get("oneway"), t.get("oneway:vehicle"), t.get("oneway:motor_vehicle"), t.get("oneway:motorcar"))
    base = O.classify({**t, "oneway": "no"} if reversible else t)
    if base is None:
        return None
    if reversible:
        return "r"
    direction = base[3]  # 1 as drawn, -1 against, 0 both
    for key in ("oneway:conditional", "oneway:vehicle:conditional", "oneway:motor_vehicle:conditional", "oneway:motorcar:conditional"):
        for v in timed_rules(t.get(key, ""), day):
            d = DIRECTION.get(v)
            # A rule that only opens the other way ("no" on a one-way road) or repeats the road's own direction takes nothing away.
            if v == "reversible" or (d is not None and d != 0 and d != direction):
                return "o"
    if any(v in O.NO_ACCESS for v in timed_rules(t.get("vehicle:conditional", ""), day)):
        return "c"
    return None


def scan(paths, day=None):
    found = {}
    for path in paths:
        for w in osmium.FileProcessor(str(path), osmium.osm.WAY).with_filter(osmium.filter.KeyFilter("highway")):
            k = kind({x.k: x.v for x in w.tags}, day)
            if k:
                found[w.id] = k
    return found


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("extracts", nargs="+", help=".osm.pbf (or .osm) files covering the cells' area")
    p.add_argument("--out", default=str(OUT))
    p.add_argument("--note", default="", help="data source and date, written in the header")
    p.add_argument("--date", type=datetime.date.fromisoformat, help="date of the data: dated rules that ended before it are dropped (default today)")
    a = p.parse_args(argv)
    found = scan(a.extracts, a.date)
    head = "# OSM way id, kind (r reversible, o one-way at certain hours, c closed at certain hours). Made by scripts/ww/timed_roads.py.\n"
    head += f"# {a.note}\n" if a.note else ""
    Path(a.out).write_text(head + "".join(f"{i} {found[i]}\n" for i in sorted(found)))
    print(len(found), "ways", dict(Counter(found.values())))


if __name__ == "__main__":
    main()
