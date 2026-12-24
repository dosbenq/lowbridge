# ND-6b: easier roads for Beginner on long trips

The calm search was limited to trips of 2 hours because one 671 km trip took about twice the memory with it
([ND-6.md](ND-6.md)). That was measured with `lowbridge-cells batch`, which has no long-trip thinning and keeps decoded
cells on the heap. The app plans long trips on thinned roads mapped from files. Measured that way, the calm search costs
much less, so the limit is now **72 hours** (`max_fastest_s`), longer than any drive in the contiguous US.

## How it was checked

`lowbridge-cells trips --config auto,end4,pop30,long100 --lowmem`, plain and then `--calm`, on the published cells
`us-20261215-v1`, release build on Linux (4 cores), peak RssAnon. 74 trips: every 28th of `scripts/nav/us_trips.json`
(49), the 24 of `tests/nav/long-trips.json` and Key West to Neah Bay (53 hours).

| Check | Result |
|---|---|
| Fastest route of a calm request against the plain request | **73 of 73 the same line and time** (the 74th has no route either way) |
| Calm routes | 40 calm, 27 no calmer route, 1 no hard turn, 5 trucks (ordinary route). On trips over 2 hours, 27 of 42 got a calm route |
| Cap of `min(20%, 8 minutes)` | never exceeded |
| Largest peak of any trip | plain 690 MB, calm 686 MB |
| Largest rise on one trip | Bangor to Jacksonville 402 to 581 MB; Seattle to Miami 492 to 618 MB |
| CPU time, all 74 | 619 s plain, 715 s calm (+16%); largest rise Key West to Neah Bay 57 to 83 s |

The first run had one difference: a 4 hour trip whose fastest route came out 0.2 s shorter inside a calm request, on the
same line. The long-trip loop loaded the side roads around the calm route only. It now loads them around both routes, and
the second run had no difference. CPU times above are from the first run, where plain and calm ran side by side.

The 671 km trip ND-6 flagged (`metro-to-metro-128`) peaks at 221 MB plain and 229 MB calm here. One process routes all the trips, so a
peak includes what earlier trips left behind: compare the two columns with each other, not with other reports.

## Not checked

Not measured on a phone. On New York to Los Angeles the iPhone 15 Pro peaks at 0.91 GB for the plain route, about twice
what Linux and the simulator show, so a long calm trip should be expected to hold more there than the numbers above.
