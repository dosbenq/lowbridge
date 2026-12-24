import CoreLocation
import LowbridgePlaces
import MapLibre
import Observation
import SwiftUI
import struct LowbridgeSearch.ChargerInfo

/// What a search found, shown twice: as numbered pins on the map and as a list under it, with one row selected in both.
@MainActor @Observable
final class PlaceResults {
    static let shared = PlaceResults()
    struct Kind {
        var title: String, symbol: String, tint: Theme.Token, queries: [String]
        /// Places to walk to: the ones you saved and the parks, all within walking range; a row walks there.
        var walk = false
    }

    private(set) var kind: Kind?
    private(set) var hits: [PlaceSearch.Hit] = []
    private(set) var selected: Int?  // index into `hits`
    private(set) var loading = false
    private(set) var note: String?
    private(set) var around: CLLocationCoordinate2D?  // where the category search looked, for "Try again"
    /// Bumped with every change the map draws.
    private(set) var version = 0
    /// The height of the list over the map, so the pins are fitted above it.
    var sheetHeight: CGFloat = 320
    @ObservationIgnored private var task: Task<Void, Never>?
    private var model: RouteModel { RouteModel.shared }

    var active: Bool { kind != nil }

    /// A category tile: search around you (or around the map, when it shows somewhere else).
    func start(_ k: Kind, around: CLLocationCoordinate2D? = nil) {
        task?.cancel()
        self.around = around
        kind = k; hits = []; selected = nil; note = nil; loading = true; version += 1
        let near = around ?? model.origin ?? WorldCoverage.shared.mapCenter
        if k.walk { return startWalk(k, near: near) }
        task = Task {
            var found: [PlaceSearch.Hit] = [], complete = true
            for q in k.queries {
                let r = await PlaceSearch.shared.search(q, near: near, limit: k.queries.count > 1 ? 5 : 12)
                complete = complete && r.isComplete
                for h in r.hits where !h.failed && !found.contains(where: { $0.id == h.id }) { found.append(h) }
            }
            guard !Task.isCancelled else { return }
            if k.queries.count > 1, let n = near { found.sort { Self.metres($0.coord, n) < Self.metres($1.coord, n) } }
            hits = found; loading = false
            note = found.isEmpty ? (complete ? "Nothing found near here" : "No connection, and nothing on this phone matches") : nil
            version += 1
            fit()
        }
    }

    static let walkSavedWithin_m = 5_000.0, walkParksWithin_m = 3_000.0

    /// "Where to walk": saved places and the parked car in walking range, then parks by name (the search data has no park
    /// category, so a park is a place whose name has the word Park).
    private func startWalk(_ k: Kind, near: CLLocationCoordinate2D?) {
        guard let here = near else { loading = false; note = "Waiting for your location. Try again in a moment."; return }
        task = Task {
            var found: [PlaceSearch.Hit] = []
            func add(_ name: String, _ line: String, _ c: CLLocationCoordinate2D, within m: Double) {
                let d = Self.metres(c, here)
                guard d > 30, d <= m, !found.contains(where: { Self.metres($0.coord, c) < 40 }) else { return }
                found.append(.init(id: -1000 - found.count, name: name, context: "", line: line, coord: c, distance: RoutePanel.distance(d)))
            }
            if let p = model.arrivalSession.parked { add("Your car", "Parked", .init(latitude: p.latitude, longitude: p.longitude), within: Self.walkSavedWithin_m) }
            for e in PlacesStore.shared.places.displayEntries { add(e.place.name, e.kind, e.place.coord, within: Self.walkSavedWithin_m) }
            let r = await PlaceSearch.shared.search("park ", near: here, limit: 40)  // a whole word: as a prefix, parking lots fill the answer
            guard !Task.isCancelled else { return }
            let parks = r.hits.filter { !$0.failed && Self.isPark($0.name) }.sorted { Self.metres($0.coord, here) < Self.metres($1.coord, here) }
            for h in parks.prefix(12) { add(h.name, "Park", h.coord, within: Self.walkParksWithin_m) }
            found.sort { Self.metres($0.coord, here) < Self.metres($1.coord, here) }
            hits = found; loading = false
            note = found.isEmpty ? "No parks or saved places within walking distance. Search, or press and hold the map, then tap Walk." : nil
            version += 1
            fit()
        }
    }

