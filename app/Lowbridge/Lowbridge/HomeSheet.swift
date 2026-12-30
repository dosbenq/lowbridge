import CoreLocation
import LowbridgeEngine
import LowbridgeGuidance
import LowbridgePlaces
import SwiftUI

/// A search opened from Home: what to start with, and (for Set Home / Set Work) where the pick goes.
struct HomeSearch {
    let id = UUID()
    var prompt = "Search destination"
    var choose: ((Place) -> Void)?
}

/// The kinds of place offered on Home. Each query is a phrase the search knows, the same as typing it.
struct HomeCategory: Identifiable {
    let id: String, title: String, symbol: String, queries: [String], tint: Theme.Token
    static let all: [HomeCategory] = [
        .init(id: "coffee", title: "Coffee", symbol: "cup.and.saucer.fill", queries: ["coffee"], tint: Theme.catFood),
        .init(id: "food", title: "Food and drink", symbol: "fork.knife", queries: ["restaurant"], tint: Theme.catFood),
        .init(id: "fuel", title: "Fuel", symbol: "fuelpump.fill", queries: ["gas station"], tint: Theme.catFuel),
        .init(id: "parking", title: "Parking", symbol: "parkingsign", queries: ["parking"], tint: Theme.catTrip),
        .init(id: "grocery", title: "Groceries", symbol: "cart.fill", queries: ["grocery"], tint: Theme.catGrocery),
        .init(id: "pharmacy", title: "Pharmacy", symbol: "cross.case.fill", queries: ["pharmacy"], tint: Theme.catFuel),
        .init(id: "things", title: "Things to do", symbol: "ticket.fill", queries: ["museum", "theater", "zoo"], tint: Theme.catThings),
    ]
}

/// A destination that gets a card of its own at the top of Home: where you usually go now, Work and Home.
struct HomeCard: Identifiable {
    let id: String, title: String, symbol: String
    var place: Place?  // nil: Home or Work not set yet
    var why: String?
    var wide = false
}

/// The drive times on those cards, from where you are now. Asked again when you have moved about half a kilometre.
@MainActor @Observable
final class HomeQuotes {
    static let shared = HomeQuotes()
    private(set) var seconds: [String: Double] = [:]  // by `key`
    private(set) var usual: UsualDestination?
    @ObservationIgnored private var asked = ""
    @ObservationIgnored private var loaded = false

    static func key(_ c: CLLocationCoordinate2D) -> String { String(format: "%.4f,%.4f", c.latitude, c.longitude) }

    static func cell(_ c: CLLocationCoordinate2D?) -> String {
        guard let c else { return "" }
        return String(format: "%.3f,%.3f", (c.latitude * 200).rounded() / 200, (c.longitude * 200).rounded() / 200)
    }

    /// The place the driver usually goes at this hour, from the drives saved on this phone. Nothing when saving is off.
    func suggest(model: RouteModel) {
        guard DriveLogStore.enabled, let here = model.origin else { usual = nil; return }
        if !loaded { DriveLogStore.shared.load(); loaded = true }  // read once: the store keeps its list current after that
        let places = PlacesStore.shared.places
        usual = UsualDestinations.suggest(DriveLogStore.shared.drives, now: Date().timeIntervalSince1970, here: (lat: here.latitude, lon: here.longitude),
                                          skip: [places.home, places.work].compactMap { $0.map { (lat: $0.coord.latitude, lon: $0.coord.longitude) } })
    }

    /// Only on the region's own roads: a card never downloads anything to fill in a number.
    func refresh(model: RouteModel, to targets: [CLLocationCoordinate2D]) async {
        guard let from = model.origin, case .ready = model.engineState else { return }
        let now = Self.cell(from) + targets.map(Self.key).joined()
        guard now != asked else { return }
        var found: [String: Double] = [:]
        for to in targets {
            guard await model.service.covers([from, to]) else { continue }
            let r = await model.service.route(from, to, vehicle: model.vehicle.request, options: model.avoid.request)
            if let s = r.0?.route?.duration_s { found[Self.key(to)] = s }
            guard !Task.isCancelled else { return }
        }
        seconds = found
        asked = now
    }
}

