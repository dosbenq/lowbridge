import LowbridgeWalk
import MapKit
import SwiftUI

/// The bottom of the screen while a walk is planned or walked.
struct WalkPanel: View {
    var walk: WalkSession

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch walk.phase {
            case .idle:
                EmptyView()
            case .planning:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Finding a way to walk to \(walk.name)…").font(Theme.Text.secondary).lineLimit(2)
                    Spacer()
                    close
                }
            case .failed(let why):
                HStack(alignment: .top) {
                    Text(why).font(Theme.Text.secondary).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("walk-failed")
                    Spacer()
                    close
                }
                if let d = walk.destination {
                    Button("Open in Apple Maps") { ArrivalSession.walk(to: d, name: walk.name) }.font(Theme.Text.tile).frame(minHeight: Theme.Size.minTap)
                }
            case .preview(let r):
                header(r)
                notes(r.overview)
                Button { walk.start() } label: { Label("Start walking", systemImage: "figure.walk").frame(maxWidth: .infinity) }
                    .buttonStyle(DriveButtonStyle(wide: true)).accessibilityIdentifier("walk-start")
            case .walking(let r, let p):
                HStack {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("\(Self.minutes(p?.remaining_s ?? r.duration_s)) · \(WalkRoute.distanceText(p?.remaining_m ?? r.distance_m))").font(Theme.Text.heading)
                        Text(walk.rerouting ? "Finding a new way…" : "to \(walk.name)").font(Theme.Text.secondary).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button("End") { walk.end() }.buttonStyle(DriveButtonStyle(fill: Theme.stopFill)).accessibilityIdentifier("walk-end")
                }
                notes(ahead(r.notes, at: p?.along_m ?? 0))
            case .arrived:
                HStack {
                    Text("You have arrived").font(Theme.Text.heading).accessibilityIdentifier("walk-arrived")
                    Spacer()
                    Button("Done") { walk.end() }.buttonStyle(DriveButtonStyle()).accessibilityIdentifier("walk-done")
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheetSurface()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("walk-panel")
    }

    private var close: some View {
        Button { walk.end() } label: { Image(systemName: "xmark.circle.fill").font(.title2).minTap() }
            .foregroundStyle(.secondary).accessibilityLabel("Close").accessibilityIdentifier("walk-close")
    }

    private func header(_ r: WalkRoute) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(Self.minutes(r.duration_s)) walk · \(WalkRoute.distanceText(r.distance_m))").font(Theme.Text.heading).accessibilityIdentifier("walk-summary")
                Text(([walk.name, r.crossings == 1 ? "1 street to cross" : r.crossings > 1 ? "\(r.crossings) streets to cross" : nil, r.hasStairs ? "stairs" : nil] as [String?])
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(Theme.Text.secondary).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            close
        }
    }

    /// What to look for, in full; a long list scrolls.
    @ViewBuilder private func notes(_ notes: [WalkNote]) -> some View {
        if !notes.isEmpty {
            let list = VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(notes.enumerated()), id: \.offset) { _, n in
                    Label(n.text, systemImage: "eye.fill").font(Theme.Text.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(Theme.lookInk.color)
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            if notes.count > 2 {
                ScrollView { list }.frame(height: 150).background(Theme.lookFill.color, in: .rect(cornerRadius: 14, style: .continuous))
                    .accessibilityIdentifier("walk-notes")
            } else {
                list.background(Theme.lookFill.color, in: .rect(cornerRadius: 14, style: .continuous)).accessibilityIdentifier("walk-notes")
            }
        }
    }

    /// While walking, only what is here or coming up within 60 m.
    private func ahead(_ notes: [WalkNote], at along: Double) -> [WalkNote] {
        Array(notes.filter { $0.kind != .quietStreets && $0.kind != .unlit && $0.from_m <= along + 60 && $0.to_m >= along - 10 }.prefix(2))
    }

    static func minutes(_ s: Double) -> String {
        let m = max(1, Int((s / 60).rounded()))
        return m < 60 ? "\(m) min" : "\(m / 60) h \(m % 60) min"
    }
}

/// The top of the screen while walking: the next thing to do and how far it is.
struct WalkStepCard: View {
    var walk: WalkSession

    var body: some View {
        if case .walking(let r, let p) = walk.phase, r.steps.indices.contains(p?.step ?? 0) {
            let step = r.steps[p?.step ?? 0]
            HStack(spacing: 14) {
                Image(systemName: Self.symbol(step.kind)).font(.system(size: 30, weight: .bold)).frame(width: 44)
                VStack(alignment: .leading, spacing: 2) {
                    if let p, step.kind != .depart { Text(WalkRoute.distanceText(p.toStep_m)).font(Theme.Text.heading) }
                    Text(step.instruction).font(Theme.Text.instruction).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.primary)
            .padding(16)
            .background(Theme.panel.color, in: .rect(cornerRadius: 22, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("walk-step")
        }
    }

    private static func symbol(_ k: WalkStep.Kind) -> String {
        switch k {
        case .depart: "figure.walk"
        case .turn(.left): "arrow.turn.up.left"
        case .turn(.right): "arrow.turn.up.right"
        case .turn(.slightLeft): "arrow.up.left"
        case .turn(.slightRight): "arrow.up.right"
        case .turn(.back): "arrow.uturn.down"
        case .turn(.straight): "arrow.up"
        case .cross: "figure.walk.motion"
        case .stairs: "figure.stairs"
        case .arrive: "mappin.circle.fill"
        }
    }
}
