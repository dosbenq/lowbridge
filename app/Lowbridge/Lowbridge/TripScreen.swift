import LowbridgeTripModel
import LowbridgeTripScreen
import MapLibre
import SwiftUI

// Trip screen (PL-8): the saved trip on the map with one colour per day, a stop list grouped by day, and a cost bar.
// The grouping, drive times, over-limit flags and costs come from `app/TripScreen` (tested there); this file only draws them.

extension Theme {
    /// A day's colour as design tokens, from the tested palette (`DayPalette`).
    static func day(_ c: DayColour) -> Token { Token(light: c.lightHex, dark: c.darkHex) }
    /// The cost bar's two segments: neutral grey and ink, so they are neither a day colour nor one of the app's meanings.
    static let costFuel = Token(light: "#6B7280", dark: "#9CA3AF")
    static let costStays = Token(light: "#111827", dark: "#F3F4F6")
    /// Day number badge fill: the Light value in both appearances, so the white numeral keeps 4.5:1 (the Dark values are for lines on the dark map).
    static func dayBadge(_ c: DayColour) -> Token { Token(light: c.lightHex, dark: c.lightHex) }
}

@MainActor @Observable
final class TripScreenState {
    static let shared = TripScreenState()
    var show = false
    /// "Type a destination and stops": the entry sheet opens once this screen has closed.
    var typeAfterClose = false
    /// `-tripDemo YES` saves and opens a sample trip; `-tripOpen YES` opens the newest saved one; `-tripScroll N` scrolls the list to day N (screenshots).
    static let demo = ProcessInfo.processInfo.arguments.contains("-tripDemo")
    static let launchOpen = demo || ProcessInfo.processInfo.arguments.contains("-tripOpen")
    static let scrollTo = UserDefaults.standard.integer(forKey: "tripScroll")
    private(set) var model: TripScreenModel?

    private var store: FileTripStore? {
        (try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)).map(FileTripStore.documents(in:))
    }

    /// Loads the newest saved trip. `-tripDemo YES` saves a sample North Carolina trip first, for screenshots.
    func open() {
        if Self.demo, let store { try? store.save(TripDemo.trip) }
        model = (try? store?.list().trips.first).map { TripScreenModel(trip: $0) }
        show = true
    }
}

struct TripScreenView: View {
    var state: TripScreenState
    /// The two ways to start a plan; the screen closes first.
    var speak: () -> Void = {}
    var draw: () -> Void = {}
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    private func typeTrip() { state.typeAfterClose = true; dismiss() }

    /// A saved trip is showing: the same three ways to plan another.
    private var newTrip: some View {
        Menu {
            Button { dismiss(); speak() } label: { Label("Say your trip", systemImage: "mic.fill") }
            Button { dismiss(); draw() } label: { Label("Draw your route", systemImage: "pencil.tip") }
            Button { typeTrip() } label: { Label("Type a destination and stops", systemImage: "keyboard") }
        } label: { Image(systemName: "plus").font(.title3).foregroundStyle(Theme.go.color).minTap().background(.regularMaterial, in: .circle) }
            .accessibilityLabel("Plan another trip").accessibilityIdentifier("trip-new").padding(.vertical, 8)
    }

    private var close: some View {
        Button { dismiss() } label: { Image(systemName: "xmark").font(.title3).foregroundStyle(Theme.go.color).minTap().background(.regularMaterial, in: .circle) }
            .accessibilityLabel("Close trip").accessibilityIdentifier("trip-close").padding(8)
    }

