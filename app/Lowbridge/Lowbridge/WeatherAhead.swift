import LowbridgeEngine
import LowbridgeGuidance
import SwiftUI

// Weather and low sun ahead: the National Weather Service's forecast and the sun's position, timed to when the car gets there.
// What counts and how it is worded is `AheadWeather` and `AheadText` in app/Guidance (tested there). This file asks, keeps the
// answer for the route on screen, and draws it: lines on the route screen, one card or slim line while driving.

@MainActor @Observable final class WeatherAhead {
    static let shared = WeatherAhead()
    static let key = "weatherAhead"  // Bool, default on: the forecast, the only part that sends anything
    static var enabled: Bool { UserDefaults.standard.object(forKey: key) == nil || UserDefaults.standard.bool(forKey: key) }
    /// UI tests keep off the network and the clock: nothing unless the test asks for the sample forecast.
    static var off: Bool { UITestHooks.enabled && !UITestHooks.sampleWeather }
    /// How long the driving card or line stays up for one stretch.
    static let onScreen_s = 30.0
    /// Stretches of one kind this close in time are the same one.
    static let same_s = 600.0

    struct Report {
        var routeID: Int
        var timeline: RouteTimeline
        var departure: Date
        var events: [AheadEvent]
        var note: String?
    }
    private(set) var report: Report?
    /// The stretches the driver has been shown on this drive, by the clock, so that a reroute does not bring them back.
    private var seen: [(kind: AheadEvent.Kind, from: Date, to: Date)] = []
    @ObservationIgnored private var showing: [String: Date] = [:]
    private let loader = ForecastLoader(fetch: UITestHooks.sampleWeather ? UITestHooks.weatherAnswer : WeatherAhead.fetch)

    /// Only the address goes out, with a name for the app and nothing about its owner.
    nonisolated private static let fetch: ForecastLoader.Fetch = { url in
        var r = URLRequest(url: url, timeoutInterval: 8)
        r.setValue("Lowbridge navigation app", forHTTPHeaderField: "User-Agent")
        r.setValue("application/geo+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await WeatherAhead.session.data(for: r)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
    nonisolated private static let session = URLSession(configuration: .ephemeral)  // no cookies, nothing kept on disk

    /// A change here asks again at once.
    static func taskKey(_ m: RouteModel, enabled: Bool) -> String {
        "\(m.route == nil ? -1 : m.routeID)|\(m.navigating)|\(m.tripTime)|\(m.vehicle.kind)|\(enabled)"
    }

    func refresh(_ model: RouteModel) async {
        if !model.navigating { seen = []; showing = [:] }
        guard !Self.off, let r = model.route else { report = nil; return }
        let id = model.routeID
        if report?.routeID != id { report = nil }
        let t = RouteTimeline(route: r)
        let traveled = model.navigating ? max(r.distance_m - (model.progress?.remaining_m ?? r.distance_m), 0) : 0
        let departure = model.navigating ? Date().addingTimeInterval(-t.time(at: traveled)) : model.departureDate
        let tall = model.vehicle.kind != .car
        let samples = AheadWeather.samples(t, traveled_m: traveled)
        let asked = Self.enabled
        var forecasts: [PlaceForecast?] = []
        if asked { forecasts = await loader.forecasts(samples.map(\.point)) }
        guard !Task.isCancelled, model.routeID == id, model.route != nil else { return }
        let events = AheadWeather.events(t, samples: samples, forecasts: forecasts, departure: departure, tall: tall)
            + AheadWeather.sun(t, traveled_m: traveled, departure: departure, samples: samples, forecasts: forecasts)
        // how much of the way has a forecast for the hour the car is there
        let covered = samples.indices.filter { forecasts.indices.contains($0) && forecasts[$0]?.hour(at: departure.addingTimeInterval(t.time(at: samples[$0].at_m))) != nil }.count
        var note: String?
        if asked {
            let weather = events.contains { $0.kind != .sun }
            if covered == 0 { note = forecasts.contains { $0 != nil } ? "No forecast yet for that time." : "Weather along the way couldn\u{2019}t be loaded." }
            else if covered < samples.count { note = "National Weather Service forecast. Only part of the way could be checked." }
            else { note = weather ? "National Weather Service forecast." : "National Weather Service forecast: no rain, snow, ice or fog showing." }
            if covered > 0, t.duration_s - t.time(at: traveled) > AheadWeather.window_s { note = (note ?? "") + " First 12 hours of driving only." }
        }
        report = Report(routeID: id, timeline: t, departure: departure, events: events, note: note)
    }

    private func traveled(_ model: RouteModel) -> Double {
        guard let r = model.route, let p = model.progress else { return 0 }
        return max(r.distance_m - p.remaining_m, 0)
    }

    /// What the driving screen should show now: nil when there is nothing near, or this stretch has had its turn.
    func driving(_ model: RouteModel) -> AheadEvent? {
        guard model.navigating, let rep = report, rep.routeID == model.routeID, model.progress?.arrived == false else { return nil }
        let fresh = rep.events.filter { e in
            let (from, to) = clock(e, rep)
            return !seen.contains { $0.kind == e.kind && $0.from <= to.addingTimeInterval(Self.same_s) && from <= $0.to.addingTimeInterval(Self.same_s) }
        }
        return AheadWeather.next(fresh, rep.timeline, traveled_m: traveled(model))
    }

    /// The card or line is on screen: after a while, or a tap, this stretch is done.
    func shown(_ e: AheadEvent) async {
        let first = showing[e.id] ?? Date()
        showing[e.id] = first
        try? await Task.sleep(for: .seconds(max(Self.onScreen_s - Date().timeIntervalSince(first), 0)))
        if !Task.isCancelled { done(e) }
    }
    func done(_ e: AheadEvent) {
        guard let rep = report else { return }
        let (from, to) = clock(e, rep)
        seen.append((e.kind, from, to))
    }

    /// When the car is in the stretch.
    private func clock(_ e: AheadEvent, _ rep: Report) -> (Date, Date) {
        (rep.departure.addingTimeInterval(rep.timeline.time(at: e.from_m)), rep.departure.addingTimeInterval(rep.timeline.time(at: e.to_m)))
    }

    func when(_ e: AheadEvent, _ model: RouteModel) -> String {
        guard let rep = report else { return "" }
        return AheadText.when(e, rep.timeline, maneuvers: model.route?.maneuvers ?? [], traveled_m: model.navigating ? traveled(model) : 0, driving: model.navigating)
    }
}

/// On the route screen, under the trip's warnings: one line for each thing ahead, and where the forecast came from.
struct WeatherAheadLines: View {
    var model: RouteModel
    var body: some View {
        if let rep = WeatherAhead.shared.report, rep.routeID == model.routeID {
            let events = AheadWeather.summary(rep.events)
            if !events.isEmpty || rep.note != nil {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(events) { e in
                        Label {
                            Text("\(AheadText.title(e.kind)): \(WeatherAhead.shared.when(e, model))").fixedSize(horizontal: false, vertical: true)
                        } icon: { Image(systemName: AheadText.symbol(e.kind)) }
                        .font(Theme.Text.secondary.weight(.semibold))
                    }
                    if let n = rep.note { Text(n).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
                .padding(events.isEmpty ? 0 : 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(events.isEmpty ? Color.clear : Theme.panelInset.color, in: .rect(cornerRadius: 14, style: .continuous))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("weather-ahead")
            }
        }
    }
}

/// While driving, when the slot under the header is free.
struct WeatherDriveCard: View {
    var model: RouteModel
    var body: some View {
        if let e = WeatherAhead.shared.driving(model) {
            HStack(spacing: 10) {
                Image(systemName: AheadText.symbol(e.kind)).font(.title2).frame(width: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(AheadText.title(e.kind)).font(Theme.Text.cue)
                    Text(WeatherAhead.shared.when(e, model)).font(Theme.Text.secondary).foregroundStyle(.secondary)
                }
                .lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 6).frame(minHeight: 46)
            .drivePanel(radius: Theme.Size.cardRadius)
            .contentShape(.rect)
            .onTapGesture { WeatherAhead.shared.done(e) }
            .task(id: e.id) { await WeatherAhead.shared.shown(e) }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("weather-card")
        }
    }
}

/// The same in one slim line, under a card that has the slot.
struct WeatherDriveLine: View {
    var model: RouteModel
    var body: some View {
        if let e = WeatherAhead.shared.driving(model) {
            Label("\(AheadText.title(e.kind)) \(WeatherAhead.shared.when(e, model))", systemImage: AheadText.symbol(e.kind))
                .font(Theme.Text.minimum.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, 12).frame(minHeight: 32)
                .background(Theme.panel.color, in: .capsule)
                .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
                .task(id: e.id) { await WeatherAhead.shared.shown(e) }
                .accessibilityIdentifier("weather-line")
        }
    }
}

/// Settings > Weather.
struct WeatherAheadSection: View {
    @AppStorage(WeatherAhead.key) private var enabled = true
    var body: some View {
        Section("Weather ahead") {
            Toggle("Forecast along the route", isOn: $enabled)
            Text(enabled
                 ? "For a route on screen, the US National Weather Service is asked about places along it, each rounded to about 7 miles. No name, account or identifier goes with the request. The low-sun warning is worked out on this iPhone."
                 : "Off: nothing is sent. The low-sun warning is worked out on this iPhone and stays.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

/// Keeps the report up to date while a route is on screen or driven: at once on a change, then every five minutes.
struct WeatherAheadRefresh: ViewModifier {
    var model: RouteModel
    @AppStorage(WeatherAhead.key) private var enabled = true
    func body(content: Content) -> some View {
        content.task(id: WeatherAhead.taskKey(model, enabled: enabled)) {
            while !Task.isCancelled {
                await WeatherAhead.shared.refresh(model)
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }
}
