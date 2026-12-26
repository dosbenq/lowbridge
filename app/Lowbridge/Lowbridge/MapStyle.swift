import Foundation

/// A small driving style for the Protomaps v4 basemap schema, written to Caches as JSON.
/// Every URL in it is a local file: tiles from Documents, glyphs and sprites from the app bundle.
enum MapStyle {
    static var tilesURL: URL { DataFiles.url(.tiles) }

    struct Palette {
        var water, land, park, wood, building, minor, minorCase, major, majorCase,
            highway, highwayCase, rail, boundary, label, halo, roadLabel, waterLabel: String
        /// Picks the Light or Dark value of the Theme tokens the map draws itself with (POI tints).
        var dark = false
    }

    static let day = Palette(
        water: "#a5d0ee", land: "#ebe9e4", park: "#cde6bd", wood: "#c4dfb4", building: "#dfdcd4",
        minor: "#ffffff", minorCase: "#c9c4b9", major: "#fff2bd", majorCase: "#d6b758",
        highway: "#ffd067", highwayCase: "#cf932f", rail: "#bab5ad", boundary: "#8e7fa6",
        label: "#202124", halo: "#ffffff", roadLabel: "#4c4a46", waterLabel: "#2a6a94")

    static let night = Palette(
        water: "#16344d", land: "#1a1e26", park: "#192a22", wood: "#17261e", building: "#242933",
        minor: "#464e5e", minorCase: "#12151a", major: "#6a7388", majorCase: "#12151a",
        highway: "#96712f", highwayCase: "#2a1e0a", rail: "#3a3f48", boundary: "#8279a0",
        label: "#eef0f4", halo: "#0d0f13", roadLabel: "#dfe3ea", waterLabel: "#7fb0d0", dark: true)

    static func json(_ p: Palette) -> [String: Any] {
        // Build file URLs by hand: URL.absoluteString would percent-encode the {fontstack}/{range} tokens.
        let assets = "file://" + Bundle.main.bundlePath + "/MapAssets"
        var sources: [String: Any]
        if TileSource.enabled {  // WW-2: ordinary z/x/y tiles from the tile reader (saved area, then cache, then network)
            sources = ["pm": ["type": "vector", "tiles": [TileSource.shared.tileTemplate], "minzoom": 0, "maxzoom": TileSource.styleMaxZoom, "attribution": Credits.html]]
        } else {  // WW-0 debug: `-streamtiles YES` reads one NC file through MapLibre itself
            let tiles = TileStream.source ?? "pmtiles://file://" + TileAlias.url(for: tilesURL).path
            sources = ["pm": ["type": "vector", "url": tiles, "maxzoom": 14, "attribution": Credits.html]]
        }
        // World skeleton (WW-3): the whole planet at z0 to z6, bundled in the app (`MapAssets/world-z6.pmtiles`), drawn under
        // every regional or streamed tile. It also replaces LB-078's underlay (the regional file read to z5): that file ends at
        // its bounding box, so a zoomed-out view past about z8.5 showed bare background (the water colour) beyond it. The
        // skeleton reaches everywhere, so zooming out from street level never shows an empty map. Past z6 it is stretched.
        sources["world"] = ["type": "vector", "url": World.skeletonSource, "maxzoom": World.skeletonMaxZoom, "attribution": Credits.html]
        return [
            "version": 8,
            "glyphs": assets + "/glyphs/{fontstack}/{range}.pbf",
            // One sprite for both schemes: in the simulator, a live light/dark swap kept the old sprite
            // images (same names), so shields came out wrong after a switch.
            "sprite": assets + "/sprites/light",
            // The tiles stop at z14 (get_nc_tiles.sh default). Without maxzoom, MapLibre asks for z15+ tiles
            // that are not in the file and leaves gaps; with it, MapLibre stretches the z14 tiles past z14.
            "sources": sources,
            "layers": layers(p),
        ]
    }

    // MARK: layers

