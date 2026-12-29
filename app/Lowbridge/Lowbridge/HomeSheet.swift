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
        .init(id: "food", title: "Food and drink", symbol: "fork.knife", queries: ["restaurant"], tint: Theme.catFood),
        .init(id: "grocery", title: "Groceries", symbol: "cart.fill", queries: ["grocery"], tint: Theme.catGrocery),
        .init(id: "fuel", title: "Fuel", symbol: "fuelpump.fill", queries: ["gas station"], tint: Theme.catFuel),
        .init(id: "things", title: "Things to do", symbol: "ticket.fill", queries: ["museum", "theater", "zoo"], tint: Theme.catThings),
    ]
}

/// The first screen over the map: Where to?, the places you go back to, and what you need. Drag down (or tap the handle)
/// to keep only the search and the chips, so more of the map shows.
struct HomeSheet: View {
    var model: RouteModel
    var voice: VoicePlanner
    var search: (HomeSearch) -> Void
    var browse: (HomeCategory) -> Void
    var planTrip: () -> Void
    var walk: () -> Void
    var help: () -> Void
    /// Walking data exists where you are (the tile is offered only then).
    @State private var walkable = false
    @State private var small = UserDefaults.standard.string(forKey: "homeSheet") == "small"  // `-homeSheet small`: tests that tap the map
    private let store = PlacesStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            handle
            HStack(spacing: 6) {
                Button { search(HomeSearch()) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Theme.go.color)
                        Text("Where to?").foregroundStyle(.primary)
                        Spacer()
                    }
                    .font(Theme.Text.field)
                    .padding(.leading, 16).frame(minHeight: Theme.Size.driveButton)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("where-to")
                VoiceMicButton(planner: voice).padding(.trailing, 6)  // LB-065
            }
            .background(Theme.panelInset.color, in: .rect(cornerRadius: 17, style: .continuous))
            ParkedCarRow(model: model)  // NAV-24: where the car is
            if model.isPreparing { PreparingMap(model: model) }
            // Home and Work first, then every kind of place, as round shortcuts.
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 12) {
                savedShortcut("Home", symbol: "house.fill", tint: Theme.catFuel, place: store.places.home) { store.setHome($0) }
                savedShortcut("Work", symbol: "briefcase.fill", tint: Theme.catTrip, place: store.places.work) { store.setWork($0) }
                if !small {
                    ForEach(HomeCategory.all) { c in
                        tile(c.title, symbol: c.symbol, tint: c.tint, id: c.id) { browse(c) }
                    }
                    if walkable { tile("Walk", symbol: "figure.walk", tint: Theme.catWalk, id: "walk", action: walk) }
                    tile("Plan a trip", symbol: "point.topleft.down.to.point.bottomright.curvepath.fill", tint: Theme.catTrip, id: "trip", action: planTrip)
                }
            }
            if !small { recents }
            Divider()
            DrivingHelpRow(action: help)
        }
        .padding(.horizontal, 16).padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheetSurface()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home-sheet")
        .task(id: walkKey) {
            guard let c = model.origin else { walkable = false; return }
            walkable = await AppWalkTiles.shared.covers(c)
        }
    }

    /// Changes when you move to another walking tile (about 10 km), not with every fix.
    private var walkKey: String {
        guard let c = model.origin else { return "" }
        return String(format: "%.1f,%.1f", c.latitude, c.longitude)
    }

    private var handle: some View {
        Button { withAnimation(.snappy) { small.toggle() } } label: {
            Capsule().fill(Color.secondary.opacity(0.5)).frame(width: 44, height: 5)
                .frame(maxWidth: .infinity, minHeight: 22)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .highPriorityGesture(DragGesture(minimumDistance: 12).onEnded { v in
            if abs(v.translation.height) > 20 { withAnimation(.snappy) { small = v.translation.height > 0 } }
        })
        .accessibilityLabel(small ? "Show more" : "Show less")
        .accessibilityIdentifier("home-handle")
    }

    /// Home or Work: one tap routes there; with none saved yet, the tap searches for it and saves the pick.
    private func savedShortcut(_ title: String, symbol: String, tint: Theme.Token, place: Place?, set: @escaping (Place?) -> Void) -> some View {
        Button {
            if let p = place { model.setDestination(p.coord, name: p.name) }
            else { search(HomeSearch(prompt: "Search for \(title)", choose: { set($0) })) }
        } label: {
            shortcut(place == nil ? "Set \(title)" : title, symbol: symbol, tint: tint)
        }
        .buttonStyle(.plain)
        .contextMenu { if let p = place { PlaceMenu(place: p) } }
        .accessibilityIdentifier("saved-\(title.lowercased())")
    }

    private func tile(_ title: String, symbol: String, tint: Theme.Token, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { shortcut(title, symbol: symbol, tint: tint) }
            .buttonStyle(.plain)
            .accessibilityIdentifier("tile-\(id)")
    }

    /// A round, lightly tinted badge with its name under it.
    private func shortcut(_ title: String, symbol: String, tint: Theme.Token) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .bold)).foregroundStyle(tint.color)
                .frame(width: 50, height: 50)
                .background(tint.color.opacity(0.14), in: .circle)
                .accessibilityHidden(true)
            Text(title).font(Theme.Text.minimum.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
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
        ForEach(rows) { row in
            Button { model.setDestination(row.place.coord, name: row.place.name) } label: {
                HStack(spacing: 12) {
                    Image(systemName: row.icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.go.color)
                        .frame(width: 44, height: 44).background(Theme.panelInset.color, in: .rect(cornerRadius: 14, style: .continuous))
                    Text(row.place.name).font(Theme.Text.tile).lineLimit(1).foregroundStyle(.primary)
                    Spacer()
                }
                .frame(minHeight: Theme.Size.minTap).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .contextMenu { PlaceMenu(place: row.place) }
        }
    }
}

/// At the foot of Home: the driving help level, what it adds on screen, one tap from changing it.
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