    /// "Central Park", not "Park Avenue Deli" or a parking deck.
    nonisolated static func isPark(_ name: String) -> Bool {
        let n = name.lowercased()
        return (n.hasSuffix(" park") || n.hasSuffix(" gardens") || n.hasSuffix(" greenway") || n.hasSuffix(" trail")) && !n.contains("parking")
    }

    /// Typed search: the hits the field already has, one of them selected when it was tapped.
    func show(_ title: String, _ found: [PlaceSearch.Hit], selected index: Int?) {
        task?.cancel()
        kind = Kind(title: title, symbol: "magnifyingglass", tint: Theme.catTrip, queries: [title])
        hits = found; selected = index; note = nil; loading = false; version += 1
        if let i = index, hits.indices.contains(i) { model.camera = command([hits[i].coord]) } else { fit() }
    }

    func select(_ i: Int) {
        guard hits.indices.contains(i), selected != i else { return }
        selected = i; version += 1
    }

    func close() {
        task?.cancel()
        kind = nil; hits = []; selected = nil; note = nil; loading = false; version += 1
    }

    private func fit() {
        guard !hits.isEmpty else { return }
        // every pin and where you are, except that one far match does not zoom the map out to another town
        var coords = hits.map(\.coord)
        if let here = model.here, coords.contains(where: { Self.metres($0, here) < 30_000 }) {
            coords.removeAll { Self.metres($0, here) >= 30_000 }
            coords.append(here)
        }
        model.camera = command(coords)
    }

    private func command(_ c: [CLLocationCoordinate2D]) -> CameraCommand {
        // the list grows after the hits arrive, so its height comes from their number and not only from the last measurement;
        // then the header, the safe area, the credits line and a pin's own size
        let expected = min(CGFloat(hits.count) * 66 + 70, 260) + 150
        return CameraCommand(id: (model.camera?.id ?? 0) + 1, coords: c, bottom: max(sheetHeight + 60, expected))
    }

    private nonisolated static func metres(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude).distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }
}

/// The list half. Tap a row to find it on the map (or a pin to find its row); the selected row offers Directions and Details.
struct ResultsSheet: View {
    var results: PlaceResults
    var model: RouteModel
    var details: (PlaceSearch.Hit) -> Void

