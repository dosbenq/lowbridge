import CoreLocation
import LowbridgeGuidance
import LowbridgeSearch
import LowbridgeWalk
import MapLibre
import Observation
import SwiftUI

/// Parking near a place (docs/interfaces/parking.md): lots and garages from the search data, and streets where a car might be left,
/// from the walking tiles and the bundled table of what OpenStreetMap marks on each street (`LowbridgeWalk.StreetParking`).
///
/// Nothing here says a space is empty or that parking is allowed. It says where to look and tells the driver to check the signs.
@MainActor @Observable final class ParkingSession {
    static let shared = ParkingSession()

    /// The place parking is wanted near: where the driver is going, not the space they pick.
    struct Target: Equatable {
        var latitude: Double, longitude: Double
        var name: String
        var coord: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
        init(_ c: CLLocationCoordinate2D, name: String) { latitude = c.latitude; longitude = c.longitude; self.name = name }
    }

    /// How close to the end of a drive the Parking button comes up and the streets are drawn.
    static let nearEnd_m = 800.0

    private(set) var target: Target?
    private(set) var lots = ParkingResult.searching
    private(set) var streets: StreetParkingResult?  // nil while looking
    private(set) var failed = false                 // the street data could not be loaded
    var showing = false                             // the sheet is up
    private(set) var version = 0                    // bumped when what the map should draw changes
    /// The space being driven to, and what it is near.
    @ObservationIgnored private var pick: (spot: CLLocationCoordinate2D, target: Target)?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// The place to park near for a drive to `destination`: itself, unless it is a space picked here, when it is the place behind it.
    func target(for destination: CLLocationCoordinate2D, name: String?) -> Target {
        walkTarget(for: destination) ?? Target(destination, name: name ?? "your destination")
    }

    /// The place to walk to from the car, when `destination` is a space picked here.
    func walkTarget(for destination: CLLocationCoordinate2D?) -> Target? {
        guard let d = destination, let p = pick, abs(d.latitude - p.spot.latitude) < 1e-5, abs(d.longitude - p.spot.longitude) < 1e-5 else { return nil }
        return p.target
    }

    func load(_ t: Target) {
        guard t.latitude != target?.latitude || t.longitude != target?.longitude || failed else { return }
        task?.cancel()
        target = t; lots = .searching; streets = nil; failed = false; version += 1
        task = Task { [weak self] in
            async let street = Self.streets(near: WalkPoint(lat: t.latitude, lon: t.longitude))
            let l = await PlaceSearch.shared.parking(near: t.coord)
            guard !Task.isCancelled else { return }
            self?.lots = l  // the lots are on the phone already: they do not wait for the streets
            self?.version += 1
            let result = await street
            var described = l
            if case .options(let found) = l {  // most car parks have no name: say which street each is by
                let by = found.contains(where: \.unnamed) ? await Self.streetNames(by: found.map(\.location)) : []
                described = .options(ParkingRanker.described(found, byStreet: by, from: GeoPoint(latitude: t.latitude, longitude: t.longitude)))
            }
            guard let self, !Task.isCancelled else { return }
            self.lots = described
            self.streets = result ?? StreetParkingResult()
            self.failed = result == nil
            self.version += 1
            NSLog("PARKING streets=%d barred=%d data=%d", self.streets?.options.count ?? 0, self.streets?.barred.count ?? 0, (self.streets?.hasData ?? false) ? 1 : 0)
        }
    }

    private nonisolated static func streets(near place: WalkPoint) async -> StreetParkingResult? {
        do { return try await StreetParking.find(near: place, source: AppWalkTiles.shared) }
        catch { NSLog("PARKING streets failed %@", String(describing: error)); return nil }
    }

    private nonisolated static func streetNames(by points: [GeoPoint]) async -> [String] {
        let at = points.map { WalkPoint(lat: $0.latitude, lon: $0.longitude) }
        return (try? await StreetParking.streetNames(by: at, source: AppWalkTiles.shared)) ?? []
    }

