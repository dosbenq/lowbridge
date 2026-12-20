import LowbridgeSketch
import MapLibre
import SwiftUI

// Pen mode (PL-1): draw a freehand stroke on the map, get a simplified polyline in the `lowbridge.sketch.v1` format that PL-2
// consumes. Capture and the map layers are here; the maths (dedupe, Ramer-Douglas-Peucker, JSON) is `app/Sketch` (tested there).

/// What the map needs from pen mode (a part of `MapView.RouteOverlay`).
struct PenOverlay {
    var enabled = false
    var raw: [CLLocationCoordinate2D] = []  // the stroke as drawn, faint
    var line: [CLLocationCoordinate2D] = []  // the simplified polyline, bold, with its vertices
    var version = 0
    var onStroke: ([CLLocationCoordinate2D]) -> Void = { _ in }
}

@MainActor @Observable
final class SketchPen {
    static let shared = SketchPen()
    /// `-pen YES` starts in pen mode (screenshots and tests).
    var active = ProcessInfo.processInfo.arguments.contains("-pen")
    var name = "Sketch"
    var toleranceMetres = StrokeSimplifier.defaultToleranceMetres { didSet { simplify() } }
    private(set) var raw: [CLLocationCoordinate2D] = []
    private(set) var simplified: [SketchPoint] = []
    private(set) var version = 0
    private(set) var savedURL: URL?
    private(set) var note: String?

    var overlay: PenOverlay {
        PenOverlay(enabled: active, raw: raw, line: simplified.map { .init(latitude: $0.lat, longitude: $0.lon) }, version: version,
                   onStroke: { SketchPen.shared.finish($0) })
    }

    func finish(_ stroke: [CLLocationCoordinate2D]) {
        raw = stroke
        savedURL = nil
        simplify()
        if let first = simplified.first, simplified.count < 2 || simplified.allSatisfy({ $0 == first }) {  // a tap, or a loop smaller than the tolerance
            simplified = []
            version += 1
            note = "Draw a longer line"
        } else { note = nil }
    }

    func clear() { raw = []; simplified = []; savedURL = nil; note = nil; version += 1 }

    /// Writes `Documents/sketches/<name>.json` and returns it.
    @discardableResult func save() -> URL? {
        let title = name.trimmingCharacters(in: .whitespaces).isEmpty ? "Sketch" : name.trimmingCharacters(in: .whitespaces)
        do {
            let dir = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("sketches")
            let url = dir.appendingPathComponent(SketchFile.fileName(for: title))
            try SketchFile(name: title, points: simplified).write(to: url)
            savedURL = url
            note = "Saved \(url.lastPathComponent)"
            print("PEN_SAVED \(url.lastPathComponent) raw=\(raw.count) points=\(simplified.count) tolerance=\(Int(toleranceMetres))m")
            return url
        } catch {
            note = "Could not save: \(error)"
            return nil
        }
    }

    /// `-penDemo YES` (with `-pen YES`): feeds a wobbly stroke through `finish` where a finger would, and saves it, for screenshots on a
    /// simulator that cannot be touched from a script. The touch path itself (`PenGesture`) is not exercised.
    func launchDemo() {
        guard ProcessInfo.processInfo.arguments.contains("-penDemo") else { return }
        let stroke = (0...240).map { i -> CLLocationCoordinate2D in
            let t = Double(i) / 240
            return .init(latitude: 35.78 + 0.12 * sin(t * 5.5) + 0.0004 * sin(Double(i) * 1.9), longitude: -78.95 + 0.4 * t + 0.0004 * cos(Double(i) * 2.3))
        }
        active = true
        finish(stroke)
        save()
    }

    private func simplify() {
        simplified = StrokeSimplifier.simplify(raw.map { SketchPoint(lat: $0.latitude, lon: $0.longitude) }, toleranceMetres: toleranceMetres)
        savedURL = nil
        version += 1
    }
}

/// Follows one finger and reports its screen points; a second finger cancels the stroke.
final class PenGesture: UIGestureRecognizer {
    private(set) var pending: [CGPoint] = []
    func drain() -> [CGPoint] { defer { pending = [] }; return pending }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = touches.first, numberOfTouches == 1 else { state = state == .possible ? .failed : .cancelled; return }
        pending = [t.location(in: view)]
        state = .began
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard numberOfTouches == 1, let t = touches.first else { state = .cancelled; return }
        pending += (event.coalescedTouches(for: t) ?? [t]).map { $0.location(in: view) }
        state = .changed
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let t = touches.first { pending.append(t.location(in: view)) }
        state = .ended
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .cancelled }
    override func reset() { pending = [] }
}

/// The map side: the gesture, the live line and the two layers (the style reload of a look switch drops them, so `install` runs again).
final class PenMapLayer {
    private let gesture = PenGesture()
    private var live: [CLLocationCoordinate2D] = []
    private var drawn = PenOverlay()  // what the committed sketch looks like, for a cancelled stroke
    private weak var map: MLNMapView?
    private var onStroke: ([CLLocationCoordinate2D]) -> Void = { _ in }

    init(target: Any, action: Selector) {
        gesture.addTarget(target, action: action)
        gesture.cancelsTouchesInView = false
    }

    var recognizer: UIGestureRecognizer { gesture }

    func setEnabled(_ on: Bool, _ map: MLNMapView, onStroke: @escaping ([CLLocationCoordinate2D]) -> Void) {
        self.map = map
        self.onStroke = onStroke
        guard on != (gesture.view != nil) else { return }
        if on { map.addGestureRecognizer(gesture) } else { map.removeGestureRecognizer(gesture); live = [] }
        // The finger draws, so the map holds still. Leave pen mode to pan or zoom.
        map.isScrollEnabled = !on; map.isZoomEnabled = !on; map.isRotateEnabled = !on; map.isPitchEnabled = !on
    }