    private static let name: Any = ["coalesce", ["get", "name:en"], ["get", "name"]]
    private static func kind(_ k: String...) -> Any { kinds(k) }
    private static func kinds(_ k: [String]) -> Any { ["in", ["get", "kind"], ["literal", k]] }
    private static func zoom(_ stops: [Double]) -> Any { ["interpolate", ["exponential", 1.6], ["zoom"]] + stops.map { $0 as Any } }

    private static func layer(_ id: String, _ type: String, _ src: String?, filter: Any? = nil, minzoom: Double? = nil,
                              maxzoom: Double? = nil, layout: [String: Any] = [:], paint: [String: Any]) -> [String: Any] {
        var l: [String: Any] = ["id": id, "type": type, "paint": paint, "layout": layout]
        if let src { l["source"] = "pm"; l["source-layer"] = src }
        if let filter { l["filter"] = filter }
        if let minzoom { l["minzoom"] = minzoom }
        if let maxzoom { l["maxzoom"] = maxzoom }
        return l
    }

    /// One road class: its [zoom, width] pairs on the free map and while driving (`driving`), and how its casing is drawn.
    /// Driving widths stay under the real width of the road at the lane stage's zooms (19 to 21), so they never stick out
    /// from under the lanes.
    private struct RoadClass {
        let id: String, kind: String
        let map: [Double], drive: [Double]
        let edge: Double, minzoom: Double
    }
    private static let roadClasses = [  // lowest first
        RoadClass(id: "minor", kind: "minor_road", map: [11, 0.4, 14, 2.2, 16, 7, 18, 20],
                  drive: [11, 0.4, 14, 2.8, 16, 11, 17, 19, 18, 30, 21, 80], edge: 1.6, minzoom: 11),
        RoadClass(id: "major", kind: "major_road", map: [6, 0.4, 10, 1.4, 14, 4.6, 16, 11, 18, 27],
                  drive: [6, 0.4, 10, 1.4, 14, 5.5, 16, 16, 17, 27, 18, 40, 21, 100], edge: 2, minzoom: 6),
        RoadClass(id: "highway", kind: "highway", map: [4, 0.6, 8, 1.6, 12, 3.2, 15, 9, 18, 30],
                  drive: [4, 0.6, 8, 1.6, 12, 3.4, 15, 11, 17, 28, 18, 42, 21, 110], edge: 2, minzoom: 4),
    ]

    /// A line width that follows the zoom: `add` points are added to every width (casings), and a `service` road
    /// (driveways, parking aisles) is drawn at little over half, so streets stand out from them.
    private static func width(_ w: [Double], minzoom: Double, add: Double, service: Bool) -> Any {
        var stops: [Any] = []
        for i in stride(from: 0, to: w.count, by: 2) {
            let extra = add * min(1, max(0, w[i] - minzoom) / 2)  // no casing at the class's first zoom
            let full = w[i + 1] + extra
            stops.append(w[i])
            stops.append(service ? ["match", ["get", "kind_detail"], "service", w[i + 1] * 0.55 + extra, full] as [Any] : full)
        }
        return ["interpolate", ["exponential", 1.6], ["zoom"]] + stops
    }

    /// Casing and fill for one road class.
    private static func road(_ id: String, _ filter: Any, _ c: RoadClass, fill: Any, casing: Any, edge: Double) -> [[String: Any]] {
        let round: [String: Any] = ["line-cap": "round", "line-join": "round"]
        let service = c.id == "minor"
        return [
            layer(id + "_case", "line", "roads", filter: filter, minzoom: c.minzoom, layout: round,
                  paint: ["line-color": casing, "line-width": width(c.map, minzoom: c.minzoom, add: edge, service: service)]),
            layer(id, "line", "roads", filter: filter, minzoom: c.minzoom, layout: round,
                  paint: ["line-color": fill, "line-width": width(c.map, minzoom: c.minzoom, add: 0, service: service)]),
        ]
    }

