"""Tag value parsers: limits, speeds, lanes, access, conditionals. Pure functions."""
import math
import re

NUM = r"(\d+(?:\.\d+)?)"
NONE_WORDS = {"none", "default", "below_default", "no", "unsigned", "unknown", "legal"}
ACCESS_VALUE = {"no": 0, "private": 0, "destination": 1, "delivery": 1, "customers": 1,
                "permit": 1, "yes": 2, "designated": 2, "permissive": 2}
DAYS = {d: i for i, d in enumerate(["mo", "tu", "we", "th", "fr", "sa", "su"])}
MPH = 1.609344


def _floor(x):
    return int(math.floor(x + 1e-6))


def parse_duration(s):
    """OSM `duration` -> seconds: `HH:MM[:SS]`, ISO `PT1H30M`, or a bare number of minutes. None if unparseable or 0."""
    s = (s or "").strip().upper()
    if m := re.fullmatch(r"(\d+):(\d\d)(?::(\d\d))?", s):
        v = int(m[1]) * 3600 + int(m[2]) * 60 + int(m[3] or 0)
    elif m := re.fullmatch(r"P(?:(\d+)D)?T?(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?", s):
        v = sum(int(x or 0) * k for x, k in zip(m.groups(), (86400, 3600, 60, 1)))
    elif re.fullmatch(r"\d+(?:\.\d+)?", s):
        v = float(s) * 60
    else:
        return None
    return v or None


def parse_len(s):
    """Length/height/width tag -> whole cm rounded down; 0 for none/default; None if unparseable."""
    s = s.strip().lower()
    if s in NONE_WORDS:
        return 0
    m = re.fullmatch(NUM + r"\s*(m|meters?|metres?)?", s)
    if m:
        return min(65535, _floor(float(m[1]) * 100))
    m = re.fullmatch(NUM + r"\s*(?:'|ft|feet)\s*(?:" + NUM + r"\s*(?:\"|in|inch|inches)?)?", s)
    if m:
        return min(65535, _floor(float(m[1]) * 30.48 + float(m[2] or 0) * 2.54))
    return None


def parse_weight(s):
    """Weight tag -> units of 10 kg rounded down; default unit is tonnes; short tons for st/ton(s)."""
    s = s.strip().lower()
    if s in NONE_WORDS:
        return 0
    m = re.fullmatch(NUM + r"\s*(t|tonnes?|kg|lbs?|st|tons?)?", s)
    if not m:
        return None
    t = {"kg": 0.001, "lb": 0.00045359237, "lbs": 0.00045359237, "st": 0.90718474,
         "ton": 0.90718474, "tons": 0.90718474}.get(m[2], 1.0)
    return min(65535, _floor(float(m[1]) * t * 100))


KNOT = 1.852


def parse_speed(s, bare_mph=False, zones=None):
    """maxspeed -> km/h float, or None (missing, 'none', 'walk', signals, out of range).
    Units: km/h (default for bare numbers unless bare_mph), mph, knots; `zones` maps 'DE:urban'-style values."""
    s = (s or "").strip().lower()
    if zones and s in zones:
        return float(zones[s])
    m = re.fullmatch(NUM + r"\s*(mph|knots?|kn|km/h|kmh|kph)?", s)
    if not m:
        return None
    u = m[2] or ("mph" if bare_mph else "kmh")
    v = float(m[1]) * (MPH if u == "mph" else KNOT if u.startswith("kn") else 1.0)
    return v if 5 <= v <= 150 else None


def speed_is_mph(s, bare_mph=False):
    """True when a maxspeed value is in mph: an explicit `mph`, or a bare number where bare numbers are mph."""
    m = re.fullmatch(NUM + r"\s*(mph|knots?|kn|km/h|kmh|kph)?", (s or "").strip().lower())
    return bool(m) and (m[2] == "mph" or (m[2] is None and bare_mph))


DIRECTION = {"forward": "f", "backward": "b", "both": "all", "all": "all"}


def parse_direction(s):
    """Sign `direction` tag -> 'f' / 'b' (relative to the way), 'all', or None (untagged or a compass value)."""
    return DIRECTION.get((s or "").strip().lower())


def parse_int(s):
    m = re.match(r"\s*(\d+)", s or "")
    return min(255, int(m[1])) if m else 0


LANE_BITS = {"through": 0, "left": 1, "slight_left": 2, "sharp_left": 3, "right": 4, "slight_right": 5,
             "sharp_right": 6, "reverse": 7, "merge_to_left": 8, "merge_to_right": 9, "none": 10, "": 10}


def parse_turn_lanes(s):
    """'left|through;right' -> tuple of u16 masks, left to right."""
    out = []
    for lane in s.strip().lower().split("|"):
        mask = 0
        for v in lane.split(";"):
            b = LANE_BITS.get(v.strip())
            mask |= (1 << b) if b is not None else (1 << 15)
        out.append(mask)
    return tuple(out)


