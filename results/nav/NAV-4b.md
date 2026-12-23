# NAV-4, second part: address layers

House numbers for the states the search set could not cover, as **one file per source**: 70 sources, 15,647,486 addresses, 69.7 MB in all. Each is looked up
next to the search shards and never merged into them, has its own credit line on the licence screen, and can be dropped by itself.
Contract: `docs/interfaces/search.md`, "Address layers". Licence texts: [NAV-4.md](NAV-4.md), "Address licences".

| State | Sources | Addresses | Files |
|---|---|--:|--:|
| Florida | 63 counties | 8,601,834 | 35.4 MB |
| Massachusetts | MassGIS, statewide | 2,279,638 | 10.1 MB |
| Minnesota | MnGeo, participating counties | 2,025,808 | 10.2 MB |
| Oregon | GEOHub, statewide | 1,606,958 | 7.8 MB |
| Mississippi | MARIS, east and west | 616,615 | 4.2 MB |
| Michigan | Oakland County | 492,890 | 1.9 MB |
| Nevada | Carson City | 23,743 | 0.1 MB |

Florida is in by the owner's decision of 22 December 2026: for most counties "public domain" rests on a court ruling, not on the county's own terms.
Left out, with the reason in `address-sources.json`: Hillsborough (Tampa) and Manatee, by the owner's decision; the CC BY counties in Georgia; Ada ID,
Muskegon, Kent and Allegan MI, Colorado, and the Mississippi county lists. Hawaii and New Hampshire have no list we can use.

An address counts once per street, ZIP and number, so flats at one door are one address (Massachusetts has 3.7 million rows and 2.3 million doors).

## Before and after

Right in the first five results, percent; same code, with and without the layers. The cities were named before any of these results was seen, except the development set.

| City | All, before | All, after | Addresses, before | Addresses, after |
|---|--:|--:|--:|--:|
| Jacksonville FL | 74.8 | 92.9 | 57.8 | 97.8 |
| Orlando FL | 58.3 | 87.4 | 27.8 | 92.2 |
| Miami FL | 80.4 | 84.4 | 75.6 | 84.4 |
| Tampa FL (development set; its county is left out) | 63.4 | 63.4 | 30.7 | 30.7 |
| Boston MA | 77.7 | 89.2 | 73.3 | 98.9 |
| Portland OR | 85.4 | 92.5 | 84.4 | 100.0 |
| Minneapolis MN | 78.9 | 93.5 | 63.3 | 95.6 |
| Jackson MS | 55.5 | 73.5 | 17.8 | 57.8 |
| Pontiac MI (Oakland County) | 71.9 | 90.5 | 51.1 | 92.2 |
| Detroit MI (outside the covered county) | 66.2 | 65.2 | 40.0 | 37.8 |
| Carson City NV | 63.6 | 86.2 | 35.6 | 85.6 |

| Set | Queries | Before | After |
|---|--:|--:|--:|
| Miami, Orlando, Jacksonville, Boston, Portland, Jackson, Pontiac | 2,787 | 72.0 | 87.2 |
| Run 2 of NAV-4.md (Chicago, Phoenix, Philadelphia, Nashville, Atlanta, Detroit, Minneapolis) | 2,787 | 83.7 | **85.7** |
| Development set | 4,424 | 85.0 | 85.0 |

Everything that is not an address scored the same with and without the layers.

**Run 2 now passes the 85% target.** Detroit lost one address (four of 398 queries: "100 St Clair St", which the search took for a street named "St"); the
search is fixed in this change, and the table is from before that fix. Tampa and Detroit stay weak. No more address sources are planned (owner, 22 December 2026).

On the final code (`718c4db`) with the layers: run 2 **85.9**, the seven cities in the new states 87.2, and North Carolina with the region installed 91.8 and 92.7, as before.

## Published

`addresses/us-20261222-v1`, 22 December 2026, with the owner's approval, add-only, manifest last: 72 objects (70 source files, `LICENSES.txt`, `manifest.json`). Before that
`address_layers.py verify` read back all 217 shards with 0 problems; after it all 72 objects matched by sha256 through the public address, and the search code answered from there. The bucket is 12.95 GB.

## Tests

On `718c4db`, on main `6595502`: the app builds (Release, simulator); `app/Regions`, `app/AlongRoute`, `app/TripPlanner` and pytest (215) pass; `app/Search` 74 of 75. The one failure is
`testDurhamQueriesOnRealIndex`, a 50 ms wall-clock limit in a debug build, on a Mac busy with other builds (89 ms; its results are right). Without other load the code of #347 took
35 ms, against 31 ms for the code before it.

## Not done

- The licence screen and the new "only cities, states and ZIP codes" message were built, not looked at on a screen.
- A first address search far away reads the area around the user too: "350 S 5th St Minneapolis" from Orlando fetched 26 pieces.
