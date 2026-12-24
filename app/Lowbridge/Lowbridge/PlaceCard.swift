import CoreLocation
import LowbridgeEngine
import LowbridgePlaces
import LowbridgeRegions
import LowbridgeSearch
import Observation
import SwiftUI

/// NAV-21 (US-18, US-19): a place the driver tapped or dropped a pin on, and the card that offers what to do with it.
struct PickedPlace: Equatable {
    enum Kind: String { case poi, place, building, road, pin }
    var kind: Kind
    var lat: Double, lon: Double
    /// What the map or the search layer calls it (nil for a building without a name, a dropped pin).
    var name: String?
    /// "Stadium", "Residential road", "Building": the data's own category, made readable.
    var category: String?
    /// "123 Main Street, Durham NC": the nearest door from the search layers; else the street from the road graph with the town; else nil.
    var address: String?
    /// Only what the data has. The search layers and the map tiles carry no hours, phone or website today, so these stay nil until a source does.
    var hours: String?, phone: String?, website: String?
    /// A credit line some data requires (places from Overture Maps).
    var credit: String?
    /// A charger's plugs and speed as far as the data has them; nil for any other place.
    var charger: String?
    /// The address lookup is still running.
    var resolving = true
    /// Why the address is missing when a layer is not published (`LayerAvailability`).
    var layerNote: String?

    var coord: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
    /// The card's heading: its name, else what it is.
    var title: String { name ?? (kind == .road ? "Road" : kind == .building ? "Building" : "Dropped pin") }
    /// What a route to it, a stop or a saved place is called: its name, else its address, else the heading.
    var routeName: String { name ?? address ?? title }
    var place: Place { Place(name: routeName, coord: coord) }
}

/// Runs `op`, or gives up with nil after `seconds`: a lookup that needs shards must not keep the card waiting when there is no connection.
func withinSeconds<T: Sendable>(_ seconds: Double, _ op: @escaping @Sendable () async -> T?) async -> T? {
    await withTaskGroup(of: T?.self) { g in
        g.addTask { await op() }
        g.addTask { try? await Task.sleep(for: .seconds(seconds)); return nil }
        let first = await g.next() ?? nil
        g.cancelAll()
        return first
    }
}

/// The place the card shows. One for the whole app, like `RouteModel`.
@MainActor @Observable
final class PlacePick {
    static let shared = PlacePick()
    private(set) var current: PickedPlace?
    /// Bumped with every change of `current`, so the map redraws its pin only then.
    private(set) var version = 0
    /// A line shown over the route panel for a few seconds ("Start set to ...").
    private(set) var note: String?
    @ObservationIgnored private var lookup: Task<Void, Never>?
    @ObservationIgnored private var noteTask: Task<Void, Never>?
    private var model: RouteModel { RouteModel.shared }

    /// A tap on the map. The card opens for what the style drew there; with nothing drawn, for a place of the search layers under the
    /// finger (a saved area without map labels), else for a road of the graph; a tap on nothing closes the card.
    func tap(_ t: MapTap) {
        guard !model.navigating else { return }
        if let f = t.feature {
            let kind: PickedPlace.Kind = { switch f.kind { case .poi: .poi; case .place: .place; case .building: .building; case .road: .road } }()
            var p = PickedPlace(kind: kind, lat: t.coord.latitude, lon: t.coord.longitude, name: f.name ?? (kind == .road ? f.ref : nil), category: Self.words(f.detail, kind))
            if kind == .building, p.category == "Yes" { p.category = "Building" }
            show(p)
            return
        }
        lookup?.cancel()
        lookup = Task {
            let c = LowbridgeSearch.Coordinate(lat: t.coord.latitude, lon: t.coord.longitude)
            if let n = await withinSeconds(4, { try? await PlaceSearch.shared.ready().place(at: c, withinM: 40) }), !Task.isCancelled {
                var p = PickedPlace(kind: .poi, lat: n.result.location.lat, lon: n.result.location.lon, name: n.result.name, category: n.category)
                p.credit = n.result.attribution
                if n.result.poi?.amenity == "charging_station" { p.charger = ChargerInfo.line(ChargerDirectory.info(osm: n.result.osm)) }
                return show(p)
            }
            if !Task.isCancelled, let r = roadAt(t.coord, within: 25, allowUnnamed: true) {
                return show(PickedPlace(kind: .road, lat: t.coord.latitude, lon: t.coord.longitude, name: r.isEmpty ? nil : r, category: "Road"))
            }
            if !Task.isCancelled { clear() }
        }
    }

    /// A long-press: a pin with the address under it from the reverse lookup.
    func drop(_ c: CLLocationCoordinate2D) {
        guard !model.navigating else { return }
        show(PickedPlace(kind: .pin, lat: c.latitude, lon: c.longitude))
    }

    func clear() { lookup?.cancel(); current = nil; version += 1 }

    /// "Details" on a search result: the same card as a tap on the map.
    func show(hit: PlaceSearch.Hit) {
        var p = PickedPlace(kind: .poi, lat: hit.coord.latitude, lon: hit.coord.longitude, name: hit.name, category: nil)
        p.credit = hit.credit
        p.charger = hit.charger
        show(p)
    }

