import MapLibre
import SwiftUI

/// The driver's own marker on the map: an arrow or a car, in a colour they pick, instead of a dot. Each is a picture rendered from a 3D
/// model (Artwork/car): the sports car from "Car Concept" (CC BY 4.0, credited in Settings > About Lowbridge > Licences), the others from our own models. No car
/// maker's name, badge or design is shown.
enum VehicleMarkerKind: String, CaseIterable, Identifiable {
    case arrow, sport, sedan, suv
    var id: String { rawValue }
    var title: String { switch self { case .arrow: "Arrow"; case .sport: "Sport"; case .sedan: "Sedan"; case .suv: "SUV" } }
}

/// Where the car is seen from: from behind, at the tilt of the guidance camera (55 to 60 degrees), or straight down, for a flat map.
enum VehicleMarkerAngle: String { case behind = "chase", above = "top"
    /// Points the picture takes on the screen, with room round the marker for its shadow.
    var size: CGSize { self == .behind ? CGSize(width: 96, height: 96) : CGSize(width: 88, height: 88) }
}

struct VehicleMarkerColor: Identifiable, Equatable {
    let name: String, hex: UInt32
    var id: String { name }
    var ui: UIColor { UIColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1) }
    /// White stands out most on the blue route line, by day and by night.
    static let standard = VehicleMarkerColor(name: "White", hex: 0xF4F6FA)
    static let all: [VehicleMarkerColor] = [
        .init(name: "Blue", hex: 0x2F6BFF), .init(name: "Red", hex: 0xE5383B), .init(name: "Green", hex: 0x1FA055),
        .init(name: "Orange", hex: 0xF08A24), .init(name: "Purple", hex: 0x7C4DFF), .init(name: "Black", hex: 0x1B1F27), standard,
    ]
}

enum VehicleMarkerSettings {
    static let kindKey = "marker.kind", colorKey = "marker.color", changed = Notification.Name("VehicleMarkerSettingsChanged")
    static var kind: VehicleMarkerKind { VehicleMarkerKind(rawValue: UserDefaults.standard.string(forKey: kindKey) ?? "") ?? .sedan }
    static var color: VehicleMarkerColor { VehicleMarkerColor.all.first { $0.name == UserDefaults.standard.string(forKey: colorKey) } ?? .standard }
    static var key: String { "\(kind.rawValue)-\(color.name)" }
}

/// The marker as a picture pointing up (the nose at the top), so a rotation by the heading turns it onto the road. By night its lamps glow.
/// `estimated`: the position is dead-reckoned, so the marker is orange, see-through and has a dashed line round it.
enum VehicleGlyph {
    static func image(kind: VehicleMarkerKind, color: VehicleMarkerColor, angle: VehicleMarkerAngle, traits: UITraitCollection, estimated: Bool) -> UIImage {
        guard let img = UIImage(named: "\(kind.rawValue)-\(angle.rawValue)-\(estimated ? "Orange" : color.name)", in: nil, compatibleWith: traits) else {
            assertionFailure("no picture for \(kind.rawValue) \(color.name)")
            return UIImage()
        }
        guard estimated else { return img }
        let r = CGRect(origin: .zero, size: angle.size)
        return UIGraphicsImageRenderer(size: r.size).image { _ in
            let around = UIBezierPath(ovalIn: r.insetBy(dx: angle == .behind ? 10 : 12, dy: angle == .behind ? 14 : 5))
            UIColor.systemOrange.withAlphaComponent(0.18).setFill(); around.fill()
            img.draw(in: r, blendMode: .normal, alpha: 0.6)
            around.lineWidth = 2.5; around.setLineDash([6, 4], count: 2, phase: 0)
            UIColor.systemOrange.setStroke(); around.stroke()
        }
    }
}

/// The marker as a view: fixed on screen in guidance (the camera turns under it, so it always points up) or turned to the heading
/// on the free map.
final class VehicleMarkerView: UIView {
    var estimated = false { didSet { if estimated != oldValue { rebuild() } } }
    /// Which way the car faces is not known yet (the start of a drive): a round dot, which points nowhere.
    var unsure = false { didSet { if unsure != oldValue { rebuild() } } }
    private var shown = 0.0
    /// Set while not driving: a plain arrow, whatever marker the driver picked for the road.
    var idle = false { didSet { if idle != oldValue { settingsChanged() } } }
    /// Seen from behind on the tilted guidance map, from above on the flat one.
    var angle = VehicleMarkerAngle.above { didSet { if angle != oldValue { settingsChanged() } } }
    private let picture = UIImageView()
    private var color: VehicleMarkerColor { idle ? VehicleMarkerColor.all[0] : VehicleMarkerSettings.color }  // the blue "you are here" arrow
    private var kind: VehicleMarkerKind { idle ? .arrow : VehicleMarkerSettings.kind }

    override init(frame: CGRect) {
        super.init(frame: CGRect(origin: .zero, size: VehicleMarkerAngle.above.size))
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
        bounds = CGRect(origin: .zero, size: angle.size)
        center = c
        rebuild()
    }

