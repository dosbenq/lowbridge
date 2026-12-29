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
    /// Search-only food categories (LB-079): a food place whose name has one of these words is in the category too, so an
    /// untagged "M Sushi" or "Thai Cafe" is found. Matched in the index (`place_fts`), not by `matches(...)`.
    public var nameWords: [String] = []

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
                                       "meal", "diner"], amenity: ["restaurant", "fast_food", "food_court"]),
        c("fast_food", "Fast food", ["fast food", "drive thru", "drive through"], amenity: ["fast_food"]),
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

    /// Kinds of food a typed search names ("thai food", "burgers", "sushi"), LB-079. Search-only: not in `all`, so they are not
    /// ids of the trip planner's closed category list (trip_request.md), but `resolve` and `category(id:)` know them, so typed
    /// search and "thai on my route" use them. A place is in one when it is a food place (`cuisineAmenities`) with one of
    /// the cuisines, or whose name has one of the name words.
    public static let food: [StopCategory] = [
        f("thai", "Thai", ["thai"], cuisine: ["thai"]),
        f("chinese", "Chinese", ["chinese", "dim sum"], cuisine: ["chinese", "dim_sum", "cantonese", "szechuan", "sichuan"]),
        f("mexican", "Mexican", ["mexican", "taco", "tex mex", "burrito", "taqueria"],
          cuisine: ["mexican", "tex-mex", "tacos", "taco", "burrito"], name: ["mexican", "taco", "tacos", "taqueria"]),
        f("japanese", "Japanese", ["japanese", "hibachi"], cuisine: ["japanese", "sushi", "ramen", "hibachi"], name: ["japanese", "hibachi"]),
        f("sushi", "Sushi", ["sushi"], cuisine: ["sushi"]),
        f("ramen", "Ramen", ["ramen", "noodle", "noodle bar"], cuisine: ["ramen", "noodle"], name: ["ramen", "noodle", "noodles"]),
        f("indian", "Indian", ["indian", "curry"], cuisine: ["indian", "nepalese", "pakistani"], name: ["indian", "tandoori"]),
        f("italian", "Italian", ["italian", "pasta"], cuisine: ["italian", "pasta", "italian_pizza"], name: ["italian", "trattoria", "pasta"]),
        f("bbq", "Barbecue", ["bbq", "barbecue", "barbeque", "bar b q"], cuisine: ["barbecue", "bbq"],
          name: ["bbq", "barbecue", "barbeque", "smokehouse"]),
        f("burger", "Burgers", ["burger", "hamburger", "cheeseburger"], cuisine: ["burger"], name: ["burger", "burgers"]),
        f("sandwich", "Sandwiches", ["sandwich", "sub", "deli"], cuisine: ["sandwich", "deli", "sub"],
          name: ["sandwich", "sandwiches", "subs", "deli"]),
        f("chicken", "Chicken", ["chicken", "fried chicken", "wing", "chicken wing"], cuisine: ["chicken", "fried_chicken", "wings"],
          name: ["chicken", "wings"]),
        f("seafood", "Seafood", ["seafood", "fish", "fish and chip", "oyster"], cuisine: ["seafood", "fish", "fish_and_chips"],
          name: ["seafood", "fish", "oyster"]),
        f("breakfast", "Breakfast", ["breakfast", "brunch", "pancake", "waffle"], cuisine: ["breakfast", "brunch", "pancake", "waffle"],
          name: ["breakfast", "brunch", "pancake", "pancakes", "waffle", "waffles"]),
        f("bagel", "Bagels", ["bagel"], cuisine: ["bagel"]),
        f("steak", "Steakhouse", ["steak", "steakhouse", "steak house"], cuisine: ["steak_house", "steak"], name: ["steak", "steakhouse"]),
        f("vietnamese", "Vietnamese", ["vietnamese", "pho"], cuisine: ["vietnamese"], name: ["vietnamese", "pho"]),
        f("korean", "Korean", ["korean"], cuisine: ["korean"]),
        f("mediterranean", "Mediterranean", ["mediterranean", "greek", "middle eastern", "falafel", "gyro"],
          cuisine: ["mediterranean", "greek", "lebanese", "middle_eastern", "turkish", "kebab", "falafel"],
          name: ["mediterranean", "greek", "gyro", "gyros", "falafel"]),
        f("bubble_tea", "Bubble tea", ["bubble tea", "boba"], cuisine: ["bubble_tea"], name: ["boba"]),
        f("hot_dog", "Hot dogs", ["hot dog", "hotdog"], cuisine: ["hot_dog"], name: ["hot dog", "hot dogs", "hotdog", "hotdogs"]),
        f("smoothie", "Smoothies", ["smoothie", "juice", "juice bar"], cuisine: ["juice", "smoothie"], name: ["smoothie", "smoothies", "juice"]),
    ]

    /// Search-only travel categories (PL-6): rest areas and attractions for corridor stops, and malls. Not in `all` (the trip planner's closed
    /// voice list, trip_request.md), but `resolve` and `category(id:)` know them, like `food`. They match OSM `tourism` / `amenity`
    /// tags and Overture places mapped to them; parks (`leisure`) are not in the index tags, so there is no park category.
    public static let travel: [StopCategory] = [
        StopCategory(id: "rest_area", label: "Rest area", phrases: ["rest area", "rest stop", "picnic area", "picnic"], amenities: ["toilets"],
                     shops: [], cuisines: [], tourisms: ["picnic_site"]),
        StopCategory(id: "attraction", label: "Attraction", phrases: ["attraction", "tourist attraction", "sightseeing", "museum", "viewpoint", "scenic view", "zoo", "theme park"],
                     amenities: [], shops: [], cuisines: [],
                     tourisms: ["attraction", "museum", "viewpoint", "zoo", "theme_park", "aquarium", "gallery"]),
        StopCategory(id: "mall", label: "Mall", phrases: ["mall", "shopping mall", "shopping center", "shopping centre"],
                     amenities: [], shops: ["mall"], cuisines: [], tourisms: []),
    ]

    /// A food category; the name words default to its id-like phrase words (a single-word phrase is a name word).
    private static func f(_ id: String, _ label: String, _ phrases: [String], cuisine: [String], name: [String]? = nil) -> StopCategory {
        var cat = StopCategory(id: id, label: label, phrases: phrases, amenities: [], shops: [], cuisines: cuisine, tourisms: [])
        cat.nameWords = name ?? phrases.filter { !$0.contains(" ") }
        return cat
    }

    /// Words dropped from the start / end of a phrase before matching.
    private static let leadingFiller: [[String]] = [["stop", "for"], ["stop", "at"], ["stop", "to", "get"], ["find", "me"], ["find"], ["get"],
                                                    ["nearest"], ["closest"], ["nearby"], ["a"], ["an"], ["the"], ["some"], ["any"],
                                                    ["good"], ["best"], ["cheap"]]
    private static let trailingFiller: [[String]] = [["near", "me"], ["nearby"], ["near", "here"], ["around", "here"], ["close", "by"],
                                                     ["on", "the", "way"], ["along", "the", "way"]]

    /// Generic words after a kind of food: "thai food", "mexican restaurant", "pizza place", "burger joint" (LB-079).
    private static let foodSuffixes: Set<String> = ["food", "restaurant", "restaurants", "place", "places", "joint", "joints", "spot", "spots"]

    private static let byPhrase: [String: StopCategory] = {
        var m: [String: StopCategory] = [:]
        for cat in all + food + travel { for p in cat.phrases { m[normalise(p).joined(separator: " ")] = cat } }
        return m
    }()

    public static func category(id: String) -> StopCategory? { all.first { $0.id == id } ?? food.first { $0.id == id } ?? travel.first { $0.id == id } }

    /// The category the whole text names, or nil. "gas station", "nearest coffee", "stop for coffee near me" resolve;
    /// "durham station" and "starbucks" do not. A plural ("burgers", "restaurants", "sandwiches") and a generic word after a
    /// kind of food ("thai food", "mexican restaurant") resolve like the phrase itself (LB-079).
    public static func resolve(_ text: String) -> StopCategory? {
        let t = core(text)
        func lookup(_ w: [String]) -> StopCategory? {
            guard let last = w.last else { return nil }
            if let c = byPhrase[w.joined(separator: " ")] { return c }
            // plural: burgers, tacos, sandwiches, restaurants
            for cut in ["es", "s"] where last.count > cut.count + 2 && last.hasSuffix(cut) {
                if let c = byPhrase[(w.dropLast() + [String(last.dropLast(cut.count))]).joined(separator: " ")] { return c }
            }
            return nil
        }
        if let c = lookup(t) { return c }
        if t.count > 1, foodSuffixes.contains(t.last!), let c = lookup(Array(t.dropLast())), food.contains(where: { $0.id == c.id }) || c.id == "pizza" {
            return c
        }
        return nil
    }

    /// "airport", "nearest airport", "airports near me". Airports are not a category: the search data has no tag to find them by,
    /// so `PlaceFinder` lists them from the bundled places (`Landmarks.airports`).
    static func asksForAirports(_ text: String) -> Bool { let t = core(text); return t == ["airport"] || t == ["airports"] }

    /// The words of `text` without the filler around them ("nearest", "near me").
    private static func core(_ text: String) -> [String] {
        var t = normalise(text)
        var changed = true
        while changed && t.count > 1 {
            changed = false
            for f in leadingFiller where t.count > f.count && Array(t.prefix(f.count)) == f { t.removeFirst(f.count); changed = true; break }
            for f in trailingFiller where t.count > f.count && Array(t.suffix(f.count)) == f { t.removeLast(f.count); changed = true; break }
        }
        return t
    }

    /// Lowercase ASCII words of `text` (what `resolve` matches on).
    public static func normaliseWords(_ text: String) -> [String] { normalise(text) }

    static func normalise(_ text: String) -> [String] {
        text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }
}
