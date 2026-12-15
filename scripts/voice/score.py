"""Score a model's TripRequest / TripEdit outputs against tests/voice/requests.jsonl (LB-060).

    uv run scripts/voice/score.py outputs.jsonl [--requests tests/voice/requests.jsonl]
        [--time-tol 5] [--min-field-accuracy 0.9] [--json] [--fields destination,stops,times]

`outputs.jsonl` has one object per line: {"id": "vr-001", "output": {...}}. `output` is the
model's JSON (an object, or a string holding one). Schema: docs/interfaces/trip_request.md.

Comparisons, per field, both always reported:
  exact       equal after filling defaults (omitted == null == default); strings byte for byte
              (case and punctuation count), times as strings.
  normalized  query text casefolded, accents and punctuation dropped, a leading "the" dropped,
              and any of the case's `accept_queries` alternatives accepted; times within
              --time-tol minutes; numbers within 2 percent or 0.5; lists of avoid options and
              removed stop indexes as sets. `stops` stay order-sensitive in both modes.

An edit's per-field table compares the TripEdit fields (a restated unchanged value is ignored);
its whole-case result is whether applying it to the case's context gives the expected request.

Field accuracy counts only "active" fields: those where the expected or the predicted value is
not the default, so the many empty fields of a request do not inflate it (the voice planner
gate is 90 percent of fields right). A missing, unparsable or schema-invalid output scores every
active expected field wrong; a line that is not JSON or has no id cannot be attributed to a case
and is only counted. Of a duplicated id the last line counts. Standard library only.
"""

import argparse
import json
import math
import re
import sys
import unicodedata
from collections import defaultdict
from pathlib import Path

TIMES = ("arrive_by", "depart_at")
MINUTES = ("arrive_in_min", "depart_in_min")
AVOIDS = ("tolls", "highways", "ferries")
KINDS = ("place", "category", "brand")
# Stop category ids: the ids of StopCategories.all (app/Search, LB-062, search.md v1.1).
CATEGORIES = (
    "fuel", "ev_charging", "coffee", "pharmacy", "restaurant", "fast_food", "pizza", "bakery",
    "ice_cream", "grocery", "convenience", "restroom", "bank", "hospital", "car_wash", "atm", "parking", "hotel",
)
VEHICLE_TYPES = ("car", "van", "truck", "rv")
CLEARS = ("arrive_by", "arrive_in_min", "depart_at", "depart_in_min", "fuel_range_mi", "vehicle", "origin")
MAX_STOPS = 4

REQUEST_FIELDS = (
    "destination", "origin", "stops", "arrive_by", "arrive_in_min", "depart_at",
    "depart_in_min", "day", "fuel_range_mi", "order", "avoid", "vehicle",
)
EDIT_FIELDS = (
    "destination", "origin", "remove_stops", "add_stops", "arrive_by", "arrive_in_min",
    "depart_at", "depart_in_min", "day", "fuel_range_mi", "order", "vehicle",
    "add_avoid", "remove_avoid", "clear",
)
REQUEST_DEFAULTS = {"stops": [], "day": "today", "order": "best", "avoid": []}
EDIT_DEFAULTS = {"remove_stops": [], "add_stops": [], "add_avoid": [], "remove_avoid": [], "clear": []}


# ---------------------------------------------------------------- validation

def _num(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v)


def _int(v):
    return isinstance(v, int) and not isinstance(v, bool)


def _time_ok(v):
    m = re.fullmatch(r"(\d\d):(\d\d)", v) if isinstance(v, str) else None
    return bool(m) and int(m[1]) <= 23 and int(m[2]) <= 59


def _query_ok(v):
    return isinstance(v, str) and 0 < len(v.strip()) and len(v) <= 80


def _check_place(v, at, errs):
    if not isinstance(v, dict):
        errs.append(f"{at}: not an object")
        return
    _keys(v, {"query", "kind"}, at, errs)
    if not _query_ok(v.get("query")):
        errs.append(f"{at}.query: must be a non-empty string of at most 80 characters")
    if v.get("kind") not in (None,) + KINDS:
        errs.append(f"{at}.kind: not one of {KINDS}")
    elif v.get("kind") == "category" and _query_ok(v.get("query")) and v["query"] not in CATEGORIES:
        errs.append(f"{at}.query: category must be one of {CATEGORIES}")


