import CoreLocation
import LowbridgeRegions
import SwiftUI

/// WW-19: where navigation and search work, and whether the map is looking at somewhere they do not.
///
/// The shape comes from `world.json`, the manifest at the bucket root (`scripts/ww/publish_basemap.sh`): a copy cached in
/// Caches (written when the app reads the manifest), else the coverage-only default bundled in `MapAssets/world.default.json`.
/// Adding a country is a data change: a new `basemaps` entry with its own `coverage`.
@MainActor @Observable
final class WorldCoverage {
    static let shared = WorldCoverage()
    static var cachedManifestURL: URL { URL.cachesDirectory.appending(path: "world.json") }

    private(set) var coverage = Coverage([])
    /// Where the map looks, kept by the map view. Not observed: a pinch moves it every frame, and only the flip of
    /// `viewOutside` should redraw SwiftUI.
    @ObservationIgnored private var viewCenter: CLLocationCoordinate2D?
    /// Centre of the map as last drawn: what search calls "near" before there is a location fix.
    var mapCenter: CLLocationCoordinate2D? { viewCenter }
    var mapZoom: Double? { viewCenter == nil ? nil : viewZoom }
    @ObservationIgnored private var viewZoom = 0.0
    /// Zoomed in past the world skeleton (z6) on somewhere outside the coverage: the map has no more detail than the skeleton,
    /// and routing and search have no data. Drives the banner, the search note and the route panel hint. Set only when it flips.
    private(set) var viewOutside = false

    init() { reload() }

    /// The manifest the app last read, else the bundled default. A manifest that does not parse is ignored.
    func reload() {
        let bundled = Bundle.main.url(forResource: "world.default", withExtension: "json", subdirectory: "MapAssets")
        for url in [Self.cachedManifestURL, bundled].compactMap({ $0 }) {
            if let data = try? Data(contentsOf: url), let m = try? WorldManifest.decode(data), !m.coverage.isEmpty {
                coverage = m.coverage
                update()
                return
            }
        }
    }

    /// With no shape to check against (it failed to load) everything counts as covered: never block the US on a bad file.
    func contains(_ c: CLLocationCoordinate2D) -> Bool { coverage.isEmpty || coverage.contains(lat: c.latitude, lon: c.longitude) }

    func viewChanged(center: CLLocationCoordinate2D, zoom: Double) {
        viewCenter = center; viewZoom = zoom
        update()
    }

    private func update() {
        guard let c = viewCenter else { return }
        let outside = viewZoom > OutsideCoverage.bannerZoom && !contains(c)
        if outside != viewOutside { viewOutside = outside }
    }
}

/// The small banner over the map outside the coverage.
struct OutsideCoverageBanner: View {
    var body: some View {
        Label(OutsideCoverage.banner, systemImage: "globe")
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.regularMaterial, in: .capsule)
            .overlay(Capsule().strokeBorder(.secondary.opacity(0.25)))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isStaticText)
            .transition(.opacity)
    }
}
