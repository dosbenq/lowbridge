"""The search quality evaluation outside North Carolina, in the format of make_eval.py, scored by score_eval.py over the packed US set.

    uv run python -I scripts/searchq/make_us_eval.py SPOT_CASES.jsonl OUT.jsonl [nohand]

SPOT_CASES is the output of scripts/ww/us_search_cases.py for seven cities (100 businesses each; the user stands 2 to 12 km away):
street addresses and names of open businesses from Overture places. The address cases test coverage, because the address points come from other
sources; the name cases mostly say "can be found", because the places in the index come from the same release. This script adds:

  far_*      the same targets typed with city and state by a user in another part of the country
  typo, typing   the name with one wrong letter, or half typed, near the user
  city*, zip, category_city, landmark   cities, ZIPs and sights whose positions are written below by hand, not read from any of our data

Deterministic. The seven cities of the first draw (Austin, Columbus, Seattle, Brooklyn, Fresno, Denver, Tampa) are the development set: bugs they
showed were fixed. The clean number is a second draw from other cities, named before it was run (results/nav/NAV-4.md). "nohand" as a third
argument leaves out the cities, ZIPs and sights, which do not change between draws.
"""
import json
import random
import re
import sys

SEATTLE, DURHAM = [47.6062, -122.3321], [35.994, -78.8986]
CITIES = """Austin,TX,30.267,-97.743|Chicago,IL,41.878,-87.630|Houston,TX,29.760,-95.370|Phoenix,AZ,33.448,-112.074|Philadelphia,PA,39.953,-75.165
Boston,MA,42.360,-71.058|Miami,FL,25.762,-80.192|Denver,CO,39.739,-104.990|Atlanta,GA,33.749,-84.388|Nashville,TN,36.163,-86.781|Detroit,MI,42.331,-83.046
Minneapolis,MN,44.978,-93.265|New Orleans,LA,29.951,-90.072|Las Vegas,NV,36.170,-115.140|San Diego,CA,32.716,-117.161|Salt Lake City,UT,40.761,-111.891
St. Louis,MO,38.627,-90.199|Kansas City,MO,39.100,-94.578|Pittsburgh,PA,40.441,-79.996|Cleveland,OH,41.499,-81.694|Tucson,AZ,32.222,-110.975
Albuquerque,NM,35.084,-106.650|Omaha,NE,41.257,-95.935|Boise,ID,43.615,-116.202|Honolulu,HI,21.307,-157.858|Anchorage,AK,61.218,-149.900
Burlington,VT,44.476,-73.212|Savannah,GA,32.081,-81.091|El Paso,TX,31.762,-106.485|Fargo,ND,46.877,-96.790|Billings,MT,45.783,-108.501
Little Rock,AR,34.746,-92.290|Des Moines,IA,41.587,-93.625|Louisville,KY,38.253,-85.759|Charleston,SC,32.776,-79.931|Flagstaff,AZ,35.198,-111.651
Santa Fe,NM,35.687,-105.938|Fort Worth,TX,32.755,-97.331|Spokane,WA,47.659,-117.426|Buffalo,NY,42.886,-78.878""".replace("\n", "|").split("|")
ZIPS = """10001,40.751,-73.997|60601,41.886,-87.622|94103,37.773,-122.411|78701,30.271,-97.742|33139,25.783,-80.133|98101,47.611,-122.334|80202,39.752,-104.999
02116,42.350,-71.077|20001,38.910,-77.018|30303,33.753,-84.390|85004,33.451,-112.070|70112,29.957,-90.077|97201,45.508,-122.690|37203,36.150,-86.790
19103,39.953,-75.174|55401,44.985,-93.270|84101,40.756,-111.900|89109,36.126,-115.168|63101,38.631,-90.193|48226,42.332,-83.049""".replace("\n", "|").split("|")
LANDMARKS = """Space Needle,47.6205,-122.3493|Pike Place Market,47.6097,-122.3422|Lumen Field,47.5952,-122.3316|Empire State Building,40.7484,-73.9857
Grand Central Terminal,40.7527,-73.9772|Madison Square Garden,40.7505,-73.9934|Times Square,40.7580,-73.9855|Wrigley Field,41.9484,-87.6553|Willis Tower,41.8789,-87.6359
Navy Pier,41.8917,-87.6043|Fenway Park,42.3467,-71.0972|Alcatraz Island,37.8267,-122.4230|Oracle Park,37.7786,-122.3893|Golden Gate Bridge,37.8199,-122.4783
Disneyland,33.8121,-117.9190|Dodger Stadium,34.0739,-118.2400|Griffith Observatory,34.1184,-118.3004|Lincoln Memorial,38.8893,-77.0502|Union Station,38.8973,-77.0063
Texas State Capitol,30.2747,-97.7404|The Alamo,29.4260,-98.4861|Coors Field,39.7559,-104.9942|Bellagio,36.1126,-115.1767|Gateway Arch,38.6247,-90.1848
Liberty Bell,39.9496,-75.1503|Reading Terminal Market,39.9533,-75.1594|Georgia Aquarium,33.7634,-84.3951|Ryman Auditorium,36.1612,-86.7785|Mall of America,44.8549,-93.2422
Hoover Dam,36.0161,-114.7377|Powell's City of Books,45.5231,-122.6812|Logan International Airport,42.3656,-71.0096|Kennedy Space Center Visitor Complex,28.5237,-80.6819""".replace("\n", "|").split("|")
CATEGORIES = [("coffee", "coffee"), ("gas", "fuel"), ("pharmacy", "pharmacy"), ("pizza", "pizza"), ("hotels", "hotel")]


