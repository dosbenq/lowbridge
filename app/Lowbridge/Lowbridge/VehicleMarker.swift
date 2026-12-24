import MapLibre
import SwiftUI

/// The driver's own marker on the map: an arrow or a generic sedan / SUV, in a colour they pick, instead of a dot.
/// The cars are pictures rendered from our own 3D models (Artwork/car). No make or model is drawn: the shapes are generic on purpose (no
/// maker's name, badge or trade dress).
enum VehicleMarkerKind: String, CaseIterable, Identifiable {
    case arrow, sedan, suv
    var id: String { rawValue }
    var title: String { switch self { case .arrow: "Arrow"; case .sedan: "Sedan"; case .suv: "SUV" } }
    /// Points the marker takes on the screen. The car pictures have room round the car for its shadow.
    func size(_ view: VehicleMarkerAngle) -> CGSize {
        guard self != .arrow else { return CGSize(width: 30, height: 34) }
        return view == .behind ? CGSize(width: 88, height: 88) : CGSize(width: 80, height: 80)
    }
}

/// Where the car is seen from: from behind, at the tilt of the guidance camera (55 to 60 degrees), or straight down, for a flat map.
enum VehicleMarkerAngle: String { case behind = "chase", above = "top" }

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

/// The marker as a picture pointing up (the nose at the top), so a rotation by the heading turns it onto the road.
/// `estimated`: the position is dead-reckoned, so the marker is orange, see-through and has a dashed line round it.
enum VehicleGlyph {
    static func image(kind: VehicleMarkerKind, color: VehicleMarkerColor, angle: VehicleMarkerAngle, ring: UIColor, estimated: Bool) -> UIImage {
        kind == .arrow ? arrow(color: color.ui, ring: ring, estimated: estimated) : car(kind, color, angle, estimated)
    }

    private static func car(_ kind: VehicleMarkerKind, _ color: VehicleMarkerColor, _ angle: VehicleMarkerAngle, _ estimated: Bool) -> UIImage {
        guard let img = UIImage(named: "\(kind.rawValue)-\(angle.rawValue)-\(estimated ? "Orange" : color.name)") else { return UIImage() }
        guard estimated else { return img }
        let r = CGRect(origin: .zero, size: kind.size(angle))
        return UIGraphicsImageRenderer(size: r.size).image { _ in
            let around = UIBezierPath(ovalIn: r.insetBy(dx: angle == .behind ? 8 : 14, dy: angle == .behind ? 12 : 3))
            UIColor.systemOrange.withAlphaComponent(0.18).setFill(); around.fill()
            img.draw(in: r, blendMode: .normal, alpha: 0.6)
            around.lineWidth = 2.5; around.setLineDash([6, 4], count: 2, phase: 0)
            UIColor.systemOrange.setStroke(); around.stroke()
        }
    }

    /// The arrow, with room round it for its shadow.
    private static func arrow(color: UIColor, ring: UIColor, estimated: Bool) -> UIImage {
        let pad: CGFloat = 6, s = VehicleMarkerKind.arrow.size(.above)
        let body = CAShapeLayer()
        body.frame = CGRect(origin: .zero, size: s)
        let p = UIBezierPath(), w = s.width, h = s.height
        p.move(to: CGPoint(x: w / 2, y: 0)); p.addLine(to: CGPoint(x: w, y: h)); p.addLine(to: CGPoint(x: w / 2, y: h * 0.74)); p.addLine(to: CGPoint(x: 0, y: h))
        p.close()
        body.path = p.cgPath
        body.fillColor = (estimated ? UIColor.systemOrange.withAlphaComponent(0.75) : color).cgColor
        body.strokeColor = ring.cgColor
        body.lineWidth = 2.5
        body.lineDashPattern = estimated ? [4, 3] : nil
        body.shadowColor = UIColor.black.cgColor; body.shadowOpacity = 0.35; body.shadowRadius = 3; body.shadowOffset = CGSize(width: 0, height: 1)
        return UIGraphicsImageRenderer(size: CGSize(width: w + pad * 2, height: h + pad * 2)).image { ctx in
            ctx.cgContext.translateBy(x: pad, y: pad)
            body.render(in: ctx.cgContext)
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
    /// Seen from behind on the tilted guidance map, from above on the flat one.
    var angle = VehicleMarkerAngle.above { didSet { if angle != oldValue { settingsChanged() } } }
    private let picture = UIImageView()
    private var kind: VehicleMarkerKind { idle ? .arrow : VehicleMarkerSettings.kind }

    override init(frame: CGRect) {
        super.init(frame: CGRect(origin: .zero, size: VehicleMarkerSettings.kind.size(.above)))
        picture.contentMode = .center
        addSubview(picture)
        isUserInteractionEnabled = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: VehicleMarkerView, _) in v.rebuild() }
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: VehicleMarkerSettings.changed, object: nil)
        rebuild()
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func settingsChanged() {
        let c = center
        bounds = CGRect(origin: .zero, size: kind.size(angle))
        center = c
        rebuild()
    }

    private func rebuild() {
        let ring = Theme.puckRing.ui.resolvedColor(with: traitCollection)
        picture.image = VehicleGlyph.image(kind: kind, color: VehicleMarkerSettings.color, angle: angle, ring: ring, estimated: estimated)
        picture.sizeToFit()
        picture.center = CGPoint(x: bounds.midX, y: bounds.midY)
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
            Preview(key: "\(kind)-\(color)").frame(maxWidth: .infinity, minHeight: 92)
        } header: { Text("Your marker on the map") } footer: { Text("Generic shapes: they point the way you are heading.") }
        .onChange(of: kind) { NotificationCenter.default.post(name: VehicleMarkerSettings.changed, object: nil) }
        .onChange(of: color) { NotificationCenter.default.post(name: VehicleMarkerSettings.changed, object: nil) }
    }

    private struct Preview: UIViewRepresentable {
        let key: String  // changes with the choice, so the view is asked to update
        final class Holder: UIView {
            let marker = VehicleMarkerView(frame: .zero)
            override init(frame: CGRect) { super.init(frame: frame); marker.angle = .behind; addSubview(marker) }
            required init?(coder: NSCoder) { fatalError() }
            override func layoutSubviews() { super.layoutSubviews(); marker.center = CGPoint(x: bounds.midX, y: bounds.midY) }
        }
        func makeUIView(context: Context) -> Holder { Holder() }
        func updateUIView(_ v: Holder, context: Context) { v.setNeedsLayout() }
    }
}
