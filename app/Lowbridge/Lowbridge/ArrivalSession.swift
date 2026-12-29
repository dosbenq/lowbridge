import CoreLocation
import LowbridgeGuidance
import LowbridgePlaces
import LowbridgeSearch
import LowbridgeWalk
import MapKit
import Observation
import SwiftUI

/// NAV-24 (US-27): what happens at the end of a drive. The first fix within 20 m of the end latches the arrival, as do slow fixes in a
/// car park by the pin just short of it (`NearArrival`). It stays even if the car then creeps off the line, and no reroute starts from
/// there. Then: which side of the street the destination is on, the trip summary, parking near it, "Park here", and the walk from the
/// car (WalkSession; Apple Maps is offered only when the walk cannot be planned here). The logic is in `LowbridgeGuidance` (Arrival.swift, RouteTracker.swift); this is the state the views read.
@MainActor @Observable
final class ArrivalSession {
    private(set) var latched = false
    private(set) var reading: ArrivalSide.Reading?
    var side: StreetSide? { reading?.side }
    private(set) var summary: TripSummary?
    /// The car's saved spot (one, kept on this device only); survives the app.
    private(set) var parked = ParkedSpotStore.standard.load()
    private(set) var destinationName: String?
    @ObservationIgnored private(set) var destination: CLLocationCoordinate2D?
    @ObservationIgnored private var odometer = TripOdometer()
    @ObservationIgnored private var gate = ArrivalLatch()  // NAV-24b: one bad fix near the end does not latch
    @ObservationIgnored private var lot = NearArrival()
    @ObservationIgnored private var lastFix: CLLocation?
    @ObservationIgnored private var routeID = -1

    /// Guidance started: a new trip, nothing latched.
    func begin() { reset() }

    /// Guidance ended or the route was cleared.
    func reset() {
        gate.reset(); lot.reset(); lastFix = nil; latched = false; reading = nil; cached = nil; summary = nil; destinationName = nil; destination = nil
        odometer.reset()
    }

    /// Every fix while navigating (before the arrival: afterwards the summary stays as it was).
    func fix(_ loc: CLLocation) {
        guard !latched else { return }
        lastFix = loc
        if !odometer.isRunning { odometer.begin(at: loc.timestamp) }
        odometer.add(GeoPoint(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude), accuracy_m: loc.horizontalAccuracy, at: loc.timestamp)
    }

    /// Every fix's progress. The first one that has arrived latches; the side is read from the route as it ended.
    func progress(_ p: GuidanceProgress, model: RouteModel, at: Date, accuracy_m: Double) {
        guard !latched, !model.routeIsPartial, let r = model.route, let d = model.destination else { return }
        let atEnd = gate.latches(arrived: p.arrived, accuracy_m: accuracy_m)
        let inLot = lot.latches(lastLeg: !r.maneuvers.dropFirst(p.step).contains { $0.type == "arrive_waypoint" }, remaining_m: p.remaining_m, offset_m: p.offset_m,
                                pin_m: lastFix?.distance(from: CLLocation(latitude: d.latitude, longitude: d.longitude)) ?? .infinity,
                                speed_mps: lastFix?.speed ?? -1, accuracy_m: accuracy_m)
        guard atEnd || inLot else { return }
        latched = true
        destination = d; destinationName = model.destinationName
        reading = sideOfStreet(model: model)
        summary = odometer.summary(arrivedAt: at)
        if let rd = reading { print(String(format: "ARRIVAL side=%@ lateral=%.1f m along=%.1f m", rd.side?.rawValue ?? "none", rd.lateral_m, rd.along_m)); fflush(stdout) }
        else { print("ARRIVAL side=none"); fflush(stdout) }
        model.trafficLoop?.cancel(); model.trafficLoop = nil; model.dropFasterRoute()  // no traffic reroute from the car park
        model.camera = CameraCommand(id: (model.camera?.id ?? 0) + 1, coords: [model.here ?? d, d])  // the car and the pin in one frame
        model.overlayVersion += 1
        ParkingSession.shared.load(ParkingSession.shared.target(for: d, name: model.destinationName))
    }

