"""Write the restaurant search regression list (LB-079, #230) and its CI fixture from the NC search index.

    uv run python -I scripts/lb079/make_restaurant_queries.py data/m8/north-carolina.search.sqlite app/Search/Tests/LowbridgeSearchTests

Writes restaurant_queries.json (queries, focus points, expected OSM ids) and restaurant_places.json (the index rows the CI test
builds a small index from). Expected places are chosen from OSM tags only (poi_tag brand / name / amenity / cuisine), never from
search output: for a brand or a name, the nearest branch to the focus; for a category word, the 3 nearest places with the tag.
A query passes when one of its expected ids is in the first 5 results of the app's call (SearchQuery(text, focus, limit: 6)).
The fixture keeps, for every query, the 40 nearest rows that carry the expected tag, the rows whose name or brand shares a word
with the query anywhere in the state (nearest 25 and 25 farthest: the far branches, "McDonalds Chapel", "Cookout Terrace" are the
distractors), and every food POI within 3 km of a focus point. Standard library only; output is sorted, so it is reproducible.
"""

import json
import math
import re
import sqlite3
import sys
import unicodedata
from pathlib import Path

FOCI = {  # public places, not personal locations
    "durham": (35.9940, -78.8986),     # downtown Durham, CCB Plaza
    "ninth": (36.0110, -78.9220),      # Ninth Street, Durham
    "southpoint": (35.9046, -78.9437), # The Streets at Southpoint, south Durham
    "raleigh": (35.7780, -78.6390),    # Fayetteville Street, downtown Raleigh
    "chapelhill": (35.9130, -79.0560), # Franklin Street, Chapel Hill
}
FOOD = ("restaurant", "fast_food", "cafe", "ice_cream", "food_court", "bar", "pub")