    var body: some View {
        if let m = state.model {
            VStack(spacing: 0) {
                TripMap(model: m, dark: scheme == .dark)
                    .overlay(alignment: .topLeading) { legend(m).padding(8) }
                    .overlay(alignment: .topTrailing) { HStack(spacing: 0) { newTrip; close } }
                    .frame(maxHeight: 300)
                    .accessibilityIdentifier("trip-map")
                ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.name).font(Theme.Text.instruction)
                            Text("\(m.days.count) days · \(m.totalDistanceText) · \(m.totalDriveText) driving").font(Theme.Text.secondary).foregroundStyle(.secondary)
                        }
                        ForEach(m.days) { day in DayCard(day: day).id("day-\(day.number)") }
                    }
                    .padding(12)
                }
                .onAppear { if TripScreenState.scrollTo > 0 { proxy.scrollTo("day-\(TripScreenState.scrollTo)", anchor: .top) } }
                }
                CostBarView(cost: m.cost)
            }
        } else {
            VStack(spacing: 14) {
                Spacer()
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath.fill").font(.system(size: 40, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 88, height: 88).background(Theme.catTrip.color.gradient, in: .rect(cornerRadius: 26, style: .continuous))
                    .accessibilityHidden(true)
                Text("Plan a trip").font(.system(size: 30, weight: .heavy, design: .rounded)).accessibilityAddTraits(.isHeader)
                Text("Say or type where you want to go and the stops on the way, or draw the road you want on the map. A saved trip shows here.")
                    .font(Theme.Text.secondary).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Spacer()
                Button { dismiss(); speak() } label: { Label("Say your trip", systemImage: "mic.fill").frame(maxWidth: .infinity) }
                    .buttonStyle(DriveButtonStyle(wide: true)).accessibilityIdentifier("trip-speak")
                Button { dismiss(); draw() } label: {
                    Label("Draw your route", systemImage: "pencil.tip").font(Theme.Text.cue).foregroundStyle(Theme.go.color)
                        .frame(maxWidth: .infinity, minHeight: Theme.Size.driveButton).background(Theme.panelInset.color, in: .capsule)
                }
                .buttonStyle(.plain).accessibilityIdentifier("trip-draw")
                Button { typeTrip() } label: {
                    Label("Type a destination and stops", systemImage: "keyboard").font(Theme.Text.cue).foregroundStyle(Theme.go.color)
                        .lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: Theme.Size.driveButton).background(Theme.panelInset.color, in: .capsule)
                }
                .buttonStyle(.plain).accessibilityIdentifier("trip-type")
            }
            .padding(24)
            .background(Theme.panel.color)
            .overlay(alignment: .topTrailing) { close }
        }
    }

    private func legend(_ m: TripScreenModel) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(m.days) { d in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(Theme.day(d.colour).color).frame(width: 18, height: 6)
                    Text("\(d.number)").font(.system(size: 13, weight: .bold)).monospacedDigit()
                    Text(d.driveText).font(Theme.Text.minimum).monospacedDigit()
                    if d.overLimit { Image(systemName: "exclamationmark.triangle.fill").font(Theme.Text.minimum).foregroundStyle(Theme.act.color) }
                }
            }
        }
        .padding(8).background(.regularMaterial, in: .rect(cornerRadius: 10))
        .accessibilityElement(children: .combine).accessibilityIdentifier("trip-legend")
    }
}

private struct DayCard: View {
    let day: DaySection
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("\(day.number)").font(Theme.Text.cue).foregroundStyle(.white).frame(width: 28, height: 28)
                    .background(Theme.dayBadge(day.colour).color, in: .circle)
                Text(day.title).font(Theme.Text.cue)
                if let date = day.date { Text(date).font(Theme.Text.secondary).foregroundStyle(.secondary) }
                Spacer()
                Text("\(day.driveText) · \(day.distanceText)").font(Theme.Text.secondary).monospacedDigit()
            }
            if day.overLimit {
                Label("Over the \(day.limitText) daily limit", systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.Text.minimum.weight(.semibold)).foregroundStyle(Theme.act.color)
            }
            ForEach(Array(day.stops.enumerated()), id: \.offset) { _, s in
                HStack(spacing: 8) {
                    Image(systemName: icon(s.kind)).frame(width: 22).foregroundStyle(Theme.day(day.colour).color)
                    Text(s.name).font(Theme.Text.secondary)
                    Spacer()
                    if s.nights > 0 { Text("\(s.nights) night\(s.nights == 1 ? "" : "s")").font(Theme.Text.minimum).foregroundStyle(.secondary) }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: .rect(cornerRadius: Theme.Size.cardRadius))
        .overlay(alignment: .leading) { Capsule().fill(Theme.day(day.colour).color).frame(width: 4).padding(.vertical, 10) }
        .accessibilityIdentifier("day-\(day.number)")
    }

    private func icon(_ k: StopKind) -> String {
        switch k { case .start: "flag.fill"; case .end: "mappin.circle.fill"; case .overnight: "bed.double.fill"; case .waypoint: "circle.fill" }
    }
}

