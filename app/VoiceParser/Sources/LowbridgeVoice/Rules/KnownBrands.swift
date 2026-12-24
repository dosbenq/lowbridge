import Foundation

// LB-088: chain names, so a stop or destination the model calls a specific place ("a Food Lion", "the Costco in Durham")
// is typed brand (trip_request.md: a chain is a brand). The list is every OSM `brand` with 20 or more POIs in the
// north-carolina search index (poi_tag, search.md v1.1; OSM data of 2026-12-13), less three non-stop tags; in the app
// it would come from the region's index. Words after "in", "on", "at", "near" (a location qualifier) are ignored.

public enum KnownBrands {
    public static let names: [String] = [
        "7-Eleven", "76", "ABC", "ALDI", "AT&T", "Aaron's", "Ace Hardware", "Advance Auto Parts", "Aldi", "Allstate",
        "American Automobile Association", "Anytime Fitness", "Applebee's Neighborhood Grill & Bar", "Arby's",
        "AutoZone", "BB&T", "BP", "BP Shop", "Bank of America", "Barnes & Noble", "Bath & Body Works", "Belk",
        "Best Buy", "Best Western", "Big Lots", "Biscuitville", "Bojangles'", "Boost Mobile", "Buffalo Wild Wings",
        "Burger King", "Burlington", "CVS Pharmacy", "Caliber Collision", "Carquest", "Cato", "ChargePoint", "Chase",
        "Chevrolet", "Chick-fil-A", "Chili's", "Chipotle", "Circle K", "Citgo", "Coinstar", "Cold Stone Creamery",
        "Comfort Inn", "Comfort Suites", "Cook Out", "Costco", "Country Inn & Suites", "Courtyard", "Cracker Barrel",
        "Cricket Wireless", "Culver's", "DQ Grill & Chill", "Dairy Queen", "Days Inn", "Denny's",
        "Dick's Sporting Goods", "Discount Tire", "Dollar General", "Dollar Tree", "Domino's", "Dunkin'",
        "Econo Lodge", "Edward Jones", "Enterprise", "Extended Stay America", "Extra Space Storage", "Exxon",
        "Fairfield Inn", "Family Dollar", "FedEx", "FedEx Office", "Fidelity Bank", "Fifth Third Bank",
        "Firehouse Subs", "Firestone", "First Bank", "First Citizens Bank", "First National Bank", "Five Below",
        "Five Guys", "Food Lion", "Ford", "GNC", "GameStop", "Golden Corral", "Goodwill", "Great Clips", "H&R Block",
        "Habitat for Humanity ReStore", "Hallmark", "Hampton", "Hampton Inn & Suites", "Harbor Freight Tools",
        "Hardee's", "Harris Teeter", "Hibbett Sports", "Hilton Garden Inn", "Hobby Lobby", "Holiday Inn Express",
        "Holiday Inn Express & Suites", "Home2 Suites", "HomeGoods", "Honda", "IGA", "IHOP", "Ingles",
        "Ingles Gas Express", "Jackson Hewitt", "Jersey Mike's Subs", "Jiffy Lube", "Jimmy John's", "KFC",
        "Kangaroo Express", "Kay Jewelers", "Kohl's", "Krispy Kreme", "Liberty Tax", "Lidl", "Little Caesars",
        "LongHorn Steakhouse", "Love's", "Lowe's", "Lowes Foods", "Marathon", "Marco's Pizza", "Marshalls",
        "Massage Envy", "Mattress Firm", "Mattress Warehouse", "McAlister's Deli", "McDonald's", "Meineke",
        "Metro by T-Mobile", "Michaels", "Mobil", "Moe's Southwest Grill", "Motel 6", "Murphy Express", "Murphy USA",
        "NAPA Auto Parts", "Nationwide", "Nothing Bundt Cakes", "O'Reilly Auto Parts", "Office Depot", "Old Navy",
        "Olive Garden", "Ollie's Bargain Outlet", "Outback Steakhouse", "PNC Bank", "Panera Bread", "Papa John's",
        "PetSmart", "Petco", "Piggly Wiggly", "Pizza Hut", "Planet Fitness", "Popeyes", "Public Storage", "Publix",
        "Quality Inn", "Quality Inn & Suites", "QuikTrip", "Rack Room Shoes", "Redbox", "Rent-A-Center",
        "Residence Inn", "Rite Aid", "Rodeway Inn", "Roses", "Ross", "Ruby Tuesday", "Sally Beauty", "Sam's Club",
        "Sheetz", "Shell", "Sherwin-Williams", "Shoe Show", "Sleep Inn", "Smoothie King", "Sonic", "Southern Bank",
        "Speedway", "Sport Clips", "SpringHill Suites", "Staples", "Starbucks", "State Employees Credit Union",
        "State Farm", "Subway", "SunTrust", "Sunoco", "Super 8", "Supercuts", "T-Mobile", "TJ Maxx", "Taco Bell",
        "Target", "Tesla Supercharger", "The Fresh Market", "The Home Depot", "The UPS Store", "Toyota",
        "Tractor Supply Company", "Tropical Smoothie Cafe", "Truist", "U-Haul", "U.S. Cellular", "UPS", "Ulta Beauty",
        "United States Post Office", "Valero", "Valvoline", "Verizon", "Waffle House", "Walgreens", "Walmart",
        "Wells Fargo", "Wendy's", "Wingstop", "YMCA", "Zaxby's", "sweetFrog",
    ]
    /// National and large regional chains the North Carolina index does not have: trips are planned anywhere in the US.
    public static let elsewhere: [String] = [
        "Buc-ee's", "Casey's", "Del Taco", "Dutch Bros", "H-E-B", "In-N-Out", "In-N-Out Burger", "Jack in the Box", "Kroger",
        "Kwik Trip", "Meijer", "Panda Express", "Safeway", "Shake Shack", "Tim Hortons", "Trader Joe's", "Wawa", "Wegmans",
        "Whataburger", "White Castle", "Whole Foods", "Whole Foods Market",
    ]
    static let generic: Set<String> = ["pharmacy", "bread", "subs", "grill", "restaurant", "cafe", "deli", "store", "stores"]

    static let keys: Set<String> = {
        var k = Set<String>()
        for n in names + elsewhere {
            var w = StopRules.norm(n)
            if w.first == "the" { w.removeFirst() }
            k.insert(w.joined(separator: " "))
            if w.count > 1, let l = w.last, generic.contains(l) { k.insert(w.dropLast().joined(separator: " ")) }
        }
        return k
    }()

    /// True if `words` (without a leading article or a trailing location qualifier) name a known chain.
    public static func isBrand(_ words: String) -> Bool {
        var w = StopRules.norm(words)
        while let f = w.first, ["a", "an", "the", "my", "nearest", "closest"].contains(f) { w.removeFirst() }
        if let i = w.firstIndex(where: { ["in", "on", "at", "near", "off", "by"].contains($0) }), i > 0 { w = Array(w[..<i]) }
        return !w.isEmpty && keys.contains(w.joined(separator: " "))
    }
}