    /// Only the main roads get the major colour: tertiary streets, which fill a downtown, are drawn like any street.
    private static func colors(_ c: RoadClass, _ p: Palette) -> (fill: Any, casing: Any) {
        switch c.id {
        case "highway": (p.highway, p.highwayCase)
        case "major": (["match", ["get", "kind_detail"], ["tertiary", "tertiary_link"], p.minor, p.major] as [Any],
                       ["match", ["get", "kind_detail"], ["tertiary", "tertiary_link"], p.minorCase, p.majorCase] as [Any])
        default: (p.minor, p.minorCase)
        }
    }

    /// What changes while the app guides a drive (MapView applies it and puts the free map back afterwards), by layer id:
    /// `line-width`, `text-size`, or `visibility`. Roads are as wide as they are on the ground, street names are bigger,
    /// and the small places that a driver does not look for are left out.
    static var driving: [String: [String: Any]] {
        var out: [String: [String: Any]] = [:]
        for c in roadClasses {
            let service = c.id == "minor"
            for (prefix, edge) in [("", c.edge), ("bridge_", 3.5)] {
                out[prefix + c.id] = ["line-width": width(c.drive, minzoom: c.minzoom, add: 0, service: service)]
                out[prefix + c.id + "_case"] = ["line-width": width(c.drive, minzoom: c.minzoom, add: edge, service: service)]
            }
            out["tunnel_" + c.id] = ["line-width": width(c.drive, minzoom: 0, add: 2, service: service)]
        }
        out["road_label_minor"] = ["text-size": 15]
        out["road_label_major"] = ["text-size": 16]
        for id in ["pois_z17", "pois_z16", "places_subplace"] { out[id] = ["visibility": "none"] }
        out["crosswalks"] = ["visibility": "visible"]
        return out
    }

    /// Street names follow their road but stay upright to the eye on the tilted map, and repeat less often.
    private static let roadText: [String: Any] = ["symbol-placement": "line", "text-max-angle": 30, "text-rotation-alignment": "map",
                                                  "text-pitch-alignment": "viewport", "text-padding": 6, "symbol-spacing": 340]

    private static func label(_ id: String, _ src: String, filter: Any, minzoom: Double, maxzoom: Double? = nil,
                              font: String = "NotoSansRegular", size: Any, color: String, halo: String,
                              haloWidth: Double = 1.5, extra: [String: Any] = [:]) -> [String: Any] {
        let layout: [String: Any] = ["text-field": name, "text-font": [font], "text-size": size]
            .merging(extra) { $1 }
        return layer(id, "symbol", src, filter: filter, minzoom: minzoom, maxzoom: maxzoom, layout: layout,
                     paint: ["text-color": color, "text-halo-color": halo, "text-halo-width": haloWidth])
    }