private struct CostBarView: View {
    let cost: CostBar
    @State private var showWhy = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(cost.totalText).font(Theme.Text.distance).accessibilityIdentifier("cost-total")
                Text("est. \(cost.rangeText)").font(Theme.Text.secondary).foregroundStyle(.secondary)
                Spacer()
                Button { showWhy = true } label: { Image(systemName: "info.circle") }.minTap().accessibilityLabel("About these estimates")
            }
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(Array(cost.segments.enumerated()), id: \.offset) { i, s in
                        Rectangle().fill(i == 0 ? Theme.costFuel.color : Theme.costStays.color).frame(width: max(2, g.size.width * s.fraction))
                    }
                }.clipShape(.rect(cornerRadius: 5))
            }.frame(height: 12)
            HStack(spacing: 16) {
                ForEach(Array(cost.segments.enumerated()), id: \.offset) { i, s in
                    HStack(spacing: 4) {
                        Image(systemName: i == 0 ? "fuelpump.fill" : "bed.double.fill").foregroundStyle(i == 0 ? Theme.costFuel.color : Theme.costStays.color)
                        Text("\(s.label) \(s.text)").font(Theme.Text.secondary).monospacedDigit()
                    }
                }
            }
            if cost.perPerson.count > 1 || cost.perPerson.first?.name != "You" {
                Text(cost.perPerson.map { "\($0.name) \($0.typicalText)" }.joined(separator: " · ")).font(Theme.Text.secondary).monospacedDigit()
                    .accessibilityIdentifier("cost-split")
            } else if let p = cost.perPerson.first { Text("Per person: \(p.typicalText)").font(Theme.Text.secondary) }
            Text(cost.note).font(Theme.Text.minimum).foregroundStyle(.secondary)
        }
        .padding(12).background(.regularMaterial)
        .sheet(isPresented: $showWhy) {
            NavigationStack {
                List(cost.assumptions, id: \.self) { Text($0).font(Theme.Text.secondary) }
                    .navigationTitle("How this is estimated").navigationBarTitleDisplayMode(.inline)
            }.presentationDetents([.medium])
        }
    }
}

/// The map: one source, one line layer per day, drawn again after every style load (a look switch drops them).
struct TripMap: UIViewRepresentable {
    let model: TripScreenModel
    let dark: Bool

    func makeCoordinator() -> Coordinator { Coordinator(model: model, dark: dark) }

    func makeUIView(context: Context) -> MLNMapView {
        let map = MLNMapView(frame: .zero, styleURL: Look.classic.url(dark: dark))
        map.delegate = context.coordinator
        map.minimumZoomLevel = 0
        map.maximumZoomLevel = 19
        map.compassViewPosition = .bottomRight
        context.coordinator.dark = dark
        return map
    }

    func updateUIView(_ map: MLNMapView, context: Context) {
        if context.coordinator.dark != dark {
            context.coordinator.dark = dark
            map.styleURL = Look.classic.url(dark: dark)  // didFinishLoading draws the days again
        }
    }

    final class Coordinator: NSObject, MLNMapViewDelegate {
        let model: TripScreenModel
        var dark: Bool
        private var fitted = false
        init(model: TripScreenModel, dark: Bool) { self.model = model; self.dark = dark }

        func mapView(_ map: MLNMapView, didFinishLoading style: MLNStyle) {
            var shapes: [MLNShape & MLNFeature] = []
            for d in model.days where d.polyline.count > 1 {
                var c = d.polyline.map { CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) }
                let f = MLNPolylineFeature(coordinates: &c, count: UInt(c.count))
                f.attributes = ["day": d.index]
                shapes.append(f)
            }
            let overnight = model.days.flatMap(\.stops).filter { $0.kind != .waypoint }
            for s in overnight {
                let p = MLNPointFeature(); p.coordinate = .init(latitude: s.lat, longitude: s.lon); p.attributes = ["kind": s.kind.rawValue]; shapes.append(p)
            }
            let src = MLNShapeSource(identifier: "trip", shape: MLNShapeCollectionFeature(shapes: shapes), options: nil)
            style.addSource(src)
            for d in model.days {
                let colour = Theme.day(d.colour)
                let casing = MLNLineStyleLayer(identifier: "trip-casing-\(d.index)", source: src)
                casing.predicate = NSPredicate(format: "day == %d", d.index)
                casing.lineColor = NSExpression(forConstantValue: UIColor(white: dark ? 0 : 1, alpha: 1))
                casing.lineWidth = NSExpression(forConstantValue: 9)
                casing.lineCap = NSExpression(forConstantValue: "round"); casing.lineJoin = NSExpression(forConstantValue: "round")
                style.addLayer(casing)
                let line = MLNLineStyleLayer(identifier: "trip-day-\(d.index)", source: src)
                line.predicate = casing.predicate
                line.lineColor = NSExpression(forConstantValue: UIColor(hex: colour.hex(dark: dark)))
                line.lineWidth = NSExpression(forConstantValue: 6)
                line.lineCap = NSExpression(forConstantValue: "round"); line.lineJoin = NSExpression(forConstantValue: "round")
                style.addLayer(line)
            }
            let dots = MLNCircleStyleLayer(identifier: "trip-stops", source: src)
            dots.predicate = NSPredicate(format: "kind != nil")
            dots.circleRadius = NSExpression(forConstantValue: 6)
            dots.circleColor = NSExpression(forConstantValue: UIColor.white)
            dots.circleStrokeColor = NSExpression(forConstantValue: UIColor(hex: "#0B1220"))
            dots.circleStrokeWidth = NSExpression(forConstantValue: 2.5)
            style.addLayer(dots)
            fit(map)
        }

