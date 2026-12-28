import SwiftUI

/// Panel and lane-moment tokens for the overview and cruise screens (LB-072, concept UI-7). Same rule as `Theme`:
/// views take colors from here, each with a Light and a Dark value.
extension Theme {
    /// Cards on the map: the route sheet, the maneuver card and the ETA bar. Solid, so the map never shows through the text.
    static let panel = Token(light: "#FFFFFF", dark: "#0F1833")
    static let panelStroke = Token(light: "#D6DCEB", dark: "#2A3763")
    /// A tinted strip inside a card (the heads-up line, a moment row).
    static let panelInset = Token(light: "#EDF1FB", dark: "#1B2749")
    /// The number in an amber moment pin (the pin itself is `act`).
    static let pinText = Token(light: "#FFFFFF", dark: "#1A1206")
    /// The lane ruler: one cell per lane, the lanes to be in filled blue.
    static let rulerCell = Token(light: "#EEF1F6", dark: "#1B2130")
    static let rulerCellStroke = Token(light: "#D5DAE3", dark: "#2A3244")
    static let rulerArrow = Token(light: "#5B6578", dark: "#9AA6B8")
    static let rulerTargetStroke = Token(light: "#3426B8", dark: "#AAA4FF")
    /// Secondary text on the driving panels: 4.5:1 or better on `panel`, unlike the system's secondary grey.
    static let inkSoft = Token(light: "#4B5563", dark: "#B4BECF")
    /// The "Then" row on the navy driving header when the turn after comes soon, under white text.
    static let thenFill = Token(light: "#2E3358", dark: "#2B2F52")
}

extension View {
    /// The rounded solid card the overview and cruise screens use.
    func drivePanel(radius: CGFloat = Theme.Size.cardRadius + 6) -> some View {
        background(Theme.panel.color, in: .rect(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).stroke(Theme.panelStroke.color, lineWidth: 1))
            .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
    }
}

extension View {
    /// The bottom sheet: a material blur under a mostly solid panel colour, so text keeps its contrast over any map.
    func sheetSurface() -> some View {
        background {
            let shape = UnevenRoundedRectangle(topLeadingRadius: Theme.Size.sheetRadius, topTrailingRadius: Theme.Size.sheetRadius, style: .continuous)
            shape.fill(.regularMaterial)
                .overlay(shape.fill(Theme.panel.color.opacity(0.92)))
                .overlay(shape.stroke(Theme.panelStroke.color, lineWidth: 1))
                .shadow(color: .black.opacity(0.28), radius: 18, y: -4)
                .ignoresSafeArea(edges: .bottom)
        }
    }
}

extension Theme.Text {
    /// The time on a route's card.
    static let cardTime = Font.system(size: 24, weight: .bold).monospacedDigit()
    /// The destination at the head of the route sheet.
    static let routeTitle = Font.system(size: 26, weight: .bold)
    /// The time in the route sheet and the ETA bar ("14 min").
    static let sheetTitle = Font.system(size: 28, weight: .bold, design: .rounded).monospacedDigit()
}