    /// The skeleton's layers in three groups, because the regional or streamed tiles (source `pm`) also carry z0 to z5 tiles
    /// (a z1 tile of the file is a whole hemisphere) whose opaque land and water fills would hide anything drawn below them:
    /// `fills` go first, under everything (ids `earth_low` and `water_low` are what the pinch benchmark probes for "an underlay
    /// is showing"); `lines` (borders, highways) go above `pm`'s fills and below its roads; `labels` go last. Where a
    /// regional tile also exists, lines are drawn twice in the same colours and labels collide, so neither doubles visibly.
    private static func worldLayers(_ p: Palette) -> (fills: [[String: Any]], lines: [[String: Any]], labels: [[String: Any]]) {
        func w(_ id: String, _ type: String, _ src: String, filter: Any? = nil, minzoom: Double? = nil, maxzoom: Double? = nil,
               layout: [String: Any] = [:], paint: [String: Any]) -> [String: Any] {
            var l: [String: Any] = ["id": id, "type": type, "source": "world", "source-layer": src, "paint": paint, "layout": layout]
            if let filter { l["filter"] = filter }
            if let minzoom { l["minzoom"] = minzoom }
            if let maxzoom { l["maxzoom"] = maxzoom }
            return l
        }
        let round: [String: Any] = ["line-cap": "round", "line-join": "round"]
        func text(_ id: String, _ k: String, minzoom: Double, maxzoom: Double, size: Any, font: String = "NotoSansRegular",
                  extra: [String: Any] = [:], color: String) -> [String: Any] {
            w(id, "symbol", "places", filter: kind(k), minzoom: minzoom, maxzoom: maxzoom,
              layout: ["text-field": name, "text-font": [font], "text-size": size, "text-max-width": 7].merging(extra) { $1 },
              paint: ["text-color": color, "text-halo-color": p.halo, "text-halo-width": 1.5])
        }
        let fills = [
            w("earth_low", "fill", "earth", paint: ["fill-color": p.land]),
            w("water_low", "fill", "water", filter: ["==", ["geometry-type"], "Polygon"], paint: ["fill-color": p.water]),
            w("wood_low", "fill", "landcover", filter: kind("forest"), maxzoom: 9, paint: ["fill-color": p.wood]),
        ]
        let lines = [
            w("boundaries_low", "line", "boundaries", filter: kind("country"), maxzoom: 10,
              paint: ["line-color": p.boundary, "line-width": zoom([0, 0.5, 6, 1.1]), "line-dasharray": [3, 2]]),
            w("highway_low", "line", "roads", filter: kind("highway"), minzoom: 4, maxzoom: 10, layout: round,
              paint: ["line-color": p.highway, "line-width": zoom([4, 0.4, 8, 1.2, 10, 1.6])]),
            w("major_low", "line", "roads", filter: kind("major_road"), minzoom: 7, maxzoom: 10, layout: round,
              paint: ["line-color": p.major, "line-width": zoom([7, 0.3, 10, 0.9])]),
        ]
        let labels = [
            text("country_label_low", "country", minzoom: 1, maxzoom: 7, size: ["interpolate", ["linear"], ["zoom"], 1, 10, 6, 15],
                 font: "NotoSansMedium", extra: ["text-transform": "uppercase", "text-letter-spacing": 0.1], color: p.boundary),
            text("region_label_low", "region", minzoom: 3.5, maxzoom: 8, size: ["interpolate", ["linear"], ["zoom"], 4, 10, 8, 13],
                 extra: ["text-transform": "uppercase", "text-letter-spacing": 0.12], color: p.boundary),
            text("locality_label_low", "locality", minzoom: 3, maxzoom: 9,
                 size: ["interpolate", ["linear"], ["zoom"], 4, ["step", ["get", "population_rank"], 10, 9, 11, 11, 12], 8, 13],
                 extra: ["symbol-sort-key": ["-", 20, ["coalesce", ["get", "population_rank"], 0]]], color: p.label),
        ]
        return (fills, lines, labels)
    }

    // MARK: NAV-11 areas, crossings, points of interest

    /// US-20: airports, hospitals, campuses and shopping areas as filled areas, and runways and taxiways. Fills are quiet tints of
    /// the palette's own land colour so roads and labels still carry the weight.
    private static func areaLayers(_ p: Palette) -> [[String: Any]] {
        let d = p.dark
        let tint = { (day: String, night: String) in d ? night : day }
        let aero = tint("#e3e0ea", "#242732"), hosp = tint("#f1dfe0", "#2c2328"), campus = tint("#e9e4d3", "#26261f")
        let shop = tint("#ece2d6", "#22252c"), school = tint("#ebe6d6", "#25251f")
        return [
            layer("landuse_shop", "fill", "landuse", filter: kind("retail"), minzoom: 12,
                  paint: ["fill-color": shop, "fill-opacity": ["interpolate", ["linear"], ["zoom"], 12, 0, 14, 1]]),
            layer("landuse_campus", "fill", "landuse", filter: kind("university", "college"), minzoom: 10,
                  paint: ["fill-color": campus]),
            layer("landuse_school", "fill", "landuse", filter: kind("school", "kindergarten"), minzoom: 13, paint: ["fill-color": school]),
            layer("landuse_hospital", "fill", "landuse", filter: kind("hospital"), minzoom: 10, paint: ["fill-color": hosp]),
            layer("landuse_aerodrome", "fill", "landuse", filter: kind("aerodrome"), minzoom: 8, paint: ["fill-color": aero]),
            layer("runway", "line", "roads", filter: ["==", ["get", "kind_detail"], "runway"], minzoom: 9,
                  layout: ["line-cap": "butt"], paint: ["line-color": tint("#cfc9d8", "#343846"), "line-width": zoom([9, 1, 13, 5, 16, 22, 18, 48])]),
            layer("taxiway", "line", "roads", filter: ["==", ["get", "kind_detail"], "taxiway"], minzoom: 12,
                  paint: ["line-color": tint("#d9d4e0", "#2e323e"), "line-width": zoom([12, 0.5, 16, 6, 18, 14])]),
        ]
    }

