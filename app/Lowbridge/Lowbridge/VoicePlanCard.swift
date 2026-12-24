import LowbridgeTripPlanner
import SwiftUI

/// LB-065: the microphone next to the search field.
struct VoiceMicButton: View {
    var planner: VoicePlanner
    var body: some View {
        Button { planner.micTapped() } label: {
            Image(systemName: planner.isListening ? "stop.fill" : "mic.fill")
                .font(.system(size: 20, weight: .semibold)).foregroundStyle(.white)
                .frame(width: Theme.Size.minTap, height: Theme.Size.minTap)
                .background((planner.isListening ? Theme.stopFill : Theme.goFill).color, in: .circle)
        }
        .accessibilityLabel(planner.isListening ? "Stop listening" : "Plan a trip by voice")
    }
}

/// LB-065: the voice planner's panel above the route panel: listening, planning, the plan (Go and Edit), or the fallback.
struct VoicePlanCard: View {
    var planner: VoicePlanner

    var body: some View {
        Group {
            switch planner.phase {
            case .idle: EmptyView()
            case .listening(let t): listening(t)
            case .working(let t): working(t)
            case .card(let c): PlanCardView(planner: planner, card: c)
            case .fallback(let f): fallback(f)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func panel<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10, content: c).padding(14).frame(maxWidth: .infinity, alignment: .leading).drivePanel()
    }

    private func listening(_ t: String) -> some View {
        panel {
            Label("Listening", systemImage: "waveform").font(Theme.Text.cue).foregroundStyle(Theme.go.color)
            Text(t.isEmpty ? "Say where you are going, and any stops." : "\u{201C}\(t)\u{201D}").font(Theme.Text.instruction)
                .foregroundStyle(t.isEmpty ? .secondary : .primary)
            HStack {
                Button("Done") { planner.micTapped() }.buttonStyle(DriveButtonStyle())
                Button("Cancel") { planner.dismiss() }.font(Theme.Text.cue).minTap().foregroundStyle(.secondary)
            }
        }
    }

    private func working(_ t: String) -> some View {
        panel {
            HStack { ProgressView(); Text("Planning your trip").font(Theme.Text.cue) }
            if !t.isEmpty { Text("\u{201C}\(t)\u{201D}").font(Theme.Text.secondary).foregroundStyle(.secondary) }
            Button("Cancel") { planner.dismiss() }.font(Theme.Text.cue).minTap().foregroundStyle(.secondary)
        }
    }

    private func fallback(_ f: VoicePlanner.Fallback) -> some View {
        panel {
            Label(f.title, systemImage: "exclamationmark.triangle.fill").font(Theme.Text.cue).foregroundStyle(Theme.act.color)
            Text(f.message).font(Theme.Text.secondary)
            if let h = f.heard { Text("Heard: \u{201C}\(h)\u{201D}").font(Theme.Text.secondary).foregroundStyle(.secondary) }
            HStack {
                Button("Enter trip") { planner.enterManually() }.buttonStyle(DriveButtonStyle())
                if f.canRetry { Button("Try again") { planner.micTapped() }.font(Theme.Text.cue).minTap() }
                Spacer(minLength: 0)
                Button("Close") { planner.dismiss() }.font(Theme.Text.cue).minTap().foregroundStyle(.secondary)
            }
        }
    }
}

/// The plan: where, the stops in the planned order, arrival and spare minutes, the engine's conflicts and options, Go and Edit.
private struct PlanCardView: View {
    var planner: VoicePlanner
    var card: VoicePlanner.Card
    private var plan: Plan { card.plan }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let a = plan.arrive { arrival(a) }
            stopRows
            if let w = card.warning {
                Label(w, systemImage: "exclamationmark.triangle.fill").font(Theme.Text.secondary).foregroundStyle(Theme.act.color)
            }
            ForEach(Array(plan.conflicts.enumerated()), id: \.offset) { _, c in conflict(c) }
            if plan.conflicts.isEmpty { ForEach(plan.notes, id: \.self) { Text($0).font(Theme.Text.secondary).foregroundStyle(.secondary) } }
            buttons
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).drivePanel()
        .onAppear { planner.cardShown(card) }
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(plan.destination.map { "To \($0.name)" } ?? "No plan yet").font(Theme.Text.instruction).lineLimit(2)
                if !card.heard.isEmpty { Text("\u{201C}\(card.heard)\u{201D}").font(Theme.Text.minimum).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer(minLength: 4)
            Button { planner.dismiss() } label: { Image(systemName: "xmark.circle.fill").minTap() }.foregroundStyle(.secondary).accessibilityLabel("Close")
        }
    }

    private func arrival(_ a: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .lastTextBaseline, spacing: 10) {
                Text("Arrive").font(Theme.Text.minimum).foregroundStyle(.secondary)
                Text(PlanSummary.clock12(a)).font(Theme.Text.sheetTitle).lineLimit(1).fixedSize()
                if let t = plan.total {
                    Text("\(PlanSummary.duration(minutes: t.minutes)) · \(String(format: "%.1f", t.distance_mi)) mi").font(Theme.Text.secondary).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if let line = PlanSummary.spareLine(plan), let d = plan.deadline {
                Label(line, systemImage: d.status == .late ? "exclamationmark.octagon.fill" : (d.status == .tight ? "exclamationmark.triangle.fill" : "checkmark.circle"))
                    .font(Theme.Text.cue).foregroundStyle(d.status == .late ? Theme.stop.color : (d.status == .tight ? Theme.act.color : Color.primary))
            }
        }
    }

    @ViewBuilder private var stopRows: some View {
        if let d = plan.depart, plan.request.depart_at != nil || plan.request.depart_in_min != nil {
            Label("Leave at \(PlanSummary.clock12(d))", systemImage: "clock").font(Theme.Text.secondary)
        }
        ForEach(Array(plan.stops.enumerated()), id: \.offset) { i, s in
            Label { Text(PlanSummary.stopLine(s)).font(Theme.Text.secondary) } icon: {
                Image(systemName: "\(i + 1).circle.fill").foregroundStyle(Theme.act.color)
            }
        }
    }

    private func conflict(_ c: PlanConflict) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(c.message, systemImage: "exclamationmark.triangle.fill").font(Theme.Text.secondary).foregroundStyle(Theme.act.color)
            ForEach(Array(c.options.enumerated()), id: \.offset) { _, o in
                if o.edit != nil {
                    Button(o.message) { planner.apply(o, to: card) }.font(Theme.Text.secondary.weight(.semibold)).multilineTextAlignment(.leading)
                }
            }
        }
    }

    private var buttons: some View {
        HStack {
            Button("Go") { planner.go(card) }.buttonStyle(DriveButtonStyle()).disabled(plan.destination == nil || plan.route_request == nil)
            Button("Edit") { planner.edit(card) }.font(Theme.Text.cue).minTap().padding(.horizontal, 8)
            Spacer(minLength: 0)
        }
    }
}
