# lowbridge: project plan

`lowbridge` is a working name. Written 2026-12-14 from a planning conversation; a new
session should be able to work from this file alone.

## What we are building

A small, open navigation engine whose routes depend on **the vehicle and the time of day**:
height, weight, width and length limits, truck bans, and restrictions that only apply at
certain hours. On top of it, a small local language model turns a plain-language request
("3.5 m rental truck, Durham to Boston, Friday night") into the vehicle and route rules.

**Who it is for:** people driving rental moving trucks, RVs and vans with trailers. They use
ordinary consumer navigation, which does not know their vehicle. Durham's own Gregson Street
railway bridge (11 ft 8 in until 2019, 12 ft 4 in since) still takes the tops off rented
trucks several times a year.

**Why this and not a general map:** a general map would be a weaker Google Maps. Google's
consumer app has no tall or heavy vehicle mode; its large vehicle routing launched for fleet
software only. Paid truck and RV navigation apps exist, so the gap is a free, open,
consumer-friendly one, not "nobody does this".

**Why the owner:** nearly five years at HARMAN on navigation and driver assistance, including
restriction handling and MAN truck programs. This is that experience rebuilt lean and open.

## Rules for the whole project

- **Zero cost** through every stage except publishing an iPhone app ($99 a year, last stage).
- **No accounts or keys for data.** Everything a stage needs downloads by itself. The one
  exception is optional live traffic, behind the owner's own TomTom key.
- **One command per stage.** It downloads its data, runs, resumes after a crash or sleep,
  and ends by writing a results file and a demo. The owner should not need Claude to rerun it.
- **Lean code is a goal, not a slogan.** Track lines of code as a reported number.
- **Every claim is measured.** Each stage ends in a demo and a number, with a baseline.
- **Safety:** routes are best effort and labelled so. Predicted or inferred restrictions may
  only make a route more cautious; they never open a road that the map closes.
- **The engine is not machine learning.** The ML is in stages 3 and 4. Say so plainly.

## The machine

- A single laptop with an Apple-silicon GPU and 32 GB shared memory, fanless.
- Long GPU runs slow down from heat, and sleep kills runs: plug in, keep awake, and size
  training to finish overnight.
- Python through `uv`, with PyTorch. Installing other toolchains (Xcode, Rust, Node) needs
  the owner's go-ahead.
- Large data lives in the project folder but stays out of git.

## Stage 0: measure before building (go/no-go gate)

Earlier ideas in the planning conversation failed because their labels were assumed. This
stage exists so that does not happen again. Nothing is built until these are measured and
written to `results/stage0.md`.

1. **Restriction coverage.** Download OpenStreetMap extracts for North Carolina, one
   well-mapped European region (for example a German state) and one Indian region. Count
   road segments carrying height, weight, width, length, truck-access and time-conditional
   tags. Check that the Gregson Street bridge clearance is tagged.
2. **Bridge clearances.** Confirm the US National Bridge Inventory downloads without an
   account, and estimate how many North Carolina clearances can be matched to roads that
   have no height tag.
3. **Headline metric feasibility.** On a few thousand sampled trips, how often does the
   ordinary fastest car route cross a restriction that a 4 m, 12 t vehicle may not pass?
   If the answer is "almost never", the product has no visible effect in that region.
4. **Scale.** Load one region's road graph and measure memory and plain search time.
   Extrapolate to a continent. Do not rely on old published figures for other engines.
5. **Engine language.** Benchmark the search loop. Recommendation to confirm with the owner:
   a Rust core (fast, and it compiles for iPhone, Android and the browser) with Python for
   the ML. Python alone is the fallback if the owner does not want Rust installed.

**Go** if at least one region shows enough tagged restrictions that the headline metric is
clearly above zero. **Otherwise stop and report**; the fallback project is the same lean
engine with learned travel times as the ML core (New York taxi trips, real durations as
labels, scored against the speed-limit estimate).

## Stages

Each stage is usable by itself, so the project can stop after any of them.

