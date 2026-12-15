import Foundation
// Checks of VoicePrompts.swift's pure functions. Run: app/scripts/voice_prompts_test.sh
var fails = 0
func eq(_ a: String, _ b: String) { if a != b { fails += 1; print("FAIL: \(a) != \(b)") } }
eq(VoicePrompt.speakable("Merge onto I-40 E"), "Merge onto I 40 east")
eq(VoicePrompt.speakable("Take exit 4A toward NC-147 / US-15 W"), "Take exit 4A toward N C 147 / U S 15 west")
eq(VoicePrompt.speakable("Turn left onto West Chapel Hill Street"), "Turn left onto West Chapel Hill Street")
eq(VoicePrompt.distance(3219), "2 miles"); eq(VoicePrompt.distance(805), "half a mile"); eq(VoicePrompt.distance(402), "a quarter mile")
eq(VoicePrompt.distance(1609), "1 mile"); eq(VoicePrompt.distance(250), "800 feet"); eq(VoicePrompt.distance(60), "200 feet")
eq(VoicePrompt.text(instruction: "Take exit 4A toward Chapel Hill Street", type: "off_ramp", threshold: 805, last: false, d: 800), "In half a mile, take exit 4A toward Chapel Hill Street")
eq(VoicePrompt.text(instruction: "Take exit 4A toward Chapel Hill Street", type: "off_ramp", threshold: 200, last: true, d: 190), "Take exit 4A toward Chapel Hill Street")
eq(VoicePrompt.text(instruction: "Turn left onto Main Street", type: "turn", threshold: 805, last: false, d: 300), "In 1000 feet, turn left onto Main Street")  // first sighted close in
eq(VoicePrompt.text(instruction: "You have arrived", type: "arrive", threshold: 250, last: false, d: 240), "You have arrived")
eq("\(VoicePrompt.thresholds(legSpeed: 27))\(VoicePrompt.thresholds(legSpeed: 15))\(VoicePrompt.thresholds(legSpeed: 7))", "[3219.0, 805.0, 200.0][805.0, 120.0][250.0, 60.0]")
var s = Set<Double>(); let hw = VoicePrompt.thresholds(legSpeed: 27)
var seq: [String] = []
for d in [4000.0, 3300, 3100, 2000, 900, 700, 400, 190, 100] { if let t = VoicePrompt.due(thresholds: hw, spoken: &s, d: d) { seq.append("\(t)") } else { seq.append("-") } }
eq(seq.joined(separator: " "), "- - 3219.0 - - 805.0 - 200.0 -")  // each threshold once
s = []; eq(String(VoicePrompt.due(thresholds: hw, spoken: &s, d: 500)!), "805.0")  // first sight at 500 m: 2 mi skipped, half mile spoken
eq(String(describing: VoicePrompt.due(thresholds: hw, spoken: &s, d: 400)), "nil")
s = []; eq(String(describing: VoicePrompt.due(thresholds: hw, spoken: &s, d: 806)), "nil")  // first sight just above the half mile: it is spoken next fix
eq(String(VoicePrompt.due(thresholds: hw, spoken: &s, d: 790)!), "805.0")
print(fails == 0 ? "all passed" : "\(fails) failed"); if fails > 0 { exit(1) }
