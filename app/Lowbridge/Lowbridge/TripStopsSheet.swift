import LowbridgeEngine
import LowbridgeTripPlanner
import SwiftUI

/// NAV-25 (US-33, LB-078): the trip's stops and deadline on one screen. Stops in driving order with the time you reach each one,
/// drag to reorder (the route is made again), the "Arrive by" chip, and a line that says whether the deadline is made with spare
/// minutes or missed. Times and the deadline rules are `TripSchedule` in `app/TripPlanner` (tested there); this file only draws them.
/// Not the multi-day trip screen of PL-8 (`TripScreen.swift`, saved trips).
extension RouteModel {
    /// The timetable of the route on screen. nil without a route, or while the stops were just changed and the route is still being made
    /// (its legs then belong to the old order).
    func tripSchedule(now: Date = Date()) -> TripSchedule? {
        guard let r = route, let legs = r.legs, !legs.isEmpty else { return nil }
        let shown = Array(stops.suffix(legs.count - 1))  // while navigating, stops already reached are no longer legs
        guard shown.count == legs.count - 1 else { return nil }
        let names = shown.map(\.name) + [destinationName ?? "Destination"]
        let labels = legs.dropLast().compactMap(\.waypoint_label)
        if labels.count == shown.count, labels != shown.map(\.name) { return nil }
        var deadline: Date?
        if case .arriveBy(let d) = tripTime { deadline = d }
        return TripSchedule(departure: max(departureDate, now), legs: zip(names, legs).map { ScheduleLeg(to: $0, distanceM: $1.distance_m, durationS: $1.duration_s) },
                            deadline: deadline)
    }
}

struct TripStopsSummary: View {
    var model: RouteModel
    @State private var open = false

    var body: some View {
        let s = model.tripSchedule(), text = ScheduleText(), now = Date()
        Button { open = true } label: {
            HStack(spacing: 8) {
                Image(systemName: icon(s?.deadline?.status)).foregroundStyle(color(s?.deadline?.status))
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.stops.isEmpty ? "Arrive by" : "\(model.stops.count) stop\(model.stops.count == 1 ? "" : "s")").font(.subheadline.weight(.semibold))
                    if let c = s?.deadline { Text(text.deadlineLine(c, now: now)).font(Theme.Text.minimum).foregroundStyle(color(c.status)) }
                    else if let s { Text("Arrive \(text.clock(s.arrival, now: now)) including stops").font(Theme.Text.minimum).foregroundStyle(.secondary) }
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            .frame(minHeight: Theme.Size.minTap).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityIdentifier("trip-stops-button")
        .sheet(isPresented: $open) { TripStopsSheet(model: model) }
    }

    private func icon(_ s: DeadlineStatus?) -> String {
        switch s { case .late?: return "exclamationmark.triangle.fill"; case .tight?: return "clock.badge.exclamationmark"; case .on_time?: return "checkmark.circle.fill"; case nil: return "list.number" }
    }
    private func color(_ s: DeadlineStatus?) -> Color {
        switch s { case .late?: return Theme.stop.color; case .tight?: return Theme.act.color; case .on_time?: return Theme.go.color; case nil: return Color.secondary }
    }
}

struct TripStopsSheet: View {
    var model: RouteModel
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var along = false

    var body: some View {
        let sched = model.tripSchedule(), text = ScheduleText(), now = Date()
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Trip").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { dismiss() }.font(.body.weight(.semibold)).frame(minHeight: Theme.Size.minTap).accessibilityIdentifier("trip-done")
            }
            Button { picking = true } label: {
                Label(deadlineChip, systemImage: model.tripTime.isNow ? "clock" : "clock.fill").font(Theme.Text.secondary.weight(.semibold)).padding(.horizontal, 12)
                    .frame(minHeight: Theme.Size.minTap).background(isArriveBy ? Theme.go.color.opacity(0.2) : Color.secondary.opacity(0.14), in: .capsule)
            }
            .buttonStyle(.plain).accessibilityIdentifier("trip-arrive-chip")
            deadline(sched, text, now)
            if model.busy { HStack(spacing: 8) { ProgressView(); Text("Updating times…").font(Theme.Text.secondary).foregroundStyle(.secondary) }.accessibilityIdentifier("trip-updating") }
            list(sched, text, now)
            HStack(spacing: 16) {
                Button { dismiss(); model.addingStop = true } label: { Label("Add stop", systemImage: "plus.circle") }.accessibilityIdentifier("trip-add-stop")
                Button { along = true } label: { Label("Along the route", systemImage: "fuelpump") }.accessibilityIdentifier("trip-along")
            }
            .font(.subheadline.weight(.semibold)).frame(minHeight: Theme.Size.minTap)
        }
        .padding(.horizontal, 16).padding(.top, 14)
        .accessibilityIdentifier("trip-sheet")
        .presentationDetents([.medium, .large])
        .sheet(isPresented: $picking) { DepartSheet(model: model) }
        .sheet(isPresented: $along) { AlongRouteSheet(model: model) }
    }

    private var isArriveBy: Bool { if case .arriveBy = model.tripTime { return true }; return false }
    private var deadlineChip: String { isArriveBy ? model.tripTime.label : "Arrive by…" }

    @ViewBuilder private func deadline(_ s: TripSchedule?, _ text: ScheduleText, _ now: Date) -> some View {
        if let c = s?.deadline, let s {
            let late = c.status == .late, tight = c.status == .tight
            VStack(alignment: .leading, spacing: 4) {
                Label(text.deadlineLine(c, now: now), systemImage: late ? "exclamationmark.triangle.fill" : tight ? "clock.badge.exclamationmark" : "checkmark.circle.fill")
                    .font(Theme.Text.secondary.weight(.semibold)).foregroundStyle(late ? Theme.stop.color : tight ? Theme.act.color : Theme.go.color)
                    .accessibilityIdentifier("trip-deadline")
                if let a = text.advice(c, stops: model.stops.count, leavingNow: s.departure <= now.addingTimeInterval(60), now: now) {
                    Text(a).font(Theme.Text.minimum).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("trip-advice")
                    if let better = c.achievableDeadline {
                        Button("Aim for \(text.clock(better, now: now))") { model.tripTime = .arriveBy(better) }.buttonStyle(.bordered).accessibilityIdentifier("trip-new-deadline")
                    }
                }
                Text(text.leaveBy(c, now: now) + " to keep the \(c.bufferMin) min buffer").font(Theme.Text.minimum).foregroundStyle(.secondary).accessibilityIdentifier("trip-leave-by")
            }
            .accessibilityElement(children: .contain)
        }
    }

    private func list(_ s: TripSchedule?, _ text: ScheduleText, _ now: Date) -> some View {
        List {
            HStack(spacing: 10) {
                Image(systemName: "location.fill").frame(width: 24).foregroundStyle(Theme.go.color)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Start").font(.body)
                    if let s { Text("Leave \(text.clock(s.departure, now: now))").font(Theme.Text.minimum).foregroundStyle(.secondary) }
                }
            }
            .listRowBackground(Color.clear).moveDisabled(true).deleteDisabled(true)
            ForEach(Array(model.stops.enumerated()), id: \.element.id) { i, st in
                let r = s?.rows[safe: i - (model.stops.count - ((s?.rows.count ?? 1) - 1))]
                HStack(spacing: 10) {
                    Text("\(model.stopsReached + i + 1)").font(.caption.bold()).frame(width: 24, height: 24).background(Theme.act.color, in: .circle).foregroundStyle(Theme.signText.color)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(st.name).lineLimit(1)
                        if let r { Text("Arrive \(text.clock(r.arrive, now: now)) · stop 5 min").font(Theme.Text.minimum).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if let r { Text(Self.leg(r)).font(Theme.Text.minimum).foregroundStyle(.secondary) }
                }
                .listRowBackground(Color.clear).accessibilityElement(children: .combine).accessibilityIdentifier("trip-stop-\(i)")
                .accessibilityAction(named: "Move up") { if i > 0 { model.moveStops(from: IndexSet(integer: i), to: i - 1) } }
                .accessibilityAction(named: "Move down") { if i < model.stops.count - 1 { model.moveStops(from: IndexSet(integer: i), to: i + 2) } }
            }
            .onMove { model.moveStops(from: $0, to: $1) }
            .onDelete { model.removeStops(at: $0) }
            if let d = s?.rows.last {
                HStack(spacing: 10) {
                    Image(systemName: "flag.checkered").frame(width: 24).foregroundStyle(Theme.go.color)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.destinationName ?? "Destination").lineLimit(1)
                        Text("Arrive \(text.clock(d.arrive, now: now))").font(Theme.Text.minimum).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(Self.leg(d)).font(Theme.Text.minimum).foregroundStyle(.secondary)
                }
                .listRowBackground(Color.clear).moveDisabled(true).deleteDisabled(true).accessibilityIdentifier("trip-destination")
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .environment(\.editMode, .constant(.active))
        .opacity(model.busy ? 0.5 : 1)
    }

    static func leg(_ r: ScheduleRow) -> String { "\(RoutePanel.duration(r.legDurationS)) · \(RoutePanel.distance(r.legDistanceM))" }
}

private extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }
