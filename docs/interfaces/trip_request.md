# Trip request (voice trip planner)

**Status: v1.0.** Contract between the on-device language model (Apple Foundation Models, guided
generation, see the voice trip planner decision doc) and the trip solver (Swift, LowbridgeEngine).
The model turns one spoken sentence into a `TripRequest`, or, for a follow-up, into a
`TripEdit`. It never picks places, orders stops, computes times or judges feasibility: the engine
does all of that. Output is JSON; the Swift types are `Generable` structs that mirror it one to
one. The test set for it is `tests/voice/requests.jsonl`, scored by `scripts/voice/score.py`. The solver's output is
[trip_plan.md](trip_plan.md) (LB-064); `app/TripPlanner` has the Swift types and `TripRequest.apply(_:)`.

Changes: additive optional fields bump the minor version (`1.x`). Renaming or removing a field,
changing an enum value or a unit needs `2.0` and a new test set. The version is not a model
output field; the app stamps it.

## Conventions

- Every field is always present in the model's output (guided generation fills all properties).
  `null` means "not said". In stored JSON (fixtures, the test set) a field whose value is `null`,
  `[]`, or its default may be omitted; readers treat omitted and `null` the same.
- Times are 24-hour local `"HH:MM"` strings (`"20:00"`), because the model must copy the spoken
  time, not compute with it. "8 PM" is `"20:00"`, "noon" `"12:00"`, "midnight" `"00:00"`. If the
  driver gives no am/pm, the model picks the likelier one from context (a movie at 8 is 20:00).
- Distances are miles, heights and lengths feet, weights pounds, as spoken. The app converts to
  the SI units of [route.md](route.md). The model never converts units.
- A `query` is the name as spoken, with fillers and a leading "a", "the" (not part of a name) and
  "my" dropped, and location qualifiers that disambiguate kept ("Costco in Cary"). It is **not
  corrected**: see "Misheard names".

## TripRequest

| Field | Type | Default | Notes |
|---|---|---|---|
| `destination` | Place or null | null | where the trip ends. null only when none was said; the app then asks. |
| `origin` | Place or null | null | only when the driver names a start ("from Durham Station"); null means the current location. |
| `stops` | list of Stop | `[]` | places to visit between origin and destination, in spoken order; at most 4 (the solver tries every order of up to 4). |
| `arrive_by` | string or null | null | `"HH:MM"`, a deadline at the destination ("be there by 7:30"). |
| `arrive_in_min` | int or null | null | a deadline relative to now ("in ten minutes"), whole minutes, 1 to 1440. At most one of `arrive_by` and `arrive_in_min`. |
| `depart_at` | string or null | null | `"HH:MM"`, leave time ("leave at 5"). null: leave now. |
| `depart_in_min` | int or null | null | leave time relative to now ("leave in 20 minutes"), 1 to 1440. At most one of `depart_at` and `depart_in_min`. |
| `day` | `"today"` or `"tomorrow"` | `"today"` | the day the times above refer to. |
| `fuel_range_mi` | number or null | null | the driver's stated remaining range, miles, 1 to 1000. The engine decides whether a fuel stop is needed and how much of the range is safe to use; a spoken range does not by itself add a stop. |
| `order` | `"best"` or `"given"` | `"best"` | `"given"`: visit stops in the spoken order (the driver said first, then, in that order). `"best"`: the engine picks the order. Only meaningful with two or more stops; with fewer, the scorer and the engine ignore it. |
| `avoid` | list of enum | `[]` | any of `"tolls"`, `"highways"`, `"ferries"`; no duplicates. |
| `vehicle` | Vehicle or null | null | only when the driver described a vehicle. |

