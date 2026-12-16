import Foundation

/// A small driving style for the Protomaps v4 basemap schema, written to Caches as JSON.
/// Every URL in it is a local file: tiles from Documents, glyphs and sprites from the app bundle.
enum MapStyle {
    static var tilesURL: URL { DataFiles.url(.tiles) }

    struct Palette {
        var water, land, park, wood, building, minor, minorCase, major, majorCase,
            highway, highwayCase, rail, boundary, label, halo, roadLabel, waterLabel: String
    }

    static let day = Palette(
        water: "#9ecbe6", land: "#efebe4", park: "#d6e6c6", wood: "#cddfc0", building: "#e0dbd3",
        minor: "#ffffff", minorCase: "#d3ccc1", major: "#ffffff", majorCase: "#b8ad9c",
        highway: "#ffc861", highwayCase: "#c07f1f", rail: "#aaa49c", boundary: "#8e7fa6",
        label: "#1f1f1f", halo: "#ffffff", roadLabel: "#333333", waterLabel: "#2a6185")

    static let night = Palette(
        water: "#1b3d57", land: "#1a1d23", park: "#1b2820", wood: "#1a251d", building: "#272b33",
        minor: "#3b414d", minorCase: "#1a1d23", major: "#5c6372", majorCase: "#1a1d23",
        highway: "#a8752c", highwayCase: "#3d2a0f", rail: "#3a3f48", boundary: "#7d7396",
        label: "#eceef2", halo: "#101216", roadLabel: "#d7dbe2", waterLabel: "#7fb0d0")

    static func json(_ p: Palette) -> [String: Any] {
        // Build file URLs by hand: URL.absoluteString would percent-encode the {fontstack}/{range} tokens.
        let assets = "file://" + Bundle.main.bundlePath + "/MapAssets"
        let tiles = TileStream.source ?? "pmtiles://file://" + TileAlias.url(for: tilesURL).path  // WW-0 debug: streamed
        var sources: [String: Any] = ["pm": ["type": "vector", "url": tiles, "maxzoom": 14, "attribution": Credits.html]]
        // LB-078 underlay: the same file read only to z5. The region's tiles end at its bounding box (36.6 N for NC at
        // z6-z14), so a view zoomed out past about z8.5 showed bare background (the water colour) beyond them; the z5
        // tiles reach far past it. Two plain fills draw that coarse land and water under the real layers at every
        // zoom, also under any tile still loading. `-mapfix NO` leaves them out (before/after runs).
        if MapPerf.enabled { sources["pm_low"] = ["type": "vector", "url": tiles, "maxzoom": 5] }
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
    private static func kind(_ k: String...) -> Any { ["in", ["get", "kind"], ["literal", k]] }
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

    /// Casing and fill for one road class. `w` are [zoom, width] pairs; casing adds `edge` px.
    private static func road(_ id: String, _ filter: Any, _ w: [Double], fill: String, casing: String,
                             edge: Double, minzoom: Double) -> [[String: Any]] {
        var cased: [Double] = []
        for i in stride(from: 0, to: w.count, by: 2) {
            let fade: Double = min(1, max(0, w[i] - minzoom) / 2)  // no casing at the class's first zoom
            cased += [w[i], w[i + 1] + edge * fade]
        }
        let round: [String: Any] = ["line-cap": "round", "line-join": "round"]
        return [
            layer(id + "_case", "line", "roads", filter: filter, minzoom: minzoom, layout: round,
                  paint: ["line-color": casing, "line-width": zoom(cased)]),
            layer(id, "line", "roads", filter: filter, minzoom: minzoom, layout: round,
                  paint: ["line-color": fill, "line-width": zoom(w)]),
        ]
    }

    private static func label(_ id: String, _ src: String, filter: Any, minzoom: Double, maxzoom: Double? = nil,
                              font: String = "NotoSansRegular", size: Any, color: String, halo: String,
                              extra: [String: Any] = [:]) -> [String: Any] {
        let layout: [String: Any] = ["text-field": name, "text-font": [font], "text-size": size]
            .merging(extra) { $1 }
        return layer(id, "symbol", src, filter: filter, minzoom: minzoom, maxzoom: maxzoom, layout: layout,
                     paint: ["text-color": color, "text-halo-color": halo, "text-halo-width": 1.5])
    }

    static func layers(_ p: Palette) -> [[String: Any]] {
        let highway = kind("highway")
        let major = kind("major_road")
        let minor = kind("minor_road")
        let byRank: Any = ["step", ["get", "population_rank"], 11, 9, 13, 11, 15, 13, 18]

        var out: [[String: Any]] = [
            layer("water_bg", "background", nil, paint: ["background-color": p.water]),
        ]
        if MapPerf.enabled {
            out += [["id": "earth_low", "type": "fill", "source": "pm_low", "source-layer": "earth", "paint": ["fill-color": p.land]],
                    ["id": "water_low", "type": "fill", "source": "pm_low", "source-layer": "water",
                     "filter": ["==", ["geometry-type"], "Polygon"], "paint": ["fill-color": p.water]]]
        }
        out += [
            layer("earth", "fill", "earth", paint: ["fill-color": p.land]),
            layer("wood", "fill", "landcover", filter: kind("forest"), paint: ["fill-color": p.wood]),
            layer("park", "fill", "landuse",
                  filter: kind("park", "national_park", "nature_reserve", "protected_area", "forest", "wood",
                               "golf_course", "cemetery", "grass", "garden"),
                  paint: ["fill-color": p.park]),
            layer("water", "fill", "water", filter: ["==", ["geometry-type"], "Polygon"], paint: ["fill-color": p.water]),
            layer("river", "line", "water", filter: kind("river", "canal"), minzoom: 9,
                  paint: ["line-color": p.water, "line-width": zoom([9, 0.5, 15, 3, 18, 8])]),
            layer("buildings", "fill", "buildings", filter: kind("building", "building_part"), minzoom: 14,
                  paint: ["fill-color": p.building, "fill-opacity": ["interpolate", ["linear"], ["zoom"], 14, 0, 15, 1]]),
            layer("boundaries", "line", "boundaries", filter: kind("country", "region"),
                  paint: ["line-color": p.boundary, "line-width": 1.2, "line-dasharray": [3, 2]]),
            layer("rail", "line", "roads", filter: kind("rail"), minzoom: 11,
                  paint: ["line-color": p.rail, "line-width": zoom([11, 0.6, 18, 3]), "line-dasharray": [4, 3]]),
            layer("other", "line", "roads", filter: kind("other", "path"), minzoom: 14,
                  paint: ["line-color": p.minor, "line-width": zoom([14, 0.5, 18, 4]), "line-opacity": 0.8]),
        ]
        out += road("minor", minor, [11, 0.4, 14, 1.8, 16, 5, 18, 14], fill: p.minor, casing: p.minorCase, edge: 1.5, minzoom: 11)
        out += road("major", major, [6, 0.4, 10, 1.4, 14, 4, 16, 8, 18, 18], fill: p.major, casing: p.majorCase, edge: 2, minzoom: 6)
        out += road("highway", highway, [4, 0.6, 8, 1.6, 12, 3, 15, 8, 18, 22], fill: p.highway, casing: p.highwayCase, edge: 2, minzoom: 4)
        out += [
            label("water_label", "water", filter: ["all", kind("lake", "water", "river", "bay", "ocean", "sea", "strait")],
                  minzoom: 11, size: 12, color: p.waterLabel, halo: p.halo, extra: ["symbol-placement": "point"]),
            label("road_label_minor", "roads", filter: kind("minor_road"), minzoom: 14, size: 12, color: p.roadLabel,
                  halo: p.halo, extra: ["symbol-placement": "line", "text-max-angle": 30]),
            label("road_label_major", "roads", filter: kind("highway", "major_road"), minzoom: 11, size: 13,
                  color: p.roadLabel, halo: p.halo, extra: ["symbol-placement": "line", "text-max-angle": 30]),
            layer("shields", "symbol", "roads",
                  filter: ["all", kind("highway", "major_road"), ["has", "shield_text"],
                           ["<=", ["length", ["get", "shield_text"]], 5]],
                  minzoom: 7,
                  layout: ["icon-image": ["match", ["get", "network"],
                                          "US:I", ["concat", "US:I-", ["length", ["get", "shield_text"]], "char"],
                                          ["concat", "generic_shield-", ["length", ["get", "shield_text"]], "char"]],
                           "text-field": ["get", "shield_text"], "text-font": ["NotoSansMedium"], "text-size": 10,
                           "symbol-placement": "line", "symbol-spacing": 400,
                           "icon-rotation-alignment": "viewport", "text-rotation-alignment": "viewport"],
                  paint: ["text-color": "#1f1f1f"]),
            label("places_subplace", "places", filter: kind("neighbourhood", "macrohood"), minzoom: 12,
                  size: 12, color: p.label, halo: p.halo, extra: ["text-transform": "uppercase", "text-letter-spacing": 0.08,
                                                                  "text-max-width": 7]),
            label("places_locality", "places", filter: kind("locality"), minzoom: 5, font: "NotoSansMedium",
                  size: ["interpolate", ["linear"], ["zoom"], 6, byRank, 12, ["+", byRank, 4]],
                  color: p.label, halo: p.halo,
                  extra: ["symbol-sort-key": ["-", 20, ["coalesce", ["get", "population_rank"], 0]], "text-max-width": 8]),
            label("places_region", "places", filter: kind("region"), minzoom: 5, maxzoom: 9, size: 14,
                  color: p.boundary, halo: p.halo, extra: ["text-transform": "uppercase", "text-letter-spacing": 0.15]),
        ]
        return out
    }
}