    private func show(_ p: PickedPlace) {
        lookup?.cancel()
        current = p; version += 1
        let key = p
        // the road under the point first (instant, from the graph); the nearest door replaces it when the address layers answer
        if p.kind == .pin || p.kind == .building, let street = roadAt(p.coord, within: 40) {
            current?.address = street; version += 1
        }
        lookup = Task {
            let c = LowbridgeSearch.Coordinate(lat: p.lat, lon: p.lon), radius: Double = p.kind == .pin ? 150 : 60
            let finder = await PlaceSearch.shared.ready()
            let d = await withinSeconds(6) { await finder.describe(at: c, withinM: radius) } ?? finder.locality(at: c)
            guard !Task.isCancelled, current?.lat == key.lat, current?.lon == key.lon else { return }
            var q = current!
            // a charger tapped on the map: its plugs are keyed by the search layer's id for it
            if q.charger == nil, q.kind == .poi, q.category?.lowercased().contains("charging") == true,
               let n = await withinSeconds(4, { try? await finder.place(at: c, withinM: 40) }), n.result.poi?.amenity == "charging_station" {
                guard !Task.isCancelled, current?.lat == key.lat, current?.lon == key.lon else { return }
                q.charger = ChargerInfo.line(ChargerDirectory.info(osm: n.result.osm))
            }
            // the nearest door, else the road under the point from the graph (fallback of US-19 when the address layers have nothing)
            let street = d.door == nil ? roadAt(p.coord, within: 40) : nil
            q.address = d.line(street: street) ?? [d.town, d.state].compactMap { $0 }.joined(separator: " ").nilIfEmpty.map { "Near \($0)" } ?? q.address
            if d.door == nil, street == nil { q.layerNote = Self.layers().message(for: LayerAvailability.searchUS) }
            q.resolving = false
            current = q; version += 1
        }
    }

    /// The name of the graph road within `m` metres of a point; nil without a graph, or with no named road there.
    private func roadAt(_ c: CLLocationCoordinate2D, within m: Double, allowUnnamed: Bool = false) -> String? {
        guard let g = model.engine?.graph, let m0 = model.matcher else { return nil }
        // the nearest edge that has a name (or a ref): an unnamed service road beside a named one must not hide it
        for r in m0.roads(near: c.latitude, c.longitude, radius_m: m) {
            let n = g.displayRoad(r.edge)
            if !n.isEmpty { return n }
        }
        // `allowUnnamed`: a road is there (an unnamed service road), answer with an empty name
        return allowUnnamed && !m0.roads(near: c.latitude, c.longitude, radius_m: m).isEmpty ? "" : nil
    }

    static func layers() -> LayerAvailability {
        LayerAvailability(manifest: (try? Data(contentsOf: TileSource.manifestURL)).flatMap { try? WorldManifest.decode($0) }, appVersion: AppInfo.version)
    }

    static func words(_ s: String?, _ kind: PickedPlace.Kind) -> String? {
        guard let s, !s.isEmpty else { return nil }
        var t = s.replacingOccurrences(of: "_", with: " ").capitalized
        if kind == .road { t = ["Highway": "Highway", "Major Road": "Major road", "Minor Road": "Minor road", "Other": "Road", "Path": "Path"][t] ?? t }
        return t
    }

    // MARK: what the card's buttons do

    func directions() {
        guard let p = current else { return }
        model.setDestination(p.coord, name: p.routeName)
        clear()
    }

    func walk() {
        guard let p = current else { return }
        WalkSession.shared.plan(to: p.coord, name: p.routeName)
    }

    /// "Directions from here": the start of the route is this place; with a destination chosen the route is made again.
    func directionsFromHere() {
        guard let p = current else { return }
        model.start = p.coord; model.overlayVersion += 1
        if model.destination != nil { Task { await model.compute() } }
        say(model.destination == nil ? "Start set to \(p.routeName). Search or tap a destination." : "Start set to \(p.routeName)")
        clear()
    }

    func addStop() {
        guard let p = current, model.destination != nil else { return }
        model.addStop(p.coord, name: p.routeName)
        clear()
    }

    func toggleSave() {
        guard let p = current else { return }
        PlacesStore.shared.toggleFavourite(p.place)
        version += 1
    }

    private func say(_ s: String) {
        note = s
        noteTask?.cancel()
        noteTask = Task { try? await Task.sleep(for: .seconds(7)); if !Task.isCancelled { note = nil } }
    }
}

/// The card: name, what it is, address, distance, what the data knows, and the actions. "Directions" is the main button.
struct PlaceCard: View {
    var pick: PlacePick
    var model: RouteModel
    private let store = PlacesStore.shared