/// Home at half height: the destinations you go back to with their drive times, the kinds of place, and your car.
struct HomePeek: View {
    var model: RouteModel
    var search: (HomeSearch) -> Void
    var browse: (HomeCategory) -> Void
    var walk: () -> Void
    /// Walking data exists where you are (the chip is offered only then).
    @State private var walkable = false
    private let store = PlacesStore.shared
    private let quotes = HomeQuotes.shared
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            cards
            chips
            ParkedCarRow(model: model)  // NAV-24: where the car is
            if model.isPreparing { PreparingMap(model: model) }
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: walkKey) {
            guard let c = model.origin else { walkable = false; return }
            walkable = await AppWalkTiles.shared.covers(c)
        }
        .task(id: quoteKey) {
            quotes.suggest(model: model)
            await quotes.refresh(model: model, to: list.compactMap { $0.place?.coord })
        }
    }

    /// Changes when you move to another walking tile (about 10 km), not with every fix.
    private var walkKey: String {
        guard let c = model.origin else { return "" }
        return String(format: "%.1f,%.1f", c.latitude, c.longitude)
    }

    private var quoteKey: String {
        let p = store.places
        let ready = if case .ready = model.engineState { true } else { false }
        return "\(HomeQuotes.cell(model.origin))|\(ready)|\(p.home?.id ?? "")|\(p.work?.id ?? "")"
    }

    private var list: [HomeCard] {
        var out: [HomeCard] = []
        if let u = quotes.usual, let name = u.end.name {
            let place = Place(name: name, coord: .init(latitude: u.end.lat, longitude: u.end.lon))
            let took = u.minutes.lowerBound == u.minutes.upperBound ? "\(u.minutes.lowerBound)" : "\(u.minutes.lowerBound)\u{2013}\(u.minutes.upperBound)"
            out.append(.init(id: "home-usual", title: name, symbol: "clock.arrow.circlepath", place: place, why: "Usually \(took) min", wide: true))
        }
        out.append(.init(id: "saved-home", title: store.places.home == nil ? "Set Home" : "Home", symbol: "house.fill", place: store.places.home))
        out.append(.init(id: "saved-work", title: store.places.work == nil ? "Set Work" : "Work", symbol: "briefcase.fill", place: store.places.work))
        return out
    }

    /// Side by side, one under another at the accessibility text sizes.
    private var cards: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            ForEach(list) { c in card(c) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func card(_ c: HomeCard) -> some View {
        let time = c.place.flatMap { quotes.seconds[HomeQuotes.key($0.coord)] }
        return Button {
            if let p = c.place { model.setDestination(p.coord, name: p.name) }
            else { set(c) }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                if let t = time {
                    Text(RoutePanel.duration(t)).font(.title2.weight(.heavy)).foregroundStyle(Theme.eta.color).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                } else if c.place == nil {
                    Image(systemName: "plus").font(.title3.weight(.bold)).foregroundStyle(Theme.go.color)
                }
                HStack(spacing: 5) {
                    Image(systemName: c.symbol).font(.footnote.weight(.bold)).accessibilityHidden(true)
                    Text(c.title).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                }
                .foregroundStyle(.primary)
                if let why = c.why { Text(why).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: Theme.Size.driveButton, maxHeight: .infinity, alignment: .leading)
            .background(Theme.panelInset.color, in: .rect(cornerRadius: 18, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .layoutPriority(c.wide ? 1 : 0)
        .contextMenu { if let p = c.place { PlaceMenu(place: p) } }
        .accessibilityIdentifier(c.id)
    }

    /// Home or Work with nothing saved yet: search for it and save the pick.
    private func set(_ c: HomeCard) {
        let work = c.id == "saved-work"
        search(HomeSearch(prompt: "Search for \(work ? "Work" : "Home")", choose: { [store] p in work ? store.setWork(p) : store.setHome(p) }))
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(HomeCategory.all) { c in chip(c.title, symbol: c.symbol, id: c.id) { browse(c) } }
                if walkable { chip("Walk", symbol: "figure.walk", id: "walk", action: walk) }
            }
        }
    }

    private func chip(_ title: String, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                .padding(.horizontal, 14).frame(minHeight: Theme.Size.minTap)
                .overlay(Capsule().stroke(Theme.panelStroke.color, lineWidth: 1))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("tile-\(id)")
    }
}

/// Home at full height: saved and recent places, planning a trip, and the driving help level.
struct HomeRest: View {
    var model: RouteModel
    var search: (HomeSearch) -> Void
    var planTrip: () -> Void
    var help: () -> Void
    private let store = PlacesStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            recents
            row("Plan a trip", symbol: "point.topleft.down.to.point.bottomright.curvepath.fill", action: planTrip)
                .accessibilityIdentifier("tile-trip")
            Divider()
            DrivingHelpRow(action: help)
        }
        .padding(.horizontal, 16).padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var recents: some View {
        let others = store.places.displayEntries.filter { $0.place.id != store.places.home?.id && $0.place.id != store.places.work?.id }
        let rows = Array(others.prefix(2))
        if !rows.isEmpty {
            HStack {
                Text(rows.contains { $0.kind == "Favourite" } ? "Saved and recent" : "Recent").font(Theme.Text.heading).accessibilityAddTraits(.isHeader)
                Spacer()
                if others.count > rows.count {  // the search lists the saved places while nothing is typed
                    Button("See more") { search(HomeSearch()) }
                        .font(Theme.Text.secondary.weight(.semibold)).foregroundStyle(Theme.go.color)
                        .frame(minWidth: Theme.Size.minTap, minHeight: Theme.Size.minTap)
                        .accessibilityIdentifier("home-see-more")
                }
            }
        }
        ForEach(rows) { r in
            row(r.place.name, symbol: r.icon) { model.setDestination(r.place.coord, name: r.place.name) }
                .contextMenu { PlaceMenu(place: r.place) }
        }
    }

    private func row(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.go.color)
                    .frame(width: 40, height: 40).background(Theme.panelInset.color, in: .circle).accessibilityHidden(true)
                Text(title).font(.body.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading).foregroundStyle(.primary)
                Spacer()
            }
            .frame(minHeight: Theme.Size.driveButton).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// The driving help level, what it adds on screen, one tap from changing it.