def _check_stop(v, at, errs):
    if not isinstance(v, dict):
        errs.append(f"{at}: not an object")
        return
    _keys(v, {"kind", "query", "where", "before", "within_mi"}, at, errs)
    if v.get("kind") not in KINDS:
        errs.append(f"{at}.kind: not one of {KINDS}")
    if not _query_ok(v.get("query")):
        errs.append(f"{at}.query: must be a non-empty string of at most 80 characters")
    elif v.get("kind") == "category" and v["query"] not in CATEGORIES:
        errs.append(f"{at}.query: category must be one of {CATEGORIES}")
    if v.get("where") not in (None, "on_the_way", "near_destination"):
        errs.append(f"{at}.where: not on_the_way or near_destination")
    if v.get("before") not in (None, "destination"):
        errs.append(f"{at}.before: not destination or null")
    w = v.get("within_mi")
    if w is not None and not (_num(w) and 0.1 <= w <= 100):
        errs.append(f"{at}.within_mi: not a number in 0.1..100")


def _check_vehicle(v, at, errs):
    if not isinstance(v, dict):
        errs.append(f"{at}: not an object")
        return
    _keys(v, {"type", "height_ft", "length_ft", "weight_lb"}, at, errs)
    if v.get("type") not in (None,) + VEHICLE_TYPES:
        errs.append(f"{at}.type: not one of {VEHICLE_TYPES}")
    for k, lo, hi in (("height_ft", 1, 20), ("length_ft", 1, 100), ("weight_lb", 100, 200000)):
        x = v.get(k)
        if x is not None and not (_num(x) and lo <= x <= hi):
            errs.append(f"{at}.{k}: not a number in {lo}..{hi}")


def _keys(obj, allowed, at, errs):
    for k in obj:
        if k not in allowed:
            errs.append(f"{at}: unknown field {k!r}" if at else f"unknown field {k!r}")


def _check_common(o, errs):
    for k in TIMES:
        if o.get(k) is not None and not _time_ok(o[k]):
            errs.append(f"{k}: not an HH:MM time")
    for k in MINUTES:
        if o.get(k) is not None and not (_int(o[k]) and 1 <= o[k] <= 1440):
            errs.append(f"{k}: not an integer in 1..1440")
    if o.get("day") not in (None, "today", "tomorrow"):
        errs.append("day: not today or tomorrow")
    f = o.get("fuel_range_mi")
    if f is not None and not (_num(f) and 1 <= f <= 1000):
        errs.append("fuel_range_mi: not a number in 1..1000")
    if o.get("order") not in (None, "best", "given"):
        errs.append("order: not best or given")
    if o.get("arrive_by") is not None and o.get("arrive_in_min") is not None:
        errs.append("arrive_by and arrive_in_min are both set")
    if o.get("depart_at") is not None and o.get("depart_in_min") is not None:
        errs.append("depart_at and depart_in_min are both set")
    for k in ("destination", "origin"):
        if o.get(k) is not None:
            _check_place(o[k], k, errs)
    if o.get("vehicle") is not None:
        _check_vehicle(o["vehicle"], "vehicle", errs)


def _check_list(o, key, errs, allowed=None, item=None):
    v = o.get(key)
    if v is None:
        return []
    if not isinstance(v, list):
        errs.append(f"{key}: not a list")
        return []
    for i, x in enumerate(v):
        if item:
            item(x, f"{key}[{i}]", errs)
        elif x not in allowed:
            errs.append(f"{key}[{i}]: {x!r} not one of {tuple(allowed)}")
    if allowed is not None and len(set(map(str, v))) != len(v):
        errs.append(f"{key}: duplicates")
    return v