    /// Drive to a space instead of the door. While driving, the route changes and guidance carries on.
    func drive(to spot: CLLocationCoordinate2D, name: String, model: RouteModel) {
        guard let t = target else { return }
        pick = (spot, t)
        showing = false
        version += 1
        if model.navigating && model.arrivalSession.latched {  // already there and no space: a new short drive, started at once
            model.stopNavigation()
            Task { await model.setTrip(destination: spot, name: name, stops: [], startNow: true) }
        } else {
            model.driveToParking(spot, name: name)
        }
    }

    /// One line for the route screen.
    var summary: String {
        guard let s = streets else { return "Looking…" }
        var parts: [String] = []
        if s.options.contains(where: { $0.evidence == .marked }) { parts.append("Street parking marked nearby") }
        else if s.options.contains(where: { $0.evidence == .likely }) { parts.append("Street parking likely nearby") }
        else if !s.options.isEmpty { parts.append("Street parking maybe") }
        if case .options(let l) = lots { parts.append(l.count == 1 ? "1 lot" : "\(l.count) lots") }
        return parts.isEmpty ? "Nothing to suggest nearby" : parts.joined(separator: " · ")
    }

    /// What the map draws.
    func overlay(shown: Bool) -> ParkingOverlay {
        guard shown, target != nil else { return ParkingOverlay(version: 0) }
        var o = ParkingOverlay(version: version &* 2 &+ 1)
        for s in streets?.options ?? [] {
            for line in s.lines { o.lines.append(ParkingOverlay.Line(coords: line.map(Self.coordinate), evidence: s.evidence)) }
        }
        for line in streets?.barred ?? [] { o.barred.append(line.map(Self.coordinate)) }
        if case .options(let l) = lots { o.lots = l.map { CLLocationCoordinate2D(latitude: $0.location.latitude, longitude: $0.location.longitude) } }
        return o
    }

    private static func coordinate(_ p: WalkPoint) -> CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon) }

    /// The place, the spaces and the lots, for a camera that shows them together.
    var framing: [CLLocationCoordinate2D] {
        guard let t = target else { return [] }
        let o = overlay(shown: true)
        var all = [t.coord]
        for s in streets?.options ?? [] { all.append(Self.coordinate(s.spot)) }
        return all + o.lots
    }
}

extension RouteModel {
    /// The destination becomes the space to park in. Stops stay; while driving, the new route takes over.
    func driveToParking(_ c: CLLocationCoordinate2D, name: String) {
        addingStop = false; destination = c; destinationName = name; destinationCredit = nil; nextPressIsStart = true; overlayVersion += 1
        RouteOrigin.shared.clear()
        Task { await compute() }
    }

    /// Whether this is the end of a drive: close enough that where to leave the car is the next question.
    var nearParkingEnd: Bool {
        guard navigating, !routeIsPartial, destination != nil, let p = progress else { return false }
        return arrivalSession.latched || p.remaining_m <= ParkingSession.nearEnd_m
    }
}

/// Parking lines and lots on the map, in an equatable form so the map redraws only when they change.
struct ParkingOverlay: Equatable {
    struct Line { var coords: [CLLocationCoordinate2D]; var evidence: ParkingEvidence }
    var lines: [Line] = []
    var barred: [[CLLocationCoordinate2D]] = []
    var lots: [CLLocationCoordinate2D] = []
    var car: CLLocationCoordinate2D?  // the saved spot
    var version = 0
    static func == (a: Self, b: Self) -> Bool { a.version == b.version }
}

/// Solid: the map marks parking. Dashed: likely. Short dashes: maybe. Thin red: marked no parking. Lots carry a "P".
enum ParkingLayer {
    private static let source = "parking"

    static func draw(_ style: MLNStyle, _ overlay: ParkingOverlay, dark: Bool) {
        if style.source(withIdentifier: source) == nil { install(style, dark: dark) }
        guard let src = style.source(withIdentifier: source) as? MLNShapeSource else { return }
        var features: [MLNShape & MLNFeature] = []
        func line(_ c: [CLLocationCoordinate2D], _ role: String) {
            var c = c
            let f = MLNPolylineFeature(coordinates: &c, count: UInt(c.count))
            f.attributes = ["role": role]
            features.append(f)
        }
        for l in overlay.lines where l.coords.count > 1 { line(l.coords, l.evidence == .marked ? "marked" : l.evidence == .likely ? "likely" : "maybe") }
        for b in overlay.barred where b.count > 1 { line(b, "barred") }
        for c in overlay.lots {
            let f = MLNPointFeature()
            f.coordinate = c
            f.attributes = ["role": "lot"]
            features.append(f)
        }
        if let c = overlay.car {
            let f = MLNPointFeature()
            f.coordinate = c
            f.attributes = ["role": "car"]
            features.append(f)
        }
        src.shape = MLNShapeCollectionFeature(shapes: features)
    }