    /// The side from the route's end, for the voice (which says the arrival 20 to 200 m before the latch) and for the latch itself. One reading per route.
    func sideOfStreet(model: RouteModel) -> ArrivalSide.Reading? {
        guard let r = model.route, let d = model.destination else { return nil }
        if cached?.route == model.routeID { return cached?.reading }
        let line = r.geometry.coordinates.suffix(200).map { GeoPoint(latitude: $0[1], longitude: $0[0]) }  // the last stretch gives the direction
        let reading = ArrivalSide.side(route: line, destination: GeoPoint(latitude: d.latitude, longitude: d.longitude))
        cached = (model.routeID, reading)
        return reading
    }
    @ObservationIgnored private var cached: (route: Int, reading: ArrivalSide.Reading?)?

    /// For the test status line.
    var statusWord: String {
        guard latched else { return "none" }
        switch ParkingSession.shared.lots {
        case .searching: return "searching"
        case .options(let o): return "options\(o.count)"
        case .noneNearby: return "none-nearby"
        case .noData: return "no-data"
        }
    }

    // MARK: park here

    /// Saves where the car is now (the phone's position), not where the destination is.
    func parkHere(at c: CLLocationCoordinate2D, note: String?) {
        let s = ParkedSpot(point: GeoPoint(latitude: c.latitude, longitude: c.longitude), savedAt: .now, note: note ?? "")
        ParkedSpotStore.standard.save(s); parked = s
    }
    func forgetParked() { ParkedSpotStore.standard.clear(); parked = nil }

    // MARK: walking handoff, for where there is no walking data

    /// Apple Maps, walking directions from where the phone is to `c`.
    static func walk(to c: CLLocationCoordinate2D, name: String?) {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: c))
        item.name = name ?? "Destination"
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
    }
}

extension PlaceSearch {
    /// Parking (OSM `amenity=parking`, from the search index) near `c`. Three answers, never mixed up: lots within walking range,
    /// none within range (the data covers here), or no data to say (not installed, not downloaded, or the search failed).
    func parking(near c: CLLocationCoordinate2D) async -> ParkingResult {
        await opened()
        let q = SearchQuery(text: "", focus: LowbridgeSearch.Coordinate(lat: c.latitude, lon: c.longitude), limit: 20, category: "parking")
        let dest = GeoPoint(latitude: c.latitude, longitude: c.longitude)
        do {
            let a = try await finder.search(q)
            // What the map says about each: a private or permit lot is no use to a driver, so it is not offered at all.
            let lots = a.results.compactMap { r -> ParkingCandidate? in
                let info = LotTable.bundled[r.osm]
                if info?.access == .restricted { return nil }
                return ParkingCandidate(id: r.id, name: r.name, location: GeoPoint(latitude: r.location.lat, longitude: r.location.lon), note: info?.words ?? "")
            }
            return ParkingRanker.result(lots, near: dest, hasData: a.isComplete && !a.isLayerMissing)
        } catch { return .noData }
    }
}

extension LotInfo {
    /// "Garage · Paid", for the list. Empty when the map says nothing the driver needs.
    var words: String {
        var w: [String] = []
        switch kind {
        case .garage: w.append("Garage")
        case .underground: w.append("Underground garage")
        case .unsaid: break
        }
        if paid { w.append("Paid") }
        if access == .customers { w.append("Customers only") }
        return w.joined(separator: " · ")
    }
}

// MARK: views

