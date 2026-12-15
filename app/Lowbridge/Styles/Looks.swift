import Foundation
import MapLibre
import UIKit

/// Switchable map looks (LB-021). Each starts from MapStyle's layers and changes palette, buildings, shields
/// and relief; all share the signature route line. Everything is a local file, so every look works offline.
enum Look: String, CaseIterable, Identifiable {
    case classic, depth, night, terrain
    var id: String { rawValue }
    var title: String { ["Classic", "Depth", "Night drive", "Terrain"][Self.allCases.firstIndex(of: self)!] }

    static let sampleRoute = ProcessInfo.processInfo.arguments.contains("-sampleroute")
    static var terrainURL: URL { DataFiles.url(.terrain) }
    static let terrainCredit = "Terrain: 3DEP, SRTM, GMTED2010 courtesy of the U.S. Geological Survey; ETOPO1 courtesy of NOAA"
    /// True when this look draws the offline elevation pack (and so must credit it).
    var usesTerrain: Bool { self == .terrain && FileManager.default.fileExists(atPath: Self.terrainURL.path) }

    /// Writes the style JSON to Caches and returns its file URL.
    func url(dark: Bool) -> URL {
        let night = self == .night || dark
        let out = URL.cachesDirectory.appending(path: "style-\(rawValue)-\(night ? "night" : "day").json")
        try! JSONSerialization.data(withJSONObject: style(dark: night)).write(to: out)
        return out
    }