    private func rebuild() {
        picture.image = unsure && !estimated ? Self.dot : VehicleGlyph.image(kind: kind, color: color, angle: angle, traits: traitCollection, estimated: estimated)
        picture.sizeToFit()
        picture.center = CGPoint(x: bounds.midX, y: bounds.midY)
        accessibilityLabel = estimated ? "Your approximate position" : "Your position"
    }

    private static let dot = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 30)).image { c in
        c.cgContext.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: UIColor.black.withAlphaComponent(0.35).cgColor)
        UIColor.white.setFill(); c.cgContext.fillEllipse(in: CGRect(x: 3, y: 3, width: 24, height: 24))
        c.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
        UIColor.systemBlue.setFill(); c.cgContext.fillEllipse(in: CGRect(x: 7, y: 7, width: 16, height: 16))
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
/// fixed marker is the car and this is hidden, so there is one marker, not two. While the driver looks around during guidance the fixed
/// marker is gone, and this shows the position as a small dot (also always with `-debugRawFix YES`). Off the road (not driving and not
/// walking) it is a plain location dot, and nothing at all where you are the start of a route on screen, which has its own dot.
final class VehicleUserLocationView: MLNUserLocationAnnotationView {
    private(set) static var guiding = false
    static func setGuiding(_ on: Bool) {
        guard on != guiding else { return }
        guiding = on
        NotificationCenter.default.post(name: VehicleMarkerSettings.changed, object: nil)
    }
    private(set) static var lookingAround = false
    static func setLookingAround(_ on: Bool) {
        guard on != lookingAround else { return }
        lookingAround = on
        NotificationCenter.default.post(name: VehicleMarkerSettings.changed, object: nil)
    }
    private(set) static var driving = false
    static func setDriving(_ on: Bool) {
        guard on != driving else { return }
        driving = on
        NotificationCenter.default.post(name: VehicleMarkerSettings.changed, object: nil)
    }
    private(set) static var idle = false
    private(set) static var routeStart: CLLocationCoordinate2D?  // of a route on screen that is not being driven
    static func setIdle(_ on: Bool, routeStart start: CLLocationCoordinate2D?) {
        guard on != idle || start?.latitude != routeStart?.latitude || start?.longitude != routeStart?.longitude else { return }
        (idle, routeStart) = (on, start)
        NotificationCenter.default.post(name: VehicleMarkerSettings.changed, object: nil)
    }
    private let car = VehicleMarkerView(frame: .zero)
    private let dot = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 12))
    private let here = UIView(frame: CGRect(x: 0, y: 0, width: 18, height: 18))

    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 56, height: 56)
        car.idle = !Self.driving
        car.center = CGPoint(x: 28, y: 28)
        dot.center = CGPoint(x: 28, y: 28)
        dot.backgroundColor = Theme.puck.ui; dot.layer.cornerRadius = 6; dot.layer.borderWidth = 2; dot.layer.borderColor = UIColor.white.cgColor
        here.center = dot.center
        here.backgroundColor = .systemBlue; here.layer.cornerRadius = 9; here.layer.borderWidth = 3; here.layer.borderColor = UIColor.white.cgColor
        here.layer.shadowColor = UIColor.black.cgColor; here.layer.shadowOpacity = 0.3; here.layer.shadowRadius = 3; here.layer.shadowOffset = CGSize(width: 0, height: 1)
        here.isHidden = true
        addSubview(dot); addSubview(here); addSubview(car)
        NotificationCenter.default.addObserver(self, selector: #selector(update), name: VehicleMarkerSettings.changed, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func update() {
        let plain = Self.idle && !Self.guiding
        car.isHidden = Self.guiding || plain; here.isHidden = !plain || Self.routeStart.map(atStart) == true; dot.isHidden = !(Self.guiding && (Self.lookingAround || UserDefaults.standard.bool(forKey: "debugRawFix")))
        car.idle = !Self.driving
        car.center = CGPoint(x: bounds.midX, y: bounds.midY); dot.center = car.center; here.center = car.center
        guard !Self.guiding else { return }
        let course = userLocation?.location?.course ?? -1
        if course >= 0 { car.turn(to: course - (mapView?.direction ?? 0)) } else { car.turn(to: -(mapView?.direction ?? 0), animated: false) }
    }

    /// Within 40 m of the previewed route's start, or with no fix to compare.
    private func atStart(_ start: CLLocationCoordinate2D) -> Bool {
        guard let l = userLocation?.location else { return true }
        return l.distance(from: CLLocation(latitude: start.latitude, longitude: start.longitude)) < 40
    }
}

/// Settings: which marker and which colour, with a preview.
struct VehicleMarkerPicker: View {
    @AppStorage(VehicleMarkerSettings.kindKey) private var kind = VehicleMarkerKind.sedan.rawValue
    @AppStorage(VehicleMarkerSettings.colorKey) private var color = VehicleMarkerColor.standard.name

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
            Preview(key: "\(kind)-\(color)").frame(maxWidth: .infinity, minHeight: 100)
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
