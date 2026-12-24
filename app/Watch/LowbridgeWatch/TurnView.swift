import SwiftUI

struct TurnView: View {
    var link: PhoneLink

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let now = context.date.timeIntervalSince1970
            let card = link.card
            let age = now - card.sentAt
            if card.phase == .idle || age > 120 {
                message("location.north.circle", "Start driving on your iPhone")
            } else if age > WatchCard.stale_s && card.phase != .arrived {
                message("iphone.slash", "Not hearing from your iPhone")
            } else if card.phase == .rerouting {
                message("arrow.triangle.2.circlepath", "Rerouting…")
            } else {
                turn(card, now: context.date)
            }
        }
    }

    private func turn(_ card: WatchCard, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: card.symbol).font(.system(size: 34, weight: .bold)).accessibilityHidden(true)
                Text(card.phase == .arrived ? "Arrived" : card.distance)
                    .font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(red: 0.12, green: 0.39, blue: 1), in: .rect(cornerRadius: 14))  // the iPhone guidance card's blue
            Text(card.road).font(.system(size: 20, weight: .semibold)).lineLimit(3).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            if card.phase != .arrived, let a = card.arrival {
                let arrival = Date(timeIntervalSince1970: a)
                Text("\(arrival.formatted(date: .omitted, time: .shortened)) · \(Self.left(arrival.timeIntervalSince(now)))")
                    .font(.system(size: 17, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityLabel("Arrive \(arrival.formatted(date: .omitted, time: .shortened))")
            }
        }
    }

    private func message(_ symbol: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 34)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(text).font(.system(size: 17)).multilineTextAlignment(.center)
        }
    }

    static func left(_ s: TimeInterval) -> String {
        let min = max(Int((s / 60).rounded()), 0)
        return min < 60 ? "\(min) min" : "\(min / 60) h \(min % 60) min"
    }
}