    func style(dark: Bool) -> [String: Any] {
        let p: MapStyle.Palette = switch self {
        case .classic: dark ? MapStyle.night : MapStyle.day
        case .depth: dark ? Self.depthNight : Self.depthDay
        case .night: Self.nightDrive
        case .terrain: dark ? MapStyle.night : Self.terrainDay
        }
        var s = MapStyle.json(p)
        var layers = s["layers"] as! [[String: Any]]
        var sources = s["sources"] as! [String: Any]

        func edit(_ id: String, _ f: (inout [String: Any]) -> Void) {
            if let i = layers.firstIndex(where: { $0["id"] as? String == id }) { f(&layers[i]) }
        }
        func insert(_ new: [[String: Any]], before id: String) {
            layers.insert(contentsOf: new, at: layers.firstIndex { $0["id"] as? String == id } ?? layers.count)
        }

        if dark {  // low-glare shields: dark body, light text (images added by app/scripts/make_sprite.py)
            edit("shields") { l in
                var lay = l["layout"] as! [String: Any]
                lay["icon-image"] = ["concat", "night-", lay["icon-image"]!]
                l["layout"] = lay
                l["paint"] = ["text-color": "#c9d1dc"]
            }
        }
        if self == .night {  // faint sodium-light glow under highways: reads at a glance without glare
            insert([["id": "highway_glow", "type": "line", "source": "pm", "source-layer": "roads",
                     "filter": ["==", ["get", "kind"], "highway"], "minzoom": 8,
                     "layout": ["line-cap": "round", "line-join": "round"],
                     "paint": ["line-color": p.highway, "line-opacity": 0.22,
                               "line-width": ["interpolate", ["exponential", 1.6], ["zoom"], 8, 6, 12, 12, 16, 40],
                               "line-blur": ["interpolate", ["exponential", 1.6], ["zoom"], 8, 5, 12, 10, 16, 30]]]],
                   before: "highway_case")
        }
        if self == .depth {
            edit("buildings") { l in
                l["type"] = "fill-extrusion"
                l["paint"] = [
                    "fill-extrusion-color": ["interpolate", ["linear"], ["coalesce", ["get", "height"], 7],
                                             8, p.building, 60, dark ? "#56657e" : "#bccbe3"],
                    "fill-extrusion-height": ["interpolate", ["linear"], ["zoom"], 14, 0, 15.5,
                                              ["coalesce", ["get", "height"], 7]],
                    "fill-extrusion-base": ["coalesce", ["get", "min_height"], 0],
                    "fill-extrusion-opacity": dark ? 0.9 : 0.85,
                    "fill-extrusion-vertical-gradient": true,
                ]
            }
            s["light"] = ["anchor": "viewport", "color": dark ? "#9fb4d8" : "#ffffff",
                          "intensity": dark ? 0.3 : 0.45, "position": [1.4, 200, 35]]
        }
        if usesTerrain {
            sources["dem"] = ["type": "raster-dem", "url": "pmtiles://file://" + TileAlias.url(for: Self.terrainURL).path,
                              "encoding": "terrarium", "tileSize": 256, "maxzoom": 12, "attribution": Self.terrainCredit]
            insert([["id": "hillshade", "type": "hillshade", "source": "dem", "paint": [
                "hillshade-exaggeration": ["interpolate", ["linear"], ["zoom"], 6, 0.6, 10, 0.9, 13, 1, 16, 0.6],
                "hillshade-shadow-color": dark ? "#05070a" : "#6b5d48",
                "hillshade-highlight-color": dark ? "#2a3140" : "#fffdf5",
                "hillshade-accent-color": dark ? "#0b0e13" : "#8a7a60",
                "hillshade-illumination-direction": 315,
            ]]], before: "water")
        }

        // Signature route line: soft glow, deep casing, cyan-to-indigo gradient along the trip, glossy core;
        // the upcoming maneuver is a white segment with an arrowhead. Route sits under labels; markers on top.
        // The app fills this source with the live route (RouteSource.swift); `-sampleroute` shows LB-021's demo route.
        let empty: [String: Any] = ["type": "FeatureCollection", "features": [Any]()]
        sources["route"] = ["type": "geojson", "lineMetrics": true,
                            "data": Self.sampleRoute ? "file://" + Bundle.main.bundlePath + "/sample-route.geojson" as Any : empty]
        let role = { (r: String) -> Any in ["==", ["get", "role"], r] }
        let w = { (k: Double) -> Any in ["interpolate", ["exponential", 1.5], ["zoom"], 8, 4 * k, 13, 7 * k, 17, 16 * k] }
        let round: [String: Any] = ["line-cap": "round", "line-join": "round"]
        func line(_ id: String, _ r: String, _ paint: [String: Any]) -> [String: Any] {
            ["id": id, "type": "line", "source": "route", "filter": role(r), "layout": round, "paint": paint]
        }
        insert([
            line("route_alt_casing", "alt", ["line-color": Theme.routeAltCasing.hex(dark: dark), "line-width": w(1.2)]),  // LB-050: alternatives, muted
            line("route_alt", "alt", ["line-color": Theme.routeAlt.hex(dark: dark), "line-width": w(0.8)]),
            line("route_glow", "route", ["line-color": Theme.routeGlow.hex(dark: dark), "line-width": w(3.2),
                                         "line-blur": w(1.6), "line-opacity": dark ? 0.35 : 0.3]),
            line("route_casing", "route", ["line-color": Theme.routeCasing.hex(dark: dark), "line-width": w(1.45)]),
            line("route_line", "route", ["line-width": w(1), "line-gradient":
                ["interpolate", ["linear"], ["line-progress"], 0, Theme.routeStart.hex(dark: dark), 0.5, Theme.routeMid.hex(dark: dark), 1, Theme.routeEnd.hex(dark: dark)]]),
            line("route_core", "route", ["line-color": "#ffffff", "line-width": w(0.25), "line-opacity": 0.35]),
            line("maneuver_casing", "maneuver", ["line-color": Theme.maneuverCasing.hex(dark: dark), "line-width": w(1.25)]),
            line("maneuver", "maneuver", ["line-color": Theme.maneuverLine.hex(dark: dark), "line-width": w(0.8)]),
        ], before: "water_label")
        layers += [
            ["id": "maneuver_arrow", "type": "symbol", "source": "route", "filter": role("arrow"),
             "layout": ["icon-image": "route-arrow", "icon-rotate": ["get", "bearing"], "icon-rotation-alignment": "map",
                        "icon-pitch-alignment": "map", "icon-allow-overlap": true, "icon-ignore-placement": true,
                        "icon-size": ["interpolate", ["linear"], ["zoom"], 12, 0.8, 17, 1.8]]],
            ["id": "route_ends", "type": "circle", "source": "route", "filter": ["in", ["get", "role"], ["literal", ["start", "end", "stop"]]],
             "paint": ["circle-radius": ["interpolate", ["linear"], ["zoom"], 8, 4, 16, 9],
                       "circle-color": ["match", ["get", "role"], "start", Theme.startDot.hex(dark: dark), "stop", Theme.stopDot.hex(dark: dark), Theme.routeEndDot.hex(dark: dark)],
                       "circle-stroke-color": ["match", ["get", "role"], "start", Theme.startDotRing.hex(dark: dark), Theme.startDot.hex(dark: dark)],
                       "circle-stroke-width": ["interpolate", ["linear"], ["zoom"], 8, 2, 16, 4]]],
        ]
        s["layers"] = layers
        s["sources"] = sources
        return s
    }