    /// US-20: bridges are redrawn on top of the other roads with a heavier casing, tunnels are veiled with a dashed land-coloured
    /// overlay so a road that runs underground reads as hidden. Class widths repeat `layers`'s `road` calls.
    private static func crossingLayers(_ p: Palette) -> [[String: Any]] {
        var out: [[String: Any]] = []
        for c in roadClasses {
            let bridge: Any = ["all", kind(c.kind), ["==", ["get", "is_bridge"], true]]
            out += road("bridge_" + c.id, bridge, c, fill: colors(c, p).fill, casing: colors(c, p).casing, edge: 3.5)
        }
        for c in roadClasses {
            out.append(layer("tunnel_" + c.id, "line", "roads", filter: ["all", kind(c.kind), ["==", ["get", "is_tunnel"], true]],
                             minzoom: c.minzoom, layout: ["line-cap": "butt"],
                             paint: ["line-color": p.land, "line-opacity": 0.6, "line-dasharray": [1.4, 1.4],
                                     "line-width": width(c.map, minzoom: 0, add: 2, service: c.id == "minor")]))
        }
        return out
    }

    /// Mapped pedestrian crossings (`footway=crossing` ways) as bars about 3 m wide, shown only while a drive is guided (`driving`).
    /// The tiles do not say whether a crossing is painted.
    private static func crosswalkLayer(_ p: Palette) -> [String: Any] {
        layer("crosswalks", "line", "roads", filter: ["==", ["get", "kind_detail"], "crossing"], minzoom: 16.5, layout: ["visibility": "none"],
              paint: ["line-color": Theme.crosswalk.hex(dark: p.dark), "line-width": ["interpolate", ["exponential", 2], ["zoom"], 16, 3.1, 19, 24.8],
                      "line-dasharray": [0.17, 0.23]])
    }

    /// One-way arrows from z16.5 (the tiles carry `oneway`: "yes", or "-1" when the way is drawn against its direction).
    private static func onewayLayer(_ p: Palette) -> [String: Any] {
        layer("oneway", "symbol", "roads",
              filter: ["all", kind("minor_road", "major_road"), ["in", ["get", "oneway"], ["literal", ["yes", "-1"]]]],
              minzoom: 16.5,
              layout: ["icon-image": "oneway", "symbol-placement": "line", "symbol-spacing": 140, "icon-size": 0.7,
                       "icon-rotate": ["case", ["==", ["get", "oneway"], "-1"], 180, 0], "icon-padding": 6,
                       "icon-rotation-alignment": "map", "icon-keep-upright": false],
              paint: ["icon-color": p.dark ? "#9aa6b8" : "#7c8798", "icon-opacity": 0.9])
    }

