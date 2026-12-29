# Break reminders

On a long drive, one short spoken sentence, and nothing on the driving screen:

> "You've been driving for 2 hours, so a break is a good idea. The next rest area is about 12 minutes ahead."

## When

- After **2 hours** of driving without a real stop (Highway Code rule 91 asks for a break every two hours), then again only
  after another 2 hours.
- A **real stop** is 10 minutes or more with the car not moving, or not seen moving (the route ended and the car parked).
  Ending a route for a short stop does not start the clock over, and nor does a relaunch.
- Not when less than 20 minutes of the drive are left: the destination is the break.
- Only at a quiet moment: not with a turn prompt, a road warning, a coaching line or a question near, not while there are
  lanes to take, and not right after a turn. It waits for one.
- Not while the voice is muted. **Settings > Voice > Break reminders** turns it off.
- In free drive too, without naming a stop.

## Which stop is named

The exits of the next 30 miles (`docs/interfaces/exit_stops.md`): the first rest area or service area, else the first exit
with gas or food. Exits closer than 1.5 km, or 30 seconds, are too late to take. Off a freeway, with no data or with no
signal, the sentence is said without a stop. The fuel button's exit list is where a stop is added to the trip.

## Limits

- The app knows only the driving it has seen: a drive begun before the app was opened is not counted. It says nothing about
  how the driver feels.
- A stop of under 10 minutes does not count. Someone else taking over the wheel is not known to the app.
- The stops are only as good as OpenStreetMap, and opening hours are not checked.

`-breakAfter <seconds>` (launch argument) shortens the two hours for a demo.