    // MARK: palettes

    /// Depth: an architectural model. Monochrome cool greys and white roads, so the lit buildings and the
    /// route are the only things with weight.
    static let depthDay = MapStyle.Palette(
        water: "#a9c3d8", land: "#e4e6e9", park: "#d3dfd2", wood: "#d6e0d5", building: "#fafafb",
        minor: "#ffffff", minorCase: "#d3d6dc", major: "#ffffff", majorCase: "#bfc4cc",
        highway: "#ffffff", highwayCase: "#9aa1ad", rail: "#b4b8bf", boundary: "#9aa0b4",
        label: "#2b3038", halo: "#f4f5f7", roadLabel: "#424852", waterLabel: "#3d6585")

    static let depthNight = MapStyle.Palette(
        water: "#121d29", land: "#171a20", park: "#18201c", wood: "#181f1b", building: "#3b4252",
        minor: "#2c313b", minorCase: "#171a20", major: "#3c4250", majorCase: "#171a20",
        highway: "#5d6578", highwayCase: "#22262e", rail: "#2c313a", boundary: "#5c5a78",
        label: "#d9dee6", halo: "#0f1115", roadLabel: "#aab2bf", waterLabel: "#6b93b3")

    /// Night drive: near-black blue land, roads a few steps lighter, muted amber highways, no pure white anywhere.
    static let nightDrive = MapStyle.Palette(
        water: "#0b1a26", land: "#0e1116", park: "#0f1913", wood: "#0f1712", building: "#191d24",
        minor: "#232831", minorCase: "#0e1116", major: "#323845", majorCase: "#0e1116",
        highway: "#7d6234", highwayCase: "#241a0b", rail: "#22262d", boundary: "#463f5e",
        label: "#a9b2bf", halo: "#07090c", roadLabel: "#8892a0", waterLabel: "#4a7290")

    /// Terrain: a warm paper atlas with terracotta highways; pale greens so the hillshade carries the relief.
    static let terrainDay = MapStyle.Palette(
        water: "#8fbccf", land: "#f0e8d6", park: "#e2e5c6", wood: "#e0e3c4", building: "#e2d6c0",
        minor: "#fffcf5", minorCase: "#d8c9ae", major: "#fffaf0", majorCase: "#c4ab88",
        highway: "#e7a46e", highwayCase: "#a5592c", rail: "#a59c8c", boundary: "#8d7a9e",
        label: "#2b2620", halo: "#fbf8f0", roadLabel: "#3d362c", waterLabel: "#2d6680")
}

/// LB-078: switch a map between looks or Light/Dark. A new style URL makes MapLibre drop every parsed tile and draw the
/// bare background until they are parsed again (seconds at low zoom on a phone). iOS flips the appearance twice each
/// time the app goes to the background (for its app-switcher snapshots), so the map came back blank after every
/// switch away. When only paint and layout values differ (Light/Dark of one look), they are set on the loaded style
/// in place and the tiles stay; a look switch with different layers still reloads.
extension MLNMapView {
    /// Returns true when the change was made in place.
    @discardableResult
    func show(_ look: Look, dark: Bool, after old: (look: Look, dark: Bool)?) -> Bool {
        if MapPerf.enabled, let old, old.look == look, let style,
           StyleDiff.apply(from: look.style(dark: look == .night || old.dark), to: look.style(dark: look == .night || dark), on: style) {
            return true
        }
        styleURL = look.url(dark: dark)
        return false
    }
}