    /// POI categories: the glyph, the Theme token that tints it, and the kinds it covers with the zoom each starts at (the tile's own
    /// layer filters by kind only: a zoom cannot be used in a filter, so the data's `min_zoom` only orders collisions).
    private struct Poi { let icon: String; let token: Theme.Token; let kinds: [(String, Double)] }
    private static let pois: [Poi] = [
        Poi(icon: "poi-plane", token: Theme.poiTransit, kinds: [("terminal", 14), ("aerodrome", 14)]),
        Poi(icon: "poi-hospital", token: Theme.poiHealth, kinds: [("hospital", 14), ("clinic", 16), ("pharmacy", 16), ("chemist", 16)]),
        Poi(icon: "poi-cap", token: Theme.poiLearn, kinds: [("university", 14), ("college", 14), ("school", 15)]),
        Poi(icon: "poi-bag", token: Theme.poiShop, kinds: [("mall", 14), ("department_store", 14), ("marketplace", 15), ("supermarket", 15), ("convenience", 16)]),
        Poi(icon: "poi-fuel", token: Theme.poiAuto, kinds: [("fuel", 15)]),
        Poi(icon: "poi-ev", token: Theme.poiAuto, kinds: [("charging_station", 15)]),
        Poi(icon: "poi-parking", token: Theme.poiAuto, kinds: [("parking", 16)]),
        Poi(icon: "poi-food", token: Theme.poiFood, kinds: [("restaurant", 16), ("fast_food", 16), ("food_court", 16), ("bar", 16), ("pub", 16), ("nightclub", 16)]),
        Poi(icon: "poi-cup", token: Theme.poiFood, kinds: [("cafe", 16), ("bakery", 16), ("ice_cream", 16)]),
        Poi(icon: "poi-bed", token: Theme.poiLodging, kinds: [("hotel", 15), ("motel", 15), ("hostel", 16), ("guest_house", 16)]),
        Poi(icon: "poi-tree", token: Theme.poiNature, kinds: [("park", 14), ("national_park", 14), ("nature_reserve", 14), ("garden", 15), ("dog_park", 16), ("camp_site", 15)]),
        Poi(icon: "poi-star", token: Theme.poiCulture, kinds: [("attraction", 14), ("zoo", 14), ("aquarium", 14), ("stadium", 14), ("viewpoint", 15)]),
        Poi(icon: "poi-museum", token: Theme.poiCulture, kinds: [("museum", 14), ("theatre", 15), ("gallery", 16), ("arts_centre", 16), ("library", 15)]),
        Poi(icon: "poi-train", token: Theme.poiTransit, kinds: [("station", 14), ("bus_station", 15), ("ferry_terminal", 14)]),
        Poi(icon: "poi-rest", token: Theme.poiNature, kinds: [("rest_area", 14), ("picnic_site", 16)]),
        Poi(icon: "poi-dot", token: Theme.poiCivic, kinds: [("post_office", 16), ("fire_station", 16), ("police", 16), ("courthouse", 15), ("townhall", 15)]),
    ]

    /// US-20: category icons and names from z14, one symbol layer per start zoom so that collision gives the bigger places the
    /// space first (higher layers are placed first). Icons survive when their label does not fit (`text-optional`).
    private static func poiLayers(_ p: Palette) -> [[String: Any]] {
        let dark = p.dark
        func match(_ value: (Poi) -> Any, _ kinds: [(Poi, String)], fallback: Any) -> Any {
            var m: [Any] = ["match", ["get", "kind"]]
            for (poi, k) in kinds { m += [k, value(poi)] }
            return m + [fallback]
        }
        var out: [[String: Any]] = []
        for start in [17.0, 16, 15, 14] {  // lowest layer first: the later (higher) layers win collisions
            let here = pois.flatMap { poi in poi.kinds.filter { $0.1 == start }.map { (poi, $0.0) } }
            if here.isEmpty { continue }
            let hex = { (poi: Poi) -> Any in poi.token.hex(dark: dark) }
            let icon: Any = match({ $0.icon }, here, fallback: "poi-dot")
            let color: Any = match(hex, here, fallback: Theme.poiCivic.hex(dark: dark))
            out.append(layer("pois_z\(Int(start))", "symbol", "pois", filter: ["all", kinds(here.map { $0.1 }), ["has", "name"]], minzoom: start,
                             layout: ["icon-image": icon, "icon-size": ["interpolate", ["linear"], ["zoom"], 14, 0.85, 18, 1.1],
                                      "icon-padding": 3, "text-field": name, "text-font": ["NotoSansRegular"],
                                      "text-size": ["interpolate", ["linear"], ["zoom"], 14, 10, 18, 12],
                                      "text-anchor": "top", "text-offset": [0, 0.7], "text-max-width": 7, "text-optional": true,
                                      "text-padding": 2, "symbol-sort-key": ["coalesce", ["get", "min_zoom"], 20]],
                             paint: ["icon-color": color, "icon-halo-color": p.halo, "icon-halo-width": 1.5,
                                     "text-color": color, "text-halo-color": p.halo, "text-halo-width": 1.4]))
        }
        return out
    }