    private static func install(_ style: MLNStyle, dark: Bool) {
        let src = MLNShapeSource(identifier: source, shape: nil, options: nil)
        style.addSource(src)
        style.setImage(badge(dark: dark), forName: "parking-lot")
        let below = style.layer(withIdentifier: "route_alt_casing")  // under the route line and every label above it
        func add(_ layer: MLNStyleLayer) {
            if let below { style.insertLayer(layer, below: below) } else { style.addLayer(layer) }
        }
        func line(_ role: String, _ token: Theme.Token, width: Double, dash: [Double]? = nil, opacity: Double = 1) {
            let l = MLNLineStyleLayer(identifier: "parking_\(role)", source: src)
            l.predicate = NSPredicate(format: "role == %@", role)
            l.lineColor = NSExpression(forConstantValue: token.ui.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light)))
            l.lineWidth = NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'exponential', 1.5, %@)",
                                       [13: width * 0.5, 16: width, 19: width * 2.2])
            l.lineOpacity = NSExpression(forConstantValue: opacity)
            if let dash { l.lineDashPattern = NSExpression(forConstantValue: dash) } else { l.lineCap = NSExpression(forConstantValue: "round") }
            add(l)
        }
        line("barred", Theme.stop, width: 3, opacity: 0.7)
        line("maybe", Theme.curb, width: 4, dash: [0.6, 1.4], opacity: 0.85)
        line("likely", Theme.curb, width: 5, dash: [2, 1])
        line("marked", Theme.curb, width: 6)
        let lot = MLNSymbolStyleLayer(identifier: "parking_lot", source: src)
        lot.predicate = NSPredicate(format: "role == %@", "lot")
        lot.iconImageName = NSExpression(forConstantValue: "parking-lot")
        lot.iconAllowsOverlap = NSExpression(forConstantValue: true)
        style.addLayer(lot)
        style.setImage(carBadge(dark: dark), forName: "parked-car")
        let car = MLNSymbolStyleLayer(identifier: "parking_car", source: src)
        car.predicate = NSPredicate(format: "role == %@", "car")
        car.iconImageName = NSExpression(forConstantValue: "parked-car")
        car.iconAllowsOverlap = NSExpression(forConstantValue: true)
        style.addLayer(car)
    }

    /// A round dark badge with a car: where the car was left, not where the driver is.
    private static func carBadge(dark: Bool) -> UIImage {
        let size = CGSize(width: 34, height: 34)
        return UIGraphicsImageRenderer(size: size).image { _ in
            let circle = UIBezierPath(ovalIn: CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2))
            (dark ? UIColor.white : UIColor(white: 0.12, alpha: 1)).setFill()
            circle.fill()
            (dark ? UIColor.black : UIColor.white).setStroke()
            circle.lineWidth = 2
            circle.stroke()
            let symbol = UIImage(systemName: "car.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))?
                .withTintColor(dark ? .black : .white, renderingMode: .alwaysOriginal)
            if let symbol { symbol.draw(at: CGPoint(x: (size.width - symbol.size.width) / 2, y: (size.height - symbol.size.height) / 2)) }
        }
    }

    /// A blue square with a white "P", as on a US parking sign.
    private static func badge(dark: Bool) -> UIImage {
        let size = CGSize(width: 28, height: 28)
        return UIGraphicsImageRenderer(size: size).image { _ in
            let box = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 1.5, dy: 1.5), cornerRadius: 7)
            Theme.curbFill.ui.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light)).setFill()
            box.fill()
            UIColor.white.setStroke()
            box.lineWidth = 2
            box.stroke()
            let p = NSAttributedString(string: "P", attributes: [.font: UIFont.systemFont(ofSize: 17, weight: .heavy), .foregroundColor: UIColor.white])
            let s = p.size()
            p.draw(at: CGPoint(x: (size.width - s.width) / 2, y: (size.height - s.height) / 2))
        }
    }
}

