import CoreLocation
import LowbridgeEngine
import LowbridgeGuidance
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

    /// A neighbour of the open place, picked from "Also at this spot".
    func show(near n: NearbyPlace) {
        var p = PickedPlace(kind: .poi, lat: n.result.location.lat, lon: n.result.location.lon, name: n.result.name, category: n.category)
        p.credit = n.result.attribution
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
        RouteOrigin.shared.remember(place: p, results: PlaceResults.shared.snapshot)
        clear()
    }

    /// Back from a route that was opened from this place.
    func reopen(_ p: PickedPlace) { show(p) }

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

/// The drive to the open place from where you are (or the chosen start): how long, how far, and the last stretch of road.
@MainActor @Observable
final class PlaceQuote {
    static let shared = PlaceQuote()
    private(set) var seconds: Double?
    private(set) var metres: Double?
    private(set) var approach: Approach?
    @ObservationIgnored private var asked = ""

    /// Only on the region's own roads: opening a place never downloads anything to fill in a number.
    func load(_ p: PickedPlace, model: RouteModel) async {
        let key = "\(p.lat),\(p.lon)|\(HomeQuotes.cell(model.origin))"
        guard key != asked else { return }
        seconds = nil; metres = nil; approach = nil; asked = ""
        guard let from = model.origin, case .ready = model.engineState, await model.service.covers([from, p.coord]) else { return }
        let r = await model.service.route(from, p.coord, vehicle: model.vehicle.request, options: model.avoid.request)
        guard !Task.isCancelled, let route = r.0?.route else { return }
        seconds = route.duration_s; metres = route.distance_m
        let line = route.geometry.coordinates.suffix(200).map { LowbridgeGuidance.GeoPoint(latitude: $0[1], longitude: $0[0]) }
        approach = Approach.of(route: line, destination: LowbridgeGuidance.GeoPoint(latitude: p.lat, longitude: p.lon))
        asked = key
    }
}

/// The place page, top: back, name, what it is and how far, Save, Share, and the way there. Always on screen.
struct PlaceHead: View {
    var pick: PlacePick
    var model: RouteModel
    var back: () -> Void
    private let store = PlacesStore.shared
    private let quote = PlaceQuote.shared

    var body: some View {
        if let p = pick.current {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 4) {
                    Button(action: back) { Image(systemName: "chevron.left").font(.system(size: 18, weight: .bold)).minTap() }
                        .buttonStyle(.plain).accessibilityLabel("Back").accessibilityIdentifier("placeCardBack")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.title).font(Theme.Text.heading).minimumScaleFactor(0.7).lineLimit(2)
                            .accessibilityIdentifier("placeCardTitle")
                        if let c = p.category { Text(c).font(Theme.Text.secondary).foregroundStyle(.secondary).lineLimit(1) }
                        way(p)
                    }
                    .padding(.top, 8)
                    Spacer(minLength: 4)
                    let saved = store.places.isFavourite(p.place)
                    Button { pick.toggleSave() } label: { round(saved ? "star.fill" : "star") }
                        .buttonStyle(.plain).accessibilityLabel(saved ? "Saved" : "Save").accessibilityIdentifier("placeCardSave")
                    ShareLink(item: shareURL(p), subject: Text(p.routeName), message: Text([p.name ?? p.title, p.address].compactMap { $0 }.joined(separator: "\n"))) { round("square.and.arrow.up") }
                        .buttonStyle(.plain).accessibilityLabel("Share").accessibilityIdentifier("placeCardShare")
                }
                HStack(spacing: 8) {
                    Button { pick.directions() } label: { Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill").frame(maxWidth: .infinity) }
                        .buttonStyle(DriveButtonStyle(wide: true)).accessibilityIdentifier("placeCardDirections")
                    Button { pick.walk() } label: { Label("Walk", systemImage: "figure.walk") }
                        .buttonStyle(DriveButtonStyle(fill: Theme.doneFill)).accessibilityIdentifier("placeCardWalk")
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .task(id: "\(p.lat),\(p.lon)|\(HomeQuotes.cell(model.origin))") { await quote.load(p, model: model) }
        }
    }

    /// "12 min drive · 4.2 mi", or the straight-line distance until a drive is known.
    @ViewBuilder private func way(_ p: PickedPlace) -> some View {
        if let s = quote.seconds, let m = quote.metres {
            (Text("\(RoutePanel.duration(s)) drive").foregroundStyle(Theme.eta.color).fontWeight(.bold) + Text(" · \(RoutePanel.distance(m))").foregroundStyle(.secondary))
                .font(Theme.Text.secondary).monospacedDigit().accessibilityIdentifier("placeCardDrive")
        } else if let h = model.here {
            let m = CLLocation(latitude: h.latitude, longitude: h.longitude).distance(from: CLLocation(latitude: p.lat, longitude: p.lon))
            Text("\(RoutePanel.distance(m)) from your location").font(Theme.Text.secondary).foregroundStyle(.secondary)
        }
    }

    private func round(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.go.color)
            .frame(width: Theme.Size.minTap, height: Theme.Size.minTap)
            .background(Theme.panelInset.color, in: .circle)
    }

    /// An Apple Maps link: it opens in whatever the receiver uses. The coordinates leave the phone only when the driver shares.
    private func shareURL(_ p: PickedPlace) -> URL {
        var c = URLComponents(string: "https://maps.apple.com/")!
        c.queryItems = [URLQueryItem(name: "ll", value: String(format: "%.6f,%.6f", p.lat, p.lon)), URLQueryItem(name: "q", value: p.routeName)]
        return c.url!
    }
}