    var body: some View {
        if let k = results.kind {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: k.symbol).font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 36, height: 36).background(k.tint.color.gradient, in: .rect(cornerRadius: 12, style: .continuous))
                        .accessibilityHidden(true)
                    Text(k.title).font(Theme.Text.heading).lineLimit(1).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 4)
                    Button { results.close() } label: { Image(systemName: "xmark.circle.fill").font(.title2).minTap() }
                        .foregroundStyle(.secondary).accessibilityLabel("Close results").accessibilityIdentifier("results-close")
                }
                if Self.energy.contains(k.queries) { energyPicker(k) }
                if results.loading { HStack(spacing: 8) { ProgressView(); Text("Searching…").foregroundStyle(.secondary) }.frame(minHeight: Theme.Size.minTap) }
                if let n = results.note {
                    Text(n).font(Theme.Text.secondary).foregroundStyle(.secondary)
                    Button { results.start(k, around: results.around) } label: { Label("Try again", systemImage: "arrow.clockwise").font(Theme.Text.tile).frame(minHeight: Theme.Size.minTap) }
                        .accessibilityIdentifier("results-retry")
                }
                if !results.hits.isEmpty { list(k) }
                if results.hits.contains(where: { $0.charger != nil }) { Text(ChargerInfo.caveat).font(.caption2).foregroundStyle(.secondary) }
                if let c = movedMap {
                    Button { results.start(k, around: c) } label: { Label("Search this area", systemImage: "map").font(Theme.Text.tile).frame(minHeight: Theme.Size.minTap) }
                }
            }
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .sheetSurface()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("results-sheet")
        }
    }

    /// Fuel is gas or charging: the Fuel tile's list switches between them.
    private static let energy: [[String]] = [["gas station"], ["ev charging"]]

    private func energyPicker(_ k: PlaceResults.Kind) -> some View {
        HStack(spacing: 8) {
            ForEach([("Gas", "fuelpump.fill", "gas station", "Fuel"), ("EV charging", "bolt.car.fill", "ev charging", "EV charging")], id: \.0) { label, icon, query, title in
                let on = k.queries == [query]
                Button {
                    if !on { results.start(.init(title: title, symbol: icon, tint: k.tint, queries: [query]), around: results.around) }
                } label: {
                    Label(label, systemImage: icon).font(Theme.Text.secondary.weight(.semibold)).padding(.horizontal, 16).frame(minHeight: Theme.Size.minTap)
                        .background(on ? Theme.go.color.opacity(0.2) : Color.secondary.opacity(0.14), in: .capsule)
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier("results-energy-\(query == "gas station" ? "gas" : "ev")")
            }
        }
    }

    private func list(_ k: PlaceResults.Kind) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(Array(results.hits.enumerated()), id: \.element.id) { i, h in row(i, h, k).id(i) }
                }
            }
            .frame(height: min(CGFloat(results.hits.count) * 66 + 70, 260))
            .onChange(of: results.selected, initial: true) { _, s in if let s { withAnimation { proxy.scrollTo(s, anchor: .center) } } }
        }
    }

    private func row(_ i: Int, _ h: PlaceSearch.Hit, _ k: PlaceResults.Kind) -> some View {
        let on = results.selected == i
        return VStack(alignment: .leading, spacing: 8) {
            Button { results.select(i) } label: {
                HStack(spacing: 12) {
                    Text("\(i + 1)").font(.system(size: 15, weight: .bold, design: .rounded)).foregroundStyle(.white)
                        .frame(width: 30, height: 30).background(k.tint.color, in: .circle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(h.name).font(Theme.Text.tile).foregroundStyle(.primary).lineLimit(1)
                        if !h.lineWithoutDistance.isEmpty { Text(h.lineWithoutDistance).font(Theme.Text.minimum).foregroundStyle(.secondary).lineLimit(1) }
                        if let c = h.charger { Text(c).font(Theme.Text.minimum).foregroundStyle(.secondary).lineLimit(on ? 3 : 1) }
                        if let c = h.credit, on { Text(c).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }  // LB-084
                    }
                    Spacer(minLength: 4)
                    if let d = h.distance { Text(d).font(Theme.Text.minimum).monospacedDigit().foregroundStyle(.secondary) }
                }
                .frame(minHeight: Theme.Size.minTap).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
            .accessibilityIdentifier("result-\(i)")
            if on {
                HStack(spacing: 10) {
                    if k.walk {
                        Button { WalkSession.shared.plan(to: h.coord, name: h.name) } label: { Label("Walk", systemImage: "figure.walk") }
                            .buttonStyle(DriveButtonStyle()).accessibilityIdentifier("results-walk")
                    } else {
                        Button { model.setDestination(h.coord, name: h.name, credit: h.credit); results.close() } label: {
                            Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                        }
                        .buttonStyle(DriveButtonStyle()).accessibilityIdentifier("results-directions")
                    }
                    Button { details(h) } label: { Text("Details").font(Theme.Text.tile).padding(.horizontal, 12).frame(minHeight: Theme.Size.minTap) }
                        .buttonStyle(.bordered).accessibilityIdentifier("results-details")
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(on ? Theme.panelInset.color : .clear, in: .rect(cornerRadius: 16, style: .continuous))
        .contextMenu { PlaceMenu(place: Place(name: h.name, coord: h.coord)) }
    }

    /// The map's centre when it shows somewhere over 5 km from the results.
    private var movedMap: CLLocationCoordinate2D? {
        guard !results.loading, let k = results.kind, !k.walk, k.symbol != "magnifyingglass", let c = WorldCoverage.shared.mapCenter else { return nil }
        guard let from = results.hits.first?.coord ?? model.origin else { return nil }
        let d = CLLocation(latitude: c.latitude, longitude: c.longitude).distance(from: CLLocation(latitude: from.latitude, longitude: from.longitude))
        return d > 5000 ? c : nil
    }
}

/// The map half: numbered pins in the category's colour, the selected one larger.
enum ResultPins {
    struct Overlay { var coords: [CLLocationCoordinate2D] = []; var selected: Int?; var tint = Theme.catTrip; var version = 0 }
    static let layer = "results"

    static func draw(_ style: MLNStyle, _ o: Overlay) {
        let src: MLNShapeSource
        if let s = style.source(withIdentifier: layer) as? MLNShapeSource { src = s }
        else {
            guard !o.coords.isEmpty else { return }
            src = MLNShapeSource(identifier: layer, shape: nil, options: nil)
            style.addSource(src)
            let l = MLNSymbolStyleLayer(identifier: layer, source: src)
            l.iconImageName = NSExpression(forKeyPath: "img")
            l.iconAllowsOverlap = NSExpression(forConstantValue: true)
            l.iconIgnoresPlacement = NSExpression(forConstantValue: true)
            l.iconAnchor = NSExpression(forConstantValue: "bottom")  // the tail marks the place: your arrow there hides only that
            l.symbolSortKey = NSExpression(forKeyPath: "order")  // the selected on top, then the nearest
            style.addLayer(l)
        }
        var features: [MLNPointFeature] = []
        for (i, c) in o.coords.enumerated() {
            let on = o.selected == i
            // places a block or so apart land on top of each other: each later one steps to the side, so every number shows
            let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
            let under = min(2, o.coords[..<i].filter { here.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) < 250 }.count)
            let dim = o.selected != nil && !on
            let name = "result-\(i)-\(on)-\(dim)-\(under)-\(o.tint.light)"
            if style.image(forName: name) == nil { style.setImage(pin(i + 1, o.tint, selected: on, dim: dim, step: under), forName: name) }
            let f = MLNPointFeature(); f.coordinate = c
            f.attributes = ["img": name, "index": i, "order": on ? 3000 : i == 0 ? 2000 : 500 - i]
            features.append(f)
        }
        src.shape = MLNShapeCollectionFeature(shapes: features)
    }

    private static func pin(_ n: Int, _ tint: Theme.Token, selected: Bool, dim: Bool, step: Int) -> UIImage {
        let d: CGFloat = selected ? 42 : 30, pad: CGFloat = 4
        let tail: CGFloat = 8
        let shift = CGFloat(step) * 56  // the image is centred on the place: empty space on the left moves the pin right by half of it
        return UIGraphicsImageRenderer(size: CGSize(width: d + pad * 2 + shift, height: d + pad + tail)).image { ctx in
            let r = CGRect(x: pad + shift, y: pad, width: d, height: d)
            if dim { ctx.cgContext.setAlpha(0.55); ctx.cgContext.beginTransparencyLayer(auxiliaryInfo: nil) }  // the others step back
            defer { if dim { ctx.cgContext.endTransparencyLayer() } }
            ctx.cgContext.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: UIColor.black.withAlphaComponent(0.35).cgColor)
            UIColor.white.setFill()
            let point = UIBezierPath()
            point.move(to: CGPoint(x: r.midX - 7, y: r.maxY - 3)); point.addLine(to: CGPoint(x: r.midX + 7, y: r.maxY - 3))
            point.addLine(to: CGPoint(x: r.midX, y: r.maxY + tail)); point.close(); point.fill()
            UIBezierPath(ovalIn: r).fill()
            ctx.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
            UIColor(hex: tint.light).setFill(); UIBezierPath(ovalIn: r.insetBy(dx: selected ? 4 : 2.5, dy: selected ? 4 : 2.5)).fill()
            let s = "\(n)" as NSString
            let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: selected ? 18 : 13, weight: .bold), .foregroundColor: UIColor.white]
            let z = s.size(withAttributes: a)
            s.draw(at: CGPoint(x: r.midX - z.width / 2, y: r.midY - z.height / 2), withAttributes: a)
        }
    }
}
