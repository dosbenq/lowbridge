# New-driver coaching: cue script

Status: the sounds, lines and picture cards below were approved on 2026-12-25. They are in `CoachScript.swift` (what) and `MomentCoach.swift` (when), in `app/Guidance`.

**Not for public release as written.** The state rules below were read from page summaries, not the full laws. Before any public release every rule, card and voice line needs a full re-read of the law of each state it is used in, by a person. Until then the cues use only wording that tells the driver to wait or check when unsure.

## Levels
- **Proficient** (default): no coaching. Guidance is exactly as it is.
- **New to US driving**: turn prompts as they are, plus only what is different in the US: right on red, yielding on a plain green left, all-way stops. A rule card the first time a situation comes up.
- **Beginner**: sounds, short lines and picture cards at every hard moment, rule cards, "what to expect" before the drive, a 20-second recap after.

## Rules for every cue
1. The app never says it is safe, clear or okay to go. It says what to do with the car or where to look, and leaves the decision with the driver.
2. Nothing is said in the turn itself. A line that finds no room is dropped, never said late. "Where to look" goes ahead of anything else.
3. A line said while moving is 10 words or fewer. A card is one picture and a few words, not a paragraph.
4. When the map doesn't know something (a no-turn-on-red sign, a green arrow, an all-way stop), the line says what to look for and what to check, then the general rule. It never guesses.
5. Where we haven't checked a state, use the wording that is right everywhere. State wording only for the states in the table at the bottom.
6. Detail goes on the rule card or in the "before" summary, not in the voice line.

## The four sounds
| Sound | Heard as | Means |
|---|---|---|
| Get ready | two rising notes | something to do with the car: signal, slow down, move over |
| Slow down | two falling notes | a sign, tracks or a school ahead |
| Look | a double knock from the left, the right or both sides | check that side; the edge of the screen glows there too |
| On track | a soft chord | the turn is behind you and you are on the route |

The speaker button goes from voice and sounds, to sounds only, to off. The cards show in all three. Proficient keeps its two states. `Artwork/coach/sounds.py` makes the sounds and `pictures.mjs` the pictures.

## When (Beginner)
1. **Get ready**, about 9 seconds before (exits, merges and splits 14): what to do with the car. It takes the place of the last turn prompt. The route line turns amber from here to the place to slow down for, except on a highway.
2. **Look**, about 5 seconds before (7): where to look, in order. If there was no room for "get ready", this line starts with the turn: "Turn right. People first. ..."
3. **Standing** at the light or the line: one more line, once. When the car moves off again, the knocks repeat without words.
4. **On track**, once the car is past the turn and on the route.

One place at a time: nothing is said or shown about a turn, exit or sign while another one is still ahead of it.

| Moment | Get ready | Look | Standing there |
|---|---|---|---|
| Right turn at a light | "Turn right at the light. Signal, and slow down." | "People first. Then cars from the left." | "If it's red, look for a No Turn on Red sign. Not sure? Wait for green." In New York City: "New York City has no right on red. Wait for green." |
| Left turn at a light | "Turn left at the light. Signal, and slow down." | "Oncoming cars first. Then people." | "On a plain green light, oncoming cars still go first." |
| Turn with no light | "Turn right. Signal, and slow down." | as above; left at the end of a road: "Cars both ways. Then people." | |
| All-way stop | "All-way stop ahead. Slow down." | "Stop fully. First to stop goes first." | "Look left. Right. And left again." |
| Stop sign | "Stop sign ahead. Slow down." | "Stop fully. Look left, right, and left again." | |
| Yield sign | "Yield ahead. Slow down." | "Be ready to stop. Look left." | |
| Roundabout | "Roundabout. Slow down. Take the second exit." | "Look left. Yield to the circle." | |
| Merge | "Merging soon. Signal, and match their speed." A ramp that joins from the left: "Signal right, ..." | "Mirror. Then over your shoulder." | |
| Exit | "Exit 12 is next. Signal right." Without a number: "Your exit is next. ..." | "Mirror. Then over your shoulder." | |
| Split | "Keep left at the split." | "Mirror. Then over your shoulder." | |
| Lane change (lane known) | "Move one lane right." | "Mirror. Then over your shoulder." | |
| U-turn | "Make a U-turn. Signal, and slow down." | "Look for a No U-Turn sign. Then oncoming cars." | |
| Railroad crossing | "Railroad tracks ahead. Slow down." | "Look both ways. Never stop on the tracks." | |
| School zone | "School zone. Slow down." | "Watch for children near the road." | |
| Speed bump | sound and picture only | | |
| Light straight ahead | first of a trip: "Light ahead. Be ready to stop." Later ones: the look sound, at most every 20 seconds | | |
| Missed turn | "That's okay. Keep going. I'm finding a new way." | | |

## Situations: what the map knows, and the rule cards
"Map" says what the engine/app already has: **yes** = detected now, **partly** = only where OSM has the tag, **no** = not in our data.

