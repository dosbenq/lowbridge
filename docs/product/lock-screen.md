# The next turn on the Lock Screen

While a drive runs, the Lock Screen and the Dynamic Island show the next turn, so the driver does not have to unlock the phone or open
the app. It is an iOS Live Activity, drawn in the colors of the driving header.

## What it shows

- Lock Screen: the turn's arrow, the distance, the road ("Right on West Main Street"), the turn after it ("Then …") and the arrival time.
- Dynamic Island: the arrow and the distance; held open, the same as the Lock Screen.
- Off the route: "Finding a new route", with no turn or distance from the old one.
- At a stop: "Stop 1". At the end: "You have arrived" and the side of the street; it leaves by itself after 5 minutes, or on Done.
- When the app stops sending (closed, or no fixes for 3 minutes): the distance goes and it says "Not updating. Open Lowbridge."

There is nothing to press and no new switch in the app. iPhone Settings > Lowbridge > Live Activities turns it off. Destination names and
addresses are not shown; road names are, to anyone who can see the phone.

## How it works

- `app/Guidance` `LockScreenDirections` makes the words, `LockScreenPacer` says when to send them (tested).
- `app/Lowbridge/Lowbridge/DriveActivity.swift` starts, updates and ends the activity. Updates come from the same location fixes as the
  voice, so they continue with the screen locked. No push, no server.
- `app/Lowbridge/LiveActivity/` is the widget extension that draws it. It has no location, network or packages of its own.

## Limits

- iOS lets the app start it only while it is in front. A drive started by Siri with the phone locked shows it once the app is opened.
- Swiped away, it stays away until the next drive. iOS ends one after 8 hours; a new one starts the next time the app is in front.

## Signing with a free Apple ID

A Live Activity with local updates needs no paid capability, but the extension is a second bundle id
(`app.lowbridge.Lowbridge.LiveActivity`), which Xcode registers on the first signed build. So that build needs
`-allowProvisioningUpdates` with `DEVELOPMENT_TEAM=…` on the command line (which covers both targets). A free account can register 10
bundle ids in 7 days; the extension uses one.

If signing the extension fails, build the app without it. Everything else works as before:

    xcodebuild … LOWBRIDGE_LIVE_ACTIVITY=NO

**Not yet proved:** a signed build of either kind on a Mac, and the look on a real phone.