def validate_request(o):
    """List of problems with a TripRequest (empty: valid)."""
    errs = []
    if not isinstance(o, dict):
        return ["not an object"]
    _keys(o, set(REQUEST_FIELDS), "", errs)
    _check_common(o, errs)
    stops = _check_list(o, "stops", errs, item=_check_stop)
    if len(stops) > MAX_STOPS:
        errs.append(f"stops: more than {MAX_STOPS}")
    _check_list(o, "avoid", errs, allowed=AVOIDS)
    return errs


def validate_edit(o, context=None):
    """List of problems with a TripEdit; with `context`, also index and clear conflicts."""
    errs = []
    if not isinstance(o, dict):
        return ["not an object"]
    _keys(o, set(EDIT_FIELDS), "", errs)
    _check_common(o, errs)
    _check_list(o, "add_stops", errs, item=_check_stop)
    _check_list(o, "add_avoid", errs, allowed=AVOIDS)
    _check_list(o, "remove_avoid", errs, allowed=AVOIDS)
    clear = _check_list(o, "clear", errs, allowed=CLEARS)
    rm = o.get("remove_stops") or []
    if not isinstance(rm, list) or not all(_int(i) and i >= 0 for i in rm) or len(set(rm)) != len(rm):
        errs.append("remove_stops: not a list of distinct non-negative integers")
    elif context is not None and any(i >= len(context.get("stops") or []) for i in rm):
        errs.append("remove_stops: index outside the previous stops")
    for k in clear:
        if isinstance(k, str) and o.get(k) is not None:
            errs.append(f"clear: {k} is also set")
    return errs


# ------------------------------------------------------------ canonical form

def _canon_place(p):
    return None if p is None else {"query": p["query"], "kind": p.get("kind") or "place"}


def _canon_stop(s):
    return {
        "kind": s["kind"], "query": s["query"], "where": s.get("where") or "on_the_way",
        "before": s.get("before"), "within_mi": s.get("within_mi"),
    }


def _canon_vehicle(v):
    if v is None:
        return None
    out = {k: v.get(k) for k in ("type", "height_ft", "length_ft", "weight_lb")}
    return out if any(x is not None for x in out.values()) else None


def canon_request(o):
    """Fill defaults: omitted, null and default values become one representation.

    `order` only means something with two or more stops; with fewer it is forced to "best".
    """
    stops = [_canon_stop(s) for s in o.get("stops") or []]
    return {
        "destination": _canon_place(o.get("destination")),
        "origin": _canon_place(o.get("origin")),
        "stops": stops,
        "arrive_by": o.get("arrive_by"), "arrive_in_min": o.get("arrive_in_min"),
        "depart_at": o.get("depart_at"), "depart_in_min": o.get("depart_in_min"),
        "day": o.get("day") or "today", "fuel_range_mi": o.get("fuel_range_mi"),
        "order": (o.get("order") or "best") if len(stops) > 1 else "best", "avoid": sorted(o.get("avoid") or []),
        "vehicle": _canon_vehicle(o.get("vehicle")),
    }


def canon_edit(o):
    return {
        "destination": _canon_place(o.get("destination")),
        "origin": _canon_place(o.get("origin")),
        "remove_stops": sorted(o.get("remove_stops") or []),
        "add_stops": [_canon_stop(s) for s in o.get("add_stops") or []],
        "arrive_by": o.get("arrive_by"), "arrive_in_min": o.get("arrive_in_min"),
        "depart_at": o.get("depart_at"), "depart_in_min": o.get("depart_in_min"),
        "day": o.get("day"), "fuel_range_mi": o.get("fuel_range_mi"), "order": o.get("order"),
        "vehicle": _canon_vehicle(o.get("vehicle")),
        "add_avoid": sorted(o.get("add_avoid") or []),
        "remove_avoid": sorted(o.get("remove_avoid") or []),
        "clear": sorted(o.get("clear") or []),
    }


def drop_noops(edit, context):
    """A TripEdit (canonical) without scalar settings that already hold in `context`.

    Guided generation fills every field, so a model may restate `order: "best"` or the old
    destination; that changes nothing and is not an error.
    """
    r = canon_request(context)
    e = dict(edit)
    for k in ("destination", "origin", "arrive_by", "arrive_in_min", "depart_at", "depart_in_min",
              "day", "fuel_range_mi", "order", "vehicle"):
        if e[k] is not None and e[k] == r[k] and k not in e["clear"]:
            e[k] = None
    return e


def apply_edit(context, edit):
    """The TripRequest that `edit` makes of `context` (rules in trip_request.md)."""
    r = canon_request(context)
    e = canon_edit(edit)
    for k in e["clear"]:
        r[k] = None
    drop = set(e["remove_stops"])
    r["stops"] = [s for i, s in enumerate(r["stops"]) if i not in drop] + e["add_stops"]
    for k in ("destination", "origin", "arrive_by", "arrive_in_min", "depart_at",
              "depart_in_min", "day", "fuel_range_mi", "order", "vehicle"):
        if e[k] is not None:
            r[k] = e[k]
    if e["arrive_in_min"] is not None:
        r["arrive_by"] = None
    if e["arrive_by"] is not None:
        r["arrive_in_min"] = None
    if e["depart_in_min"] is not None:
        r["depart_at"] = None
    if e["depart_at"] is not None:
        r["depart_in_min"] = None
    r["avoid"] = sorted((set(r["avoid"]) | set(e["add_avoid"])) - set(e["remove_avoid"]))
    return r


# --------------------------------------------------------------- comparisons

def norm_text(s):
    s = unicodedata.normalize("NFKD", s.casefold())
    s = "".join(c for c in s if not unicodedata.combining(c))
    s = re.sub(r"[^a-z0-9]+", " ", s).strip()
    return re.sub(r"^the ", "", s)


def _minutes(t):
    return int(t[:2]) * 60 + int(t[3:])


def _close(a, b):
    return math.isclose(a, b, rel_tol=0.02, abs_tol=0.5)


class Cmp:
    """Equality of canonical field values in exact or normalized mode."""

    def __init__(self, normalized, time_tol=5, accept=()):
        self.n = normalized
        self.tol = time_tol
        self.accept = {norm_text(a) for a in accept}

    def query(self, exp, got):
        if exp == got:
            return True
        if not self.n:
            return False
        g = norm_text(got)
        return g == norm_text(exp) or g in self.accept

    def number(self, exp, got):
        if exp is None or got is None:
            return exp is got
        return exp == got or (self.n and _close(exp, got))

    def time(self, exp, got):
        if exp is None or got is None:
            return exp is got
        return exp == got or (self.n and abs(_minutes(exp) - _minutes(got)) <= self.tol)

    def place(self, exp, got):
        if exp is None or got is None:
            return exp is got
        return exp["kind"] == got["kind"] and self.query(exp["query"], got["query"])

    def stop(self, exp, got):
        return (
            exp["kind"] == got["kind"] and exp["where"] == got["where"]
            and exp["before"] == got["before"] and self.query(exp["query"], got["query"])
            and self.number(exp["within_mi"], got["within_mi"])
        )

    def vehicle(self, exp, got):
        if exp is None or got is None:
            return exp is got
        return exp["type"] == got["type"] and all(
            self.number(exp[k], got[k]) for k in ("height_ft", "length_ft", "weight_lb"))

    def field(self, name, exp, got):
        if name in ("destination", "origin"):
            return self.place(exp, got)
        if name in ("stops", "add_stops"):
            return len(exp) == len(got) and all(self.stop(a, b) for a, b in zip(exp, got))
        if name in TIMES:
            return self.time(exp, got)
        if name in MINUTES or name == "fuel_range_mi":
            return self.number(exp, got)
        if name == "vehicle":
            return self.vehicle(exp, got)
        return exp == got  # day, order, avoid lists (sorted), remove_stops, clear, ...


def _default(name, defaults):
    return defaults.get(name)


def is_active(name, exp, got, defaults):
    d = _default(name, defaults)
    return exp != d or got != d


# ------------------------------------------------------------------- scoring

def load_jsonl(path, strict=True):
    """Rows of a JSONL file. A bad line is an error, or with strict=False a {"_bad_line": n} row."""
    rows = []
    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            if line.strip():
                try:
                    rows.append(json.loads(line))
                except json.JSONDecodeError as e:
                    if strict:
                        raise SystemExit(f"{path}:{n}: not JSON ({e})")
                    rows.append({"_bad_line": n})
    return rows


