# Lowbridge on your iPhone: first drive (one page)

Nothing here needs a paid Apple developer account. **Nobody has run the app on a real phone yet**: you are the first test of GPS, the speaker, the mount and mobile data. Write down anything odd.

## Install (once, about 20 minutes)
Apple confirms (Compare Memberships page): a free Apple Account can install through Xcode's Personal Team; the install lasts **7 days**; up to 3 apps per device. The other steps below are **unconfirmed** (Apple's pages did not load for us; written from what we know of Xcode and iOS 16+): follow what Xcode and the phone say if names differ.
1. Xcode: open `app/Lowbridge/Lowbridge.xcodeproj`; Settings, Accounts, add your Apple ID.
2. Target Lowbridge, Signing & Capabilities: automatic signing, Team = your name (Personal Team). If the bundle identifier is taken, add something of your own to its end.
3. Plug in the iPhone, tap Trust. Phone: Settings, Privacy & Security, Developer Mode on (restarts; the switch may only show after a first run from Xcode).
4. Scheme set to **Release**, pick your iPhone, Run. If the phone says "Untrusted Developer": Settings, General, VPN & Device Management, your Apple ID, Trust.
5. After 7 days the app stops opening: plug in and press Run again (renew before a trip, not on the way).

## At home on Wi-Fi
- Open the app, allow location (While Using; "Always" keeps guiding with the screen off).
- **After every new install, open it once on Wi-Fi** so saved trips and areas are checked and repaired; wait until nothing says downloading or repairing. Download your area on Wi-Fi.
- Voice on, phone volume up; plan a short test route and listen to the first instruction.
- Parked: in a trip with several stops, **reorder the stops in the trip sheet with slow and quick drags**, a few times each, and note any drag that does not take.

## Walk, then drive
- Walk around the block with a route to a place a few streets away: does the dot stay on your street, do turns and voice come on time?
- First drive: 10 to 20 minutes, daylight, roads you know, a mount, phone on the car charger. **A passenger if possible** (they watch the screen and write notes); alone, never look at the app while moving.
- Connect Bluetooth or aux **before** pressing Start. **Set the route while parked**; never type or tap while driving.
- **Road signs, lights and police always win over the app.** If it says turn and a sign says no turn, do not turn.

## Look at, and note
Dot on your road (also under bridges)? Turn cards and voice on time, right street names? Speed limit like the signs? Arrival time like reality? Lane hints right? After a deliberate wrong turn: how long until it plans again? At the end: "arrived", right side of the street, parking nearby?
For anything odd write **where, time, what you expected, what happened**, and take a screenshot (side button + volume up; not with your home address). Especially: wrong turn or limit, silent or late voice, jumping dot, freeze or crash, slow route, hot phone, fast battery drain.
Afterwards, on Wi-Fi, open the app once more. After a crash note the time; the phone keeps a log (Settings, Privacy & Security, Analytics & Improvements, Analytics Data, "Lowbridge").