    var body: some View {
        if let p = pick.current {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: Self.symbol(p)).font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Theme.catTrip.color.gradient, in: .rect(cornerRadius: 14, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.title).font(Theme.Text.heading).minimumScaleFactor(0.7).lineLimit(2)
                            .accessibilityIdentifier("placeCardTitle")
                        let about = [p.category, distance(p)].compactMap { $0 }.joined(separator: " · ")
                        if !about.isEmpty { Text(about).font(Theme.Text.secondary).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 4)
                    Button { pick.clear() } label: { Image(systemName: "xmark.circle.fill").font(.title2).minTap() }
                        .foregroundStyle(.secondary).accessibilityLabel("Close")
                }
                if let h = p.hours { Label(h, systemImage: "clock").font(Theme.Text.secondary.weight(.semibold)) }
                if let e = p.charger {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(e, systemImage: "bolt.car.fill").font(Theme.Text.secondary.weight(.semibold)).accessibilityIdentifier("placeCardCharger")
                        Text(ChargerInfo.caveat).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if let a = p.address { Label(a, systemImage: "mappin.and.ellipse").font(Theme.Text.secondary).accessibilityIdentifier("placeCardAddress") }
                else if p.resolving { Label("Finding the address…", systemImage: "mappin.and.ellipse").font(Theme.Text.secondary).foregroundStyle(.secondary) }
                else if p.address == nil { Label(String(format: "%.5f, %.5f", p.lat, p.lon), systemImage: "mappin.and.ellipse").font(Theme.Text.secondary).foregroundStyle(.secondary).accessibilityIdentifier("placeCardAddress") }
                if let n = p.layerNote, p.address == nil, !p.resolving { Text(n).font(Theme.Text.minimum).foregroundStyle(.secondary) }
                if let t = p.phone, let u = URL(string: "tel:" + t.filter { $0.isNumber || $0 == "+" }) { Link(destination: u) { Label(t, systemImage: "phone") }.font(Theme.Text.secondary) }
                if let w = p.website, let u = URL(string: w) { Link(destination: u) { Label(u.host() ?? w, systemImage: "safari") }.font(Theme.Text.secondary).lineLimit(1) }
                if let c = p.credit { Text(c).font(.caption2).foregroundStyle(.secondary) }
                HStack(spacing: 8) {
                    Button { pick.directions() } label: { Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill").frame(maxWidth: .infinity) }
                        .buttonStyle(DriveButtonStyle(wide: true)).accessibilityIdentifier("placeCardDirections")
                    Button { pick.walk() } label: { Label("Walk", systemImage: "figure.walk") }
                        .buttonStyle(DriveButtonStyle(fill: Theme.doneFill)).accessibilityIdentifier("placeCardWalk")
                }
                HStack(spacing: 8) {
                    let saved = store.places.isFavourite(p.place)
                    Button { pick.toggleSave() } label: { action(saved ? "Saved" : "Save", saved ? "star.fill" : "star") }
                        .accessibilityLabel(saved ? "Saved" : "Save").accessibilityIdentifier("placeCardSave")
                    if model.destination != nil {
                        Button { pick.addStop() } label: { action("Add stop", "plus") }.accessibilityIdentifier("placeCardAddStop")
                    }
                    Button { pick.directionsFromHere() } label: { action("From here", "arrow.up.forward") }
                        .accessibilityLabel("Directions from here").accessibilityIdentifier("placeCardFromHere")
                    ShareLink(item: shareURL(p), subject: Text(p.routeName), message: Text([p.name ?? p.title, p.address].compactMap { $0 }.joined(separator: "\n"))) { action("Share", "square.and.arrow.up") }
                        .accessibilityIdentifier("placeCardShare")
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .sheetSurface()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("placeCard")
        }
    }

    private func action(_ title: String, _ symbol: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
            Text(title).font(Theme.Text.minimum.weight(.semibold)).lineLimit(1)
        }
        .foregroundStyle(Theme.go.color)
        .frame(maxWidth: .infinity, minHeight: Theme.Size.driveButton)
        .background(Theme.panelInset.color, in: .rect(cornerRadius: 16, style: .continuous))
    }

    private static func symbol(_ p: PickedPlace) -> String {
        switch p.kind { case .poi: "mappin"; case .place: "building.2.fill"; case .building: "house.fill"; case .road: "road.lanes"; case .pin: "mappin.and.ellipse" }
    }

    private func distance(_ p: PickedPlace) -> String? {
        guard let h = model.here else { return nil }
        let m = CLLocation(latitude: h.latitude, longitude: h.longitude).distance(from: CLLocation(latitude: p.lat, longitude: p.lon))
        let mi = m / 1609.344
        return (mi < 0.1 ? String(format: "%.0f ft", m * 3.28084) : mi < 10 ? String(format: "%.1f mi", mi) : String(format: "%.0f mi", mi)) + " from your location"
    }

    /// An Apple Maps link: it opens in whatever the receiver uses. The coordinates leave the phone only when the driver shares.
    private func shareURL(_ p: PickedPlace) -> URL {
        var c = URLComponents(string: "https://maps.apple.com/")!
        c.queryItems = [URLQueryItem(name: "ll", value: String(format: "%.6f,%.6f", p.lat, p.lon)), URLQueryItem(name: "q", value: p.routeName)]
        return c.url!
    }
}

extension PlaceSearch {
    /// The finder once the installed region's index is open, as a search has it.
    func ready() async -> PlaceFinder { await opened(); return finder }
}

private extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }
