import Foundation

/// One day's colour on the map, in the list and in the legend. Hex strings, so the app maps them to a Theme token.
public struct DayColour: Equatable, Sendable {
    public let name: String
    public let lightHex: String
    public let darkHex: String
}

/// Day colours (PL-8). Chosen to stay apart under the common kinds of colour blindness and to avoid the app's meanings
/// (blue is where to go, amber is act now, red is stop). Colour is never the only cue: every day is also numbered and named in the legend and list.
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
    public static func colour(forDay index: Int) -> DayColour {
        colours[((index % colours.count) + colours.count) % colours.count]
    }
}
