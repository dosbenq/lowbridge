import MapLibre
import SwiftUI

/// The driver's own marker on the map: an arrow or a generic sedan / SUV seen from above, in a colour they pick, instead of a dot.
/// No make or model is drawn: the shapes are generic on purpose (no maker's name, badge or trade dress).
enum VehicleMarkerKind: String, CaseIterable, Identifiable {
    case arrow, sedan, suv
    var id: String { rawValue }
    var title: String { switch self { case .arrow: "Arrow"; case .sedan: "Sedan"; case .suv: "SUV" } }
    /// Points on the screen (width, length) at the default size.
    var size: CGSize { switch self { case .arrow: CGSize(width: 30, height: 34); case .sedan: CGSize(width: 24, height: 48); case .suv: CGSize(width: 27, height: 50) } }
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
        let glass = CAShapeLayer()
        glass.frame = r
        let g = UIBezierPath()
        let w = s.width, h = s.height
        g.append(UIBezierPath(roundedRect: CGRect(x: w * 0.18, y: h * 0.20, width: w * 0.64, height: h * 0.17), cornerRadius: 3))  // windscreen
        g.append(UIBezierPath(roundedRect: CGRect(x: w * 0.2, y: h * (kind == .suv ? 0.74 : 0.70), width: w * 0.6, height: h * 0.1), cornerRadius: 2.5))  // rear window
        glass.path = g.cgPath
        glass.fillColor = UIColor(white: 0.08, alpha: 0.6).cgColor
        return [body, glass]
    }

    private static func bodyPath(_ kind: VehicleMarkerKind, _ s: CGSize) -> UIBezierPath {
        let w = s.width, h = s.height
        switch kind {
        case .arrow:
            let p = UIBezierPath()
            p.move(to: CGPoint(x: w / 2, y: 0)); p.addLine(to: CGPoint(x: w, y: h)); p.addLine(to: CGPoint(x: w / 2, y: h * 0.74)); p.addLine(to: CGPoint(x: 0, y: h))
            p.close(); p.lineJoinStyle = .round
            return p
        case .sedan:  // a tapered nose and tail
            let p = UIBezierPath()
            p.move(to: CGPoint(x: w * 0.5, y: 0))
            p.addCurve(to: CGPoint(x: w, y: h * 0.22), controlPoint1: CGPoint(x: w * 0.85, y: 0), controlPoint2: CGPoint(x: w, y: h * 0.08))
            p.addLine(to: CGPoint(x: w, y: h * 0.82))
            p.addCurve(to: CGPoint(x: w * 0.5, y: h), controlPoint1: CGPoint(x: w, y: h * 0.95), controlPoint2: CGPoint(x: w * 0.85, y: h))
            p.addCurve(to: CGPoint(x: 0, y: h * 0.82), controlPoint1: CGPoint(x: w * 0.15, y: h), controlPoint2: CGPoint(x: 0, y: h * 0.95))
            p.addLine(to: CGPoint(x: 0, y: h * 0.22))
            p.addCurve(to: CGPoint(x: w * 0.5, y: 0), controlPoint1: CGPoint(x: 0, y: h * 0.08), controlPoint2: CGPoint(x: w * 0.15, y: 0))
            p.close()
            return p
        case .suv:  // boxier, a squared tail
            let p = UIBezierPath(roundedRect: CGRect(origin: .zero, size: s), byRoundingCorners: [.topLeft, .topRight], cornerRadii: CGSize(width: w * 0.42, height: h * 0.16))
            p.append(UIBezierPath(roundedRect: CGRect(x: 0, y: h * 0.5, width: w, height: h * 0.5), byRoundingCorners: [.bottomLeft, .bottomRight], cornerRadii: CGSize(width: 5, height: 5)))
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
