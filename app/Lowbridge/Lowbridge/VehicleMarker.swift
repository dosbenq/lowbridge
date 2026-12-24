import MapLibre
import SwiftUI

/// The driver's own marker on the map: an arrow or a generic sedan / SUV seen from above, in a colour they pick, instead of a dot.
/// No make or model is drawn: the shapes are generic on purpose (no maker's name, badge or trade dress).
enum VehicleMarkerKind: String, CaseIterable, Identifiable {
    case arrow, sedan, suv
    var id: String { rawValue }
    var title: String { switch self { case .arrow: "Arrow"; case .sedan: "Sedan"; case .suv: "SUV" } }
    /// Points on the screen (width, length) at the default size.
    var size: CGSize { switch self { case .arrow: CGSize(width: 30, height: 34); case .sedan: CGSize(width: 28, height: 54); case .suv: CGSize(width: 31, height: 56) } }
}

struct VehicleMarkerColor: Identifiable, Equatable {
    let name: String, hex: UInt32
    var id: String { name }
    var ui: UIColor { UIColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1) }
    static let all: [VehicleMarkerColor] = [
        .init(name: "Blue", hex: 0x2F6BFF), .init(name: "Red", hex: 0xE5383B), .init(name: "Green", hex: 0x1FA055),
        .init(name: "Orange", hex: 0xF08A24), .init(name: "Purple", hex: 0x7C4DFF), .init(name: "Black", hex: 0x1B1F27), .init(name: "White", hex: 0xF4F6FA),
    ]
}

enum VehicleMarkerSettings {
    static let kindKey = "marker.kind", colorKey = "marker.color", changed = Notification.Name("VehicleMarkerSettingsChanged")
    static var kind: VehicleMarkerKind { VehicleMarkerKind(rawValue: UserDefaults.standard.string(forKey: kindKey) ?? "") ?? .sedan }
    static var color: VehicleMarkerColor { VehicleMarkerColor.all.first { $0.name == UserDefaults.standard.string(forKey: colorKey) } ?? VehicleMarkerColor.all[0] }
    static var key: String { "\(kind.rawValue)-\(color.name)" }
}

