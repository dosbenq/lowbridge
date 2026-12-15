import SwiftUI

@main
struct LowbridgeApp: App {
    var body: some Scene {
        WindowGroup { MapScreen() }
    }
}

/// Full-screen offline map. The PMTiles file lives in Documents (see app/scripts/get_nc_tiles.sh).
struct MapScreen: View {
    @Environment(\.colorScheme) private var scheme
    @State private var showFPS = ProcessInfo.processInfo.arguments.contains("-fps")
    @State private var fps = FrameMeter.Reading()
    @State private var showAbout = false
    private let tiles = MapStyle.tilesURL

    var body: some View {
        if FileManager.default.fileExists(atPath: tiles.path) {
            MapView(dark: scheme == .dark, onFrame: showFPS ? { fps = $0 } : nil)
                .ignoresSafeArea()
                .overlay(alignment: .topLeading) {
                    Button(showFPS ? fps.text : "fps") { showFPS.toggle() }
                        .font(.caption.monospacedDigit())
                        .padding(6)
                        .background(.ultraThinMaterial, in: .rect(cornerRadius: 6))
                        .padding(.leading, 12)
                }
                .overlay(alignment: .topTrailing) {
                    Button { showAbout = true } label: { Image(systemName: "info.circle") }
                        .font(.title3)
                        .padding(8)
                        .background(.ultraThinMaterial, in: .circle)
                        .padding(.trailing, 12)
                }
                .overlay(alignment: .bottomTrailing) { Credits.link.padding(.bottom, 26) }
                .sheet(isPresented: $showAbout) { AboutView() }
        } else {
            ContentUnavailableView("No map file",
                                   systemImage: "map",
                                   description: Text("Copy \(tiles.lastPathComponent) into the app's Documents folder."))
        }
    }
}

/// Map credits, required by ODbL (OpenStreetMap) and the Protomaps basemap license. Shown on the map and in About.
enum Credits {
    static let osm = URL(string: "https://www.openstreetmap.org/copyright")!
    static let html = "<a href=\"https://www.openstreetmap.org/copyright\">© OpenStreetMap contributors</a>, <a href=\"https://protomaps.com\">Protomaps</a>"

    static var link: some View {
        Link(destination: osm) { Text("© OpenStreetMap contributors · Protomaps") }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(.ultraThinMaterial, in: .rect(cornerRadius: 4))
            .padding(.trailing, 12)
    }
}

struct AboutView: View {
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Lowbridge is an offline map of North Carolina. Routes that respect vehicle height, weight and time limits come in later versions.")
                }
                Section("Map credits") {
                    Link("© OpenStreetMap contributors", destination: Credits.osm)
                    Text("Map data is available under the Open Database License (ODbL).")
                        .font(.footnote).foregroundStyle(.secondary)
                    Link("Protomaps basemap", destination: URL(string: "https://protomaps.com")!)
                }
            }
            .navigationTitle("About")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