    /// US-22: Interstate, US route and state route shields each have their own sprite (`US:I-`, `US:US-`, `US:state-` plus the
    /// character count, from `app/scripts/make_sprite.py`); everything else (county, local, unknown network) keeps the generic one.
    /// OSM networks look like `US:I`, `US:I:Alternate`, `US:US`, `US:US:Historic`, `US:NC`, `US:TX:Toll`; a state route is `US:` plus a state
    /// code, with or without a suffix. Sub-networks such as `US:NY:Parkway:NYC` count as state routes too.
    private static let stateCodes = ["AL", "AK", "AZ", "AR", "CA", "CO", "CT", "DE", "DC", "FL", "GA", "HI", "ID", "IL", "IN", "IA", "KS", "KY",
                                     "LA", "ME", "MD", "MA", "MI", "MN", "MS", "MO", "MT", "NE", "NV", "NH", "NJ", "NM", "NY", "NC", "ND", "OH",
                                     "OK", "OR", "PA", "RI", "SC", "SD", "TN", "TX", "UT", "VT", "VA", "WA", "WV", "WI", "WY"]
    private static let shieldImage: Any = {
        let net: Any = ["coalesce", ["get", "network"], ""]
        let n: Any = ["length", ["get", "shield_text"]]
        func sprite(_ k: String) -> Any { ["concat", k, n, "char"] }
        return ["case",
                ["any", ["==", net, "US:I"], ["==", ["slice", net, 0, 5], "US:I:"]], sprite("US:I-"),
                ["any", ["==", net, "US:US"], ["==", ["slice", net, 0, 6], "US:US:"]], sprite("US:US-"),
                ["in", ["slice", net, 3, 5], ["literal", stateCodes]], sprite("US:state-"),
                sprite("generic_shield-")] as Any
    }()