def parse_output(row, context):
    """(canonical output or None, reason when malformed)."""
    if not isinstance(row, dict) or "output" not in row:
        return None, "no output field"
    out = row["output"]
    if isinstance(out, str):
        try:
            out = json.loads(out)
        except json.JSONDecodeError:
            return None, "output is not JSON"
    errs = validate_edit(out, context) if context is not None else validate_request(out)
    if errs:
        return None, "invalid: " + "; ".join(errs[:3])
    return (canon_edit(out) if context is not None else canon_request(out)), None


def score(cases, outputs, time_tol=5):
    """Score `outputs` (rows of {"id", "output"}) on `cases`; returns the report dict."""
    by_id = {}
    dupes = bad_lines = 0
    for row in outputs:
        i = row.get("id") if isinstance(row, dict) else None
        if i is None:
            bad_lines += 1  # unparsable line, or no id to attribute it to
            continue
        dupes += i in by_id
        by_id[i] = row
    unknown = sorted(str(i) for i in by_id if i not in {c["id"] for c in cases})

    fields = {"request": defaultdict(lambda: defaultdict(int)), "edit": defaultdict(lambda: defaultdict(int))}
    whole = {k: defaultdict(int) for k in ("request", "edit")}
    problems = []
    for case in cases:
        is_edit = case.get("context") is not None
        kind = "edit" if is_edit else "request"
        names, defaults, canon = (
            (EDIT_FIELDS, EDIT_DEFAULTS, canon_edit) if is_edit else (REQUEST_FIELDS, REQUEST_DEFAULTS, canon_request))
        exp = canon(case["expected"])
        row = by_id.get(case["id"])
        if row is None:
            got, why = None, "missing"
        else:
            got, why = parse_output(row, case.get("context"))
        if why:
            problems.append({"id": case["id"], "problem": why})
        applied_ok = None
        if is_edit and got:
            applied = apply_edit(case["context"], got)
            want = canon_request(case["expected_result"])
            applied_ok = {
                m: all(c.field(n, want[n], applied[n]) for n in REQUEST_FIELDS)
                for m, c in (("exact", Cmp(False, time_tol)),
                             ("normalized", Cmp(True, time_tol, case.get("accept_queries", ()))))
            }
            got = drop_noops(got, case["context"])
        modes = {"exact": Cmp(False, time_tol), "normalized": Cmp(True, time_tol, case.get("accept_queries", ()))}
        whole[kind]["cases"] += 1
        whole[kind]["malformed"] += bool(why)
        all_ok = {m: not why for m in modes}
        for name in names:
            e = exp[name]
            g = got[name] if got else _default(name, defaults)
            f = fields[kind][name]
            f["cases"] += 1
            ok = {m: bool(got) and c.field(name, e, g) for m, c in modes.items()}
            for m in modes:
                f[m + "_all"] += ok[m]
                all_ok[m] = all_ok[m] and ok[m]
            if is_active(name, e, g, defaults):
                f["active"] += 1
                for m in modes:
                    f[m] += ok[m]
        for m in modes:
            # an edit is right when applying it gives the expected request, however it is phrased
            whole[kind][m] += applied_ok[m] if applied_ok else all_ok[m]

    def rate(a, b):
        return round(a / b, 4) if b else None

    report = {"cases": len(cases), "missing_or_malformed": len(problems), "problems": problems,
              "unknown_ids": unknown, "duplicate_ids": dupes, "unusable_lines": bad_lines, "request": {}, "edit": {}}
    tot = defaultdict(int)
    for kind in ("request", "edit"):
        w = whole[kind]
        report[kind] = {
            "cases": w["cases"], "malformed": w["malformed"],
            "whole_exact": rate(w["exact"], w["cases"]), "whole_normalized": rate(w["normalized"], w["cases"]),
            "fields": {
                n: {
                    "active": f["active"],
                    "exact": rate(f["exact"], f["active"]), "normalized": rate(f["normalized"], f["active"]),
                    "exact_all_cases": rate(f["exact_all"], f["cases"]),
                    "normalized_all_cases": rate(f["normalized_all"], f["cases"]),
                }
                for n, f in fields[kind].items()
            },
        }
        for f in fields[kind].values():
            for k in ("active", "exact", "normalized"):
                tot[k] += f[k]
        tot["whole_cases"] += w["cases"]
        tot["whole_exact"] += w["exact"]
        tot["whole_normalized"] += w["normalized"]
    report["overall"] = {
        "active_fields": tot["active"],
        "field_accuracy_exact": rate(tot["exact"], tot["active"]),
        "field_accuracy_normalized": rate(tot["normalized"], tot["active"]),
        "whole_exact": rate(tot["whole_exact"], tot["whole_cases"]),
        "whole_normalized": rate(tot["whole_normalized"], tot["whole_cases"]),
    }
    return report