# (text, focus, rule). Rules: brand=<brand or exact name>, name=<exact name>, cuisine=[...], amenity=[...], shop=[...].
B, N = "brand", "name"
QUERIES = [
    # chains, as typed: full, partial, without punctuation, joined, curly apostrophe, capitalised, trailing space
    ("chipotle", "durham", {B: "Chipotle"}),
    ("chipot", "southpoint", {B: "Chipotle"}),
    ("Chipotle", "raleigh", {B: "Chipotle"}),
    ("chipolte", "durham", {B: "Chipotle"}),
    ("mcdonalds", "durham", {B: "McDonald's"}),
    ("mcdonald's", "raleigh", {B: "McDonald's"}),
    ("McDonald’s", "southpoint", {B: "McDonald's"}),
    ("mcdonald", "durham", {B: "McDonald's"}),
    ("mc donalds", "ninth", {B: "McDonald's"}),
    ("chick fil a", "durham", {B: "Chick-fil-A"}),
    ("chick-fil-a", "raleigh", {B: "Chick-fil-A"}),
    ("chickfila", "southpoint", {B: "Chick-fil-A"}),
    ("chick fil", "ninth", {B: "Chick-fil-A"}),
    ("bojangles", "durham", {B: "Bojangles'"}),
    ("bojangles ", "raleigh", {B: "Bojangles'"}),
    ("starbucks", "durham", {B: "Starbucks"}),
    ("starbuck", "raleigh", {B: "Starbucks"}),
    ("cook out", "durham", {B: "Cook Out"}),
    ("cookout", "raleigh", {B: "Cook Out"}),
    ("waffle house", "southpoint", {B: "Waffle House"}),
    ("waffle hou", "durham", {B: "Waffle House"}),
    ("panera", "durham", {B: "Panera Bread"}),
    ("panera bread", "raleigh", {B: "Panera Bread"}),
    ("dunkin", "durham", {B: "Dunkin'"}),
    ("dunkin donuts", "ninth", {B: "Dunkin'"}),
    ("wendys", "durham", {B: "Wendy's"}),
    ("Wendy’s", "raleigh", {B: "Wendy's"}),
    ("taco bell", "durham", {B: "Taco Bell"}),
    ("five guys", "raleigh", {B: "Five Guys"}),
    ("subway", "chapelhill", {B: "Subway"}),
    ("burger king", "durham", {B: "Burger King"}),
    ("jersey mikes", "durham", {B: "Jersey Mike's Subs"}),
    ("popeyes", "durham", {B: "Popeyes"}),
    ("krispy kreme", "durham", {B: "Krispy Kreme"}),
    ("dominos", "durham", {B: "Domino's"}),
    ("papa johns", "raleigh", {B: "Papa John's"}),
    ("zaxbys", "durham", {B: "Zaxby's"}),
    ("hardees", "durham", {B: "Hardee's"}),
    ("kfc", "durham", {B: "KFC"}),
    ("pizza hut", "raleigh", {B: "Pizza Hut"}),
    ("olive garden", "southpoint", {B: "Olive Garden"}),
    ("biscuitville", "durham", {B: "Biscuitville"}),
    # local places
    ("bull city burger", "durham", {N: "Bull City Burger"}),
    ("cocoa cinnamon", "durham", {N: "Cocoa Cinnamon"}),
    ("pizzeria toro", "durham", {N: "Pizzeria Toro"}),
    ("mateo", "durham", {N: "Mateo Bar de Tapas"}),
    ("m sushi", "durham", {N: "M Sushi"}),
    ("bullocks bbq", "ninth", {N: "Bullocks BBQ"}),
    ("bullock's bbq", "durham", {N: "Bullocks BBQ"}),
    ("parizade", "ninth", {N: "Parizade"}),
    ("guglhupf", "southpoint", {N: "Guglhupf German Restaurant"}),
    ("big eds", "raleigh", {N: "Big Ed's City Market Restaurant"}),
    ("poole's diner", "raleigh", {N: "Poole's Diner"}),
    ("suttons", "chapelhill", {N: "Sutton's Drug Store"}),
    ("mama dips", "chapelhill", {N: "Mama Dip's"}),
    ("top of the hill", "chapelhill", {N: "Top of the Hill"}),
    # category words
    ("pizza", "durham", {"cuisine": ["pizza"]}),
    ("sushi", "durham", {"cuisine": ["sushi"]}),
    ("thai food", "durham", {"cuisine": ["thai"]}),
    ("thai", "raleigh", {"cuisine": ["thai"]}),
    ("chinese", "durham", {"cuisine": ["chinese"]}),
    ("chinese food", "raleigh", {"cuisine": ["chinese"]}),
    ("mexican", "durham", {"cuisine": ["mexican", "tex-mex"]}),
    ("mexican restaurant", "southpoint", {"cuisine": ["mexican", "tex-mex"]}),
    ("tacos", "durham", {"cuisine": ["mexican", "tex-mex", "tacos"]}),
    ("burgers", "durham", {"cuisine": ["burger"]}),
    ("burger", "raleigh", {"cuisine": ["burger"]}),
    ("bbq", "durham", {"cuisine": ["barbecue", "bbq"]}),
    ("barbecue", "raleigh", {"cuisine": ["barbecue", "bbq"]}),
    ("indian food", "durham", {"cuisine": ["indian"]}),
    ("italian", "durham", {"cuisine": ["italian"]}),
    ("ramen", "durham", {"cuisine": ["ramen"]}),
    ("seafood", "durham", {"cuisine": ["seafood"]}),
    ("wings", "durham", {"cuisine": ["wings", "chicken"]}),
    ("sandwiches", "durham", {"cuisine": ["sandwich"]}),
    ("breakfast", "durham", {"cuisine": ["breakfast"]}),
    ("coffee", "durham", {"amenity": ["cafe"], "shop": ["coffee"], "cuisine": ["coffee_shop"]}),
    ("coffee shop", "raleigh", {"amenity": ["cafe"], "shop": ["coffee"], "cuisine": ["coffee_shop"]}),
    ("restaurant", "durham", {"amenity": ["restaurant", "fast_food", "food_court"]}),
    ("restaurants", "raleigh", {"amenity": ["restaurant", "fast_food", "food_court"]}),
    ("food", "southpoint", {"amenity": ["restaurant", "fast_food", "food_court"]}),
    ("fast food", "durham", {"amenity": ["fast_food"]}),
    ("donuts", "durham", {"shop": ["bakery"], "cuisine": ["donut"]}),
    ("ice cream", "durham", {"amenity": ["ice_cream"], "shop": ["ice_cream"]}),
    # holdout: written after the fixes above and run once before any further change ("&" typed as "and", initials, brand plus
    # a descriptor, possessives the code never met, kinds of food with no category)
    ("noodles and company", "durham", {B: "Noodles & Company"}),
    ("noodles & company", "raleigh", {B: "Noodles & Company"}),
    ("pf changs", "southpoint", {B: "P.F. Chang's"}),
    ("popeyes chicken", "durham", {B: "Popeyes"}),
    ("starbucks coffee", "ninth", {B: "Starbucks"}),
    ("jersey mikes subs", "raleigh", {B: "Jersey Mike's Subs"}),
    ("arbys", "durham", {B: "Arby's"}),
    ("chilis", "southpoint", {B: "Chili's"}),
    ("moes", "durham", {B: "Moe's Southwest Grill"}),
    ("dennys", "raleigh", {B: "Denny's"}),
    ("jimmy johns", "durham", {B: "Jimmy John's"}),
    ("mcalisters", "durham", {B: "McAlister's Deli"}),
    ("texas roadhouse", "durham", {B: "Texas Roadhouse"}),
    ("red robin", "southpoint", {B: "Red Robin"}),
    ("cracker barrel", "durham", {B: "Cracker Barrel"}),
    ("ihop", "raleigh", {B: "IHOP"}),
    ("sonic", "durham", {B: "Sonic"}),
    ("tropical smoothie", "durham", {B: "Tropical Smoothie Cafe"}),
    ("freddys", "durham", {B: "Freddy's"}),
    ("golden corral", "raleigh", {B: "Golden Corral"}),
    ("chipotle mexican grill", "raleigh", {B: "Chipotle"}),
    ("rise biscuits", "southpoint", {N: "Rise Biscuits & Donuts"}),
    ("guasaca", "ninth", {N: "Guasaca"}),
    ("vietnamese food", "raleigh", {"cuisine": ["vietnamese"]}),
    ("korean food", "raleigh", {"cuisine": ["korean"]}),
    ("steakhouse", "durham", {"cuisine": ["steak_house", "steak"]}),
    ("hot dogs", "durham", {"cuisine": ["hot_dog"]}),
    ("pho", "durham", {"cuisine": ["vietnamese"]}),
    ("brunch", "raleigh", {"cuisine": ["brunch", "breakfast"]}),
    ("lunch", "durham", {"amenity": ["restaurant", "fast_food", "food_court"]}),
    ("subs", "chapelhill", {"cuisine": ["sandwich"]}),
    ("frozen yogurt", "durham", {"amenity": ["ice_cream"], "shop": ["ice_cream"]}),
]