        /// Frames the whole route once the map has a size (in dark mode the style can load before the first layout).
        func fit(_ map: MLNMapView) {
            guard !fitted, map.bounds.width > 0, let b = model.bounds else { return }
            fitted = true
            let bounds = MLNCoordinateBounds(sw: .init(latitude: b.south, longitude: b.west), ne: .init(latitude: b.north, longitude: b.east))
            map.setVisibleCoordinateBounds(bounds, edgePadding: UIEdgeInsets(top: 60, left: 40, bottom: 30, right: 40), animated: false)
        }

        func mapViewDidFinishRenderingFrame(_ map: MLNMapView, fullyRendered: Bool) { fit(map) }
    }
}

/// Sample trip for `-tripDemo YES`: Raleigh to Cherokee over three days, the last one deliberately long.
enum TripDemo {
    static var trip: Trip {
        func stop(_ id: String, _ name: String, _ lat: Double, _ lon: Double, _ kind: StopKind) -> LowbridgeTripModel.Stop { LowbridgeTripModel.Stop(id: id, name: name, lat: lat, lon: lon, kind: kind) }
        let ral = stop("ral", "Raleigh", 35.7796, -78.6382, .start), gso = stop("gso", "Greensboro", 36.0726, -79.7920, .waypoint)
        let clt = stop("clt", "Charlotte", 35.2271, -80.8431, .overnight), hic = stop("hic", "Hickory", 35.7345, -81.3412, .waypoint)
        let avl = stop("avl", "Asheville", 35.5951, -82.5515, .overnight), che = stop("che", "Cherokee", 35.4787, -83.3158, .end)
        func leg(_ a: LowbridgeTripModel.Stop, _ b: LowbridgeTripModel.Stop, _ via: [(Double, Double)], km: Double, hours: Double) -> Leg {
            let pts = [(a.lat, a.lon)] + via + [(b.lat, b.lon)]
            return Leg(from: a, to: b, polyline: pts.map { (lat: $0.0, lon: $0.1) }, distanceM: km * 1000, durationS: hours * 3600)
        }
        return Trip(id: "demo-nc", name: "Triangle to the Smokies", startDate: "2027-07-10", group: LowbridgeTripModel.Group(
            travellers: [Traveller(id: "t1", name: "Sam"), Traveller(id: "t2", name: "Kim", shareWeight: 2), Traveller(id: "t3", name: "Ari", shareWeight: 0.5)],
            vehicle: Vehicle(fuelEconomy: .mpg(28), fuelType: .gasoline)), days: [
            Day(index: 0, date: "2027-07-10", legs: [leg(ral, gso, [(35.95, -79.1)], km: 130, hours: 1.6), leg(gso, clt, [(35.6, -80.4)], km: 140, hours: 1.7)]),
            Day(index: 1, date: "2027-07-11", legs: [leg(clt, hic, [(35.5, -81.1)], km: 100, hours: 1.2), leg(hic, avl, [(35.65, -81.9)], km: 140, hours: 5.0)]),
            Day(index: 2, date: "2027-07-12", legs: [leg(avl, che, [(35.55, -82.9)], km: 90, hours: 1.6)]),
        ])
    }
}
