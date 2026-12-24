import CoreGraphics

/// Draws the driver's marker (an arrow, a sedan or an SUV, seen from above, nose up) with Core Graphics only, so the same painter serves the
/// view, the map symbol and the script that previews it. The cars are drawn here from plain shapes, gradients and highlights: no 3D model,
/// no third-party art, and no maker's badge or trade dress. `estimated` is the dead-reckoned look (orange, dashed).
enum CarPainter {
    enum Shape { case arrow, sedan, suv }

    struct RGB {
        var r: CGFloat, g: CGFloat, b: CGFloat
        init(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) { self.r = r; self.g = g; self.b = b }
        init(hex: UInt32) { self.init(CGFloat(hex >> 16 & 255) / 255, CGFloat(hex >> 8 & 255) / 255, CGFloat(hex & 255) / 255) }
        func mix(_ o: RGB, _ t: CGFloat) -> RGB { RGB(r + (o.r - r) * t, g + (o.g - g) * t, b + (o.b - b) * t) }
        func lighter(_ t: CGFloat) -> RGB { mix(RGB(1, 1, 1), t) }
        func darker(_ t: CGFloat) -> RGB { mix(RGB(0, 0, 0), t) }
        func cg(_ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    }

    /// Points the shape takes on the screen at the default size (the same as `VehicleMarkerKind.size`).
    static func size(_ s: Shape) -> CGSize {
        switch s { case .arrow: CGSize(width: 30, height: 34); case .sedan: CGSize(width: 26, height: 52); case .suv: CGSize(width: 29, height: 55) }
    }

    /// The room round the shape for the wheels, mirrors and shadow, in points.
    static let pad: CGFloat = 8

    /// Paints into `ctx`, whose origin is the top-left of the whole image (shape size + `pad` on every side), y down.
    static func paint(_ ctx: CGContext, shape: Shape, color: RGB, rim: RGB, estimated: Bool) {
        ctx.saveGState()
        ctx.translateBy(x: pad, y: pad)
        let paint = estimated ? RGB(0.96, 0.55, 0.14) : color
        switch shape {
        case .arrow: arrow(ctx, size(.arrow), paint, rim, estimated)
        case .sedan: car(ctx, size(.sedan), suv: false, paint, rim, estimated)
        case .suv: car(ctx, size(.suv), suv: true, paint, rim, estimated)
        }
        ctx.restoreGState()
    }

    // MARK: arrow

    private static func arrow(_ ctx: CGContext, _ s: CGSize, _ c: RGB, _ rim: RGB, _ est: Bool) {
        let w = s.width, h = s.height
        let p = CGMutablePath()
        p.move(to: CGPoint(x: w / 2, y: 0))
        p.addLine(to: CGPoint(x: w, y: h))
        p.addLine(to: CGPoint(x: w / 2, y: h * 0.72))
        p.addLine(to: CGPoint(x: 0, y: h))
        p.closeSubpath()
        shadow(ctx) { ctx.addPath(p); ctx.setFillColor(c.cg()); ctx.fillPath() }
        ctx.saveGState(); ctx.addPath(p); ctx.clip()
        gradient(ctx, [c.lighter(0.35), c, c.darker(0.25)], from: CGPoint(x: 0, y: 0), to: CGPoint(x: w, y: h))
        // the fold: the right half a little darker, so the arrow has an edge down its middle
        let right = CGMutablePath()
        right.move(to: CGPoint(x: w / 2, y: 0)); right.addLine(to: CGPoint(x: w, y: h)); right.addLine(to: CGPoint(x: w / 2, y: h * 0.72)); right.closeSubpath()
        ctx.addPath(right); ctx.setFillColor(CGColor(gray: 0, alpha: 0.18)); ctx.fillPath()
        ctx.restoreGState()
        outline(ctx, p, rim, c.darker(0.4), est, join: .round)
    }

    // MARK: car

    private static func car(_ ctx: CGContext, _ s: CGSize, suv: Bool, _ c: RGB, _ rim: RGB, _ est: Bool) {
        let w = s.width, h = s.height
        func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }

        // body outline: a rounded nose, a straighter flank, a flatter tail (an SUV is squarer at both ends)
        let body = CGMutablePath()
        let nose: CGFloat = suv ? 0.05 : 0.0, tail: CGFloat = suv ? 0.0 : 0.02
        body.move(to: P(0.5, nose))
        body.addCurve(to: P(1, 0.2 + nose), control1: P(0.86, nose), control2: P(1, 0.07 + nose))
        body.addLine(to: P(1, 0.85 - tail))
        body.addCurve(to: P(0.5, 1 - tail), control1: P(1, 0.96 - tail), control2: P(0.86, 1 - tail))
        body.addCurve(to: P(0, 0.85 - tail), control1: P(0.14, 1 - tail), control2: P(0, 0.96 - tail))
        body.addLine(to: P(0, 0.2 + nose))
        body.addCurve(to: P(0.5, nose), control1: P(0, 0.07 + nose), control2: P(0.14, nose))
        body.closeSubpath()

        // wheels, a little proud of the body, drawn first so the body covers their inner half
        let wheelW = w * 0.18, wheelH = h * (suv ? 0.15 : 0.145)
        for (x, y) in [(-wheelW * 0.72, 0.17), (w - wheelW * 0.28, 0.17), (-wheelW * 0.72, 0.69), (w - wheelW * 0.28, 0.69)] {
            let r = CGRect(x: x, y: y * h + (suv ? h * 0.02 : 0), width: wheelW, height: wheelH)
            ctx.setFillColor(CGColor(gray: 0.06, alpha: 1))
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 2, cornerHeight: 2, transform: nil)); ctx.fillPath()
        }

        shadow(ctx) { ctx.addPath(body); ctx.setFillColor(c.cg()); ctx.fillPath() }

        ctx.saveGState(); ctx.addPath(body); ctx.clip()
        // the paint: lit from the top-left, darker at the flanks
        gradient(ctx, [c.darker(0.28), c.lighter(0.22), c, c.darker(0.3)], from: P(0, 0), to: P(1, 0), locations: [0, 0.32, 0.62, 1])
        // a soft sheen down the hood and the boot
        ctx.setFillColor(CGColor(gray: 1, alpha: 0.16))
        ctx.addPath(CGPath(roundedRect: CGRect(x: w * 0.3, y: h * (0.04 + nose), width: w * 0.4, height: h * 0.16), cornerWidth: w * 0.2, cornerHeight: w * 0.2, transform: nil)); ctx.fillPath()
        ctx.addPath(CGPath(roundedRect: CGRect(x: w * 0.28, y: h * 0.83, width: w * 0.44, height: h * 0.1), cornerWidth: w * 0.2, cornerHeight: w * 0.2, transform: nil)); ctx.fillPath()
        // the shut lines of the bonnet and the boot
        ctx.setStrokeColor(c.darker(0.4).cg(0.55)); ctx.setLineWidth(0.7)
        for y in [0.24 + nose, 0.8] as [CGFloat] { ctx.move(to: P(0.08, y)); ctx.addLine(to: P(0.92, y)); ctx.strokePath() }
        ctx.restoreGState()

        // lights: white-yellow at the nose, red at the tail
        let lightW = w * 0.24, lightH = max(2.4, h * 0.03)
        for x in [0.1, 0.9 - 0.24] as [CGFloat] {
            let head = CGRect(x: x * w, y: h * (0.045 + nose), width: lightW, height: lightH)
            ctx.setFillColor(CGColor(srgbRed: 1, green: 0.97, blue: 0.82, alpha: 1))
            ctx.addPath(CGPath(roundedRect: head, cornerWidth: lightH / 2, cornerHeight: lightH / 2, transform: nil)); ctx.fillPath()
            let tailR = CGRect(x: x * w, y: h * (0.95 - tail) - lightH, width: lightW, height: lightH)
            ctx.setFillColor(CGColor(srgbRed: 0.95, green: 0.12, blue: 0.14, alpha: 1))
            ctx.addPath(CGPath(roundedRect: tailR, cornerWidth: lightH / 2, cornerHeight: lightH / 2, transform: nil)); ctx.fillPath()
        }

        // mirrors
        for left in [true, false] {
            let m = CGRect(x: left ? -w * 0.13 : w * 0.99, y: h * (suv ? 0.28 : 0.27), width: w * 0.14, height: h * 0.055)
            ctx.setFillColor(c.darker(0.12).cg())
            ctx.addPath(CGPath(roundedRect: m, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)); ctx.fillPath()
        }

        // the cabin: windscreen, roof, rear window
        let top = suv ? 0.27 : 0.285, bottom = suv ? 0.8 : 0.74
        let cabin = CGMutablePath()
        cabin.move(to: P(0.17, top + 0.06))
        cabin.addCurve(to: P(0.83, top + 0.06), control1: P(0.3, top - 0.012), control2: P(0.7, top - 0.012))
        cabin.addLine(to: P(0.9, bottom - 0.05))
        cabin.addCurve(to: P(0.1, bottom - 0.05), control1: P(0.8, bottom + 0.02), control2: P(0.2, bottom + 0.02))
        cabin.closeSubpath()
        ctx.saveGState(); ctx.addPath(cabin); ctx.clip()
        gradient(ctx, [RGB(0.08, 0.1, 0.16), RGB(0.2, 0.26, 0.36)], from: P(0, top), to: P(1, bottom))  // the glass, dark with a cooler light end
        // the roof, in the body colour with a touch of light
        let roof = CGRect(x: w * 0.2, y: h * (top + 0.12), width: w * 0.6, height: h * (bottom - top - 0.25))
        let roofPath = CGPath(roundedRect: roof, cornerWidth: w * 0.12, cornerHeight: w * 0.12, transform: nil)
        ctx.addPath(roofPath); ctx.clip()
        gradient(ctx, [c.lighter(0.25), c, c.darker(0.22)], from: CGPoint(x: roof.minX, y: roof.minY), to: CGPoint(x: roof.maxX, y: roof.maxY))
        if suv {  // roof rails
            ctx.setStrokeColor(c.darker(0.45).cg(0.8)); ctx.setLineWidth(1)
            for x in [roof.minX + w * 0.07, roof.maxX - w * 0.07] { ctx.move(to: CGPoint(x: x, y: roof.minY + 1)); ctx.addLine(to: CGPoint(x: x, y: roof.maxY - 1)); ctx.strokePath() }
        }
        ctx.restoreGState()
        // a streak of reflection on the windscreen
        ctx.saveGState(); ctx.addPath(cabin); ctx.clip()
        ctx.setFillColor(CGColor(gray: 1, alpha: 0.22))
        let streak = CGMutablePath()
        streak.move(to: P(0.3, top + 0.01)); streak.addLine(to: P(0.46, top + 0.01)); streak.addLine(to: P(0.34, top + 0.1)); streak.addLine(to: P(0.2, top + 0.1)); streak.closeSubpath()
        ctx.addPath(streak); ctx.fillPath()
        ctx.restoreGState()

        outline(ctx, body, rim, c.darker(0.45), est, join: .round)
    }

    // MARK: helpers

    private static func shadow(_ ctx: CGContext, _ draw: () -> Void) {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 4, color: CGColor(gray: 0, alpha: 0.42))
        draw()
        ctx.restoreGState()
    }

    /// The light rim that keeps the marker apart from any map colour (white by day, dark at night), outside a thin darker edge.
    private static func outline(_ ctx: CGContext, _ p: CGPath, _ rim: RGB, _ edge: RGB, _ dashed: Bool, join: CGLineJoin) {
        ctx.saveGState()
        ctx.beginPath(); ctx.addRect(CGRect(x: -60, y: -60, width: 500, height: 500)); ctx.addPath(p)
        ctx.clip(using: .evenOdd)  // only outside the shape
        ctx.setLineJoin(join)
        ctx.addPath(p); ctx.setStrokeColor(rim.cg()); ctx.setLineWidth(4)
        if dashed { ctx.setLineDash(phase: 0, lengths: [5, 3]) }
        ctx.strokePath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.setLineJoin(join)
        ctx.addPath(p); ctx.setStrokeColor(edge.cg(0.9)); ctx.setLineWidth(1); ctx.strokePath()
        ctx.restoreGState()
    }

    private static func gradient(_ ctx: CGContext, _ colors: [RGB], from: CGPoint, to: CGPoint, locations: [CGFloat]? = nil) {
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map { $0.cg() } as CFArray, locations: locations)!
        ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
}
