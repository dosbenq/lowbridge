import LowbridgeEngine
import LowbridgeTripCost
import SwiftUI

/// NAV-12 (US-16): on the route card, whether this route has tolls and where, a fuel plus toll estimate range, and the avoid-tolls switch.
/// The toll figures are ranges from published car rates (docs: results/nav/NAV-12.md), never exact prices.
struct TollCostCard: View {
    var model: RouteModel
    let route: Route

    private var stretches: [TollStretch]? {
        route.tolls.map { $0.segments.map { TollStretch(name: $0.name, kind: $0.kind, lengthMetres: $0.length_m, lat: $0.location.lat, lon: $0.location.lon) } }
    }

    var body: some View {
        let line = RouteCostLine.make(distanceMetres: route.distance_m, tolls: stretches)
        let car = model.vehicle.kind == .car  // truck and other profiles: tolls and where, but no price (rates are for a 2-axle car)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Label(headline(line), systemImage: route.tolls?.has_toll == true ? "dollarsign.circle.fill" : "dollarsign.circle").font(.subheadline.weight(.semibold)).lineLimit(2)
                    .accessibilityIdentifier("toll-headline")
                Spacer(minLength: 8)
                Toggle("Avoid tolls", isOn: Bindable(model).avoid.tolls).font(.subheadline).fixedSize().accessibilityIdentifier("avoid-tolls-toggle")
            }
            if let t = route.tolls, t.has_toll {
                Text(Self.where_(t.segments)).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                if model.avoid.tolls { Text("No toll-free route was found, so this one still has tolls.").font(.caption).foregroundStyle(Theme.act.color) }
            } else if route.tolls != nil, model.avoid.tolls {
                Text("Toll-free route.").font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("toll-free-note")
            }
            if car {
                Text(line.text + (line.fuelIsAssumed ? " (assumed 25 mpg, $3.50/gal)" : "") + ". Estimates, not exact prices.").font(.caption2).foregroundStyle(.secondary)
            } else {
                Text("Truck toll rates aren't available yet, so no price is shown.").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func headline(_ l: RouteCostLine) -> String {
        guard let t = route.tolls else { return "Tolls unknown" }
        return t.has_toll ? "Tolls on this route" : "No tolls"
    }

    /// "Downtown Expressway (0.4 mi), I-95 (12 mi)": the stretches in driving order.
    static func where_(_ s: [TollSegment]) -> String {
        s.prefix(4).map { "\($0.name) (\(RoutePanel.distance($0.length_m)))" }.joined(separator: ", ") + (s.count > 4 ? " and \(s.count - 4) more" : "")
    }
}
