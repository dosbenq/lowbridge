# Always showing the next turn

## The problem
Just after a turn, or just before one, a driver needs to know what comes next. Lowbridge had three gaps.

Measured on the 50 test trips in Durham (45 give a route, 424 turns), at planned speeds:

| | Before | Now |
|---|---|---|
| Turns after which the voice said nothing about the next one for over 10 s | 44% | 8% |
| ... for over 30 s | 27% | 1% |
| Turns with the following turn named on screen beforehand | 54% | all but the last before an arrival |
| Times "Then" pointed at a road changing its name instead of a turn | 17 | 0 |

The header also showed "Continue onto ..." with a straight arrow as the next maneuver when a road only changed its name (27 such
steps), which hid the real next turn.

## What it does now
- **Long road names.** Over 30 characters, the header and "Then" write a name as its sign does ("S DuSable Lake Shore Dr"), on two
  lines at most. The voice says it in full (`RoadName`).
- **Then row.** Under the turn on the header, all the way: arrow, a few words ("Left on Oak Street", "Exit 279") and how much later.
  Violet when it is within 400 m of the turn above, quiet when farther.
- **Name changes** are never shown in place of a turn. The distance runs to the real turn.
- **Spoken preview.** Once a turn is behind the car and the next prompt is still at least 8 s off: "In half a mile, turn left onto
  Oak Street", "Continue on I 40 west for 25 miles, then take exit 279", "Your destination is 2 miles ahead". Once per maneuver.
  It replaces the old "Continue on X for N miles" line for legs over 6 miles.
- **Tap the header** to hear both turns again (not while muted).

Turns already close together are still said as one, "turn right, then turn left" (unchanged).

## Why this shape
- A turn-by-turn display can show the second of two close turns too late to make it comfortably; drivers who can see it ahead can
  plan ([FHWA-RD-95-153](https://www.fhwa.dot.gov/publications/research/safety/95153/sec5c.cfm)). Hence "Then" is always there.
- The same review says to show only what is needed (direction, distance, road), and one source in it argues against showing more
  than the next step. Hence one short line, not a list, and loud only when the two turns are close.
- Users report the next step not appearing promptly in other apps
  ([Google Maps community](https://support.google.com/maps/thread/14622783/next-step-does-not-immediately-appear-during-turn-by-turn-navigation?hl=en)).

## Not done, and limits
- The numbers come from route geometry at planned speeds. No real drive and no traffic.
- The 8% left are mostly arrivals a short way after the last turn, which the arrival lines cover when the side of the street is known.
- The map draws the path through the turn on the header, not through the one after it.
- CarPlay still lists name changes as steps.
