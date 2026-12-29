import CoreLocation
import SwiftUI

/// NAV-10 (US-03): the first-run walk-through. Shown instead of the map, so iOS's location prompt (which the map would raise as soon as
/// it exists) comes after the explanation. The map and the rest of the app never depend on the answer: with location denied, search
/// and route preview still work.
enum Onboarding {
    static let key = "onboardingVersion"   // bump `current` to show the walk-through again after a change that matters
    static let current = 1

    /// Launches with any launch argument (benches, `-simDrive`, UI tests, `simctl launch ... -flag`) never show it; a real launch from
    /// the Home Screen has none. `-showOnboarding 1` forces it, with or without arguments.
    static var needed: Bool {
        let d = UserDefaults.standard
        if d.bool(forKey: "showOnboarding") { return true }
        if CommandLine.arguments.count > 1 { return false }
        return d.integer(forKey: key) < current
    }
    static func finish() { UserDefaults.standard.set(current, forKey: key) }
    static func reset() { UserDefaults.standard.set(0, forKey: key); UserDefaults.standard.set(false, forKey: helpAskedKey) }

    /// The one-time "How much help do you want while driving?" question. Asked by itself, so someone who has already seen
    /// the walk-through gets it too. Same rule as above: never on a launch with arguments, unless `-askDriveHelp 1`.
    static let helpAskedKey = "driveHelpAsked"
    static var helpNeeded: Bool {
        let d = UserDefaults.standard
        if d.bool(forKey: "askDriveHelp") { return true }
        if CommandLine.arguments.count > 1 { return false }
        return !d.bool(forKey: helpAskedKey)
    }
}

/// The app's root: the walk-through once, then the map.
struct RootView: View {
    @State private var onboarding = Onboarding.needed
    @State private var askHelp = Onboarding.helpNeeded
    var body: some View {
        if onboarding {
            OnboardingView { Onboarding.finish(); onboarding = false }
        } else if askHelp {
            DrivingHelpChoice(button: "Continue") { UserDefaults.standard.set(true, forKey: Onboarding.helpAskedKey); askHelp = false }
        } else {
            MapScreen()
        }
    }
}

/// Asks for When-In-Use location once, and reports when iOS has an answer (allow or deny).
@MainActor final class LocationAsk: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var done: (() -> Void)?
    func ask(_ done: @escaping () -> Void) {
        guard manager.authorizationStatus == .notDetermined else { done(); return }
        self.done = done
        manager.delegate = self
        manager.requestWhenInUseAuthorization()
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager.authorizationStatus != .notDetermined else { return }
        Task { @MainActor in self.done?(); self.done = nil }
    }
}

struct OnboardingView: View {
    let finished: () -> Void
    @State private var page = 0
    @State private var asking = false
    @State private var location = LocationAsk()

    private struct Page { let symbol: String; let title: String; let text: String; let button: String }
    private let pages = [
        Page(symbol: "map", title: "Maps and routes that work offline",
             text: "Lowbridge plans routes that respect your vehicle's height, weight and limits. Maps, search and routing run from data stored on your iPhone, so they keep working without a signal.",
             button: "Next"),
        Page(symbol: "location", title: "Your location stays on this iPhone",
             text: "Lowbridge uses your location to show where you are, start routes from there and follow guidance. Your drives, with the line you drove, are saved on this iPhone unless you turn that off in Your drives. Your exact position is not sent anywhere; the weather forecast asks about places along your route, rounded to about 7 miles. If you say no, search and route preview still work; you can change this in Settings at any time.",
             button: "Continue"),
        Page(symbol: "exclamationmark.triangle", title: "Routes are best effort",
             text: "Map data and restrictions can be wrong or out of date. Always obey road signs and your own judgement, especially for height, weight and closures, and set your destination before you drive. Lowbridge is not for emergency use.",
             button: "I understand"),
    ]