private struct DrivingHelpRow: View {
    var action: () -> Void
    @State private var voice = RouteModel.shared.voice

    private var adds: String {
        switch voice.settings.level {
        case .proficient: "Lane tips and \u{201C}Look for\u{201D} prompts"
        case .newToUS: "Lane tips and US reminders"
        case .beginner: "Lane tips, picture cards and sounds"
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "road.lanes").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.go.color).frame(width: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Driving help").font(Theme.Text.tile).foregroundStyle(.primary)
                    Text(adds).font(Theme.Text.minimum).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Text(voice.settings.level.title).font(Theme.Text.secondary.weight(.semibold)).foregroundStyle(Theme.go.color).lineLimit(1)
                Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .frame(minHeight: Theme.Size.minTap).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Driving help: \(voice.settings.level.title)")
        .accessibilityHint(adds)
        .accessibilityIdentifier("driving-help")
    }
}

/// The app's name at the top left of the Home map: two violet strokes and the word.
struct BrandPill: View {
    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(0..<2, id: \.self) { i in
                    Capsule().fill(Theme.go.color.opacity(i == 0 ? 0.55 : 1)).frame(width: 6, height: 22).rotationEffect(.degrees(28))
                }
            }
            Text("Lowbridge").font(.system(size: 19, weight: .bold))
        }
        .padding(.horizontal, 14).frame(height: Theme.Size.minTap + 2)
        .background(Theme.panel.color, in: .capsule)
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        .accessibilityHidden(true)
    }
}

/// "How much help do you want while driving?": asked once on first run, and behind the Driving help button after that.
struct DrivingHelpChoice: View {
    var button: String
    var done: () -> Void
    @State private var voice = RouteModel.shared.voice

