import SwiftUI

/// NAV-23: colors of the live traffic layer on the map. Green stays reserved for road signs (Theme.swift), so free flow is not drawn:
/// the map shows only roads that are slower than usual, and a closure. Every class also differs in line width (and a closure in its dashes),
/// and the legend names each one in text, so no cue is color alone.
extension Theme {
    /// 45% to 70% of free flow.
    static let trafficSlow = Token(light: "#E8A100", dark: "#FFC247")
    /// 20% to 45%.
    static let trafficHeavy = Token(light: "#D93A40", dark: "#FF6B72")
    /// Under 20%.
    static let trafficStopped = Token(light: "#8E1024", dark: "#FF2D55")
    /// A closed road: dark with white dashes by day, white with dark dashes at night.
    static let trafficClosed = Token(light: "#111827", dark: "#F2F5FA")
    static let trafficClosedDash = Token(light: "#FFFFFF", dark: "#111827")
}