    var body: some View {
        let p = pages[page]
        VStack(spacing: 24) {
            Spacer(minLength: 0)
            Image(systemName: p.symbol).font(.system(size: 64)).foregroundStyle(Theme.go.color)
                .accessibilityHidden(true)
            Text(p.title).font(.title.bold()).multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(p.text).font(.body).multilineTextAlignment(.center).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                ForEach(0..<pages.count, id: \.self) { Circle().fill($0 == page ? Theme.go.color : Color.secondary.opacity(0.3)).frame(width: 8, height: 8) }
            }
            .accessibilityElement(children: .ignore).accessibilityLabel("Step \(page + 1) of \(pages.count)")
            Button(action: advance) {
                Text(p.button).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent).disabled(asking)
        }
        .padding(24)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .animation(.default, value: page)
    }

    private func advance() {
        if page == 1 {  // the explanation is on screen: now iOS may ask
            asking = true
            location.ask { asking = false; page = 2 }
        } else if page < pages.count - 1 {
            page += 1
        } else {
            finished()
        }
    }
}

/// App version and build, for About.
enum AppInfo {
    static var version: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "?") (\(i?["CFBundleVersion"] as? String ?? "?"))"
    }
}

/// Settings > About Lowbridge > Licences: everything we ship or fetch under a licence that asks for a notice.
struct LegalView: View {
    private static let maplibre = """
        MapLibre Native, BSD 2-Clause License

        Copyright (c) 2021 MapLibre contributors
        Copyright (c) 2018-2021 MapTiler.com
        Copyright (c) 2014-2020 Mapbox

        Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

        * Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
        * Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.

        THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
        """

    private static var notoOFL: String {
        Bundle.main.url(forResource: "OFL", withExtension: "txt", subdirectory: "MapAssets").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            ?? "Noto Sans, SIL Open Font License 1.1: https://openfontlicense.org"
    }

    var body: some View {
        List {
            Section("Safety") {
                Text("Lowbridge's routes are best effort. Map data and restrictions can be wrong or out of date. Obey road signs and use your own judgement. Not for emergency use.")
                    .font(.footnote)
            }
            Section("Map and place data") {
                Link("OpenStreetMap contributors (ODbL)", destination: Credits.osm)
                Link("Overture Maps Foundation places (CDLA-Permissive-2.0)", destination: Credits.overture)
                NavigationLink("Place data licences") { DataLicensesView() }
                Link("Protomaps basemap", destination: URL(string: "https://protomaps.com")!)
                Text(Look.terrainCredit + " (AWS Terrain Tiles, Terrain look only).").font(.footnote).foregroundStyle(.secondary)
            }
            Section("Live traffic") {
                Text("Traffic data © TomTom. Used only if you save your own TomTom API key, under TomTom's terms: it is shown on the route and not stored.")
                    .font(.footnote).foregroundStyle(.secondary)
                Link("TomTom", destination: URL(string: "https://www.tomtom.com")!)
            }
            Section("Car on the map") {
                Text("The sports car is rendered from \u{201C}Car Concept\u{201D} by Eric Chadwick, \u{00A9} 2024 Darmstadt Graphics Group GmbH, which is based on a public domain model by Unity Fan. We removed its logos, number plate and interior, changed its materials and rendered it as pictures. The other markers are our own.")
                    .font(.footnote).foregroundStyle(.secondary)
                Link("Car Concept (CC BY 4.0)", destination: URL(string: "https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/CarConcept")!)
                Link("Creative Commons Attribution 4.0", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
            }
            Section("Software and fonts") {
                NavigationLink("MapLibre Native (BSD 2-Clause)") { text("MapLibre Native", Self.maplibre) }
                NavigationLink("Noto Sans (SIL OFL 1.1)") { text("Noto Sans", Self.notoOFL) }
            }
            Section {
                Link("Privacy policy", destination: PrivacyView.policy)
            }
        }
        .navigationTitle("Licences and credits")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func text(_ title: String, _ body: String) -> some View {
        ScrollView { Text(body).font(.footnote.monospaced()).textSelection(.enabled).padding() }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }
}