    static func layers(_ p: Palette) -> [[String: Any]] {
        let byRank: Any = ["step", ["get", "population_rank"], 11, 9, 13, 11, 15, 13, 18]

        var out: [[String: Any]] = [
            layer("water_bg", "background", nil, paint: ["background-color": p.water]),
        ]
        let world = worldLayers(p)
        out += world.fills
        out += [
            layer("earth", "fill", "earth", paint: ["fill-color": p.land]),
            layer("wood", "fill", "landcover", filter: kind("forest"), paint: ["fill-color": p.wood]),
            layer("park", "fill", "landuse",
                  filter: kind("park", "national_park", "nature_reserve", "protected_area", "forest", "wood",
                               "golf_course", "cemetery", "grass", "garden"),
                  paint: ["fill-color": p.park]),
        ]
        out += areaLayers(p)
        out += [
            layer("water", "fill", "water", filter: ["==", ["geometry-type"], "Polygon"], paint: ["fill-color": p.water]),
            layer("river", "line", "water", filter: kind("river", "canal"), minzoom: 9,
                  paint: ["line-color": p.water, "line-width": zoom([9, 0.5, 15, 3, 18, 8])]),
            layer("buildings", "fill", "buildings", filter: kind("building", "building_part"), minzoom: 14,
                  paint: ["fill-color": p.building, "fill-opacity": ["interpolate", ["linear"], ["zoom"], 14, 0, 15.5, 1]]),
            layer("boundaries", "line", "boundaries", filter: kind("country", "region"),
                  paint: ["line-color": p.boundary, "line-width": 1.2, "line-dasharray": [3, 2]]),
            layer("rail", "line", "roads", filter: kind("rail"), minzoom: 11,
                  paint: ["line-color": p.rail, "line-width": zoom([11, 0.6, 18, 3]), "line-dasharray": [4, 3]]),
            // Sidewalks and crossings run beside every street and only blur its edges.
            layer("other", "line", "roads",
                  filter: ["all", kind("other", "path"), ["!", ["in", ["get", "kind_detail"], ["literal", ["sidewalk", "crossing"]]]]],
                  minzoom: 15, layout: ["line-cap": "round", "line-join": "round"],
                  paint: ["line-color": p.minor, "line-width": zoom([15, 0.6, 18, 2.5]), "line-opacity": 0.7]),
        ]
        for c in roadClasses { out += road(c.id, kind(c.kind), c, fill: colors(c, p).fill, casing: colors(c, p).casing, edge: c.edge) }
        out += crossingLayers(p)
        out.append(crosswalkLayer(p))
        out += [
            label("water_label", "water", filter: ["all", kind("lake", "water", "river", "bay", "ocean", "sea", "strait")],
                  minzoom: 11, size: 12, color: p.waterLabel, halo: p.halo, extra: ["symbol-placement": "point"]),
            label("road_label_minor", "roads", filter: kind("minor_road"), minzoom: 15,
                  size: ["interpolate", ["linear"], ["zoom"], 15, 11.5, 17, 13], color: p.roadLabel, halo: p.halo, haloWidth: 2,
                  extra: roadText),
            label("road_label_major", "roads", filter: kind("highway", "major_road"), minzoom: 12, font: "NotoSansMedium",
                  size: ["interpolate", ["linear"], ["zoom"], 12, 11, 17, 14], color: p.roadLabel, halo: p.halo, haloWidth: 2,
                  extra: roadText),
            layer("shields", "symbol", "roads",
                  filter: ["all", kind("highway", "major_road"), ["has", "shield_text"],
                           ["<=", ["length", ["get", "shield_text"]], 5]],
                  minzoom: 7,
                  layout: ["icon-image": shieldImage,
                           "text-field": ["get", "shield_text"], "text-font": ["NotoSansMedium"], "text-size": 10,
                           "symbol-placement": "line", "symbol-spacing": 400,
                           "icon-rotation-alignment": "viewport", "text-rotation-alignment": "viewport"],
                  paint: ["text-color": "#1f1f1f"]),
            // Neighbourhood names are background: small, quiet, and gone once the streets carry their own names.
            label("places_subplace", "places", filter: kind("neighbourhood", "macrohood"), minzoom: 13, maxzoom: 16.5,
                  size: 10.5, color: p.dark ? "#98a1b2" : "#7b756b", halo: p.halo,
                  extra: ["text-transform": "uppercase", "text-letter-spacing": 0.08, "text-max-width": 7, "text-padding": 8]),
            label("places_locality", "places", filter: kind("locality"), minzoom: 5, font: "NotoSansMedium",
                  size: ["interpolate", ["linear"], ["zoom"], 6, byRank, 12, ["+", byRank, 4]],
                  color: p.label, halo: p.halo,
                  extra: ["symbol-sort-key": ["-", 20, ["coalesce", ["get", "population_rank"], 0]], "text-max-width": 8]),
            label("places_region", "places", filter: kind("region"), minzoom: 5, maxzoom: 9, size: 14,
                  color: p.boundary, halo: p.halo, extra: ["text-transform": "uppercase", "text-letter-spacing": 0.15]),
        ]
        out.insert(contentsOf: poiLayers(p) + [onewayLayer(p)], at: out.firstIndex { $0["id"] as? String == "water_label" }!)
        out.insert(contentsOf: world.lines, at: out.firstIndex { $0["id"] as? String == "river" }!)
        out += world.labels
        return out
    }
}

/// The bundled world skeleton (WW-3), z0 to z6 of the Protomaps planet build, cut by `scripts/ww/make_skeleton.sh`.
enum World {
    static let skeletonMaxZoom = 6
    /// A file URL built by hand, like the glyph and sprite URLs: nothing here may percent-encode the style tokens.
    static var skeletonSource: String { "pmtiles://file://" + Bundle.main.bundlePath + "/MapAssets/world-z6.pmtiles" }
}