`avoid` maps to the route request: `"tolls"` to `options.avoid_tolls`, `"highways"` to
`options.avoid_highways`, `"ferries"` to `options.avoid_ferries` ([route.md](route.md), "Avoid
options"). "Back roads" and "no interstates" mean `"highways"`. An avoid the driver negates
("tolls are fine") is not listed.

`vehicle` maps to `vehicle` in route.md after unit conversion: `height_ft` to `height_m`,
`length_ft` to `length_m`, `weight_lb` to `weight_kg`, and `type` of `"truck"` or `"rv"` sets
`hgv` only when the app's vehicle profile agrees; the app confirms before applying a size.

### Place

| Field | Type | Default | Notes |
|---|---|---|---|
| `query` | string | | non-empty, at most 80 characters |
| `kind` | `"place"`, `"category"` or `"brand"` | `"place"` | "take me to the nearest Walgreens" is `{"query": "Walgreens", "kind": "brand"}`, "the nearest hospital" is `{"query": "hospital", "kind": "category"}`. Same meaning and category list as in Stop. |

`"home"`, `"work"` and other saved-place words are passed through as `query` (`"home"`); the app
resolves them from saved places before searching.

### Stop

| Field | Type | Default | Notes |
|---|---|---|---|
| `kind` | `"place"`, `"category"` or `"brand"` | | `place`: a named place ("Duke Gardens"). `category`: a kind of place; `query` must be one of the category names below. `brand`: a chain ("Starbucks"); `query` is the brand as spoken. |
| `query` | string | | non-empty, at most 80 characters. |
| `where` | `"on_the_way"` or `"near_destination"` | `"on_the_way"` | where to look for it: along the route, or around the destination ("a pharmacy near the stadium"). |
| `before` | `"destination"` or null | null | `"destination"` only when the driver explicitly says the stop comes before the destination or the event ("coffee before the movie", "first stop at"). "On the way" alone does not set it. |
| `within_mi` | number or null | null | a distance the driver put on the search ("within 3 miles"), 0.1 to 100: from the route for `on_the_way`, from the destination for `near_destination`. null: engine default. |

### Categories

Category `query` values are a closed list: the ids of `StopCategories.all` in `app/Search`
(LB-062, [search.md](search.md) "Stop categories and brands"). The model maps spoken words to
an id ("gas station", "gas", "fill up" to `fuel`); the app passes the id to search as
`category`. The list is not duplicated by hand: if `StopCategories.all` changes, change the
enum here, in `scripts/voice/score.py` (`CATEGORIES`) and in the test set together.

| Category | Spoken words (examples) |
|---|---|
| `fuel` | gas, gas station, fill up, petrol |
| `ev_charging` | charger, charging station (EV charging stops are out of scope for the planner, so the engine rejects it; the id stays so it parses faithfully) |
| `coffee` | coffee, coffee shop, cafe |
| `pharmacy` | pharmacy, drugstore |
| `restaurant` | somewhere to eat, a restaurant, lunch, dinner |
| `fast_food` | fast food, drive-through, a burger |
| `pizza` | pizza |
| `bakery` | bakery, donuts |
| `ice_cream` | ice cream |
| `grocery` | groceries, supermarket |
| `convenience` | convenience store, snacks |
| `restroom` | restroom, bathroom, toilet |
| `bank` | bank |
| `hospital` | hospital, ER, emergency room |
| `car_wash` | car wash |
| `atm` | ATM, cash machine |
| `parking` | parking, a place to park |
| `hotel` | hotel, motel, a place to stay |

A spoken kind of place that is not in the list is not a category; it is passed as a `place` stop
with the spoken words, and search matches it as text. `tests/test_stop_categories.py` fails when
this table, `CATEGORIES` in `score.py`, or a category in `tests/voice/requests.jsonl` is not an id of
`StopCategories.all`.

Brands are open-ended and are not mapped by the model: `{"kind": "brand", "query": "Starbucks"}`.
A category word spoken as a chain's generic ("a Starbucks") is a brand; "coffee" is a category.
A named venue ("Duke Gardens", "Carter-Finley Stadium") is a `place`.

### Vehicle

| Field | Type | Notes |
|---|---|---|
| `type` | `"car"`, `"van"`, `"truck"` or `"rv"` | null when only dimensions were given |
| `height_ft` | number or null | 1 to 20; "12 foot 6" is 12.5 |
| `length_ft` | number or null | 1 to 100 |
| `weight_lb` | number or null | 100 to 200000 |

## TripEdit (follow-ups)

When a request is already pending, the prompt carries the previous `TripRequest` (stops
numbered from 0) and the model outputs a `TripEdit` instead, so the context stays small and the
model never re-types fields the driver did not touch. The engine applies it with the rules
below, and the result is a new `TripRequest`.

| Field | Type | Default | Notes |
|---|---|---|---|
| `destination` | Place or null | null | replaces the destination |
| `origin` | Place or null | null | replaces the origin |
| `remove_stops` | list of int | `[]` | 0-based indexes into the previous `stops` ("skip the coffee" with the Starbucks at index 0 is `[0]`) |
| `add_stops` | list of Stop | `[]` | appended after the remaining stops |
| `arrive_by`, `arrive_in_min`, `depart_at`, `depart_in_min`, `day`, `fuel_range_mi`, `order`, `vehicle` | as in TripRequest | null | set when the driver gives a new value. Setting `arrive_in_min` unsets `arrive_by` and the reverse; likewise `depart_at` and `depart_in_min`. |
| `add_avoid` | list of avoid enum | `[]` | added to `avoid` |
| `remove_avoid` | list of avoid enum | `[]` | removed from `avoid` |
| `clear` | list of enum | `[]` | any of `"arrive_by"`, `"arrive_in_min"`, `"depart_at"`, `"depart_in_min"`, `"fuel_range_mi"`, `"vehicle"`, `"origin"`: "forget the time" |

Application order: `clear`, then `remove_stops`, then every other field. Setting a field to the value it already has is a harmless
no-op (guided generation fills every field, so a model may restate one); the scorer ignores it. A field named in
`clear` must not also be set; a `remove_stops` index outside the previous list is invalid and
the app asks the driver again. A stop to replace is a `remove_stops` plus an `add_stops`
("a Dunkin' instead of the Starbucks"). There is no way to insert a stop at a position: an added
stop goes last, which matters only when `order` is `"given"`.

## Example

"Take me to South Point Mall, I want a Starbucks before the movie and I need gas along the way,
I've got about 40 miles of range, and I have to be there by 8 PM" (this is test case `vr-024`):

```json
{
  "destination": {"query": "South Point Mall"},
  "stops": [
    {"kind": "brand", "query": "Starbucks", "where": "on_the_way", "before": "destination"},
    {"kind": "category", "query": "fuel", "where": "on_the_way"}
  ],
  "arrive_by": "20:00",
  "fuel_range_mi": 40,
  "order": "best",
  "avoid": []
}
```

This is the decision doc's example JSON. Then "actually skip the coffee":

```json
{"remove_stops": [0]}
```

## Misheard names

Speech recognition spells names the way it hears them ("South Point Mall" for The Streets at
Southpoint, "Crab Tree Valley Mall"). **The parser does not normalize names.** It copies the
words as heard into `query` and the engine's fuzzy search (search.md) resolves them; the plan
card shows the matched name so the driver can correct it. Reasons: a 3B-class model has no list of
real places and "fixes" confidently and wrongly; the index does; and a wrong match is visible and
recoverable on the plan card, an invented name is not. The test set therefore expects the
heard text, and a case may list `accept_queries` (alternate spellings, such as the real name)
that the scorer also accepts under the *normalized* comparison, so a model that happens to
correct a name is not hidden but is still marked down on *exact*.

## Not in the schema

- **Feasibility.** There is no "impossible" flag. An 8 PM deadline that cannot be met, or a
  range too short for the trip, is parsed like any other request; the solver reports the
  conflict and its options. The test set marks such cases with the tag `impossible_deadline` for
  analysis only.
- Opening hours, EV charging, reading fuel from the car, and conversation unrelated to a trip
  (out of scope for v1).

## Validation

The model's output is accepted only if it passes these checks (`scripts/voice/score.py`
implements them and applies the same ones to the test set): enums and types as above; non-empty
`query`; `HH:MM` times with hour 0-23 and minute 0-59; the "at most one of" rules; no duplicate
`avoid`; at most 4 `stops`. Guided generation guarantees types and enums; the rest the app checks and
treats as a parse failure ("I could not understand that, please enter the trip").
