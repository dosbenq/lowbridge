// Spoken abbreviations and common names for places the index writes differently (trip_plan.md "Aliases").
//
// Kept short on purpose: only names a driver says that no spelling variant reaches ("DPAC", "RDU", "Crabtree"). Each entry maps the
// spoken words (lowercased, "the" and similar left out) to the names to look for, best first; the first one the index has wins, so an
// entry can end with a stand-in for places the index lacks (the airport itself is not in the NC index, its Terminal 1 stop is).
// An alias applies only when it is everything the driver said ("RDU Airport terminal 2" is resolved by its words, not by an alias).
import Foundation

enum PlaceAliases {
    static let table: [String: [String]] = [
        "dpac": ["Durham Performing Arts Center"],
        "dbap": ["Durham Bulls Athletic Park"],
        "ncma": ["North Carolina Museum of Art"],
        "rdu": airport, "rdu airport": airport, "raleigh durham airport": airport, "raleigh durham international airport": airport,
        "crabtree": ["Crabtree Valley Mall"], "crabtree valley": ["Crabtree Valley Mall"],
    ]
    static let airport = ["Raleigh-Durham International Airport", "RDU Airport at Terminal 1"]

    /// The names to look for instead of `spoken`, or nil.
    static func targets(for spoken: String) -> [String]? {
        table[PlaceResolver.core(PlaceResolver.words(spoken)).joined(separator: " ")]
    }
}