/// The glyph, drawn pointing up (the nose at the top) so a rotation by the heading turns it onto the road.
/// `estimated`: the position is dead-reckoned, so it is orange and dashed, as the old estimate dot was orange.
enum VehicleGlyph {
    static func layers(kind: VehicleMarkerKind, color: UIColor, ring: UIColor, estimated: Bool) -> [CALayer] {
        let s = kind.size
        let r = CGRect(origin: .zero, size: s)
        let fill = estimated ? UIColor.systemOrange : color
        let body = CAShapeLayer()
        body.frame = r
        body.path = bodyPath(kind, s).cgPath
        body.fillColor = fill.withAlphaComponent(estimated ? 0.75 : 1).cgColor
        body.strokeColor = ring.cgColor
        body.lineWidth = 2.5
        body.lineDashPattern = estimated ? [4, 3] : nil
        body.shadowColor = UIColor.black.cgColor; body.shadowOpacity = 0.35; body.shadowRadius = 3; body.shadowOffset = CGSize(width: 0, height: 1)
        guard kind != .arrow else { return [body] }
        let w = s.width, h = s.height, suv = kind == .suv
        func layer(_ path: UIBezierPath, _ colour: UIColor) -> CAShapeLayer {
            let l = CAShapeLayer(); l.frame = r; l.path = path.cgPath; l.fillColor = colour.cgColor; return l
        }
        func quad(_ a: (CGFloat, CGFloat), _ b: (CGFloat, CGFloat), _ c: (CGFloat, CGFloat), _ d: (CGFloat, CGFloat)) -> UIBezierPath {
            let p = UIBezierPath()
            p.move(to: CGPoint(x: w * a.0, y: h * a.1)); p.addLine(to: CGPoint(x: w * b.0, y: h * b.1))
            p.addLine(to: CGPoint(x: w * c.0, y: h * c.1)); p.addLine(to: CGPoint(x: w * d.0, y: h * d.1)); p.close()
            return p
        }
        // mirrors sit just outside the body, at the foot of the windscreen
        let mirrors = UIBezierPath(ovalIn: CGRect(x: -w * 0.12, y: h * 0.33, width: w * 0.2, height: h * 0.06))
        mirrors.append(UIBezierPath(ovalIn: CGRect(x: w * 0.92, y: h * 0.33, width: w * 0.2, height: h * 0.06)))
        // glass: windscreen, side windows and rear window around a lighter roof
        let glass = quad((0.2, 0.29), (0.8, 0.29), (0.72, 0.43), (0.28, 0.43))
        glass.append(quad((0.12, 0.34), (0.22, 0.45), (0.22, suv ? 0.74 : 0.66), (0.12, suv ? 0.78 : 0.70)))
        glass.append(quad((0.88, 0.34), (0.78, 0.45), (0.78, suv ? 0.74 : 0.66), (0.88, suv ? 0.78 : 0.70)))
        glass.append(quad((0.26, suv ? 0.78 : 0.69), (0.74, suv ? 0.78 : 0.69), (0.80, suv ? 0.86 : 0.79), (0.20, suv ? 0.86 : 0.79)))
        let roof = UIBezierPath(roundedRect: CGRect(x: w * 0.25, y: h * 0.45, width: w * 0.5, height: h * (suv ? 0.30 : 0.22)), cornerRadius: w * 0.14)
        let head = UIBezierPath(roundedRect: CGRect(x: w * 0.14, y: h * 0.055, width: w * 0.2, height: h * 0.045), cornerRadius: h * 0.02)
        head.append(UIBezierPath(roundedRect: CGRect(x: w * 0.66, y: h * 0.055, width: w * 0.2, height: h * 0.045), cornerRadius: h * 0.02))
        let tail = UIBezierPath(roundedRect: CGRect(x: w * 0.12, y: h * 0.925, width: w * 0.22, height: h * 0.035), cornerRadius: 1)
        tail.append(UIBezierPath(roundedRect: CGRect(x: w * 0.66, y: h * 0.925, width: w * 0.22, height: h * 0.035), cornerRadius: 1))
        let wing = layer(mirrors, fill); wing.strokeColor = ring.cgColor; wing.lineWidth = 1
        return [wing, body, layer(glass, UIColor(red: 0.07, green: 0.11, blue: 0.19, alpha: 0.9)), layer(roof, UIColor(white: 1, alpha: 0.22)),
                layer(head, UIColor(red: 1, green: 0.96, blue: 0.75, alpha: 1)), layer(tail, UIColor(red: 0.93, green: 0.16, blue: 0.2, alpha: 1))]
    }

