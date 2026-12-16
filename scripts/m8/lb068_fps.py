#!/usr/bin/env python3
"""LB-068: summarise the app's `-fps` console log of a drive replay.

    python3 scripts/m8/lb068_fps.py <console log> [<console log> ...]

The app prints one line per 1 s window of continuous rendering, e.g.
`fps 60 fps · worst 18 ms · >25ms 0 lanestage t=1234.5`. The tag is empty in cruise, `lanestage` while lanes are drawn and
`lanestage-nolanes` in a lane moment under 80%; `t` is the end of the window (CACurrentMediaTime). The meter starts a new
window after any gap over 0.25 s between frames, so a stall leaves seconds with no line at all. `LANESTAGE on|off <id>
t=...` lines bracket each lane stage; within them, seconds without a window are counted as missing and as failing the
60 fps target. Prints, per tag, windows at 60 fps (and >= 58), the lowest window and the worst frame.
"""
import re
import sys
from collections import defaultdict

FPS = re.compile(r"^fps (\d+) fps · worst (\d+) ms · >25ms (\d+)\s*(\S*)\s*(?:t=([\d.]+))?")
STAGE = re.compile(r"^LANESTAGE (on|off) \S+(?:\s+t=([\d.]+))?")


def main(paths):
    groups = defaultdict(list)
    stage_s = 0.0
    for p in paths:
        on = None
        for line in open(p, errors="replace"):
            line = line.strip()
            if m := STAGE.match(line):
                if m[2] is None:
                    continue
                if m[1] == "on":
                    on = float(m[2])
                elif on is not None:
                    stage_s += float(m[2]) - on
                    on = None
            elif m := FPS.match(line):
                fps, worst, slow, tag = int(m[1]), int(m[2]), int(m[3]), m[4] or "cruise"
                if tag.startswith("t="):
                    tag = "cruise"
                groups[tag].append((fps, worst, slow))
    print("| windows | n | 60 fps | >= 58 fps | lowest | worst frame ms | windows with a frame > 25 ms |")
    print("|---|---|---|---|---|---|---|")
    for tag in ["lanestage", "lanestage-nolanes", "cruise"]:
        w = groups.get(tag)
        if not w:
            continue
        n = len(w)
        at60 = sum(f >= 60 for f, _, _ in w)
        at58 = sum(f >= 58 for f, _, _ in w)
        print(f"| {tag} | {n} | {at60} ({100 * at60 / n:.1f}%) | {at58} ({100 * at58 / n:.1f}%) | "
              f"{min(f for f, _, _ in w)} | {max(x for _, x, _ in w)} | {sum(s > 0 for _, _, s in w)} |")
    if stage_s:
        n = len(groups.get("lanestage", [])) + len(groups.get("lanestage-nolanes", []))
        missing = max(0, int(stage_s) - n)
        ok = sum(f >= 60 for f, _, _ in groups.get("lanestage", []) + groups.get("lanestage-nolanes", []))
        print(f"\nLane stage: {stage_s:.0f} s, {n} windows logged, {missing} seconds with no window (a stall over 0.25 s). "
              f"60 fps in {ok} of {n + missing} seconds ({100 * ok / max(n + missing, 1):.1f}%), missing seconds counted as failing.")


if __name__ == "__main__":
    main(sys.argv[1:])