def split_lanes(t):
    """Per-direction lane counts of a two-way way -> (forward, backward); 0 = unknown. Rule (docs/interfaces/graph.md, `lanes`):
    1. `lanes:forward` / `lanes:backward` are used as tagged.
    2. One tagged, `lanes` known: the other is lanes - tagged - lanes:both_ways (unknown if that is below 1).
    3. Neither tagged, `lanes` known: take away `lanes:both_ways` (the shared centre turn lane, which counts in `lanes`),
       then an even rest splits evenly (OSM wiki convention).
    4. An odd rest uses the `turn:lanes:forward/backward` entry counts as evidence: a direction whose count is
       1..rest-1 takes it, the other direction gets the remainder (both given: they must add up to rest).
    5. An odd rest with no evidence stays unknown: either 2+3 or 3+2 is a coin toss, and a wrong count is worse for lane guidance than none."""
    n = lambda k: parse_int(t.get(k)) if t.get(k) else 0
    total, f, b, bw = n("lanes"), n("lanes:forward"), n("lanes:backward"), n("lanes:both_ways")
    if f and b:
        return f, b
    if f or b:
        rest = total - bw - (f or b)
        other = rest if total and rest >= 1 else 0
        return (f, other) if f else (other, b)
    rest = total - bw
    if rest < 2:
        return 0, 0
    if rest % 2 == 0:
        return rest // 2, rest // 2
    cf, cb = (len(parse_turn_lanes(t[k])) if t.get(k) else 0 for k in ("turn:lanes:forward", "turn:lanes:backward"))
    ok = lambda c: 1 <= c < rest
    if ok(cf) and ok(cb) and cf + cb == rest:
        return cf, cb
    if ok(cf):
        return cf, rest - cf
    if ok(cb):
        return rest - cb, cb
    return 0, 0


# ---- conditionals -------------------------------------------------------------------------
def split_rules(s):
    """Split 'a @ (x); b @ (y)' on ';' outside parentheses."""
    out, depth, cur = [], 0, ""
    for ch in s:
        depth += (ch == "(") - (ch == ")")
        if ch == ";" and depth == 0:
            out.append(cur)
            cur = ""
        else:
            cur += ch
    return [r.strip() for r in out + [cur] if r.strip()]


def _days(tok):
    days = set()
    for part in tok.split(","):
        a, _, b = part.partition("-")
        if a not in DAYS or (b and b not in DAYS):
            return None
        i, j = DAYS[a], DAYS[b or a]
        days.update(range(i, j + 1) if j >= i else list(range(i, 7)) + list(range(0, j + 1)))
    return days


def parse_time_window(s):
    """'Mo-Fr 07:00-09:00,16:00-18:00' -> 672-bit int mask (quarter hours, outward rounding), or None."""
    s = s.strip().lower()
    if s == "24/7":
        return (1 << 672) - 1
    days, spans = set(range(7)), [(0, 96)]
    toks = s.split()
    if not toks or len(toks) > 2:
        return None
    for tok in toks:
        if re.fullmatch(r"\d{1,2}:\d{2}-\d{1,2}:\d{2}(,\d{1,2}:\d{2}-\d{1,2}:\d{2})*", tok):
            spans = []
            for part in tok.split(","):
                (h1, m1), (h2, m2) = [map(int, p.split(":")) for p in part.split("-")]
                if h1 > 24 or h2 > 24 or m1 > 59 or m2 > 59:
                    return None
                spans.append(((h1 * 60 + m1) // 15, -(-(h2 * 60 + m2) // 15)))
        else:
            d = _days(tok)
            if d is None:
                return None
            days = d
    mask = 0
    for day in days:
        for a, b in spans:
            if b <= a:  # overnight (or equal): runs into the next day
                segs = [(day, a, 96), ((day + 1) % 7, 0, b)]
            else:
                segs = [(day, a, b)]
            for dd, qa, qb in segs:
                mask |= ((1 << (qb - qa)) - 1) << (dd * 96 + qa)
    return mask


VEHICLE = {"weight": 1, "maxweight": 1, "length": 2, "maxlength": 2, "width": 3, "maxwidth": 3,
           "height": 4, "maxheight": 4, "axles": 5}


def parse_condition(cond):
    """-> (vehicle_cond, threshold, mask|None, parse_flag). parse_flag 1 if any part was not understood."""
    vc, thr, mask, bad = 0, 0, None, 0
    # "07:30-08:30, 14:30-15:30" lists times; "; PH off; SH off" exempts holidays, ignored (the rule then applies on
    # holidays too: the cautious reading). Common in school-zone maxspeed:conditional.
    cond = re.sub(r",\s+", ",", re.sub(r";\s*[ps]h\s+off\b", "", cond.strip(), flags=re.I))
    if cond.startswith("(") and cond.endswith(")"):
        cond = cond[1:-1]
    for part in re.split(r"\s+and\s+", cond, flags=re.I):
        part = part.strip().strip("()")
        m = re.fullmatch(r"(\w+)\s*(>=?)\s*(.+)", part)
        if m and m[1].lower() in VEHICLE and not vc:
            k = VEHICLE[m[1].lower()]
            v = parse_weight(m[3]) if k == 1 else parse_int(m[3]) if k == 5 else parse_len(m[3])
            if v and k == 5 and m[2] == ">=":
                v -= 1  # the file stores `axles > N`; `axles >= 4` is `> 3`
            if v:
                vc, thr = k, v
                continue
        w = parse_time_window(part) if mask is None else None
        if w is None:
            bad = 1
        else:
            mask = w
    if bad:
        mask = None  # treated as always applying
    return vc, thr, mask, bad
