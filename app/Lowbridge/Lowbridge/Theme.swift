import SwiftUI

/// Design tokens (LB-075, concept UI-11): every color, text size and button size the app uses, in one place.
/// Each color has a Light and a Dark value and follows the iPhone's appearance live (SwiftUI and UIKit resolve
/// it from the trait collection; the map style gets the matching hex from `Token.hex(dark:)`).
///
/// Color means one thing: violet is where to go, amber is act now or look for, red is stop or danger. Green is a
/// drive time, and on the road itself road signs and a Beginner's turn signal arrow; the Home tiles and result pins give each kind of place its own
/// badge color, always with its name and a symbol. Every cue also carries text or an arrow, never color alone.
/// Views never write a color literal: add a token here instead.
enum Theme {
    // MARK: colors

    /// A color with a Light and a Dark value, as hex strings so the map style can use the same ones.
    struct Token {
        let light: String
        let dark: String
        func hex(dark isDark: Bool) -> String { isDark ? dark : light }
        var ui: UIColor { UIColor { $0.userInterfaceStyle == .dark ? Self.parse(dark) : Self.parse(light) } }
        var color: Color { Color(ui) }

        private static func parse(_ hex: String) -> UIColor {
            let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
            return UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255,
                           blue: CGFloat(v & 255) / 255, alpha: 1)
        }
    }

    /// Where to go: the route, the selected choice, primary buttons.
    static let go = Token(light: "#4938E8", dark: "#AAA4FF")
    /// Fills for driving buttons with white text: same in both appearances so the text keeps 4.5:1.
    static let goFill = Token(light: "#4938E8", dark: "#5446E0")
    static let stopFill = Token(light: "#D93A40", dark: "#D93A40")
    /// Act now: lane changes, warnings, stops on the route.
    static let act = Token(light: "#B45F06", dark: "#FFB347")
    /// Where a car might be left: the parking lines on the map and their icons, the blue of a US parking sign.
    static let curb = Token(light: "#1457F0", dark: "#7FB0FF")
    static let curbFill = Token(light: "#1457F0", dark: "#1F63FF")
    /// Stop or danger: errors, hazards (#D93A40 passes 4.5:1 on white, per the concept doc).
    static let stop = Token(light: "#D93A40", dark: "#FF6B72")
    /// The only green: the body of a road sign (freeway exit badge).
    static let signGreen = Token(light: "#1D5D3A", dark: "#1D5D3A")
    static let signText = Token(light: "#FFFFFF", dark: "#F2F5FA")
    /// A drive time you can compare (interface-next): on the Home cards, the route and the bar.
    static let eta = Token(light: "#0A7D46", dark: "#4FD69A")

    /// Speed limit sign (LB-040): a road sign keeps its own colors in both appearances (white face, black numerals, red ring),
    /// like the green exit badge; a Dark panel around it is not needed because the sign carries its own edge.
    static let limitFace = Token(light: "#FFFFFF", dark: "#F2F5FA")
    static let limitInk = Token(light: "#0B1220", dark: "#0B1220")
    static let limitRing = Token(light: "#D93A40", dark: "#E0383F")

    /// Lane stage on the card: panel behind the lanes and the arrows drawn on it.
    static let lanePanel = Token(light: "#E6E9EF", dark: "#10151F")
    static let laneArrow = Token(light: "#0B1220", dark: "#FFFFFF")

    /// Lane stage on the map (LB-068): the road drawn as lanes. Dark values are the design canvas's lane stage
    /// (slate asphalt, white markings, one blue for where to be); Light ones are the day palette's equivalents.
    static let laneAsphalt = Token(light: "#9AA2AF", dark: "#222937")
    static let laneMarking = Token(light: "#FFFFFF", dark: "#C9D2DE")
    static let laneDash = Token(light: "#FFFFFF", dark: "#AAB3C2")
    static let laneYellow = Token(light: "#F2C230", dark: "#D9B45A")
    static let laneTarget = Token(light: "#4938E8", dark: "#6C63F5")
    static let laneChevron = Token(light: "#FFFFFF", dark: "#D9D6FF")
    /// The white turn arrow along the lane to be in (lane stage).
    static let laneTurnArrow = Token(light: "#FFFFFF", dark: "#E3E4FA")

    /// The header of the driving screen: dark navy in both appearances, the maneuver in light violet on it.
    static let driveHeader = Token(light: "#141936", dark: "#10132B")
    static let driveHeaderInk = Token(light: "#FFFFFF", dark: "#E3E4FA")
    static let driveGlow = Token(light: "#AFAAFF", dark: "#AAA4FF")
    /// Lanes not to use, on the header.
    static let driveLaneIdle = Token(light: "#979DBB", dark: "#8F95B3")
    /// The "Look for" line under the header: amber paper by day, amber on brown at night.
    static let lookLine = Token(light: "#FFEBAF", dark: "#4A361F")
    static let lookLineInk = Token(light: "#452A08", dark: "#FFDA92")
    /// The number on a highway shield: dark on the sign's light body in both appearances, as on the map.
    static let shieldInk = Token(light: "#1F1F1F", dark: "#1F1F1F")
    /// A mapped pedestrian crossing, drawn as bars on the driving map: darker than a white street by day, white paint at night.
    static let crosswalk = Token(light: "#8E97A6", dark: "#C9D2DE")
    /// The time in a route's bubble on the map, for a route not chosen.
    static let bubbleInk = Token(light: "#151832", dark: "#E1E3FF")
    /// End, on the bar: pale red with red ink.
    static let endFill = Token(light: "#FFEBEE", dark: "#452335")
    static let endInk = Token(light: "#C22035", dark: "#FF919E")
    static let laneSignArrow = Token(light: "#FFFFFF", dark: "#E8EEF5")
    static let laneGore = Token(light: "#C9CED6", dark: "#151A24")

    /// Badges for the kinds of place (Home tiles, result pins, list rows): a solid fill under a white symbol (4.5:1).
    static let catFood = Token(light: "#C2480A", dark: "#C2480A")
    static let catGrocery = Token(light: "#0F7A39", dark: "#0F7A39")
    static let catFuel = Token(light: "#CC2532", dark: "#CC2532")
    static let catThings = Token(light: "#6D32D9", dark: "#7741E8")
    static let catTrip = Token(light: "#1457F0", dark: "#1F63FF")
    static let catWalk = Token(light: "#0C7580", dark: "#0C7580")

    /// A quiet second button with white text (4.5:1).
    static let doneFill = Token(light: "#475569", dark: "#47557A")
    /// Something to do or look for now (a lane move, notes for a walk): amber, with dark ink (12:1).
    static let lookFill = Token(light: "#FFE7A8", dark: "#FFCB57")
    static let lookInk = Token(light: "#331C02", dark: "#1F1302")
    /// The picture card of a coached driver and the light at the screen's edge: the same amber day and night, so it is known at a glance (12:1).
    static let coachFill = Token(light: "#FFCB57", dark: "#FFCB57")
    static let coachInk = Token(light: "#1F1302", dark: "#1F1302")
    static let coachGlow = Token(light: "#FFAB00", dark: "#FFAB00")
    /// The turn signal arrow on the card, as on a dashboard, lit and between blinks.
    static let signalOn = Token(light: "#7DFF8A", dark: "#7DFF8A")
    static let signalOff = Token(light: "#3C5A3F", dark: "#3C5A3F")

    /// The position puck and its ring.
    static let puck = go
    static let puckRing = Token(light: "#FFFFFF", dark: "#0B1220")

    /// Route line on the map (gradient start, middle, end; casing; glow), handed to the style JSON.
    static let routeStart = Token(light: "#5548F0", dark: "#7269F7")
    static let routeMid = Token(light: "#4938E8", dark: "#6C63F5")
    static let routeEnd = Token(light: "#4938E8", dark: "#6C63F5")
    static let routeCasing = Token(light: "#2E22AE", dark: "#17134A")
    /// The stretch of the route on which a Beginner slows down, and the chevrons on it.
    static let routeSlow = Token(light: "#FFB020", dark: "#FFB020")
    static let routeSlowMark = Token(light: "#6E3800", dark: "#6E3800")
    static let routeDone = Token(light: "#A8AEBB", dark: "#5F6676")  // the route already driven
    static let routeDoneCasing = Token(light: "#7F8796", dark: "#2B303D")
    static let routeGlow = Token(light: "#8F88FF", dark: "#AAA4FF")
    static let routeAlt = Token(light: "#CBD5E1", dark: "#64748B")
    static let routeAltCasing = Token(light: "#64748B", dark: "#0F172A")
    static let maneuverLine = Token(light: "#FFFFFF", dark: "#FFFFFF")
    static let maneuverCasing = Token(light: "#2E22AE", dark: "#221A6E")
    static let stopDot = Token(light: "#F59E0B", dark: "#F59E0B")
    static let routeEndDot = Token(light: "#6366F1", dark: "#6366F1")
    static let startDot = Token(light: "#FFFFFF", dark: "#FFFFFF")
    static let startDotRing = Token(light: "#0891B2", dark: "#0891B2")

    /// Map points of interest (NAV-11, US-20): one tint per category, drawn as SDF glyphs from the sprite (`icon-color`), with the
    /// palette's halo around them. Nature is green because the map's parks already are; in the app chrome green stays signs-only.
    static let poiFood = Token(light: "#C2570C", dark: "#FFA05C")
    static let poiShop = Token(light: "#2F63C8", dark: "#82AAFF")
    static let poiAuto = Token(light: "#475569", dark: "#A9B8CB")
    static let poiHealth = Token(light: "#CF2F6A", dark: "#FF8DB6")
    static let poiLearn = Token(light: "#5B52D1", dark: "#AEA8FF")
    static let poiNature = Token(light: "#2F7A4F", dark: "#7BD9A0")
    static let poiCulture = Token(light: "#8B3FA8", dark: "#DCA0F0")
    static let poiTransit = Token(light: "#0E7490", dark: "#67D4EC")
    static let poiLodging = Token(light: "#8A5A2B", dark: "#E0AC72")
    static let poiCivic = Token(light: "#5F6B7A", dark: "#A3AEBC")

    /// Road warning signs (LB-041). A sign keeps its own colors in both appearances, like the green exit badge: MUTCD
    /// warning yellow, regulatory red, school yellow-green, and the blue of European information signs.
    static let warnYellow = Token(light: "#FFC20E", dark: "#FFC20E")
    static let warnRed = Token(light: "#C8102E", dark: "#C8102E")
    static let warnInk = Token(light: "#111111", dark: "#111111")
    static let warnFace = Token(light: "#FFFFFF", dark: "#FFFFFF")
    static let warnSchool = Token(light: "#C4D600", dark: "#C4D600")
    static let warnBlue = Token(light: "#1F4E9E", dark: "#1F4E9E")

    // MARK: type scale (concept doc: "never under 13 pt while driving")

    enum Text {
        /// Sheet headings ("What do you need?").
        static let heading = Font.system(size: 22, weight: .heavy, design: .rounded)
        /// The Where to? field.
        static let field = Font.system(size: 19, weight: .semibold)
        /// Names under the Home tiles and on chips.
        static let tile = Font.system(size: 15, weight: .semibold)
        /// Distance to the maneuver.
        static let distance = Font.system(size: 34, weight: .bold).monospacedDigit()
        /// The instruction line.
        static let instruction = Font.system(size: 20, weight: .semibold)
        /// Cues: lane pill, exit badge, "Move 2 lanes right".
        static let cue = Font.system(size: 17, weight: .bold)
        /// Secondary lines: road name, summaries.
        static let secondary = Font.system(size: 15)
        /// Smallest size allowed on a driving screen.
        static let minimum = Font.system(size: 13)
        static let minimumPoints: CGFloat = 13
    }

    // MARK: sizes in points

    enum Size {
        /// Driving actions (Start, End, Mute, lane pill).
        static let driveButton: CGFloat = 56
        /// Apple's minimum touch target.
        static let minTap: CGFloat = 44
        /// Space between neighboring controls.
        static let controlGap: CGFloat = 12
        static let cardRadius: CGFloat = 16
        /// The top corners of a bottom sheet.
        static let sheetRadius: CGFloat = 30
        /// The bottom corners of the driving header.
        static let headerRadius: CGFloat = 27
        static let laneCell = CGSize(width: 30, height: 30)
    }
}

/// A primary action sized for driving: at least `Theme.Size.driveButton` tall, blue by default, with text.
struct DriveButtonStyle: ButtonStyle {
    var fill = Theme.goFill
    /// Stretched across the card.
    var wide = false
    /// A rounded rectangle instead of a capsule.
    var radius: CGFloat?
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Text.cue)
            .lineLimit(1).fixedSize()
            .frame(maxWidth: wide ? .infinity : nil)
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .frame(minHeight: Theme.Size.driveButton)
            .background(fill.color.opacity(configuration.isPressed ? 0.8 : 1),
                        in: radius.map { AnyShape(RoundedRectangle(cornerRadius: $0, style: .continuous)) } ?? AnyShape(Capsule()))
    }
}

extension View {
    /// Grows a small control (icon button) to Apple's 44 pt minimum touch target.
    func minTap() -> some View {
        frame(minWidth: Theme.Size.minTap, minHeight: Theme.Size.minTap).contentShape(.rect)
    }
}