/// Half height: the address and what else the data has, then starting from here or adding it as a stop.
struct PlacePeek: View {
    var pick: PlacePick
    var model: RouteModel

    var body: some View {
        if let p = pick.current {
            VStack(alignment: .leading, spacing: 10) {
                if let h = p.hours { Label(h, systemImage: "clock").font(Theme.Text.secondary.weight(.semibold)) }
                if let e = p.charger {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(e, systemImage: "bolt.car.fill").font(Theme.Text.secondary.weight(.semibold)).accessibilityIdentifier("placeCardCharger")
                        Text(ChargerInfo.caveat).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if let a = p.address { Label(a, systemImage: "mappin.and.ellipse").font(Theme.Text.secondary).accessibilityIdentifier("placeCardAddress") }
                else if p.resolving { Label("Finding the address…", systemImage: "mappin.and.ellipse").font(Theme.Text.secondary).foregroundStyle(.secondary) }
                else { Label(String(format: "%.5f, %.5f", p.lat, p.lon), systemImage: "mappin.and.ellipse").font(Theme.Text.secondary).foregroundStyle(.secondary).accessibilityIdentifier("placeCardAddress") }
                if let n = p.layerNote, p.address == nil, !p.resolving { Text(n).font(Theme.Text.minimum).foregroundStyle(.secondary) }
                if let t = p.phone, let u = URL(string: "tel:" + t.filter { $0.isNumber || $0 == "+" }) { Link(destination: u) { Label(t, systemImage: "phone") }.font(Theme.Text.secondary) }
                if let w = p.website, let u = URL(string: w) { Link(destination: u) { Label(u.host() ?? w, systemImage: "safari") }.font(Theme.Text.secondary).lineLimit(1) }
                if let c = p.credit { Text(c).font(.caption2).foregroundStyle(.secondary) }
                HStack(spacing: 8) {
                    if model.destination != nil {
                        Button { pick.addStop() } label: { action("Add stop", "plus") }.accessibilityIdentifier("placeCardAddStop")
                    }
                    Button { pick.directionsFromHere() } label: { action("Start from here", "arrow.up.forward") }
                        .accessibilityLabel("Directions from here").accessibilityIdentifier("placeCardFromHere")
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16).padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func action(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).font(Theme.Text.tile).foregroundStyle(Theme.go.color)
            .frame(maxWidth: .infinity, minHeight: Theme.Size.minTap)
            .background(Theme.panelInset.color, in: .rect(cornerRadius: 16, style: .continuous))
    }
}

/// Full height: how you arrive, what else is at this spot, and where the car could go.
struct PlaceRest: View {
    var pick: PlacePick
    var model: RouteModel
    /// The sheet is all the way up: only then are the neighbours and the parking looked up.
    var open: Bool
    private let quote = PlaceQuote.shared
    @State private var near: [NearbyPlace] = []

    /// How close another named place must be to count as the same spot.
    private static let spot_m = 25.0

    var body: some View {
        if let p = pick.current {
            VStack(alignment: .leading, spacing: 12) {
                if let a = quote.approach { ApproachSketch(approach: a) }
                if p.kind == .poi, let name = p.name {
                    Text("Entrance not mapped. Look for the \(name) sign.").font(Theme.Text.secondary).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !near.isEmpty { neighbours }
                if open {
                    Text("Parking nearby").font(Theme.Text.heading).accessibilityAddTraits(.isHeader)
                    ParkingList(model: model)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onChange(of: model.destination?.latitude) { _, _ in pick.clear() }  // a lot was chosen: the route has the screen
            .task(id: "\(open)|\(p.lat),\(p.lon)") {
                near = []
                guard open else { return }
                ParkingSession.shared.load(ParkingSession.shared.target(for: p.coord, name: p.routeName))
                let at = LowbridgeSearch.Coordinate(lat: p.lat, lon: p.lon)
                let finder = await PlaceSearch.shared.ready()
                let found = (try? await finder.places(around: at, withinM: Self.spot_m)) ?? []
                guard !Task.isCancelled else { return }
                near = Array(found.filter { $0.result.name != p.name }.prefix(3))
            }
        }
    }

    private var neighbours: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Also at this spot").font(Theme.Text.heading).accessibilityAddTraits(.isHeader)
            ForEach(Array(near.enumerated()), id: \.offset) { _, n in
                Button { pick.show(near: n) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "mappin").foregroundStyle(Theme.go.color).frame(width: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(n.result.name).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                            if let c = n.category { Text(c).font(.footnote).foregroundStyle(.secondary) }
                        }
                        Spacer()
                    }
                    .frame(minHeight: Theme.Size.driveButton).contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// The last stretch of road as you arrive, going up, with the place on its side.
struct ApproachSketch: View {
    var approach: Approach

    private var words: String { approach.side.map { "On your \($0.word)" } ?? "Side not known" }

    var body: some View {
        Canvas { g, size in
            let scale: CGFloat = 0.9, middle: CGFloat = size.width / 2, endY: CGFloat = 30
            var road = Path()
            road.addLines(approach.road.map { p in
                let x = middle + CGFloat(p.right) * scale, y = endY - CGFloat(p.ahead) * scale
                return CGPoint(x: min(max(x, 20), size.width - 20), y: min(max(y, 8), size.height - 8))
            })
            g.stroke(road, with: .color(Color.secondary.opacity(0.35)), style: StrokeStyle(lineWidth: 18, lineCap: .round, lineJoin: .round))
            g.stroke(road, with: .color(Theme.go.color), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            let x: CGFloat = approach.side == nil ? middle : approach.side == .right ? middle + 53 : middle - 53
            let pin = Path(ellipseIn: CGRect(x: x - 10, y: endY - 10, width: 20, height: 20))
            g.fill(pin, with: .color(Theme.stop.color))
            g.stroke(pin, with: .color(.white), lineWidth: 2.5)
            let text = g.resolve(Text(words).font(Theme.Text.tile).foregroundStyle(Color.primary))
            if approach.side == .left { g.draw(text, at: CGPoint(x: x - 16, y: endY), anchor: .trailing) }
            else { g.draw(text, at: CGPoint(x: x + 16, y: endY), anchor: .leading) }
        }
        .frame(height: 112)
        .background(Theme.panelInset.color, in: .rect(cornerRadius: 16, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("The way in: \(words.lowercased())")
    }
}

extension PlaceSearch {
    /// The finder once the installed region's index is open, as a search has it.
    func ready() async -> PlaceFinder { await opened(); return finder }
}

private extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }
