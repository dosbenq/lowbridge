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
        let sl = zip(names, legs).map { ScheduleLeg(to: $0, distanceM: $1.distance_m, durationS: $1.duration_s) }
        // With a deadline the sheet shows the solver's plan (leave as late as keeps the buffer, never in the past) from the legs on screen,
        // not whatever departure the last route request happened to carry: changing the deadline while a route is being made must not
        // show a stale timetable (seen once in a UI test as "11 min after" right after taking the suggested deadline).
        let leave = deadline.map { TripSchedule.plannedDeparture(deadline: $0, driveS: sl.reduce(0) { $0 + $1.durationS }, stops: sl.count - 1, now: now) }
        return TripSchedule(departure: leave ?? max(departureDate, now), legs: sl, deadline: deadline)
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

    /// Updating while a request runs; unavailable (said plainly) when it failed and no schedule is coming.
    private func times(_ s: TripSchedule?) -> TripTimesState {
        .of(hasSchedule: s != nil, busy: model.busy, hasRoute: model.route != nil, hasError: model.error != nil)
    }

    var body: some View {
        let sched = model.tripSchedule(), text = ScheduleText(), now = Date()
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("YOUR TRIP").font(Theme.Text.minimum.weight(.bold)).tracking(1).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                    // the layout does not change when the route (and with it the times) arrives: a drag in progress must not be cancelled by a reflow
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(sched.map { RoutePanel.duration($0.totalS) } ?? (times(sched) == .unavailable ? "—" : "…")).font(Theme.Text.sheetTitle).accessibilityIdentifier("trip-total")
                        Text("\(sched.map { RoutePanel.distance($0.distanceM) } ?? (times(sched) == .unavailable ? "—" : "…")) · \(model.stops.count) stop\(model.stops.count == 1 ? "" : "s")")
                            .font(Theme.Text.secondary).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Done") { dismiss() }.font(.body.weight(.semibold)).frame(minHeight: Theme.Size.minTap).accessibilityIdentifier("trip-done")
            }
            deadline(sched, text, now)
            if model.busy { HStack(spacing: 8) { ProgressView(); Text("Updating times…").font(Theme.Text.secondary).foregroundStyle(.secondary) }.accessibilityIdentifier("trip-updating") }
            list(sched, text, now)
            HStack(spacing: 12) {
                pill("Add stop", "plus", id: "trip-add-stop") { dismiss(); model.addingStop = true }
                pill("Along route", "fuelpump", id: "trip-along") { along = true }
                pill(deadlineChip, "clock", id: "trip-arrive-chip", on: isArriveBy) { picking = true }
            }
            Button { dismiss(); model.startNavigation() } label: {
                Text("Start").font(Theme.Text.cue).foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: Theme.Size.driveButton)
                    .background(Theme.goFill.color, in: .capsule)
            }
            .buttonStyle(.plain).disabled(model.route == nil).accessibilityIdentifier("trip-start")
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
        .accessibilityIdentifier("trip-sheet")
        .presentationDetents([.large])  // the list, the deadline banner and Start do not fit in the medium height
        .sheet(isPresented: $picking) { DepartSheet(model: model) }
        .sheet(isPresented: $along) { AlongRouteSheet(model: model) }
    }

    private func pill(_ title: String, _ icon: String, id: String, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(Theme.Text.secondary.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal, 12)
                .frame(minHeight: Theme.Size.minTap).background(on ? Theme.go.color.opacity(0.2) : Color.secondary.opacity(0.14), in: .capsule)
        }
        .buttonStyle(.plain).accessibilityIdentifier(id)
    }

    private var isArriveBy: Bool { if case .arriveBy = model.tripTime { return true }; return false }
    private var deadlineChip: String { isArriveBy ? model.tripTime.label : "Arrive by…" }

    @ViewBuilder private func deadline(_ s: TripSchedule?, _ text: ScheduleText, _ now: Date) -> some View {
        if s == nil, times(s) == .unavailable {  // the request failed: say so instead of waiting for ever
            Label(model.error.map { "The times could not be worked out: \($0)" } ?? "The times could not be worked out.", systemImage: "exclamationmark.triangle.fill")
                .font(Theme.Text.secondary.weight(.semibold)).foregroundStyle(Theme.stop.color).fixedSize(horizontal: false, vertical: true)
                .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.stop.color.opacity(0.12), in: .rect(cornerRadius: 12))
                .accessibilityIdentifier("trip-times-unavailable")
        } else if s == nil, isArriveBy {  // same place and about the same height as the banner it becomes
            Label("Checking the deadline…", systemImage: "clock").font(Theme.Text.secondary.weight(.semibold)).foregroundStyle(.secondary)
                .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Color.secondary.opacity(0.12), in: .rect(cornerRadius: 12))
                .accessibilityIdentifier("trip-deadline-pending")
        } else if let c = s?.deadline, let s {
            let late = c.status == .late, tight = c.status == .tight
            let tint = late ? Theme.stop.color : tight ? Theme.act.color : Theme.go.color
            VStack(alignment: .leading, spacing: 4) {
                Label(text.deadlineLine(c, now: now), systemImage: late ? "exclamationmark.triangle.fill" : tight ? "clock.badge.exclamationmark" : "checkmark.circle.fill")
                    .font(Theme.Text.secondary.weight(.semibold)).foregroundStyle(tint)
                    .accessibilityIdentifier("trip-deadline")
                if let a = text.advice(c, stops: model.stops.count, leavingNow: s.departure <= now.addingTimeInterval(60), now: now) {
                    Text(a).font(Theme.Text.minimum).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("trip-advice")
                    if let better = c.achievableDeadline {
                        Button("Aim for \(text.clock(better, now: now))") { model.tripTime = .arriveBy(better) }.buttonStyle(.bordered).accessibilityIdentifier("trip-new-deadline")
                    }
                }
                Text(text.leaveBy(c, now: now) + " to keep the \(c.bufferMin) min buffer").font(Theme.Text.minimum).foregroundStyle(.secondary).accessibilityIdentifier("trip-leave-by")
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.12), in: .rect(cornerRadius: 12)).overlay(RoundedRectangle(cornerRadius: 12).stroke(tint.opacity(0.5), lineWidth: 1))
            .accessibilityElement(children: .contain)
        }
    }

    private func list(_ s: TripSchedule?, _ text: ScheduleText, _ now: Date) -> some View {
        List {
            HStack(spacing: 12) {
                icon("location.fill", Theme.go.color)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Current location").font(.body.weight(.semibold))
                    Text(s.map { "Leave \(text.clock($0.departure, now: $0.departure))" } ?? "Leave …").font(Theme.Text.minimum).foregroundStyle(.secondary)
                }
            }
            .listRowBackground(Color.clear).moveDisabled(true).deleteDisabled(true)
            ForEach(Array(model.stops.enumerated()), id: \.element.id) { i, st in
                let r = s?.rows[safe: i - (model.stops.count - ((s?.rows.count ?? 1) - 1))]
                HStack(spacing: 12) {
                    icon(st.symbol ?? "mappin.circle.fill", Theme.act.color)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(st.name).font(.body.weight(.semibold)).lineLimit(1)
                        Text(r.map { "Arrive \(text.clock($0.arrive, now: s?.departure ?? now)) · stop 5 min" } ?? (times(s) == .unavailable ? "Times unavailable" : "Updating times…")).font(Theme.Text.minimum).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let m = st.addedMin { Text(m < 0.5 ? "on route" : "+\(Int(m.rounded())) min").font(Theme.Text.cue).monospacedDigit() }
                    else if let r { Text(Self.leg(r)).font(Theme.Text.minimum).foregroundStyle(.secondary) }
                }
                .listRowBackground(Color.clear).accessibilityElement(children: .combine).accessibilityIdentifier("trip-stop-\(i)")
                .accessibilityAction(named: "Move up") { if i > 0 { model.moveStops(from: IndexSet(integer: i), to: i - 1) } }
                .accessibilityAction(named: "Move down") { if i < model.stops.count - 1 { model.moveStops(from: IndexSet(integer: i), to: i + 2) } }
            }
            .onMove { model.moveStops(from: $0, to: $1) }
            .onDelete { model.removeStops(at: $0) }
            let d = s?.rows.last
            HStack(spacing: 12) {
                icon("flag.checkered", Theme.go.color)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.destinationName ?? "Destination").font(.body.weight(.semibold)).lineLimit(1)
                    Text(d.map(Self.leg) ?? (times(s) == .unavailable ? "—" : "…")).font(Theme.Text.minimum).foregroundStyle(.secondary)
                }
                Spacer()
                Text(d.map { text.clock($0.arrive, now: s?.departure ?? now) } ?? (times(s) == .unavailable ? "—" : "…")).font(Theme.Text.cue).monospacedDigit()
            }
            .listRowBackground(Color.clear).moveDisabled(true).deleteDisabled(true).accessibilityIdentifier("trip-destination")
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .environment(\.editMode, .constant(.active))
        .opacity(model.busy ? 0.5 : 1)
    }

    private func icon(_ name: String, _ tint: Color) -> some View {
        Image(systemName: name).font(.system(size: 16, weight: .semibold)).foregroundStyle(tint).frame(width: 36, height: 36)
            .background(tint.opacity(0.18), in: .circle)
    }

    static func leg(_ r: ScheduleRow) -> String { "\(RoutePanel.duration(r.legDurationS)) · \(RoutePanel.distance(r.legDistanceM))" }
}

private extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }
