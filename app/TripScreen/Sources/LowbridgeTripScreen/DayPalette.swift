import Foundation

/// One day's colour on the map, in the list and in the legend. Hex strings, so the app maps them to a Theme token.
public struct DayColour: Equatable, Sendable {
    public let name: String
    public let lightHex: String
    public let darkHex: String
}

/// Day colours (PL-8). Six hues that avoid the app's meanings (blue is where to go, amber is act now, red is stop); they were not checked
/// against colour-blindness simulations, so colour is never the only cue: every day is also numbered in the legend and list.
/// The Light values are dark enough for a white numeral (4.5:1, tested); the Dark values are lighter, for lines on the dark map.
public enum DayPalette {
    public static let colours: [DayColour] = [
        DayColour(name: "purple", lightHex: "#7B3FBF", darkHex: "#B58CF0"),
        DayColour(name: "teal", lightHex: "#0B7F73", darkHex: "#3FD0BF"),
        DayColour(name: "magenta", lightHex: "#B0245F", darkHex: "#F07AB0"),
        DayColour(name: "olive", lightHex: "#5E7A00", darkHex: "#B5D32E"),
        DayColour(name: "brown", lightHex: "#7A4B12", darkHex: "#D9A066"),
        DayColour(name: "slate", lightHex: "#475569", darkHex: "#A9B6C9"),
    ]

    /// The colour of a 0-based day; trips longer than the palette reuse colours in order (the day number still tells them apart).
    /// WCAG contrast ratio of white on a `#RRGGBB` colour.
    public static func contrastWithWhite(hex: String) -> Double {
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
        func lin(_ c: UInt32) -> Double { let x = Double(c) / 255; return x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        let l = 0.2126 * lin(v >> 16 & 255) + 0.7152 * lin(v >> 8 & 255) + 0.0722 * lin(v & 255)
        return 1.05 / (l + 0.05)
    }

    public static func colour(forDay index: Int) -> DayColour {
        colours[((index % colours.count) + colours.count) % colours.count]
    }
}