// MARK: views

/// The words for one street, the same on every screen.
extension StreetParkingOption {
    var title: String { name.isEmpty ? "Unnamed street" : name }

    var confidence: String {
        switch evidence {
        case .marked: "Parking marked on the map"
        case .likely: "Likely: a home street"
        case .maybe: "Maybe: meters or signs are common"
        }
    }

    var noteText: String {
        notes.map { (n: CurbNote) -> String in
            switch n {
            case .paid: "Paid"
            case .timeLimit: "Time limit"
            case .permit: "Some spaces need a permit"
            case .someTimes: "Not allowed at some times"
            case .oneSideOnly: "No parking on one side"
            }
        }.joined(separator: " · ")
    }

    /// Straight-line distance, and a walking time that allows for corners.
    var walkText: String {
        let minutes = max(1, Int((distance_m / 60).rounded(.up)))  // 1.3 m/s, and a third longer than the straight line
        return "\(ParkingRanker.label(distance_m)) away · about \(minutes) min walk"
    }
}

/// The streets and lots near a place, each with one big button to drive there.
struct ParkingList: View {
    var model: RouteModel
    private var session: ParkingSession { ParkingSession.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Check the signs before you leave the car. A space is never certain.")
                .font(Theme.Text.minimum).foregroundStyle(Theme.inkSoft.color).fixedSize(horizontal: false, vertical: true)
            lotRows
            streetRows
        }
    }

    @ViewBuilder private var lotRows: some View {
        switch session.lots {
        case .searching:
            state("Looking for parking…")
        case .options(let lots):
            header("Lots and garages")
            ForEach(lots) { l in
                Button { session.drive(to: .init(latitude: l.location.latitude, longitude: l.location.longitude), name: l.name, model: model) } label: {
                    row(symbol: "parkingsign.circle.fill", title: l.name,
                        detail: [l.note, l.distanceText].filter { !$0.isEmpty }.joined(separator: "\n"))
                }
                .buttonStyle(.plain).accessibilityIdentifier("arrival-parking-option")
                .accessibilityLabel("\(l.name). \(l.note). \(ParkingRanker.label(l.distance_m)) \(l.side.isEmpty ? "from" : "\(l.side) of") the destination. Drive there")
            }
            Text("Where the map says nothing, a lot may still be paid or private.").font(Theme.Text.minimum).foregroundStyle(Theme.inkSoft.color)
                .fixedSize(horizontal: false, vertical: true)
        case .noneNearby(let r):
            state("No lot within \(ParkingRanker.label(r)) in the place data.")
        case .noData:
            state("No place data on this phone for here, so no lots to suggest.")
        }
    }

    @ViewBuilder private var streetRows: some View {
        if let s = session.streets {
            header("On the street")
            if session.failed {
                state("Could not load street data here. Check your connection.")
                Button("Try again") { if let t = session.target { session.load(t) } }.font(Theme.Text.secondary.weight(.semibold)).frame(minHeight: Theme.Size.minTap)
            } else if !s.hasData {
                state("No street data for here, so no street parking to suggest.")
            } else if s.options.isEmpty {
                state("No street close by looks worth trying.")
            } else {
                ForEach(s.options) { o in
                    Button {
                        session.drive(to: .init(latitude: o.spot.lat, longitude: o.spot.lon), name: "Parking on \(o.name.isEmpty ? "a side street" : o.name)", model: model)
                    } label: {
                        row(symbol: o.evidence == .marked ? "parkingsign.circle.fill" : "parkingsign.circle", title: o.title,
                            detail: [o.confidence, o.noteText, o.walkText].filter { !$0.isEmpty }.joined(separator: "\n"))
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("parking-street")
                    .accessibilityLabel("\(o.title). \(o.confidence). \(o.noteText). \(o.walkText). Drive there")
                }
                Text("On the map: solid is marked parking, dashed is likely, dotted is maybe, red is marked no parking.")
                    .font(Theme.Text.minimum).foregroundStyle(Theme.inkSoft.color).fixedSize(horizontal: false, vertical: true)
            }
        } else if session.lots != .searching {
            state("Looking at the streets…")
        }
    }

    private func header(_ t: String) -> some View {
        Text(t).font(Theme.Text.secondary.weight(.semibold)).padding(.top, 6).accessibilityAddTraits(.isHeader)
    }

    private func state(_ t: String) -> some View {
        Label(t, systemImage: "parkingsign").font(Theme.Text.secondary).foregroundStyle(Theme.inkSoft.color)
            .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("arrival-parking-state")
    }

    private func row(symbol: String, title: String, detail: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.title2).foregroundStyle(Theme.curb.color)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Theme.Text.secondary.weight(.semibold)).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Text(detail).font(Theme.Text.minimum).foregroundStyle(Theme.inkSoft.color).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Image(systemName: "arrow.triangle.turn.up.right.circle.fill").font(.title2).foregroundStyle(Theme.go.color)
        }
        .frame(minHeight: Theme.Size.driveButton).contentShape(.rect)
    }
}