def words(s):
    s = s.replace("'", "").replace("’", "")
    return re.findall(r"[^\W_]+", unicodedata.normalize("NFKD", s.casefold()).encode("ascii", "ignore").decode())


def dist(a, b):
    p = math.pi / 180
    h = math.sin((b[0] - a[0]) * p / 2) ** 2 + math.cos(a[0] * p) * math.cos(b[0] * p) * math.sin((b[1] - a[1]) * p / 2) ** 2
    return 2 * 6371000 * math.asin(min(1, math.sqrt(h)))


COLS = """p.id, p.kind, p.name, p.context, p.detail, p.lat_e7, p.lon_e7, p.rank, p.osm_type || p.osm_id,
          coalesce(t.amenity, ''), coalesce(t.shop, ''), coalesce(t.cuisine, ''), coalesce(t.brand, ''),
          coalesce(t.brand_wikidata, ''), coalesce(t.tourism, '')"""


def main(db_path, out_dir):
    db = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    box = (355000000, 362500000, -792500000, -784500000)  # the Triangle, generous
    tri = db.execute(f"SELECT {COLS} FROM place p LEFT JOIN poi_tag t ON t.id = p.id WHERE p.kind = 3 AND "
                     "p.lat_e7 BETWEEN ? AND ? AND p.lon_e7 BETWEEN ? AND ?", box).fetchall()
    loc = lambda r: (r[5] / 1e7, r[6] / 1e7)
    keep = {}

    def matches(r, rule):
        if B in rule:
            want = words(rule[B])
            return words(r[12]) == want or words(r[2]) == want
        if N in rule:
            return words(r[2]) == words(rule[N])
        cuis = {c.strip() for c in r[11].split(";")}
        return (r[9] in rule.get("amenity", ()) or r[10] in rule.get("shop", ())
                or (r[9] in FOOD and bool(cuis & set(rule.get("cuisine", ())))))

    out = []
    for text, f, rule in QUERIES:
        focus = FOCI[f]
        hits = sorted((dist(focus, loc(r)), r[8], r) for r in tri if matches(r, rule))
        assert hits, text
        k = 1 if (B in rule or N in rule) else 3
        # a branch mapped twice (node and building) within 60 m of the nearest counts too
        exp = [h for h in hits if h[0] <= hits[0][0] + 60][:2] if k == 1 else hits[:k]
        out.append({"text": text, "focus": f, "osm": [h[1] for h in exp],
                    "expect": f"{exp[0][2][2]}, {exp[0][2][3]} ({exp[0][0] / 1000:.1f} km)", "category": not (B in rule or N in rule)})
        for h in hits[:40]: keep[h[2][0]] = h[2]
        # distractors: anything in the state whose name or brand shares a word with the query (prefix for the last word)
        ws = words(text)
        if ws:
            expr = " AND ".join(f'"{w}"' for w in ws[:-1]) + (" AND " if len(ws) > 1 else "") + f'"{ws[-1]}"*'
            rows = db.execute(f"SELECT {COLS} FROM place_fts JOIN place p ON p.id = place_fts.rowid LEFT JOIN poi_tag t ON t.id = p.id "
                              "WHERE place_fts MATCH ?", (f"name : ({expr})",)).fetchall()
            rows.sort(key=lambda r: (dist(focus, loc(r)), r[0]))
            for r in rows[:25] + rows[-25:]: keep[r[0]] = r
    for r in tri:   # category scans: every food POI near a focus
        if r[9] in FOOD or r[10] in ("coffee", "bakery", "ice_cream"):
            if min(dist(c, loc(r)) for c in FOCI.values()) <= 3000: keep[r[0]] = r
    # towns, so context-only matches have something to compete with
    for r in db.execute(f"SELECT {COLS} FROM place p LEFT JOIN poi_tag t ON t.id = p.id WHERE p.kind = 2 AND p.rank >= 50 AND "
                        "p.lat_e7 BETWEEN ? AND ? AND p.lon_e7 BETWEEN ? AND ?", box):
        keep[r[0]] = r
    for name in ("McDonald", "McDonalds Chapel", "Cookout Terrace", "Chickfila"):   # named distractors far away
        for r in db.execute(f"SELECT {COLS} FROM place p LEFT JOIN poi_tag t ON t.id = p.id WHERE p.name = ?", (name,)):
            keep[r[0]] = r
    places = [[r[0], r[1], r[2], r[3], r[4], round(r[5] / 1e7, 7), round(r[6] / 1e7, 7), r[7], r[8], *r[9:]] for _, r in sorted(keep.items())]
    note = ("LB-079 (#230). Written by scripts/lb079/make_restaurant_queries.py from the NC search index; expected ids come from OSM "
            "tags (nearest branch of the brand or name; 3 nearest of a category's tags), never from search output. Pass: an expected "
            "id in the first 5 results of SearchQuery(text, focus, limit: 6), the app's call.")
    Path(out_dir, "restaurant_queries.json").write_text(json.dumps(
        {"note": note, "foci": {k: {"lat": v[0], "lon": v[1]} for k, v in FOCI.items()}, "top": 5, "limit": 6, "queries": out},
        indent=1, ensure_ascii=False) + "\n")
    Path(out_dir, "restaurant_places.json").write_text(json.dumps(
        {"note": "Index rows for the CI restaurant regression (LB-079): id, kind, name, context, detail, lat, lon, rank, osm, "
                 "amenity, shop, cuisine, brand, brand_wikidata, tourism. See restaurant_queries.json.",
         "places": places}, separators=(",", ":"), ensure_ascii=False) + "\n")
    print(f"{len(out)} queries, {len(places)} fixture rows")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
