import CoreLocation
import LowbridgeGuidance
import LowbridgeSearch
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
    private(set) var parking = ParkingResult.searching
    /// The car's saved spot (one, kept on this device only); survives the app.
    private(set) var parked = ParkedSpotStore.standard.load()
    private(set) var destinationName: String?
    @ObservationIgnored private(set) var destination: CLLocationCoordinate2D?
    @ObservationIgnored private var odometer = TripOdometer()
    @ObservationIgnored private var gate = ArrivalLatch()  // NAV-24b: one bad fix near the end does not latch
    @ObservationIgnored private var lot = NearArrival()
    @ObservationIgnored private var lastFix: CLLocation?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var routeID = -1

    /// Guidance started: a new trip, nothing latched.
    func begin() { reset() }

    /// Guidance ended or the route was cleared.
    func reset() {
        task?.cancel(); task = nil
        gate.reset(); lot.reset(); lastFix = nil; latched = false; reading = nil; cached = nil; summary = nil; parking = .searching; destinationName = nil; destination = nil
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
        model.trafficLoop?.cancel(); model.trafficLoop = nil  // no traffic reroute from the car park
        model.camera = CameraCommand(id: (model.camera?.id ?? 0) + 1, coords: [model.here ?? d, d])  // the car and the pin in one frame
        model.overlayVersion += 1
        parking = .searching
        task = Task { [weak self] in
            let result = await PlaceSearch.shared.parking(near: d)
            guard !Task.isCancelled else { return }
            self?.parking = result
        }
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
        switch parking {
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
        let q = SearchQuery(text: "", focus: LowbridgeSearch.Coordinate(lat: c.latitude, lon: c.longitude), limit: 12, category: "parking")
        let dest = GeoPoint(latitude: c.latitude, longitude: c.longitude)
        do {
            let a = try await finder.search(q)
            let lots = a.results.map { ParkingCandidate(id: $0.id, name: $0.name, location: GeoPoint(latitude: $0.location.lat, longitude: $0.location.lon)) }
            return ParkingRanker.result(lots, near: dest, hasData: a.isComplete && !a.isLayerMissing)
        } catch { return .noData }
    }
}

// MARK: views

/// The arrival panel under the guidance card: summary, "Remember where I parked", the walk, Done and parking nearby. Replaces the time-left row.
struct ArrivalPanel: View {
    var model: RouteModel
    private var a: ArrivalSession { model.arrivalSession }
    @State private var showParking = true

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
            Button { model.arrivalSession.parkHere(at: model.here ?? a.destination ?? .init(), note: a.destinationName) } label: {
                Label(a.parked == nil ? "Remember where I parked" : "Parking spot saved", systemImage: a.parked == nil ? "parkingsign.circle.fill" : "checkmark.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(DriveButtonStyle(wide: true)).accessibilityIdentifier("arrival-park-here")
            HStack(spacing: 8) {
                if let d = a.destination {
                    Button { let n = a.destinationName; model.stopNavigation(); WalkSession.shared.plan(to: d, name: n, fromHere: true) } label: { Label("Walk there", systemImage: "figure.walk") }
                        .buttonStyle(ArrivalButtonStyle(fill: Theme.catTrip)).accessibilityLabel("Walk the last bit").accessibilityIdentifier("arrival-walk")
                }
                Button("Done") { model.stopNavigation(); model.reset() }  // the trip is over: the route and its pin go
                    .buttonStyle(ArrivalButtonStyle(fill: Theme.doneFill)).accessibilityIdentifier("arrival-done")
            }
            CoachBriefing(model: model, after: true)  // ND-4: the recap
            ParkingList(model: model)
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

/// Parking near the destination. Says what it knows: lots, none in range, or that there is no place data here.
struct ParkingList: View {
    var model: RouteModel
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch model.arrivalSession.parking {
            case .searching:
                Label("Looking for parking…", systemImage: "parkingsign").font(Theme.Text.secondary).foregroundStyle(Theme.inkSoft.color)
                    .accessibilityIdentifier("arrival-parking-state")
            case .options(let lots):
                Text("Parking nearby").font(Theme.Text.secondary.weight(.semibold))
                Text("The map data does not say which lots are private or paid.").font(Theme.Text.minimum).foregroundStyle(Theme.inkSoft.color)
                    .fixedSize(horizontal: false, vertical: true)
                if lots.count > 3 {  // three and a half rows, so it shows that the list scrolls
                    ScrollView { VStack(spacing: 4) { ForEach(lots) { row($0) } } }.frame(height: Theme.Size.minTap * 3.5 + 12)
                } else {
                    ForEach(lots) { row($0) }
                }
            case .noneNearby(let r):
                Label("No parking within \(ParkingRanker.label(r)) in the place data.", systemImage: "parkingsign")
                    .font(Theme.Text.secondary).foregroundStyle(Theme.inkSoft.color).accessibilityIdentifier("arrival-parking-state")
            case .noData:
                Label("No place data on this phone for here, so no parking to suggest.", systemImage: "parkingsign")
                    .font(Theme.Text.secondary).foregroundStyle(Theme.inkSoft.color).accessibilityIdentifier("arrival-parking-state")
            }
        }
    }

    private func row(_ l: ParkingOption) -> some View {
        Button { go(l) } label: {
            HStack {
                Image(systemName: "parkingsign.circle.fill").foregroundStyle(Theme.poiAuto.color)
                Text(l.name).lineLimit(1)
                Spacer()
                Text(ParkingRanker.label(l.distance_m)).foregroundStyle(Theme.inkSoft.color)
            }
            .font(Theme.Text.secondary).frame(minHeight: Theme.Size.minTap).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityIdentifier("arrival-parking-option")
        .accessibilityLabel("\(l.name), \(ParkingRanker.label(l.distance_m)) from the destination. Drive there")
    }

    /// Drive to the lot: this trip ends and a route to it is planned from here; Start begins it.
    private func go(_ l: ParkingOption) {
        let c = CLLocationCoordinate2D(latitude: l.location.latitude, longitude: l.location.longitude)
        model.stopNavigation()
        model.setDestination(c, name: l.name)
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
