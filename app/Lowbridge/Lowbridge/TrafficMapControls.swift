import SwiftUI

/// NAV-23: the traffic toggle in the map's controls (next to the look picker) and, while the layer is on, its legend. Both exist only
/// when a TomTom key is saved and live traffic is on in About (`TrafficMapDriver.available`); without one the map is exactly as before.
struct TrafficMapControls: View {
    var driver: TrafficMapDriver

    var body: some View {
        if driver.available {
            VStack(alignment: .trailing, spacing: 6) {
                Button { driver.enabled.toggle() } label: {
                    Image(systemName: "car.2.fill")
                        .font(.title3)
                        .frame(width: Theme.Size.minTap, height: Theme.Size.minTap)
                        .foregroundStyle(driver.enabled ? Theme.go.color : Color.primary)
                        .background(.ultraThinMaterial, in: .circle)
                }
                .accessibilityIdentifier("traffic-map-button")
                .accessibilityLabel("Traffic")
                .accessibilityValue(driver.enabled ? "On" : "Off")
                .accessibilityHint("Shows or hides live traffic on the map")
                if driver.enabled { TrafficLegend(driver: driver) }
            }
        }
    }
}

/// What the colors mean, in words (no cue is color alone: widths differ and a closure is dashed), where the data came from and how old it is.
struct TrafficLegend: View {
    var driver: TrafficMapDriver

    private func swatch(_ t: Theme.Token, _ h: CGFloat, dashed: Bool = false) -> some View {
        RoundedRectangle(cornerRadius: h / 2).fill(t.color).frame(width: 22, height: h)
            .overlay { if dashed { Rectangle().stroke(Theme.trafficClosedDash.color, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3])).frame(width: 18, height: 0) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            row("Slow", Theme.trafficSlow, 4)
            row("Heavy", Theme.trafficHeavy, 5)
            row("Stopped", Theme.trafficStopped, 6)
            HStack(spacing: 6) { swatch(Theme.trafficClosed, 7, dashed: true); Text("Closed") }
            Divider()
            if driver.zoomedOut {
                Text("Zoom in to see traffic")
            } else if let t = driver.newest {
                Text("Updated \(t, style: .time)")
            } else {
                Text("No data yet")
            }
            if driver.paused { Text("Paused: request limit") }
            Text("Traffic © TomTom").foregroundStyle(.secondary)
        }
        .font(.caption2)
        .padding(8)
        .background(.ultraThinMaterial, in: .rect(cornerRadius: 10))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("traffic-legend")
    }

    private func row(_ label: String, _ t: Theme.Token, _ h: CGFloat) -> some View {
        HStack(spacing: 6) { swatch(t, h); Text(label) }
    }
}