| Stage | What gets built | Demo | Number to report |
|---|---|---|---|
| 1. Engine, one region | Map import, road graph, vehicle profile, turn and access rules, two-ended search, browser map | Durham: a car goes under the Gregson Street bridge, a 13 ft truck is routed around it | Lines of code, query time, memory, agreement with an established open engine on random trips |
| 2. Restrictions in depth | Time-of-day rules, bridge inventory merged in | Same trip at 03:00 and 08:00 giving different legal routes | Share of car routes that break a restriction for the test vehicle, and the minutes it costs to comply; restrictions added by the bridge data |
| 3. Plain-language requests | Local model fine-tuned to turn a sentence into vehicle and route rules | Type a request, get a compliant route | Field accuracy against an untuned model and a hand-written parser; share of end-to-end routes that obey the request |
| 4. Missing restrictions (only if stage 0 shows enough labels) | Model that flags roads likely to have an untagged restriction | Map layer of flagged roads | Precision and recall on hidden known restrictions, against a simple rule |
| 5. Scale up | Larger regions; world map display | Cross-country route | Memory and time per region; whole-planet routing on 32 GB is a stretch goal |
| 6. Phone | iPhone app first, Android later | Route on the owner's phone | Works offline for the loaded region |

Notes on specific stages:

- **Stage 1 search.** Do not promise millisecond queries. Precomputed-shortcut methods assume
  one fixed cost per road, which conflicts with per-request vehicles and times. Start with
  plain two-ended search with restricted roads filtered out, and measure.
- **Stage 3 labels.** Generate the structured request first, then the sentence, so every
  training example has an exact answer. Vehicle dimensions for named rentals come from a
  lookup table, not from the model's memory. Measure the untuned model before training: if
  it is already near the ceiling, report that and keep the fine-tune small.
- **Stage 3 hardware.** LoRA on an openly licensed model of roughly 1.5B parameters; confirm
  licence and download access at build time. This is the main GPU stage.
- **Stage 4 honesty.** A bridge's clearance probably cannot be predicted from the map alone.
  Truck-access and weight limits are more plausible targets. Drop the stage if stage 0 shows
  thin labels or the model cannot beat the rule.
- **Stage 6.** Needs Xcode installed. Google Play makes new personal accounts run a
  12-tester, 14-day closed test before publishing.
- **Optional live traffic.** TomTom's free tier at request time only. Do not store or train
  on it until the current terms are checked.

## Timeline and effort

Rough ranges, to be firmed up after stage 0. A session is one sitting of a couple of hours.
The aim is stages 0 to 3 first and the rest afterwards.

| Stage | Build sessions | Owner's time | Unattended machine time |
|---|---|---|---|
| 0 | 1 | reading the results | under an hour |
| 1 | 2–3 | trying routes | minutes |
| 2 | 2–3 | trying routes | under an hour |
| 3 | 2–3 | trying requests | one overnight run |
| 4 | 2 | little | an hour or two |
| 5 | 1–2 | little | hours |
| 6 | 3–5 | installing Xcode, testing on the phone | minutes |

## Directions already considered and dropped

- **Text-to-SQL fine-tune:** liked at first, but a large hosted model already does it well
  and the task was not fun enough.
- **Offline in-car assistant, traffic-sign and speed-limit studies:** read as admin-style
  deliverables, which the owner does not want.
- **Calm or stress-free routes:** no public data measures stress; the score would have been
  invented. Scenic-route and drive-tracking apps already exist.
- **Handing routes to Google Maps as the product:** it hides what is ours. It may return
  later only as a convenience for guidance.
- **Matching Google Maps in general:** not possible without live traffic and search data.
- **MapmyIndia data:** proprietary, no public download. India comes from OpenStreetMap.

## Not yet verified

- How many restriction tags each region really has (stage 0 measures this).
- Bridge inventory access without an account, its data quality, and how well it matches roads.
- Whether the Gregson Street clearance is tagged in OpenStreetMap.
- TomTom's current terms on storing traffic data; an older version limited it to 24 hours.
- How many waypoints the Google Maps and Apple Maps apps accept in a handoff link.
- Google Play's registration fee (believed to be about $25 one-time).
- Rental truck dimensions for the lookup table.
- All time and effort estimates above.
