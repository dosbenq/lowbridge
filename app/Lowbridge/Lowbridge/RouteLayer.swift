import MapLibre

/// The route line and its start / destination pins as runtime style layers. Kept on its own so the
/// shared "signature route line" style (LB-021) can replace it. Call `apply` again after a style reload.
enum RouteLayer {
    static func apply(_ style: MLNStyle, line: [CLLocationCoordinate2D], start: CLLocationCoordinate2D?, end: CLLocationCoordinate2D?) {
        var coords = line
        let lineShape: MLNShape = coords.count > 1 ? MLNPolylineFeature(coordinates: &coords, count: UInt(coords.count))
                                                  : MLNShapeCollectionFeature(shapes: [])
        let pins = [(start, "start"), (end, "end")].compactMap { c, kind -> MLNPointFeature? in
            guard let c else { return nil }
            let p = MLNPointFeature(); p.coordinate = c; p.attributes = ["kind": kind]; return p
        }
        let pinShape = MLNShapeCollectionFeature(shapes: pins)
        if let src = style.source(withIdentifier: "route") as? MLNShapeSource,
           let pinSrc = style.source(withIdentifier: "route-pins") as? MLNShapeSource {
            src.shape = lineShape; pinSrc.shape = pinShape
            return
        }
        let src = MLNShapeSource(identifier: "route", shape: lineShape)
        let pinSrc = MLNShapeSource(identifier: "route-pins", shape: pinShape)
        style.addSource(src); style.addSource(pinSrc)

        func width(_ z10: Double, _ z16: Double) -> NSExpression {
            NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'linear', nil, %@)", [10: z10, 16: z16])
        }
        let casing = MLNLineStyleLayer(identifier: "route-casing", source: src)
        casing.lineColor = NSExpression(forConstantValue: UIColor(red: 0.05, green: 0.25, blue: 0.6, alpha: 1))
        casing.lineWidth = width(5, 12)
        let main = MLNLineStyleLayer(identifier: "route-line", source: src)
        main.lineColor = NSExpression(forConstantValue: UIColor(red: 0.16, green: 0.5, blue: 1, alpha: 1))
        main.lineWidth = width(3, 8)
        for l in [casing, main] {
            l.lineCap = NSExpression(forConstantValue: "round"); l.lineJoin = NSExpression(forConstantValue: "round")
        }
        let dots = MLNCircleStyleLayer(identifier: "route-pins", source: pinSrc)
        dots.circleRadius = NSExpression(forConstantValue: 8)
        dots.circleColor = NSExpression(format: "TERNARY(kind == 'start', %@, %@)", UIColor.systemGreen, UIColor.systemRed)
        dots.circleStrokeColor = NSExpression(forConstantValue: UIColor.white)
        dots.circleStrokeWidth = NSExpression(forConstantValue: 2.5)
        // Under the first label layer, so street names stay readable over the line.
        if let label = style.layers.first(where: { $0 is MLNSymbolStyleLayer }) {
            [casing, main].forEach { style.insertLayer($0, below: label) }
        } else {
            [casing, main].forEach { style.addLayer($0) }
        }
        style.addLayer(dots)
    }
}
