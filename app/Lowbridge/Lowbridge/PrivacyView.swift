import SwiftUI

/// Settings > Privacy and history: a short summary of PRIVACY.md (LB-056), which is the full statement.
struct PrivacyView: View {
    static let policy = URL(string: "https://github.com/dosbenq/lowbridge/blob/main/PRIVACY.md")!

    var body: some View {
        List {
            Section {
                Text("Your exact location stays on this device. Lowbridge has no account, no analytics and no advertising.")
            }
            Section("Stored on this device") {
                Text("Saved places (recents, home, work, favourites), where you parked (saved by itself when the car's audio disconnects near your destination, or when you tap to save it), your learned turns (counts of the turns you took at junctions, no positions or times), your vehicle and route settings, voice mute, the map look, and the maps and road data you download.")
                Text("Nothing in this list is sent anywhere. Saved places, learned turns and downloaded regions are left out of iCloud and computer backups, so a restored phone starts without them. Your settings, including the vehicle profile, are part of a backup if you make one.")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("Clearing saved places or learned turns, or deleting a region, removes it here.")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("Motion recordings, only if you start one under Lane testing: motion sensors and GPS during a drive, with positions unless you turn them off. Kept on this phone, left out of backups, and sent nowhere unless you share a recording yourself.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Your drives") {
                Text("While you follow a route or use free drive, the app saves each drive: where and when it started and ended, the line you drove, speeds and stops. It stays on this iPhone, is left out of backups and leaves only if you share the spreadsheet. Turn it off or delete drives in Your drives.")
            }
            Section("Microphone and speech") {
                Text("When you tap the microphone button to plan a trip by voice, and for a few seconds when you report something on the road or the app asks if a report is still there. Your speech is turned into text on this iPhone; a trip is read by Apple's on-device model. No audio or text is sent anywhere or kept. If either is unavailable, the app says so.")
            }
            Section("Road reports") {
                Text("When a report server is set up, a report you make sends its kind, place, heading and time, and while you drive the app asks for the reports in the map squares around you and ahead on your route. No name, account or identifier is sent. The server sees your IP address and does not keep it. Voice is recognised on this phone. With no server, nothing is sent.")
            }
            Section("Siri") {
                Text("So that Siri can start a drive, iOS gets the names of your Home, Work and favourite places, not their positions. What you say to Siri is handled by Apple under your Siri settings.")
            }
            Section("Diagnostics") {
                Text("There is no crash reporter, analytics SDK or tracking in the app. Apple can show the developer crashes and hangs of people who allow it in Settings (Privacy & Security > Analytics & Improvements). The app also keeps Apple's daily performance and crash summaries and a few counters (routes, reroutes, arrivals) on this phone. Settings > Advanced > Send diagnostics shows them as text with no location, places or searches; they go nowhere unless you share them from the share sheet.")
            }
            Section("Network use") {
                Text("Search and routing run from files on the device, so they work with no connection. The map shows saved areas (regions you downloaded) first, then pieces it kept from earlier, and only then asks for new pieces (map tiles, road data for a route's area, search data for an area) from our own server (a Cloudflare R2 bucket): the request names the map area and nothing else, no account, no identifier. The server sees your IP address and the map area, as any web server would. Without a connection the map shows what is saved or kept, and a plain world map elsewhere.")
                Text("The pieces kept from earlier are in the map cache (About, Map cache): a size limit you can change, and a Clear button.")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("Weather ahead (on unless you turn it off in Settings): for a route on screen, the US National Weather Service is asked about places along it, each rounded to about 7 miles, with no account or identifier. It sees those places and your IP address.")
                Text("Besides the map pieces and road reports (above), the weather and live traffic (below), the only request the app makes itself is to the region manifest URL you set under Regions, and to the file addresses that manifest lists. There is none by default. Those requests carry no location, and your IP address is visible to that server.")
                Text("Live traffic is off unless you save your own TomTom key under Live traffic. Then each route asks TomTom for traffic map squares (about 8 km across) along its first 40 minutes, with your key and no position or identifier. They are kept in memory for about a minute at most and never stored. The traffic layer on the map asks for the squares in view too, about once a minute each while you drive or use the map (up to a few hundred an hour), and drops what it drew when TomTom's minute is up. No key or no connection: typical speeds, nothing sent.")
                Text("Tapping a credit link opens that page in Safari.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Link("Read the full privacy policy", destination: Self.policy)
            }
        }
        .navigationTitle("Privacy")
        .navigationBarTitleDisplayMode(.inline)
    }
}