/// The sheet behind the route screen's row and the driving screen's button.
struct ParkingSheet: View {
    var model: RouteModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                Text("Park near \(ParkingSession.shared.target?.name ?? "your destination")").font(.title2.bold()).lineLimit(2).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2).minTap() }
                    .foregroundStyle(Theme.inkSoft.color).accessibilityLabel("Close").accessibilityIdentifier("parking-close")
            }
            ScrollView { ParkingList(model: model) }
        }
        .padding(.horizontal, 16).padding(.top, 14)
        .accessibilityIdentifier("parking-sheet")
        .presentationDetents([.medium, .large]).presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationBackground(Theme.panel.color)
    }
}

/// The sheet, and what brings the streets up as a drive ends. A modifier of its own, so the map screen's long chain stays quick to type-check.
struct ParkingPresentation: ViewModifier {
    var model: RouteModel
    @State private var session = ParkingSession.shared

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $session.showing) { ParkingSheet(model: model) }
            .onChange(of: model.destination != nil) { _, has in if !has { session.showing = false } }
            .onChange(of: model.nearParkingEnd) { _, near in load(near) }
            // no list to read while moving: offered before leaving, standing still, and on arrival
            .onChange(of: model.navigating && model.underWay) { _, moving in if moving { session.showing = false } }
    }

    private func load(_ near: Bool) {
        guard near, let d = model.destination else { return }
        session.load(session.target(for: d, name: model.destinationName))
    }
}

/// The route screen: one row that says what there is near the destination and opens the list.
struct ParkingRow: View {
    var model: RouteModel
    private var session: ParkingSession { ParkingSession.shared }

    var body: some View {
        if let d = model.destination {
            let t = session.target(for: d, name: model.destinationName)
            Button { open() } label: {
                HStack(spacing: 10) {
                    Image(systemName: "parkingsign.circle.fill").font(.title2).foregroundStyle(Theme.curb.color)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Parking").font(Theme.Text.secondary.weight(.semibold))
                        // Two lines from the start: the answer comes after the route, and a row that grows then moves the route cards under a finger.
                        Text(session.summary).font(Theme.Text.minimum).foregroundStyle(Theme.inkSoft.color).lineLimit(2, reservesSpace: true)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").foregroundStyle(Theme.inkSoft.color)
                }
                .frame(minHeight: Theme.Size.minTap).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityIdentifier("route-parking")
            .task(id: "\(t.latitude),\(t.longitude)") { session.load(t) }
        }
    }

    private func open() {
        session.showing = true
        if !model.navigating, session.framing.count > 1 { model.camera = CameraCommand(id: (model.camera?.id ?? 0) + 1, coords: session.framing) }
    }
}

/// The driving screen, near the end: one large button.
struct ParkingButton: View {
    var model: RouteModel

    var body: some View {
        Button { ParkingSession.shared.showing = true } label: {
            Label("Parking", systemImage: "parkingsign.circle.fill").font(Theme.Text.cue).foregroundStyle(.white)
                .padding(.horizontal, 16).frame(minHeight: Theme.Size.driveButton)
                .background(Theme.curbFill.color, in: .capsule)
                .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
        }
        .buttonStyle(.plain).accessibilityIdentifier("drive-parking")
    }
}
