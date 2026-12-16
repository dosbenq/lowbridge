import SwiftUI

/// Panel and lane-moment tokens for the overview and cruise screens (LB-072, concept UI-7). Same rule as `Theme`:
/// views take colors from here, each with a Light and a Dark value.
extension Theme {
    /// Cards on the map: the route sheet, the maneuver card and the ETA bar. Solid, so the map never shows through the text.
    static let panel = Token(light: "#FFFFFF", dark: "#121722")
    static let panelStroke = Token(light: "#D5DAE3", dark: "#283044")
    /// A tinted strip inside a card (the heads-up line, a moment row).
    static let panelInset = Token(light: "#EEF1F6", dark: "#171D2A")
    /// The number in an amber moment pin (the pin itself is `act`).
    static let pinText = Token(light: "#FFFFFF", dark: "#1A1206")
    /// The lane ruler: one cell per lane, the lanes to be in filled blue.
    static let rulerCell = Token(light: "#EEF1F6", dark: "#1B2130")
    static let rulerCellStroke = Token(light: "#D5DAE3", dark: "#2A3244")
    static let rulerArrow = Token(light: "#5B6578", dark: "#9AA6B8")
    static let rulerTargetStroke = Token(light: "#1D6FE0", dark: "#7DB2FF")
}

extension View {
    /// The rounded solid card the overview and cruise screens use.
    func drivePanel(radius: CGFloat = Theme.Size.cardRadius + 6) -> some View {
        background(Theme.panel.color, in: .rect(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).stroke(Theme.panelStroke.color, lineWidth: 1))
            .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
    }
}

extension Theme.Text {
    /// The time in the route sheet and the ETA bar ("14 min").
    static let sheetTitle = Font.system(size: 28, weight: .bold, design: .rounded).monospacedDigit()
}
