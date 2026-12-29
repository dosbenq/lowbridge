// The "Along your route" sheet's logic (NAV-25, US-32, LB-077): chips, rows, which side of the road, and where in the trip a stop goes.
// Pure Swift (no UIKit, no engine calls): the app's sheet draws it, `swift test` checks it.
import Foundation
import LowbridgeSearch

/// A chip at the top of the sheet: a stop category (Gas, Coffee, ...) or a brand found in the last results (Shell, Starbucks, ...).
public struct AlongChip: Equatable, Identifiable {
    public let id: String
    public let label: String
    /// An SF Symbol name; brands use a generic tag.
    public let icon: String
    public let query: StopQuery
    public var isBrand: Bool { if case .text = query { return true }; return false }
}

public enum AlongSheetModel {
    /// The categories, in the order of the canvas: Gas, Coffee, Food, EV first, then the others (the chip row scrolls).
    public static let categoryChips: [AlongChip] = [
        chip("fuel", "Gas", "fuelpump.fill"), chip("coffee", "Coffee", "cup.and.saucer.fill"), chip("restaurant", "Food", "fork.knife"),
        chip("ev_charging", "EV charging", "bolt.car.fill"), chip("restroom", "Restrooms", "toilet.fill"), chip("pharmacy", "Pharmacy", "cross.case.fill"),
        chip("convenience", "Convenience", "bag.fill"), chip("parking", "Parking", "parkingsign"), chip("hotel", "Hotels", "bed.double.fill"),
    ]

    /// The freeway view: what is at each exit ahead, in the order reached (`AlongRoute.exitStops`). Offered when the route has
    /// freeway exits ahead; it has its own search, so its `query` is not used.
    public static let exitsChip = AlongChip(id: "exits", label: "Exits", icon: "signpost.right.fill", query: .text(""))

    /// The chip icon of a stop category id; a pin for anything else.
    public static func icon(forCategory id: String?) -> String { categoryChips.first { $0.id == id }?.icon ?? "mappin.circle.fill" }

    private static func chip(_ id: String, _ label: String, _ icon: String) -> AlongChip {
        AlongChip(id: id, label: label, icon: icon, query: .category(id))
    }

    /// Brand chips for the places just listed: the brands that appear, most places first (ties by name), at most `max`.
    /// A brand already searched for (`except`) is not offered again.
    public static func brandChips(in stops: [AlongRouteStop], max: Int = 4, except: String? = nil) -> [AlongChip] {
        var count: [String: (n: Int, label: String)] = [:]
        for s in stops {
            guard let b = s.brand?.trimmingCharacters(in: .whitespaces), !b.isEmpty else { continue }
            let key = b.lowercased()
            count[key] = (n: (count[key]?.n ?? 0) + 1, label: count[key]?.label ?? b)
        }
        return count.filter { $0.key != except?.lowercased() }
            .sorted { ($1.value.n, $0.key) < ($0.value.n, $1.key) }
            .prefix(max).map { AlongChip(id: "brand:\($0.key)", label: $0.value.label, icon: "tag.fill", query: .text($0.value.label)) }
    }

    /// What the sheet is showing. A failed search says so: it is never shown as "nothing on your route".
    public enum Phase: Equatable {
        case loading
        case rows([AlongRow])
        case exits([ExitStops])
        case nothing(String)
        case failed(String)
    }

    /// The sheet's rows for a result, best (fewest added minutes) first: the order `stopsAlongRoute` returns.
    public static func rows(_ stops: [AlongRouteStop], route: [[Double]], rangeStartM: Double = 0) -> [AlongRow] {
        stops.map { AlongRow($0, side: RouteSide.side(of: $0, route: route), rangeStartM: rangeStartM) }
    }

    public static func nothingText(query: StopQuery) -> String {
        "No \(query == .category("ev_charging") ? "EV charging" : query.label.lowercased()) within 10 minutes of your route"
    }
}

public enum Side: String, Equatable { case left, right, onRoute }