def _pct(x):
    return "  n/a" if x is None else f"{100 * x:5.1f}"


def format_report(r):
    lines = []
    o = r["overall"]
    lines.append(f"cases {r['cases']}, missing or malformed {r['missing_or_malformed']}"
                 f", unknown ids {len(r['unknown_ids'])}, duplicate ids {r['duplicate_ids']}"
                 f", unusable lines {r['unusable_lines']}")
    lines.append(f"active-field accuracy (exact / normalized): {_pct(o['field_accuracy_exact'])} / "
                 f"{_pct(o['field_accuracy_normalized'])}  over {o['active_fields']} fields")
    lines.append(f"whole-case accuracy (exact / normalized):   {_pct(o['whole_exact'])} / {_pct(o['whole_normalized'])}")
    for kind in ("request", "edit"):
        k = r[kind]
        lines.append("")
        lines.append(f"{kind} cases: {k['cases']}  whole exact {_pct(k['whole_exact'])}  "
                     f"normalized {_pct(k['whole_normalized'])}  malformed {k['malformed']}")
        lines.append(f"  {'field':<16}{'active':>7}{'exact%':>8}{'norm%':>8}")
        for n, f in k["fields"].items():
            if f["active"]:
                lines.append(f"  {n:<16}{f['active']:>7}{_pct(f['exact']):>8}{_pct(f['normalized']):>8}")
    for p in r["problems"]:
        lines.append(f"  ! {p['id']}: {p['problem']}")
    return "\n".join(lines)


# ------------------------------------------------------- narrow mode (LB-080)

NARROW = {"destination": ("destination",), "stops": ("stops",), "times": TIMES + MINUTES}
NARROW_EDIT_KEYS = {"destination": ("destination",), "stops": ("remove_stops", "add_stops"), "times": TIMES + MINUTES}


def narrow_fields(groups):
    """Field names for a list of groups (destination, stops, times) or single time fields."""
    out = []
    for g in groups:
        if g in NARROW:
            out += [f for f in NARROW[g] if f not in out]
        elif g in TIMES + MINUTES:
            out.append(g)
        else:
            raise ValueError(f"unknown field {g!r}; use {', '.join(NARROW)} or one of {TIMES + MINUTES}")
    return tuple(out)


def _project_stop(s):
    return {k: s[k] for k in ("kind", "query", "where") if k in s} if isinstance(s, dict) else s


def project(o, is_edit):
    """Only the narrow keys of a raw output (stops lose `before` and `within_mi`)."""
    if not isinstance(o, dict):
        return o
    keys = ("destination", "remove_stops", "add_stops") + TIMES + MINUTES if is_edit else \
        ("destination", "stops") + TIMES + MINUTES
    p = {k: o[k] for k in keys if k in o}
    for k in ("stops", "add_stops"):
        if isinstance(p.get(k), list):
            p[k] = [_project_stop(s) for s in p[k]]
    return p


def _stop_key(s):
    return {"kind": s["kind"], "query": s["query"], "where": s.get("where") or "on_the_way"}


