"""LB-002: count OSM highway ways carrying restriction / conditional tags.

Usage:
  uv run python -I scripts/stage0/lb-002/count_tags.py NAME=PATH [NAME=PATH ...]
Prints one JSON document to stdout.
"""
import datetime
import json
import os
import re
import sys

import osmium

SIZE_KEYS = ["maxheight", "maxweight", "maxwidth", "maxlength"]
HGV_KEYS = ["hgv", "hgv:conditional", "maxweight:hgv", "maxaxleload"]
METRIC = re.compile(r"\s*\d+(\.\d+)?\s*(m|meters?|metres?)?\s*")
IMPERIAL = re.compile(r"\s*\d+(\.\d+)?\s*('|ft|feet|feet)\s*(\d+(\.\d+)?\s*(\"|in|inch(es)?)?)?\s*|\s*\d+\s*\"\s*")


def classify(v):
    if METRIC.fullmatch(v):
        return "metric_number"
    if IMPERIAL.fullmatch(v):
        return "imperial_number"
    if re.search(r"\d", v):
        return "other_with_digit"
    return "keyword"


class Counter(osmium.SimpleHandler):
    def __init__(self):
        super().__init__()
        self.total_highway = 0
        self.key_ways = {k: 0 for k in SIZE_KEYS + HGV_KEYS}
        self.ways_any_conditional = 0
        self.cond_key_ways = {}
        self.maxheight_values = {}

    def way(self, w):
        tags = {t.k: t.v for t in w.tags}
        if "highway" not in tags:
            return
        self.total_highway += 1
        for k in SIZE_KEYS + HGV_KEYS:
            if k in tags:
                self.key_ways[k] += 1
        if "maxheight" in tags:
            v = tags["maxheight"]
            self.maxheight_values[v] = self.maxheight_values.get(v, 0) + 1
        cond = [k for k in tags if k.endswith(":conditional")]
        if cond:
            self.ways_any_conditional += 1
            for k in cond:
                self.cond_key_ways[k] = self.cond_key_ways.get(k, 0) + 1


def run(name, path):
    h = Counter()
    h.apply_file(path)
    t = h.total_highway

    def share(n):
        return round(100.0 * n / t, 4) if t else None

    top5 = sorted(h.cond_key_ways.items(), key=lambda kv: (-kv[1], kv[0]))[:5]
    buckets = {"metric_number": 0, "imperial_number": 0, "other_with_digit": 0, "keyword": 0}
    distinct = {"metric_number": 0, "imperial_number": 0, "other_with_digit": 0, "keyword": 0}
    for v, n in h.maxheight_values.items():
        c = classify(v)
        buckets[c] += n
        distinct[c] += 1
    non_numeric_values = {v: n for v, n in h.maxheight_values.items() if classify(v) != "metric_number"}
    return {
        "region": name,
        "file": path,
        "file_bytes": os.path.getsize(path),
        "total_highway_ways": t,
        "tags": {
            k: {"ways": h.key_ways[k], "share_pct": share(h.key_ways[k])}
            for k in SIZE_KEYS + HGV_KEYS
        },
        "conditional": {
            "ways_with_any_conditional_key": h.ways_any_conditional,
            "share_pct": share(h.ways_any_conditional),
            "distinct_conditional_keys": len(h.cond_key_ways),
            "top5_keys": [{"key": k, "ways": n, "share_pct": share(n)} for k, n in top5],
        },
        "maxheight_classification": {
            "ways_by_class": buckets,
            "distinct_values_by_class": distinct,
        },
        "maxheight_non_numeric_distinct_values": len(non_numeric_values),
        "maxheight_non_numeric_values": dict(
            sorted(non_numeric_values.items(), key=lambda kv: (-kv[1], kv[0]))
        ),
    }


def main():
    regions = []
    for arg in sys.argv[1:]:
        name, _, path = arg.partition("=")
        regions.append(run(name, path))
    out = {
        "script": "scripts/stage0/lb-002/count_tags.py",
        "generated_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "notes": {
            "share_pct": "ways with tag / total highway ways in same region * 100",
            "hgv_keys": "hgv:conditional is also counted under conditional; "
            "maxweight:hgv and maxaxleload reported separately",
            "conditional": "ways having at least one key ending in ':conditional'",
            "metric_number": "digits with optional decimal and optional m/meters",
            "imperial_number": "feet/inches forms such as 12'4\", 13 ft, 13 ft 6 in",
            "other_with_digit": "contains a digit but matches neither form, e.g. 3,5",
            "keyword": "no digit, e.g. default, none, below_default",
        },
        "regions": regions,
    }
    json.dump(out, sys.stdout, indent=2, ensure_ascii=False)
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