    private static func bodyPath(_ kind: VehicleMarkerKind, _ s: CGSize) -> UIBezierPath {
        let w = s.width, h = s.height
        switch kind {
        case .arrow:
            let p = UIBezierPath()
            p.move(to: CGPoint(x: w / 2, y: 0)); p.addLine(to: CGPoint(x: w, y: h)); p.addLine(to: CGPoint(x: w / 2, y: h * 0.74)); p.addLine(to: CGPoint(x: 0, y: h))
            p.close(); p.lineJoinStyle = .round
            return p
        case .sedan, .suv:  // a rounded nose; the SUV's tail is squarer
            let nose: CGFloat = kind == .suv ? 0.11 : 0.17, tail: CGFloat = kind == .suv ? 0.07 : 0.14
            let p = UIBezierPath()
            p.move(to: CGPoint(x: w * 0.5, y: 0))
            p.addCurve(to: CGPoint(x: w * 0.96, y: h * nose), controlPoint1: CGPoint(x: w * 0.82, y: 0), controlPoint2: CGPoint(x: w * 0.94, y: h * 0.04))
            p.addCurve(to: CGPoint(x: w * 0.96, y: h * (1 - tail)), controlPoint1: CGPoint(x: w * 1.02, y: h * 0.42), controlPoint2: CGPoint(x: w * 1.02, y: h * 0.62))
            p.addCurve(to: CGPoint(x: w * 0.5, y: h), controlPoint1: CGPoint(x: w * 0.95, y: h * 0.99), controlPoint2: CGPoint(x: w * 0.82, y: h))
            p.addCurve(to: CGPoint(x: w * 0.04, y: h * (1 - tail)), controlPoint1: CGPoint(x: w * 0.18, y: h), controlPoint2: CGPoint(x: w * 0.05, y: h * 0.99))
            p.addCurve(to: CGPoint(x: w * 0.04, y: h * nose), controlPoint1: CGPoint(x: -w * 0.02, y: h * 0.62), controlPoint2: CGPoint(x: -w * 0.02, y: h * 0.42))
            p.addCurve(to: CGPoint(x: w * 0.5, y: 0), controlPoint1: CGPoint(x: w * 0.06, y: h * 0.04), controlPoint2: CGPoint(x: w * 0.18, y: 0))
            p.close()
            return p
        }
    }

    /// The glyph as an image the style can use (north-up, rotated on the map by `icon-rotate`).
    static func image(kind: VehicleMarkerKind, color: UIColor, ring: UIColor, estimated: Bool) -> UIImage {
        let pad: CGFloat = 6, s = kind.size
        let size = CGSize(width: s.width + pad * 2, height: s.height + pad * 2)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            ctx.cgContext.translateBy(x: pad, y: pad)
            for l in layers(kind: kind, color: color, ring: ring, estimated: estimated) { l.render(in: ctx.cgContext) }
        }
    }
}

/// The marker as a view: fixed on screen in guidance (the camera turns under it, so it always points up) or turned to the heading
/// on the free map.
final class VehicleMarkerView: UIView {
    var estimated = false { didSet { if estimated != oldValue { rebuild() } } }
    private var shown = 0.0
    /// Set while not driving: a plain arrow, whatever marker the driver picked for the road.
    var idle = false { didSet { if idle != oldValue { settingsChanged() } } }
    private var kind: VehicleMarkerKind { idle ? .arrow : VehicleMarkerSettings.kind }

    override init(frame: CGRect) {
        super.init(frame: CGRect(origin: .zero, size: VehicleMarkerSettings.kind.size))
        isUserInteractionEnabled = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: VehicleMarkerView, _) in v.rebuild() }
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: VehicleMarkerSettings.changed, object: nil)
        rebuild()
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func settingsChanged() {
        let c = center
        bounds = CGRect(origin: .zero, size: kind.size)
        center = c
        rebuild()
    }

    private func rebuild() {
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        let ring = Theme.puckRing.ui.resolvedColor(with: traitCollection)
        for l in VehicleGlyph.layers(kind: kind, color: VehicleMarkerSettings.color.ui, ring: ring, estimated: estimated) { layer.addSublayer(l) }
        accessibilityLabel = estimated ? "Your approximate position" : "Your position"
    }

    /// Turn to `degrees` (0 = up) by the shorter way round, smoothly.
    func turn(to degrees: Double, animated: Bool = true) {
        var d = (degrees - shown).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 } else if d < -180 { d += 360 }
        shown += d
        let t = CGAffineTransform(rotationAngle: shown * .pi / 180)
        if animated { UIView.animate(withDuration: 0.35, delay: 0, options: [.beginFromCurrentState, .curveLinear]) { self.transform = t } } else { transform = t }
    }
}