| # | Situation | Map | Look for | Check | Card text |
|---|---|---|---|---|---|
| 1 | Right turn at a signal (may be red) | signal: yes; no-turn-on-red sign: no | A NO TURN ON RED sign near the signal, maybe with hours; the light colour | Pedestrians in the crosswalk, cars coming from the left, bikes beside you | "If the light is red, come to a full stop at the line. Look for a NO TURN ON RED sign. If there is none, turn right only after you have checked for people crossing and for cars coming from your left, and only when you can go without cutting anyone off. If you are not sure, wait for green." |
| 1b | Same, in New York City | city: yes (route position) | A sign that permits it | n/a | "In New York City, right on red is not allowed unless a sign says it is. Wait for green." |
| 2 | Left turn at a signal (may be red, one-way onto one-way) | signal: yes; one-way: yes | A sign that allows left on red from a one-way street | n/a | "Some states allow a left turn on red, usually only from a one-way street onto a one-way street, after a full stop, if no sign forbids it. Not in New York City. If you are not sure, wait for green." |
| 3 | Left turn across oncoming traffic | turn: yes; protected arrow: no | Oncoming cars and bikes; people crossing; whether your signal shows a plain green or an arrow | Gap in oncoming traffic; people in the crosswalk | "On a plain green light, oncoming cars go first. Pull forward, keep wheels straight, and turn only when there is a gap. With a green arrow, still check the crosswalk. Never turn left just because the car behind you is waiting." |
| 4 | Stop sign (may be all-way) | stop: yes; all-way: partly | An ALL WAY plaque; other cars at the stop line | Who arrived first; cross traffic | "Stop completely at the line, even if nothing is coming. At an all-way stop, the first car to arrive goes first. If two arrive together, the driver on the left gives way to the driver on the right. A driver turning left gives way to a car coming straight. If it's unclear, let the other driver go first." |
| 5 | Yield sign | give-way: yes | Traffic from the side or ahead | Gap in that traffic | "Slow down and be ready to stop. Go only when you will not make another driver brake." |
| 6 | Traffic signal ahead | signal: yes | Light colour; yellow | Distance to the line | "A yellow light means stop if you can do so safely. A red light means stop at the line. Never stop in the middle of the intersection." |
| 7 | Roundabout | roundabout and exit number: yes | Cars already in the circle (they come from your left); crosswalks | A gap; your lane | "Slow down, give way to traffic already in the circle, then enter to the right and go counter-clockwise. Don't stop inside it. Signal right when you leave. In a two-lane roundabout, pick your lane before you enter." |
| 8 | Merging onto a highway | ramp and merge: yes | A gap in the lane beside the ramp | Mirror, then a quick look over your shoulder | "Use the ramp to speed up to the speed of the highway. Signal, find a gap, and merge. Cars already on the highway have the right of way. Don't stop on the ramp unless you must." |
| 9 | Highway exit | exit and lanes: yes | The exit sign and lane | Mirror and blind spot before moving over | "Signal early, move into the exit lane, then slow down on the ramp, not on the highway. If you miss the exit, keep going; the app will find another route." |
| 10 | Lane change for a turn | lane guidance: yes | Gap in the next lane | Mirror and blind spot | "Signal, check your mirror and over your shoulder, then move over one lane at a time." |
| 11 | School zone | partly (school-hours limits and hazard tags) | Posted hours or flashing lights; crossing guards; children | Your speed against the posted limit | "Slow down when the school-zone sign says so. Stop for people in the crosswalk." The app only knows school zones where the map has them, so also look for the sign. |
| 12 | School bus | no | Red flashing lights, extended stop arm | n/a | "When a school bus shows red flashing lights and a stop arm, stop. On a road without a divider, stop in both directions. On a divided road, rules differ by state; if you are not sure, stop. Stay stopped until the lights go off and the bus moves." |
| 13 | Railroad crossing | yes | Lights, gates, trains | Never stop on the tracks | Existing warning, plus: "Never stop on the tracks. If the gates are down, wait." |
| 14 | Speed bump / traffic calming | yes | n/a | n/a | One line only. |

Also already detected, no new coaching: speed limits, speed cameras, other hazards. Left as they are.

## Before and after (Beginner)
- **Before:** "On this route: 2 left turns across traffic, 1 roundabout, 1 highway merge." Tap a name for its card.
- **After:** the same list with the ones that came up, each with its card link. 20 seconds, no scoring, no blame.

## State wording checked so far
Everything else uses the default wording above.

| State | Rule | Source (summarized; a person should re-read before release) |
|---|---|---|
| New York (NYC only) | Right and left on red banned in cities of 1,000,000+ unless a sign allows it; elsewhere in NY allowed after a stop unless a sign forbids | [NY VTL 1111](https://law.justia.com/codes/new-york/2021/vat/title-7/article-24/1111/) |
| North Carolina | Four-way tie: the driver on the left gives way to the driver on the right; yield to a car already in a traffic circle | [UNC School of Government](https://www.sog.unc.edu/blogs/nc-criminal-law/who-has-right-way) (G.S. 20-155) |
| California | Right on red after a stop unless prohibited; four-way: first to arrive, tie goes to the right; roundabout: yield to traffic inside | [CA Driver's Handbook](https://www.dmv.ca.gov/portal/driver-handbook/laws-and-rules-of-the-road/) |

School-bus rules for divided roads and local right-on-red bans exist in many places; the app uses the "if unsure, stop / wait" wording until a state is checked ([NHTSA](https://www.nhtsa.gov/school-bus-safety/reducing-illegal-passing-school-buses)).