public struct AlongRow: Equatable, Identifiable {
    public let id: Int
    public let stop: AlongRouteStop
    public let side: Side
    /// Metres of the whole route where the detour leaves it (the result's own distance is from the start of the range searched).
    public let absoluteAlongM: Double
    public init(_ s: AlongRouteStop, side: Side, rangeStartM: Double = 0) {
        id = s.id; stop = s; self.side = side; absoluteAlongM = rangeStartM + s.distance_along_route_m
    }
    public var title: String { stop.name }
    /// A charger's plugs and speed as far as the data has them; nil for any other stop.
    public var chargerLine: String? { stop.category == "ev_charging" ? ChargerInfo.line(ChargerDirectory.info(osm: stop.osm)) : nil }
    /// "+2 min": minutes the stop adds, the list's sort key (shown big on the row).
    public var minutesText: String { stop.detourLabel }
    /// "Gas station · Shell · 4.2 mi ahead · on the right".
    public var detail: String {
        var parts: [String] = []
        if let c = stop.categoryLabel { parts.append(c) }
        if let b = stop.brand, b.lowercased() != stop.name.lowercased() { parts.append(b) }
        parts.append(Self.miles(stop.distance_along_route_m) + " ahead")
        parts.append(sideText)
        return parts.joined(separator: " · ")
    }
    public var sideText: String {
        switch side { case .left: return "on the left"; case .right: return "on the right"; case .onRoute: return "on your route" }
    }
    /// The small line under the minutes (canvas: "on your right"): the side, or the one thing it says when it is on the route.
    public var sideCaption: String {
        switch side { case .left: return "on your left"; case .right: return "on your right"; case .onRoute: return "on your route" }
    }
    /// "Gas station · Shell · 4.2 mi ahead": the line under the name (the side is its own caption).
    public var subtitle: String { detail.components(separatedBy: " · ").dropLast().joined(separator: " · ") }
    public var accessibilityText: String {
        (["\(title), \(stop.on_route ? "on your route" : "adds \(minutesText.dropFirst())"), \(detail)"] + (chargerLine.map { [$0] } ?? [])).joined(separator: ", ")
    }

    static func miles(_ m: Double) -> String {
        let mi = m / 1609.344
        return mi < 0.1 ? "\(Int((m * 3.28084 / 10).rounded()) * 10) ft" : String(format: mi < 10 ? "%.1f mi" : "%.0f mi", mi)
    }
}

/// Which side of the road a stop is on, going the way the route goes (US: right-hand traffic, so the right side is the easy one).
public enum RouteSide {
    /// `route`: `[lon, lat]` pairs. A stop the engine found on the route, or within 12 m of its line, is `.onRoute`.
    public static func side(of s: AlongRouteStop, route: [[Double]]) -> Side {
        if s.on_route || s.distance_from_route_m < 12 { return .onRoute }
        return side(lat: s.lat, lon: s.lon, route: route) ?? .onRoute
    }

    /// The side of the nearest route segment; nil with fewer than two points.
    public static func side(lat: Double, lon: Double, route: [[Double]]) -> Side? {
        guard route.count >= 2 else { return nil }
        let cl = cos(lat * .pi / 180), kx = 111_320 * cl, ky = 110_574.0
        let px = lon * kx, py = lat * ky
        var best = Double.infinity, bestCross = 0.0
        for i in 0..<(route.count - 1) {
            let ax = route[i][0] * kx, ay = route[i][1] * ky, bx = route[i + 1][0] * kx, by = route[i + 1][1] * ky
            let dx = bx - ax, dy = by - ay, l2 = dx * dx + dy * dy
            guard l2 > 0 else { continue }
            let t = min(max(((px - ax) * dx + (py - ay) * dy) / l2, 0), 1)
            let ex = ax + t * dx - px, ey = ay + t * dy - py, d = ex * ex + ey * ey
            if d < best { best = d; bestCross = dx * (py - ay) - dy * (px - ax) }  // > 0: the stop is counter-clockwise of the heading = left
        }
        guard best.isFinite else { return nil }
        return bestCross > 0 ? .left : .right
    }
}

/// Where a stop added along the route goes among the trip's stops, so it is visited in driving order, not last.
public enum StopInsertion {
    /// `existing`: where each current stop is along the route (metres, in trip order). The new stop goes before the first stop that
    /// lies farther along than it, else last.
    public static func index(newAlongM: Double, existingAlongM existing: [Double]) -> Int {
        existing.firstIndex { $0 > newAlongM } ?? existing.count
    }

    /// Metres from the start of the route to the point of its line nearest to (lat, lon). `route`: `[lon, lat]` pairs.
    public static func alongM(lat: Double, lon: Double, route: [[Double]], routeLengthM: Double) -> Double {
        let pts = route.map { (lat: $0[1], lon: $0[0]) }
        guard pts.count >= 2 else { return 0 }
        let line = Polyline(pts, routeLength: routeLengthM)
        var best = (dist: Double.infinity, along: 0.0)
        for c in 0..<line.chunkList.count {
            let h = line.nearest(lat: lat, lon: lon, chunk: c)
            if h.dist < best.dist { best = h }
        }
        return best.along
    }
}
