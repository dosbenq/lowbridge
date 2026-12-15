import MapLibre
import UIKit

/// The CarPlay window's map: the phone's current look, drawn from the same offline tiles, with the live route.
final class CarMapViewController: UIViewController, MLNMapViewDelegate {
    private(set) var map: MLNMapView!
    private var line: [CLLocationCoordinate2D] = [], nextIndex: Int?, start: CLLocationCoordinate2D?, end: CLLocationCoordinate2D?
    private var look: Look { Look(rawValue: UserDefaults.standard.string(forKey: "look") ?? "") ?? .classic }
    private var shown: (look: Look, dark: Bool)?  // what the loaded style draws; nil while blank

    override func viewDidLoad() {
        super.viewDidLoad()
        let dark = traitCollection.userInterfaceStyle == .dark
        map = MLNMapView(frame: view.bounds, styleURL: look.url(dark: dark))
        shown = (look, dark)
        map.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        map.delegate = self
        map.minimumZoomLevel = 5
        map.maximumZoomLevel = 19
        map.showsUserLocation = true
        map.attributionButton.isHidden = true  // CarPlay screens take no taps on map chrome; credits stay on the phone
        map.logoView.isHidden = true
        map.compassView.compassVisibility = .hidden
        map.setCenter(CLLocationCoordinate2D(latitude: 35.85, longitude: -78.75), zoomLevel: 9, animated: false)
        view.addSubview(map)
        observeRegionChanges()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (vc: Self, _) in  // car day / night mode, in place (LB-078)
            let dark = vc.traitCollection.userInterfaceStyle == .dark
            vc.map.show(vc.look, dark: dark, after: vc.shown)
            vc.shown = (vc.look, dark)
        }
    }

    /// A region update or delete (#133): let go of the tiles file while it is replaced, then draw the new one.
    private func observeRegionChanges() {
        NotificationCenter.default.addObserver(forName: .mapDataClosing, object: nil, queue: .main) { [weak self] _ in
            let blank = URL.cachesDirectory.appending(path: "style-blank.json")
            try? Data(#"{"version":8,"sources":{},"layers":[]}"#.utf8).write(to: blank)
            self?.map.styleURL = blank
            self?.shown = nil
        }
        NotificationCenter.default.addObserver(forName: .mapDataOpened, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            let dark = traitCollection.userInterfaceStyle == .dark
            map.styleURL = look.url(dark: dark)
            shown = (look, dark)
        }
    }

    func mapView(_ map: MLNMapView, didFinishLoading style: MLNStyle) { draw() }

    func show(line: [CLLocationCoordinate2D], next: Int?, start: CLLocationCoordinate2D?, end: CLLocationCoordinate2D?) {
        (self.line, nextIndex, self.start, self.end) = (line, next, start, end)
        draw()
    }

    private func draw() {
        guard let style = map?.style else { return }
        RouteSource.apply(style, line: line, next: nextIndex, start: start, end: end)
    }

    /// Fits the route inside the area the CarPlay template leaves free (the safe area).
    func overview() {
        map.userTrackingMode = .none
        guard let first = line.first else { return }
        var b = MLNCoordinateBounds(sw: first, ne: first)
        for c in line {
            b.sw.latitude = min(b.sw.latitude, c.latitude); b.sw.longitude = min(b.sw.longitude, c.longitude)
            b.ne.latitude = max(b.ne.latitude, c.latitude); b.ne.longitude = max(b.ne.longitude, c.longitude)
        }
        let s = view.safeAreaInsets
        map.setVisibleCoordinateBounds(b, edgePadding: UIEdgeInsets(top: s.top + 20, left: s.left + 20, bottom: s.bottom + 20, right: s.right + 20),
                                       animated: true, completionHandler: nil)
    }

    /// Guidance view: tilted, looking along the route from its start, until the first fix moves it (`track`).
    func follow() {
        guard line.count > 1 else { return }
        let (a, b) = (line[0], line[min(3, line.count - 1)])
        let heading = atan2((b.longitude - a.longitude) * cos(a.latitude * .pi / 180), b.latitude - a.latitude) * 180 / .pi
        map.setCamera(MLNMapCamera(lookingAtCenter: a, altitude: 600, pitch: 45, heading: heading), animated: true)
    }

    /// Live guidance: follow the snapped position, heading up.
    func track(_ c: CLLocationCoordinate2D, heading: Double) {
        map.setCamera(MLNMapCamera(lookingAtCenter: c, altitude: 600, pitch: 45, heading: heading), withDuration: 1,
                      animationTimingFunction: CAMediaTimingFunction(name: .linear))
    }

    func zoom(by d: Double) { map.setZoomLevel(map.zoomLevel + d, animated: true) }
}