    private static func symbol(_ l: DriverLevel) -> String {
        switch l { case .proficient: "steeringwheel"; case .newToUS: "globe.americas.fill"; case .beginner: "graduationcap.fill" }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("How much help do you want while driving?").font(.system(size: 30, weight: .heavy, design: .rounded))
                        .accessibilityAddTraits(.isHeader)
                    Text("You can change this at any time.").font(Theme.Text.secondary).foregroundStyle(.secondary)
                    ForEach(DriverLevel.allCases, id: \.self) { level in
                        let on = voice.settings.level == level
                        Button { voice.settings.level = level } label: {
                            HStack(alignment: .top, spacing: 14) {
                                Image(systemName: Self.symbol(level)).font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
                                    .frame(width: 44, height: 44)
                                    .background((on ? Theme.goFill : Theme.poiAuto).color.gradient, in: .rect(cornerRadius: 14, style: .continuous))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(level.title).font(Theme.Text.instruction)
                                    Text(level.blurb).font(Theme.Text.secondary).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title2)
                                    .foregroundStyle(on ? Theme.go.color : Color.secondary)
                            }
                            .multilineTextAlignment(.leading)
                            .padding(14)
                            .background(Theme.panelInset.color, in: .rect(cornerRadius: 20, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(on ? Theme.go.color : Theme.panelStroke.color, lineWidth: on ? 2.5 : 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                        .accessibilityIdentifier("help-\(level.rawValue)")
                    }
                    Text("Reminders tell you what to look for and leave the decision to you. They never say it is safe to go.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(20)
            }
            Button(action: done) { Text(button).frame(maxWidth: .infinity) }
                .buttonStyle(DriveButtonStyle())
                .padding(.horizontal, 20).padding(.vertical, 12)
                .accessibilityIdentifier("help-done")
        }
        .background(Theme.panel.color)
    }
}

/// The one button for everything that is not about where to go: settings, the map's look, drawing a route, traffic.
struct MapMenuButton: View {
    @Binding var look: Look
    var pen: SketchPen
    var traffic: TrafficMapDriver
    var model: RouteModel
    var about: () -> Void
    var help: () -> Void
    var trip: () -> Void
    var drives: () -> Void

    var body: some View {
        Menu {
            Button(action: about) { Label("Settings", systemImage: "gearshape") }.accessibilityIdentifier("menu-about")
            Button(action: help) { Label("Driving help", systemImage: "graduationcap") }
            if !model.navigating {
                Button { withAnimation { model.toggleFreeDrive() } } label: { Label(model.freeDrive ? "End free drive" : "Free drive", systemImage: "car") }
                    .accessibilityIdentifier("menu-free-drive")
            }
            Picker(selection: $look) { ForEach(Look.allCases) { Text($0.title).tag($0) } } label: { Label("Map look", systemImage: "square.3.layers.3d") }
                .pickerStyle(.menu)
            if traffic.available {
                Toggle(isOn: Bindable(traffic).enabled) { Label("Traffic", systemImage: "car.2") }.accessibilityIdentifier("traffic-map-button")
            }
            Button { withAnimation { pen.active.toggle() } } label: { Label(pen.active ? "Leave pen mode" : "Draw a route", systemImage: "pencil.tip") }
                .accessibilityIdentifier("pen-button")
            Button(action: trip) { Label("Plan a trip", systemImage: "list.bullet.rectangle.portrait") }.accessibilityIdentifier("trip-button")
            if !model.navigating { Button(action: drives) { Label("Your drives", systemImage: "clock.arrow.circlepath") }.accessibilityIdentifier("menu-drives") }
        } label: {
            Image(systemName: pen.active ? "pencil.tip" : "line.3.horizontal")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.primary)
                .frame(width: Theme.Size.minTap, height: Theme.Size.minTap)
                .background(Theme.panel.color, in: .circle)
                .overlay(Circle().stroke(Theme.panelStroke.color, lineWidth: 1))
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        }
        .accessibilityLabel("Menu")
        .accessibilityIdentifier("map-menu")
    }
}