/// MapLibre's own location dot, as the marker: it turns to the course of the fix (relative to the map's own rotation). While guiding, the
/// fixed marker is the car and this is hidden, so there is one marker, not two (launch with `-debugRawFix YES` to see the raw fix as a small dot).
final class VehicleUserLocationView: MLNUserLocationAnnotationView {
    private(set) static var guiding = false
    static func setGuiding(_ on: Bool) {
        guard on != guiding else { return }
        guiding = on
        NotificationCenter.default.post(name: VehicleMarkerSettings.changed, object: nil)
    }
    private(set) static var driving = false
    static func setDriving(_ on: Bool) {
        guard on != driving else { return }
        driving = on
        NotificationCenter.default.post(name: VehicleMarkerSettings.changed, object: nil)
    }
    private let car = VehicleMarkerView(frame: .zero)
    private let dot = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 12))

    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 56, height: 56)
        car.idle = !Self.driving
        car.center = CGPoint(x: 28, y: 28)
        dot.center = CGPoint(x: 28, y: 28)
        dot.backgroundColor = Theme.puck.ui; dot.layer.cornerRadius = 6; dot.layer.borderWidth = 2; dot.layer.borderColor = UIColor.white.cgColor
        addSubview(dot); addSubview(car)
        NotificationCenter.default.addObserver(self, selector: #selector(update), name: VehicleMarkerSettings.changed, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func update() {
        car.isHidden = Self.guiding; dot.isHidden = !(Self.guiding && UserDefaults.standard.bool(forKey: "debugRawFix"))  // the raw-fix dot only for the debug tools
        car.idle = !Self.driving
        car.center = CGPoint(x: bounds.midX, y: bounds.midY); dot.center = car.center
        guard !Self.guiding else { return }
        let course = userLocation?.location?.course ?? -1
        if course >= 0 { car.turn(to: course - (mapView?.direction ?? 0)) } else { car.turn(to: -(mapView?.direction ?? 0), animated: false) }
    }
}

/// Settings: which marker and which colour, with a preview.
struct VehicleMarkerPicker: View {
    @AppStorage(VehicleMarkerSettings.kindKey) private var kind = VehicleMarkerKind.sedan.rawValue
    @AppStorage(VehicleMarkerSettings.colorKey) private var color = VehicleMarkerColor.all[0].name

    var body: some View {
        Section {
            Picker("Marker", selection: $kind) { ForEach(VehicleMarkerKind.allCases) { Text($0.title).tag($0.rawValue) } }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("marker-kind")
            HStack(spacing: 12) {
                ForEach(VehicleMarkerColor.all) { c in
                    Button { color = c.name } label: {
                        Circle().fill(Color(c.ui)).frame(width: 28, height: 28)
                            .overlay(Circle().strokeBorder(.secondary.opacity(0.5), lineWidth: 1))
                            .overlay { if c.name == color { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(c.name == "White" ? .black : .white) } }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(c.name).accessibilityAddTraits(c.name == color ? .isSelected : [])
                }
            }
            .frame(maxWidth: .infinity)
            Preview(key: "\(kind)-\(color)").frame(maxWidth: .infinity, minHeight: 64)
        } header: { Text("Your marker on the map") } footer: { Text("Generic shapes: they point the way you are heading.") }
        .onChange(of: kind) { NotificationCenter.default.post(name: VehicleMarkerSettings.changed, object: nil) }
        .onChange(of: color) { NotificationCenter.default.post(name: VehicleMarkerSettings.changed, object: nil) }
    }

    private struct Preview: UIViewRepresentable {
        let key: String  // changes with the choice, so the view is asked to update
        final class Holder: UIView {
            let marker = VehicleMarkerView(frame: .zero)
            override init(frame: CGRect) { super.init(frame: frame); addSubview(marker) }
            required init?(coder: NSCoder) { fatalError() }
            override func layoutSubviews() { super.layoutSubviews(); marker.center = CGPoint(x: bounds.midX, y: bounds.midY) }
        }
        func makeUIView(context: Context) -> Holder { Holder() }
        func updateUIView(_ v: Holder, context: Context) { v.setNeedsLayout() }
    }
}
