# NAV-19: re-measure the Routing split (NAV-16) and the US search cold start

Both were measured earlier on a Mac at load 400-950, so the numbers could not be compared. This re-measures them.
Mac: 10 cores. Load (`uptime`, 1-minute): 9.8 at the start (20:15), 20.3 at the end of the drives (21:39). It was not idle the whole time (see "Load").

## 1. Route and reroute, before and after the split

A = commit before the NAV-16 split merged (9cbd174). B = main at b971836 (the split, plus NAV-4, NAV-14 and the other commits after it).
Both Release builds for the iPhone 17 simulator (iOS 27.2), one own simulator, fresh install each run (no warm data from an earlier run), voice muted
(`voiceMuted`), NC graph, Raleigh (35.7796,-78.6382) to Durham (35.9940,-78.8986), `-simDrive 1 -simSpeed 8 -simMiss 2`, 100 s per run, runs alternating A, B, A, B.
Numbers are the app's own log lines `ROUTE_FIRST` and `REROUTE` (wall ms from the fix to the published route; "engine" is the part inside the engine).

Pass 2 (the later one, lower load), 6 runs each:

| | A (before split) | B (main) |
|---|--:|--:|
| first route, ms: median / min / max | 319.5 / 310 / 343 | 334.5 / 307 / 510 |
| reroute, ms: median / min / max | 151 / 133 / 218 | 170 / 141 / 332 |
| reroute, engine ms: median / min / max | 34.5 / 32 / 46 | 36 / 33 / 47 |
| spoken prompts (`muted=1` lines) in 100 s: median / min / max | 19 / 18 / 20 | 19 / 16 / 20 |

Pass 1 (run first, load much higher: 1-minute load before/after each run 87 to 697, median 248), 6 runs each:

| | A | B |
|---|--:|--:|
| first route, ms: median / min / max | 385 / 362 / 608 | 379 / 330 / 431 |
| reroute, ms: median / min / max | 208.5 / 143 / 671 | 208 / 149 / 348 |
| reroute, engine ms: median / min / max | 45.5 / 35 / 58 | 39 / 37 / 69 |
| prompts: median / min / max | 18.5 / 16 / 20 | 18.5 / 18 / 20 |

**The 4x reroute gap (197 vs 919 ms) is not real.** In 12 runs of each build the slowest reroute on main was 348 ms and the median 170-208 ms; the build before the split
had a 671 ms run in pass 1 (a load spike). The engine part is the same (34-46 ms before, 36-39 median after). First route and prompt counts are the same too.
The reroute function itself is byte-for-byte the same before and after the split (checked by diffing the function body), and it is called from the same two places.
The wall time around the engine time (about 100-130 ms) is the main actor and queue hand-off, which stretches with load; there is nothing to fix.

The first run of each pass showed the highest numbers (A 608 ms first route in pass 1, run 1; the load before it was 333).

## 2. Search, first search after launch, US layer from the public address

What ran: the app's search code (`PlaceFinder` over the published US shards, through the same range reader and disk cache as the app) in the `search-bench` tool,
built Release from this commit, run on the Mac, not in the simulator process. Seattle user. Each run used an empty cache folder, so "cold" is the first query with nothing on disk
(manifest, shard index and shards fetched over the network) and "warm" is the median of the next 20 runs of the same query. 5 runs per query.

| Query | Shards fetched (files) | Cold, median / min / max (ms) | Warm, median (ms) |
|---|--:|--:|--:|
| Space Needle | 8 | 929 / 899 / 1219 | 6 |
| 1600 Pennsylvania Ave Washington DC | 6 | 1090 / 860 / 1324 | 3 |
| coffee in austin | 5 | 1389 / 1066 / 1954 | 5 |
| 801 Broadway Seattle | 20 | 1866 / 1441 / 2051 | 11 |

Data fetched cold: 7.9 MB (Space Needle), 8.4 MB (the DC address and coffee in austin), 23.4 MB (801 Broadway Seattle, 20 shards). Network: a fast wired/Wi-Fi link to the public address:
8 MB range read in 0.47-0.50 s (about 16 MB/s), time to first byte 0.13-0.20 s. Load during these runs: 1-minute load 18 before and after.

Three of the four queries are under the 1.5 s cold target of US-17 on this link; "coffee in austin" (median 1.39 s, max 1.95 s) and the broad address query (1.87 s) are at or over it.
Cold time follows the bytes fetched: it is network-bound, not CPU-bound (warm is 3-11 ms). On a cellular link at a few MB/s the 8 MB of an ordinary query would take seconds.

## Load

| Moment | 1-minute load |
|---|--:|
| start | 9.8 |
| drive pass 1, before/after each run | 87 to 697 (median 248) |
| drive pass 2, before/after each run | 20 to 379 (median 95) |
| search runs | 18 |
| end | 20.3 |

Other agents' builds and simulators ran on the Mac throughout, so pass 2 is "lower load", not idle.

## Not done
- Search cold/warm was not measured inside the app on the simulator (no timing line in the app, UI automation not built); it is the app's search code in a command-line tool. A cellular or iPhone number is still missing.
- Not measured: a drive with the real voice on (muted by design), and any build other than the two compared.
- Only 6 runs per build per pass; the spread of single runs (reroute 133-332 ms in pass 2) is larger than the difference between medians.