def stops_match(cmp, exp, got):
    """Multiset equality of stops on (query, kind, where); queries compared by `cmp`."""
    if len(exp) != len(got):
        return False
    left = [_stop_key(g) for g in got]
    for e in map(_stop_key, exp):
        hit = next((i for i, g in enumerate(left) if g["kind"] == e["kind"] and g["where"] == e["where"]
                    and cmp.query(e["query"], g["query"])), None)
        if hit is None:
            return False
        left.pop(hit)
    return True


def _narrow_cmp(cmp, name, exp, got):
    if name in ("stops", "add_stops"):
        return stops_match(cmp, exp, got)
    if name == "remove_stops":
        return sorted(exp) == sorted(got)
    return cmp.field(name, exp, got)


def score_narrow(cases, outputs, fields, time_tol=5):
    """Score only `fields` (from narrow_fields) of request cases; edits are a separate reference."""
    by_id = {}
    bad_lines = 0
    for row in outputs:
        i = row.get("id") if isinstance(row, dict) else None
        if i is None:
            bad_lines += 1
            continue
        by_id[i] = row
    edit_fields = tuple(dict.fromkeys(
        k for g, keys in NARROW_EDIT_KEYS.items() for k in keys
        if any(f in NARROW[g] for f in fields)))
    stat = {"request": defaultdict(lambda: defaultdict(int)), "edit": defaultdict(lambda: defaultdict(int))}
    whole = {k: defaultdict(int) for k in ("request", "edit")}
    problems, failures = [], []
    for case in cases:
        is_edit = case.get("context") is not None
        kind = "edit" if is_edit else "request"
        names = edit_fields if is_edit else fields
        defaults = EDIT_DEFAULTS if is_edit else REQUEST_DEFAULTS
        exp = (canon_edit if is_edit else canon_request)(project(case["expected"], is_edit))
        row = by_id.get(case["id"])
        got, why = None, "missing"
        if row is not None:
            if not isinstance(row, dict) or "output" not in row:
                why = "no output field"
            else:
                out = row["output"]
                if isinstance(out, str):
                    try:
                        out = json.loads(out)
                    except json.JSONDecodeError:
                        out = None
                if out is None and row.get("output") is not None:
                    why = "output is not JSON"
                elif out is None:
                    why = "no output (generation failed)"
                else:
                    p = project(out, is_edit)
                    errs = validate_edit(p, case["context"]) if is_edit else validate_request(p)
                    if errs:
                        why = "invalid: " + "; ".join(errs[:3])
                    else:
                        got, why = (canon_edit(p) if is_edit else canon_request(p)), None
                        if is_edit:
                            got = drop_noops(got, case["context"])
        w = whole[kind]
        w["cases"] += 1
        w["with_output"] += row is not None
        if why:
            w["malformed"] += 1
            problems.append({"id": case["id"], "problem": why, "edit": is_edit})
        modes = {"exact": Cmp(False, time_tol), "normalized": Cmp(True, time_tol, case.get("accept_queries", ()))}
        all_ok = {m: not why for m in modes}
        wrong = []
        for name in names:
            e = exp[name]
            g = got[name] if got else defaults.get(name)
            ok = {m: bool(got) and _narrow_cmp(c, name, e, g) for m, c in modes.items()}
            f = stat[kind][name]
            f["cases"] += 1
            for m in modes:
                f[m + "_all"] += ok[m]
                all_ok[m] = all_ok[m] and ok[m]
            if is_active(name, e, g, defaults):
                f["active"] += 1
                for m in modes:
                    f[m] += ok[m]
            if not ok["normalized"] and not why:
                wrong.append({"field": name, "expected": e, "got": g})
        for m in modes:
            w[m] += all_ok[m]
        if wrong:
            failures.append({"id": case["id"], "text": case.get("text"), "wrong": wrong})

    def rate(a, b):
        return round(a / b, 4) if b else None

    report = {"mode": "narrow", "fields": list(fields), "cases": len(cases), "problems": problems,
              "failures": failures, "unusable_lines": bad_lines}
    for kind in ("request", "edit"):
        w = whole[kind]
        tot = defaultdict(int)
        for f in stat[kind].values():
            for k in ("active", "exact", "normalized"):
                tot[k] += f[k]
        report[kind] = {
            "cases": w["cases"], "with_output": w["with_output"], "malformed": w["malformed"],
            "run": w["with_output"] > 0,
            "field_accuracy_exact": rate(tot["exact"], tot["active"]),
            "field_accuracy_normalized": rate(tot["normalized"], tot["active"]),
            "active_fields": tot["active"],
            "whole_exact": rate(w["exact"], w["cases"]), "whole_normalized": rate(w["normalized"], w["cases"]),
            "fields": {
                n: {"active": f["active"], "exact": rate(f["exact"], f["active"]),
                    "normalized": rate(f["normalized"], f["active"]),
                    "exact_all_cases": rate(f["exact_all"], f["cases"]),
                    "normalized_all_cases": rate(f["normalized_all"], f["cases"])}
                for n, f in stat[kind].items()
            },
        }
    r = report["request"]
    report["overall"] = {k: r[k] for k in ("active_fields", "field_accuracy_exact", "field_accuracy_normalized",
                                           "whole_exact", "whole_normalized")}
    return report


