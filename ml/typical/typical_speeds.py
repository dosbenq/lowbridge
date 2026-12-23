"""NAV-3: the typical-speed table the engine ships, computed from public measurements only (sources.json) and our own network (network.json).

  python3 ml/typical/typical_speeds.py            # -> ml/typical/us_typical_speeds.json, the values of IntersectionParams' defaults

Level. For each FHWA functional system and area, the measured AM and PM medians are moved to midday with the cities' day shape and averaged. The factor
of a road class is (measured time per km - our signal delay per km) / speed-limit time per km, where limit time and signals per km are the length-weighted
means of that class and area on the US graph. FHWA's speeds include the stops at signals; the engine charges those one by one, so they are taken out.
Shape. Hourly travel time relative to midday (10-14): streets from Austin and Chicago, freeways from New York, the dense boroughs and
suburban Staten Island (weight SUBURBAN). Each is raised to the power that gives the
national PM/AM ratio FHWA measured, because one city is not the country.
"""
import json
import math
import sys
from pathlib import Path

HERE = Path(__file__).parent
MPH = 1.609344
CLASSES = "motorway trunk primary secondary tertiary unclassified residential".split()
# FHWA functional systems (1 interstate, 2 other freeway, 3 other principal arterial, 4 minor arterial, 5 major collector, 6 minor collector, 7 local)
# standing for each OSM class: the usual US tagging (OSM wiki, "United States/Road classification").
# Collectors on the NHS are port and airport connectors, not ordinary streets, so systems 5 to 7 are not used: tertiary and unclassified roads take the
# factor of the class above, and residential streets keep LB-197's 1.25 (nothing public measures them).
SYSTEMS = {"motorway": {"1": .7, "2": .3}, "trunk": {"2": .5, "3": .5}, "primary": {"3": 1}, "secondary": {"4": 1}}
MIDDAY = range(10, 14)
NIGHT = (22, 23, 0, 1, 2, 3, 4, 5)
SUBURBAN = 0.7  # weight of suburban Staten Island against the dense boroughs in the freeway day shape: the mix whose own PM to AM ratio is the national
# one FHWA measured (exponent 1.00), so nothing has to be rescaled. It only moves midday and night; the peaks stay at the measured speeds.
SIGNAL_S = 12.0  # average delay per signal passed: inside the Highway Capacity Manual range of level of service B (10 to 20 s of control delay)


def gmean(v):
    return math.exp(sum(math.log(x) for x in v) / len(v))


def shape(hourly, names, day, pm_over_am, weights=None):
    """24 travel-time multipliers relative to weekday midday, smoothed over neighbouring hours, with the national PM/AM ratio; and the exponent used."""
    per = []
    for n in names:
        ref = gmean([hourly[f"{n}_weekday"][str(h)] for h in MIDDAY])
        per.append([{d: [ref / hourly[f"{n}_{d}"][str(h)] for h in range(24)] for d in ("weekday", "weekend")}][0])
    w = weights or [1 / len(per)] * len(per)
    mean = {d: [math.exp(sum(x * math.log(p[d][h]) for x, p in zip(w, per))) for h in range(24)] for d in ("weekday", "weekend")}
    a = math.log(pm_over_am) / math.log(mean["weekday"][16] / mean["weekday"][7])
    m = [x ** a for x in mean[day]]
    night = gmean([m[h] for h in NIGHT])  # few vehicles are measured then: one value for the night
    m = [night if h in NIGHT else x for h, x in enumerate(m)]
    return [round(.25 * m[h - 1] + .5 * m[h] + .25 * m[(h + 1) % 24], 3) for h in range(24)], a, mean["weekday"][7] ** a, mean["weekday"][16] ** a


def main(signal_s=None, out_path=HERE / "us_typical_speeds.json", suburban=SUBURBAN):
    src, net = json.loads((HERE / "sources.json").read_text()), json.loads((HERE / "network.json").read_text())
    f, hourly, signal_s = src["fhwa_mph"], src["hourly_mph"], signal_s or SIGNAL_S
    ratio = lambda keys: gmean([f[k]["AM"] / f[k]["PM"] for k in keys])  # noqa: E731  travel time PM / AM
    prof, am, pm = {"weekday": {}, "weekend": {}}, {}, {}
    for kind, names, keys in (("street", ["austin", "chicago"], ["3 Urban", "4 Urban"]), ("freeway", ["nyc_dense", "nyc_suburban"], ["1 Urban", "2 Urban"])):
        for day in prof:
            prof[day][kind], a, am[kind], pm[kind] = shape(hourly, names, day, ratio(keys), [1 - suburban, suburban] if kind == "freeway" else None)
        print(f"{kind}: exponent {a:.2f}, travel time vs midday AM {am[kind]:.2f}, PM {pm[kind]:.2f}")
    out = {"rural": {}, "urban": {}}
    for c, sys_ in SYSTEMS.items():
        kind = "freeway" if c in ("motorway", "trunk") else "street"
        for area in out:
            t = 0  # minutes per mile at midday
            for s, share in sys_.items():
                x = f[f"{s} {area.capitalize()}"]
                t += share / 2 * (60 / x["AM"] / (am[kind] if area == "urban" else 1) + 60 / x["PM"] / (pm[kind] if area == "urban" else 1))
            n = net[area][c]
            meas = t * 60 / MPH  # s per km
            out[area][c] = round((meas - n["signals_per_km"] * signal_s) / n["limit_s_per_km"], 2)
            print(f"{area:5} {c:10} measured {3600 / meas / MPH:5.1f} mph  limit {3600 / n['limit_s_per_km'] / MPH:5.1f} mph  signals/km {n['signals_per_km']:.2f}  factor {out[area][c]:.2f}")
    for c in ("tertiary", "unclassified"):
        out["urban"][c], out["rural"][c] = out["urban"]["secondary"], out["rural"]["secondary"]
    out["urban"].update(residential=1.25, living_street=1.25, service=1.25)
    doc = {"note": "computed by ml/typical/typical_speeds.py from sources.json and network.json; no TomTom data", "urban_junctions_per_km2": net["urban_junctions_per_km2"],
           "traffic_signals_s": signal_s, "rural_time_factor": out["rural"], "urban_time_factor": out["urban"], "day_profile": prof}
    Path(out_path).write_text(json.dumps(doc, indent=1) + "\n")


if __name__ == "__main__":
    main(*([float(sys.argv[1]), sys.argv[2]] if len(sys.argv) > 2 else []))