def typo(text, r):
    words = sorted(re.finditer(r"[A-Za-z]{5,}", text), key=lambda m: -len(m.group()))
    if not words:
        return None
    m = words[0]
    w, i = m.group(), r.randrange(1, len(m.group()) - 1)
    w = r.choice([w[:i] + w[i + 1] + w[i] + w[i + 2:], w[:i] + w[i + 1:], w[:i] + w[i] + w[i:]])
    return text[:m.start()] + w + text[m.end():] if w != m.group() else None


def main(spot, out, extra=""):
    cases = [json.loads(line) for line in open(spot)]
    rng = random.Random(20261222)
    seen = {}
    for c in list(cases):
        label, kind = c["cls"].split(":")
        c["cls"] = kind
        if kind.startswith("name"):
            c["truth"]["any_branch"] = True    # "Starbucks": the one drawn is not the only right answer
        city, state = label.rsplit("-", 1)[0].replace("-", " ").title(), label[-2:].upper()    # "austin-tx"
        n = seen[(label, kind)] = seen.get((label, kind), 0) + 1

        def add(cls, q, focus):
            if q:
                cases.append({"id": f"{c['id']}:{cls}", "cls": cls, "q": q, "focus": focus, "split": "held", "truth": c["truth"]})
        away = DURHAM if label == "seattle-wa" else SEATTLE
        if kind == "addr" and n <= 40:
            add("far_addr", f"{c['q']} {city} {state}", away)
            add("far_addr_comma", f"{c['q']}, {city}, {state}", away)
        if kind == "name" and n <= 40:
            add("far_name", f"{c['q']} {city} {state}", away)
            add("typo", typo(c["q"], rng), c["focus"])
            add("typing", c["q"][:max(4, round(0.6 * len(c["q"])))].strip(), c["focus"])
    i = 0

    def own(cls, q, focus, truth):
        nonlocal i
        i += 1
        cases.append({"id": f"own:{i}", "cls": cls, "q": q, "focus": focus, "split": "held", "truth": truth})
    for row in CITIES if extra != "nohand" else []:
        name, st, lat, lon = row.split(",")
        t = {"kind": "town", "name": name.replace("St. ", "Saint "), "lat": float(lat), "lon": float(lon)}
        for q in (name.lower(), f"{name}, {st}", f"{name.lower()} {st.lower()}"):
            own("city", q, SEATTLE, t)
        own("city_nofocus", name, None, t)
        words, cat = CATEGORIES[i % len(CATEGORIES)]
        own("category_city", f"{words} in {name.lower()}", SEATTLE if st != "WA" else DURHAM, {"kind": "category", "category": cat, "lat": float(lat), "lon": float(lon)})
    for row in ZIPS if extra != "nohand" else []:
        z, lat, lon = row.split(",")
        own("zip", z, SEATTLE, {"kind": "town", "name": z, "lat": float(lat), "lon": float(lon)})
    for row in LANDMARKS if extra != "nohand" else []:
        name, lat, lon = row.split(",")
        lat, lon = float(lat), float(lon)
        own("landmark", name, [round(lat + 0.03, 4), round(lon + 0.04, 4)], {"kind": "landmark", "name": name, "lat": lat, "lon": lon})
    with open(out, "w") as f:
        f.writelines(json.dumps(c) + "\n" for c in cases)
    print(len(cases), "cases")


if __name__ == "__main__":
    main(*sys.argv[1:4])