def format_narrow(r):
    lines = [f"narrow mode: fields {', '.join(r['fields'])}; gate = request cases, normalized active-field accuracy"]
    for kind in ("request", "edit"):
        k = r[kind]
        lines.append("")
        if kind == "edit" and not k["run"]:
            lines.append(f"edit cases: {k['cases']} not run (not in the gate)")
            continue
        label = "request cases (gate metric)" if kind == "request" else "edit cases (reference, not in the gate)"
        lines.append(f"{label}: {k['cases']}, malformed or missing {k['malformed']}")
        lines.append(f"  active-field accuracy (exact / normalized): {_pct(k['field_accuracy_exact'])} / "
                     f"{_pct(k['field_accuracy_normalized'])}  over {k['active_fields']} fields")
        lines.append(f"  whole-case accuracy (exact / normalized):   {_pct(k['whole_exact'])} / "
                     f"{_pct(k['whole_normalized'])}")
        lines.append(f"  {'field':<16}{'active':>7}{'exact%':>8}{'norm%':>8}{'all-cases norm%':>17}")
        for n, f in k["fields"].items():
            lines.append(f"  {n:<16}{f['active']:>7}{_pct(f['exact']):>8}{_pct(f['normalized']):>8}"
                         f"{_pct(f['normalized_all_cases']):>17}")
    edits_run = r["edit"]["run"]
    for p in r["problems"]:
        if edits_run or not p.get("edit"):
            lines.append(f"  ! {p['id']}: {p['problem']}")
    for f in r["failures"]:
        for w in f["wrong"]:
            lines.append(f"  x {f['id']} {w['field']}: expected {json.dumps(w['expected'])} got {json.dumps(w['got'])}")
    return "\n".join(lines)


def main(argv=None):
    here = Path(__file__).resolve().parent
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("outputs", help="JSONL of {id, output}")
    ap.add_argument("--requests", default=str(here.parent.parent / "tests" / "voice" / "requests.jsonl"))
    ap.add_argument("--time-tol", type=int, default=5, help="minutes of slack for normalized times (default 5)")
    ap.add_argument("--min-field-accuracy", type=float, help="exit 1 if exact active-field accuracy is below this (0-1)")
    ap.add_argument("--json", action="store_true", help="print the report as JSON")
    ap.add_argument("--fields", help="narrow mode (LB-080): score only these, e.g. destination,stops,times")
    a = ap.parse_args(argv)
    cases, outputs = load_jsonl(a.requests), load_jsonl(a.outputs, strict=False)
    if a.fields:
        report = score_narrow(cases, outputs, narrow_fields(a.fields.split(",")), a.time_tol)
        print(json.dumps(report, indent=2) if a.json else format_narrow(report))
        gate = a.min_field_accuracy
        return 1 if gate is not None and (report["overall"]["field_accuracy_normalized"] or 0) < gate else 0
    report = score(cases, outputs, a.time_tol)
    print(json.dumps(report, indent=2) if a.json else format_report(report))
    gate = a.min_field_accuracy
    if gate is not None and (report["overall"]["field_accuracy_exact"] or 0) < gate:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
