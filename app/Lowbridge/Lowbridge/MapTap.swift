import CoreLocation
import MapLibre

/// NAV-21 (US-18): what is under a tap on the map: the thing the style drew there (a POI or place label, a building, a road), or nothing.
struct MapTap {
    struct Feature {
        enum Kind { case poi, place, building, road }
        var kind: Kind
        var name: String?
        /// The tile's own words for it (`kind_detail`, else `kind`): "stadium", "residential", "building".
        var detail: String?
        var ref: String?
    }
    var coord: CLLocationCoordinate2D
    var feature: Feature?
}

extension MLNMapView {
    /// The nearest POI label, else place label, else the building under the finger, else the nearest road, within a finger's width.
    /// Reads the style's own layers by source layer, so a look with other layer ids needs no change here.
    func tapTarget(at p: CGPoint) -> MapTap {
        let coord = convert(p, toCoordinateFrom: self)
        guard let style else { return MapTap(coord: coord) }
        let vector = style.layers.compactMap { $0 as? MLNVectorStyleLayer }
        func ids(_ source: String, lines: Bool = false, symbols: Bool = false) -> Set<String> {
            Set(vector.filter { $0.sourceLayerIdentifier == source && (!lines || $0 is MLNLineStyleLayer) && (!symbols || $0 is MLNSymbolStyleLayer) }.map(\.identifier))
        }
        func box(_ r: CGFloat) -> CGRect { CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r) }
        func str(_ f: MLNFeature, _ k: String...) -> String? {
            for key in k { if let s = f.attribute(forKey: key) as? String, !s.isEmpty { return s } }
            return nil
        }
        func nearest(_ fs: [MLNFeature]) -> MLNFeature? {
            fs.compactMap { f -> (MLNFeature, CGFloat)? in
                guard let pt = f as? MLNPointFeature else { return (f, 0) }
                let q = convert(pt.coordinate, toPointTo: self)
                return (f, hypot(q.x - p.x, q.y - p.y))
            }.min { $0.1 < $1.1 }?.0
        }
        let pois = ids("pois", symbols: true)
        if !pois.isEmpty, let f = nearest(visibleFeatures(in: box(24), styleLayerIdentifiers: pois).filter({ str($0, "name:en", "name") != nil })) {
            return MapTap(coord: (f as? MLNPointFeature)?.coordinate ?? coord,
                          feature: .init(kind: .poi, name: str(f, "name:en", "name"), detail: str(f, "kind_detail", "kind")))
        }
        let places = ids("places", symbols: true)
        if !places.isEmpty, let f = nearest(visibleFeatures(in: box(22), styleLayerIdentifiers: places).filter({ str($0, "name:en", "name") != nil })) {
            return MapTap(coord: (f as? MLNPointFeature)?.coordinate ?? coord, feature: .init(kind: .place, name: str(f, "name:en", "name"), detail: str(f, "kind")))
        }
        let buildings = ids("buildings")
        if !buildings.isEmpty, let f = visibleFeatures(at: p, styleLayerIdentifiers: buildings).first {
            return MapTap(coord: coord, feature: .init(kind: .building, name: str(f, "name:en", "name"), detail: str(f, "kind_detail", "kind")))
        }
        let roads = ids("roads", lines: true)
        if !roads.isEmpty, let f = visibleFeatures(in: box(14), styleLayerIdentifiers: roads).first(where: { str($0, "name:en", "name", "ref") != nil }) {
            return MapTap(coord: coord, feature: .init(kind: .road, name: str(f, "name:en", "name"), detail: str(f, "kind_detail", "kind"), ref: str(f, "ref")))
        }
        return MapTap(coord: coord)
    }
}