/// The arrival panel under the guidance card: summary, "Remember where I parked", the walk, Done and parking nearby. Replaces the time-left row.
struct ArrivalPanel: View {
    var model: RouteModel
    private var a: ArrivalSession { model.arrivalSession }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let s = a.summary {
                HStack(spacing: 6) {
                    Image(systemName: "flag.checkered").foregroundStyle(Theme.inkSoft.color)
                    Text("\(RoutePanel.distance(s.distance_m)) · \(RoutePanel.duration(s.duration_s)) · arrived \(s.arrivedAt.formatted(date: .omitted, time: .shortened))")
                        .font(Theme.Text.secondary).lineLimit(1).minimumScaleFactor(0.8)
                }
                .accessibilityElement(children: .combine).accessibilityIdentifier("arrival-summary")
            }
            if let n = a.destinationName, !n.isEmpty { Text(n).font(Theme.Text.heading).lineLimit(2) }
            let behind = ParkingSession.shared.walkTarget(for: a.destination)  // parked away from the place: it is still where you are going
            let walkWords: String = behind.map { "Walk to \($0.name)" } ?? "Walk there"
            Button { model.arrivalSession.parkHere(at: model.here ?? a.destination ?? .init(), note: a.destinationName) } label: {
                Label(a.parked == nil ? "Remember where I parked" : "Parking spot saved", systemImage: a.parked == nil ? "parkingsign.circle.fill" : "checkmark.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(DriveButtonStyle(wide: true)).accessibilityIdentifier("arrival-park-here")
            HStack(spacing: 8) {
                if let d = behind?.coord ?? a.destination {
                    Button {
                        let n = behind?.name ?? a.destinationName
                        if behind != nil, let here = model.here { model.arrivalSession.parkHere(at: here, note: n) }  // so the way back to the car is kept
                        model.stopNavigation(); WalkSession.shared.plan(to: d, name: n, fromHere: true)
                    } label: { Label(walkWords, systemImage: "figure.walk") }
                        .buttonStyle(ArrivalButtonStyle(fill: Theme.catTrip)).accessibilityLabel("Walk the last bit").accessibilityIdentifier("arrival-walk")
                }
                Button("Done") { model.stopNavigation(); model.reset() }  // the trip is over: the route and its pin go
                    .buttonStyle(ArrivalButtonStyle(fill: Theme.doneFill)).accessibilityIdentifier("arrival-done")
            }
            CoachBriefing(model: model, after: true)  // ND-4: the recap
            ScrollView { ParkingList(model: model) }.frame(height: 190)  // scrolls, so Done stays on screen
        }
    }
}

extension RouteModel {
    /// The message for the share sheet, saying the arrival time on screen: the drive's while driving, the route's before Start.
    /// nil when there is no time to give (no route, no fix yet, already there).
    func arrivalMessage(now: Date = Date()) -> String? {
        let places = PlacesStore.shared.places
        func isAt(_ p: Place?) -> Bool {
            guard let p, let d = destination else { return false }
            return CLLocation(latitude: p.lat, longitude: p.lon).distance(from: CLLocation(latitude: d.latitude, longitude: d.longitude)) < 50
        }
        let to = ArrivalShare.Destination(name: destinationName, isHome: isAt(places.home), isWork: isAt(places.work))
        if navigating {
            guard let arrival, progress?.arrived == false, !arrivalSession.latched else { return nil }
            return ArrivalShare.message(to: to, arrival: arrival, now: now)
        }
        guard let r = route else { return nil }
        let leave = departureDate
        return ArrivalShare.message(to: to, arrival: leave.addingTimeInterval(r.duration_s + (stretch?.rest_s ?? 0)), departure: leave, now: now)
    }
}

/// Opens the iPhone's share sheet with the arrival time written out. The driver picks who gets it and sends it.
struct ShareArrivalButton<Content: View>: View {
    var model: RouteModel
    @ViewBuilder var label: Content

    var body: some View {
        if let text = model.arrivalMessage() {
            ShareLink(item: text, subject: Text("My arrival time")) { label }
                .buttonStyle(.plain).accessibilityLabel("Share arrival time").accessibilityIdentifier("share-arrival")
        }
    }
}

/// Buttons that share the width of the panel.
private struct ArrivalButtonStyle: ButtonStyle {
    var fill = Theme.goFill
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Theme.Text.cue).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: Theme.Size.driveButton).padding(.horizontal, 6)
            .background(fill.color.opacity(configuration.isPressed ? 0.8 : 1), in: .capsule)
    }
}

/// With no route: the saved car spot, with the way back to it and a way to forget it.
struct ParkedCarRow: View {
    var model: RouteModel
    var body: some View {
        if let p = model.arrivalSession.parked {
            HStack(spacing: 10) {
                Image(systemName: "parkingsign.circle.fill").foregroundStyle(Theme.poiAuto.color)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Your car").font(Theme.Text.secondary.weight(.semibold))
                    Text(p.note.isEmpty ? p.age(now: .now) : "\(p.age(now: .now)) · near \(p.note)").font(Theme.Text.minimum).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button { WalkSession.shared.plan(to: .init(latitude: p.latitude, longitude: p.longitude), name: "Your car", fromHere: true) } label: { Image(systemName: "figure.walk").minTap() }
                    .accessibilityLabel("Walk to your car")
                Button { model.arrivalSession.forgetParked() } label: { Image(systemName: "xmark.circle.fill").minTap() }
                    .foregroundStyle(.secondary).accessibilityLabel("Forget where the car is")
            }
            .accessibilityIdentifier("parked-car-row")
        }
    }
}