    func handle(_ g: PenGesture, _ map: MLNMapView) {
        let coords = g.drain().map { map.convert($0, toCoordinateFrom: map) }
        switch g.state {
        case .began: live = coords; showLive(map)
        case .changed: live += coords; showLive(map)
        case .ended: live += coords; let s = live; live = []; onStroke(s)
        default: live = []; if let style = map.style { draw(style, drawn) }  // cancelled: back to the committed sketch
        }
    }

    private func showLive(_ map: MLNMapView) {
        guard let src = map.style?.source(withIdentifier: "pen") as? MLNShapeSource else { return }
        src.shape = Self.shapes(raw: live, line: [])
    }

    static func install(_ style: MLNStyle) {
        let src = MLNShapeSource(identifier: "pen", shape: nil, options: nil)
        style.addSource(src)
        func line(_ id: String, _ role: String, _ color: UIColor, _ width: Double, _ opacity: Double) {
            let l = MLNLineStyleLayer(identifier: id, source: src)
            l.predicate = NSPredicate(format: "role == %@", role)
            l.lineColor = NSExpression(forConstantValue: color)
            l.lineWidth = NSExpression(forConstantValue: width)
            l.lineOpacity = NSExpression(forConstantValue: opacity)
            l.lineCap = NSExpression(forConstantValue: "round")
            l.lineJoin = NSExpression(forConstantValue: "round")
            style.addLayer(l)
        }
        line("pen-raw", "raw", UIColor(red: 1, green: 0.42, blue: 0, alpha: 1), 3, 0.55)
        line("pen-line", "line", UIColor(red: 1, green: 0.42, blue: 0, alpha: 1), 5, 1)
        let dots = MLNCircleStyleLayer(identifier: "pen-vertex", source: src)
        dots.predicate = NSPredicate(format: "role == %@", "vertex")
        dots.circleRadius = NSExpression(forConstantValue: 5)
        dots.circleColor = NSExpression(forConstantValue: UIColor.white)
        dots.circleStrokeColor = NSExpression(forConstantValue: UIColor(red: 1, green: 0.42, blue: 0, alpha: 1))
        dots.circleStrokeWidth = NSExpression(forConstantValue: 2.5)
        style.addLayer(dots)
    }

    static func shapes(raw: [CLLocationCoordinate2D], line: [CLLocationCoordinate2D]) -> MLNShapeCollectionFeature {
        var out: [MLNShape & MLNFeature] = []
        func poly(_ c: [CLLocationCoordinate2D], _ role: String) {
            guard c.count > 1 else { return }
            var c = c
            let f = MLNPolylineFeature(coordinates: &c, count: UInt(c.count))
            f.attributes = ["role": role]
            out.append(f)
        }
        poly(raw, "raw")
        poly(line, "line")
        for c in line { let f = MLNPointFeature(); f.coordinate = c; f.attributes = ["role": "vertex"]; out.append(f) }
        return MLNShapeCollectionFeature(shapes: out)
    }

    func draw(_ style: MLNStyle, _ pen: PenOverlay) {
        drawn = pen
        (style.source(withIdentifier: "pen") as? MLNShapeSource)?.shape = Self.shapes(raw: pen.raw, line: pen.line)
    }
}

/// The pen button (top-right column).
struct PenButton: View {
    var pen: SketchPen
    var body: some View {
        Button { withAnimation { pen.active.toggle() } } label: {
            Image(systemName: "pencil.tip")
                .font(.title3)
                .foregroundStyle(pen.active ? .white : Theme.go.color)
                .frame(minWidth: Theme.Size.minTap, minHeight: Theme.Size.minTap)
                .background(pen.active ? AnyShapeStyle(Theme.goFill.color) : AnyShapeStyle(.ultraThinMaterial), in: .circle)
        }
        .accessibilityIdentifier("pen-button")
        .accessibilityLabel(pen.active ? "Leave pen mode" : "Draw a route sketch")
    }
}

/// Bottom panel while pen mode is on: tolerance, point counts, clear and save.
struct SketchPenPanel: View {
    @Bindable var pen: SketchPen
    var body: some View {
        if pen.active {
            VStack(alignment: .leading, spacing: 8) {
                if pen.raw.isEmpty {
                    Text("Draw a line on the map with one finger").font(Theme.Text.cue)
                } else {
                    Text("\(pen.raw.count) touches → \(pen.simplified.count) points").font(Theme.Text.cue).monospacedDigit()
                        .accessibilityIdentifier("pen-counts")
                }
                HStack {
                    Text("Detail").font(.caption)
                    Slider(value: $pen.toleranceMetres, in: 10...500, step: 10)
                    Text("\(Int(pen.toleranceMetres)) m").font(.caption.monospacedDigit()).frame(width: 52, alignment: .trailing)
                }
                HStack {
                    TextField("Name", text: $pen.name).textFieldStyle(.roundedBorder)
                    Button("Clear") { pen.clear() }.disabled(pen.raw.isEmpty)
                    Button("Save") { pen.save() }.buttonStyle(.borderedProminent).disabled(pen.simplified.count < 2)
                        .accessibilityIdentifier("pen-save")
                    if let url = pen.savedURL { ShareLink(item: url) { Image(systemName: "square.and.arrow.up") } }
                }
                if let note = pen.note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(12)
            .background(.regularMaterial, in: .rect(cornerRadius: 14))
            .padding(.horizontal, 8)
        }
    }
}
