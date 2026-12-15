import Foundation

/// Stop categories (LB-062): the words a driver says ("gas", "coffee", "pharmacy") mapped to OSM tags.
///
/// This table is the single vocabulary shared by typed search and the voice trip planner. The planner resolves a
/// spoken stop with `StopCategories.resolve(_:)` and passes the id back as `SearchQuery.category`; typed search
/// resolves the whole query text the same way. Matching is on the **whole normalised phrase** (after dropping
/// filler such as "nearest" or "near me"), so "durham station" or "coffee house road" are never read as categories.
///
/// A place matches a category when ANY rule matches: its `amenity` is in `amenities`, its `shop` is in `shops`, its
/// `tourism` (index v1.2) is in `tourisms`, or it is a food place (`amenity` in `StopCategories.cuisineAmenities`) whose `cuisine` list (semicolon separated)
/// contains one of `cuisines`. Documented in docs/interfaces/search.md (v1.1).
public struct StopCategory: Equatable {
    public let id: String
    /// Short label for UI and speech ("Gas station").
    public let label: String
    /// Normalised (lowercase, ASCII) phrases that resolve to this category.
    public let phrases: [String]
    public let amenities: [String]
    public let shops: [String]
    public let cuisines: [String]
    /// `tourism` values (hotel, motel, ...); read from the index's `tourism` column (search.md v1.2).
    public let tourisms: [String]

    public func matches(amenity: String, shop: String, cuisine: String, tourism: String = "") -> Bool {
        if amenities.contains(amenity) || shops.contains(shop) || tourisms.contains(tourism) { return true }
        guard StopCategories.cuisineAmenities.contains(amenity), !cuisines.isEmpty else { return false }
        return !Set(cuisine.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }).isDisjoint(with: cuisines)
    }
}

public enum StopCategories {
    /// Food places whose `cuisine` tag is read by the cuisine rules.
    public static let cuisineAmenities = ["restaurant", "fast_food", "cafe", "ice_cream", "food_court", "bar", "pub"]

    private static func c(_ id: String, _ label: String, _ phrases: [String], amenity: [String] = [], shop: [String] = [],
                          cuisine: [String] = [], tourism: [String] = []) -> StopCategory {
        StopCategory(id: id, label: label, phrases: phrases, amenities: amenity, shops: shop, cuisines: cuisine, tourisms: tourism)
    }

    public static let all: [StopCategory] = [
        c("fuel", "Gas station", ["fuel", "gas", "gas station", "gas stop", "gasoline", "petrol", "petrol station", "filling station",
                                  "fill up", "fuel stop", "service station"], amenity: ["fuel"]),
        c("ev_charging", "EV charging", ["ev charging", "ev charger", "ev chargers", "ev charge", "charging", "charging station",
                                         "charger", "chargers", "electric charging", "electric vehicle charging", "supercharger"],
          amenity: ["charging_station"]),
        c("coffee", "Coffee", ["coffee", "coffee shop", "coffee house", "coffeehouse", "cafe", "espresso", "latte", "caffeine"],
          amenity: ["cafe"], shop: ["coffee"], cuisine: ["coffee_shop"]),
        c("pharmacy", "Pharmacy", ["pharmacy", "drugstore", "drug store", "chemist", "pharmacist", "prescription"],
          amenity: ["pharmacy"], shop: ["chemist"]),
        c("restaurant", "Restaurant", ["restaurant", "food", "something to eat", "place to eat", "somewhere to eat", "eat", "lunch", "dinner",
                                       "breakfast", "meal", "diner"], amenity: ["restaurant", "fast_food", "food_court"]),
        c("fast_food", "Fast food", ["fast food", "drive thru", "drive through", "burger", "burgers"], amenity: ["fast_food"]),
        c("pizza", "Pizza", ["pizza", "pizzeria"], cuisine: ["pizza"]),
        c("bakery", "Bakery", ["bakery", "donut", "donuts", "doughnut", "doughnuts"], shop: ["bakery"], cuisine: ["donut"]),
        c("ice_cream", "Ice cream", ["ice cream", "gelato", "frozen yogurt"], amenity: ["ice_cream"], shop: ["ice_cream"]),
        c("grocery", "Grocery store", ["grocery", "groceries", "grocery store", "supermarket", "food store"],
          shop: ["supermarket", "grocery", "greengrocer"]),
        c("convenience", "Convenience store", ["convenience store", "convenience", "corner store", "snacks", "snack", "c store"],
          shop: ["convenience"]),
        c("restroom", "Restroom", ["restroom", "restrooms", "bathroom", "bathrooms", "toilet", "toilets", "washroom", "rest room",
                                   "public restroom"], amenity: ["toilets"]),
        c("bank", "Bank", ["bank"], amenity: ["bank"]),
        c("hospital", "Hospital", ["hospital", "emergency room", "er"], amenity: ["hospital"]),
        c("car_wash", "Car wash", ["car wash"], amenity: ["car_wash"]),
        c("atm", "ATM", ["atm", "atms", "cash machine", "cash machines", "cash point", "cashpoint"], amenity: ["atm"]),
        c("parking", "Parking", ["parking", "parking lot", "parking garage", "parking deck", "car park", "place to park", "somewhere to park"],
          amenity: ["parking"]),
        c("hotel", "Hotel", ["hotel", "hotels", "motel", "motels", "lodging", "guest house", "place to stay", "somewhere to stay"],
          tourism: ["hotel", "motel", "guest_house"]),
    ]

    /// Words dropped from the start / end of a phrase before matching.
    private static let leadingFiller: [[String]] = [["stop", "for"], ["stop", "at"], ["stop", "to", "get"], ["find", "me"], ["find"], ["get"],
                                                    ["nearest"], ["closest"], ["nearby"], ["a"], ["an"], ["the"], ["some"], ["any"]]
    private static let trailingFiller: [[String]] = [["near", "me"], ["nearby"], ["near", "here"], ["around", "here"], ["close", "by"],
                                                     ["on", "the", "way"], ["along", "the", "way"]]

    private static let byPhrase: [String: StopCategory] = {
        var m: [String: StopCategory] = [:]
        for cat in all { for p in cat.phrases { m[normalise(p).joined(separator: " ")] = cat } }
        return m
    }()

    public static func category(id: String) -> StopCategory? { all.first { $0.id == id } }

    /// The category the whole text names, or nil. "gas station", "nearest coffee", "stop for coffee near me" resolve;
    /// "durham station" and "starbucks" do not.
    public static func resolve(_ text: String) -> StopCategory? {
        var t = normalise(text)
        var changed = true
        while changed && t.count > 1 {
            changed = false
            for f in leadingFiller where t.count > f.count && Array(t.prefix(f.count)) == f { t.removeFirst(f.count); changed = true; break }
            for f in trailingFiller where t.count > f.count && Array(t.suffix(f.count)) == f { t.removeLast(f.count); changed = true; break }
        }
        return byPhrase[t.joined(separator: " ")]
    }

    /// Lowercase ASCII words of `text` (what `resolve` matches on).
    public static func normaliseWords(_ text: String) -> [String] { normalise(text) }

    static func normalise(_ text: String) -> [String] {
        text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }
}
