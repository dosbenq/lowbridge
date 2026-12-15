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
        } else {
            ContentUnavailableView("No map file",
                                   systemImage: "map",
                                   description: Text("Copy \(tiles.lastPathComponent) into the app's Documents folder."))
        }
    }
}
