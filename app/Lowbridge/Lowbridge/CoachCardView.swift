import LowbridgeEngine
import LowbridgeGuidance
import SwiftUI

/// The picture card of a coached driver, under the turn card: one picture and a few words, read at a glance. It takes the place of a
/// paragraph to read. What it shows is `CoachCard` (app/Guidance); the pictures are drawn by Artwork/coach/pictures.mjs.
struct CoachCardView: View {
    var card: CoachCard
    /// The check that is being said.
    var active: Int
    var country: String

    var body: some View {
        HStack(spacing: 14) {
            switch card {
            case .act(let glyph, let title, let note):
                CoachGlyph(glyph: glyph, country: country).frame(width: 64, height: 64)
                words(title, note)
            case .notice(let picture, let title, let note):
                image(picture.image(0))
                words(title, note)
            case .checks(let checks, let picture):
                image(picture.image(active))
                // One check at a time, the one being said: a list was more than could be read on the way into a turn.
                if checks.indices.contains(active) { one(active + 1, of: checks.count, checks[active].label) }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Theme.coachInk.color)
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
        .background(Theme.coachFill.color, in: .rect(cornerRadius: Theme.Size.cardRadius + 6, style: .continuous))
        .shadow(color: .black.opacity(0.26), radius: 8, y: 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityIdentifier("coach-card")
    }

    private func image(_ name: String) -> some View {
        Image(name).resizable().frame(width: 124, height: 124).clipShape(.rect(cornerRadius: 16, style: .continuous))
    }

    private func words(_ title: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 27, weight: .heavy)).lineLimit(2).minimumScaleFactor(0.8)
            Text(note).font(.system(size: 19, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func one(_ n: Int, of count: Int, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("\(n)").font(.system(size: 18, weight: .heavy)).foregroundStyle(Color.white)
                    .frame(width: 30, height: 30).background(Theme.stopFill.color, in: .circle)
                if count > 1 { Text("of \(count)").font(.system(size: 17, weight: .semibold)) }
            }
            Text(text).font(.system(size: 27, weight: .heavy)).lineLimit(3).minimumScaleFactor(0.75).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var label: String {
        switch card {
        case .act(_, let t, let n), .notice(_, let t, let n): "\(t). \(n)"
        case .checks(let c, _): c.map(\.label).joined(separator: ". ")
        }
    }
}

extension SoundMode {
    var symbol: String { switch self { case .voice: "speaker.wave.2.fill"; case .soundsOnly: "bell.fill"; case .off: "speaker.slash.fill" } }
}

/// The signal arrow that blinks as the one on the dashboard does, the road's own sign, or a plain symbol.
private struct CoachGlyph: View {
    var glyph: CoachCard.Glyph
    var country: String

    var body: some View {
        switch glyph {
        case .signalLeft, .signalRight:
            TimelineView(.periodic(from: .now, by: 0.4)) { t in
                let on = Int(t.date.timeIntervalSinceReferenceDate / 0.4).isMultiple(of: 2)
                SignalArrow().fill(on ? Theme.signalOn.color : Theme.signalOff.color)
                    .scaleEffect(x: glyph == .signalLeft ? -1 : 1)
            }
            .background(Theme.coachInk.color, in: .rect(cornerRadius: 16, style: .continuous))
        case .sign(let kind):
            WarningSign(warning: RoadWarning(kind: kind, at_m: 0, location: GeoPoint(latitude: 0, longitude: 0)), us: RoadWarningSettings.usStyle(country),
                        imperial: RoadWarningSettings.imperial(country)).padding(2)
        case .circle: symbol("arrow.counterclockwise")
        case .uTurn: symbol("arrow.uturn.down")
        case .ahead: symbol("arrow.up")
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 34, weight: .heavy)).foregroundStyle(Theme.coachFill.color)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.coachInk.color, in: .rect(cornerRadius: 16, style: .continuous))
    }
}

/// The dashboard's turn signal arrow, pointing right.
private struct SignalArrow: Shape {
    func path(in r: CGRect) -> Path {
        let p = [(34, 14), (53, 32), (34, 50), (34, 39), (11, 39), (11, 25), (34, 25)].map { CGPoint(x: r.minX + r.width * $0.0 / 64, y: r.minY + r.height * $0.1 / 64) }
        return Path { $0.addLines(p); $0.closeSubpath() }
    }
}

/// The edge of the screen lights up on the side to check, together with the sound from that side. Never takes a touch.
struct CoachGlow: View {
    var player: CoachPlayer

    var body: some View {
        let g = player.glow
        HStack(spacing: 0) {
            edge(.leading, on: g.side != .right)
            Spacer(minLength: 0)
            edge(.trailing, on: g.side != .left)
        }
        .keyframeAnimator(initialValue: 0.0, trigger: g.id) { v, k in v.opacity(k) } keyframes: { _ in
            LinearKeyframe(g.side == .both ? 0.45 : 0.95, duration: 0.12)
            LinearKeyframe(0, duration: 1.0)
        }
        .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }

    private func edge(_ side: UnitPoint, on: Bool) -> some View {
        LinearGradient(stops: [.init(color: Theme.coachGlow.color, location: 0), .init(color: Theme.coachGlow.color.opacity(0.45), location: 0.26), .init(color: Theme.coachGlow.color.opacity(0), location: 1)],
                       startPoint: side, endPoint: side == .leading ? .trailing : .leading)
            .frame(width: 96).opacity(on ? 1 : 0)
    }
}