enum StyleDiff {
    /// Applies the paint, layout and light differences between two styles with the same sources and layers. Returns false
    /// (and changes nothing) when anything else differs or a property has no MapLibre counterpart.
    static func apply(from a: [String: Any], to b: [String: Any], on style: MLNStyle) -> Bool {
        func same(_ x: Any?, _ y: Any?) -> Bool { (x as AnyObject?)?.isEqual(y as AnyObject?) ?? (y == nil) }
        guard same(a["sources"], b["sources"]), same(a["glyphs"], b["glyphs"]), same(a["sprite"], b["sprite"]),
              let la = a["layers"] as? [[String: Any]], let lb = b["layers"] as? [[String: Any]], la.count == lb.count
        else { return false }
        var changes: [(MLNStyleLayer, String, Any?)] = []
        for (x, y) in zip(la, lb) {
            guard let id = y["id"] as? String, same(x["id"], id), same(x["type"], y["type"]), same(x["source"], y["source"]),
                  same(x["source-layer"], y["source-layer"]), same(x["filter"], y["filter"]),
                  same(x["minzoom"], y["minzoom"]), same(x["maxzoom"], y["maxzoom"]) else { return false }
            for group in ["paint", "layout"] {
                let px = x[group] as? [String: Any] ?? [:], py = y[group] as? [String: Any] ?? [:]
                for key in Set(px.keys).union(py.keys) where !same(px[key], py[key]) {
                    guard let layer = style.layer(withIdentifier: id) else { return false }
                    // Hillshade colors take arrays in MapLibre 7 (a constant color raises); those layers reload instead.
                    let prop = property(key)
                    guard ["background", "fill", "line", "symbol", "circle", "fill-extrusion"].contains(y["type"] as? String ?? ""),
                          layer.responds(to: NSSelectorFromString(prop)) else { return false }
                    changes.append((layer, prop, py[key]))
                }
            }
        }
        var light: (color: Any?, intensity: Any?)?
        if !same(a["light"], b["light"]) {
            let x = a["light"] as? [String: Any], y = b["light"] as? [String: Any]
            guard let x, let y, same(x["anchor"], y["anchor"]), same(x["position"], y["position"]) else { return false }
            light = (y["color"], y["intensity"])
        }
        for (layer, prop, value) in changes { layer.setValue(value.map(expression), forKey: prop) }
        if let light {
            let l = style.light
            l.color = expression(light.color ?? "#ffffff")
            l.intensity = expression(light.intensity ?? 0.5)
            style.light = l
        }
        return true
    }

    /// A style JSON value as an NSExpression; a constant "#rrggbb" becomes a UIColor (MapLibre expects one there).
    private static func expression(_ v: Any) -> NSExpression {
        if let hex = v as? String, hex.hasPrefix("#"), hex.count == 7, let n = UInt32(hex.dropFirst(), radix: 16) {
            return NSExpression(forConstantValue: UIColor(red: CGFloat(n >> 16 & 255) / 255, green: CGFloat(n >> 8 & 255) / 255,
                                                          blue: CGFloat(n & 255) / 255, alpha: 1))
        }
        return NSExpression(mglJSONObject: v)
    }

    /// Style-spec key to MLNStyleLayer property: kebab to camel case, plus the names MapLibre spells differently.
    static func property(_ key: String) -> String {
        let renamed = ["icon-image": "iconImageName", "text-field": "text", "text-font": "textFontNames",
                       "line-dasharray": "lineDashPattern", "icon-rotate": "iconRotation", "text-rotate": "textRotation",
                       "fill-extrusion-vertical-gradient": "fillExtrusionHasVerticalGradient",
                       "icon-allow-overlap": "iconAllowsOverlap", "icon-ignore-placement": "iconIgnoresPlacement",
                       "text-max-width": "maximumTextWidth", "text-max-angle": "maximumTextAngle",
                       "text-letter-spacing": "textLetterSpacing", "text-transform": "textTransform"]
        if let r = renamed[key] { return r }
        let parts = key.split(separator: "-")
        return String(parts[0]) + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
    }
}
