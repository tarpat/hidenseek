import MapKit
import SwiftUI

/// Why a finger-drawn outline couldn't be used.
enum DrawIssue: String, Error {
    case tooShort = "That stroke was too short. Draw all the way around the area."
    case crosses = "Your outline crosses itself. Draw it again as one loop."
}

/// Asks the draw map to move (for "Go to my location").
struct RegionRequest: Equatable {
    let id = UUID()
    let region: MKCoordinateRegion
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

/// A map you draw on with one finger. Two fingers move the map and pinch zooms.
/// SwiftUI's Map can't tell one finger from two, so this wraps MKMapView: its own one-finger
/// scrolling is turned off, a one-finger pan draws, and a two-finger pan moves the map.
struct DrawMapView: UIViewRepresentable {
    var outline: [CLLocationCoordinate2D]
    var initialRegion: MKCoordinateRegion?
    var request: RegionRequest?
    var onRegionChange: (MKCoordinateRegion) -> Void
    var onDrawn: (Result<[CLLocationCoordinate2D], DrawIssue>) -> Void

    static let maxPoints = 50

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MKMapView {
        let c = context.coordinator
        let map = MKMapView()
        map.delegate = c
        map.showsUserLocation = true
        map.isScrollEnabled = false  // one finger draws instead
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.isZoomEnabled = true  // pinch and double-tap
        if let initialRegion {
            map.setRegion(initialRegion, animated: false)
        } else {
            map.setUserTrackingMode(.follow, animated: false)
        }

        let draw = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.draw(_:)))
        draw.maximumNumberOfTouches = 1
        draw.delegate = c
        map.addGestureRecognizer(draw)

        let move = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.move(_:)))
        move.minimumNumberOfTouches = 2
        move.delegate = c
        map.addGestureRecognizer(move)

        c.map = map
        c.drawGesture = draw
        c.show(outline: outline)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let c = context.coordinator
        c.parent = self
        if let request, request.id != c.lastRequest {
            c.lastRequest = request.id
            map.setRegion(request.region, animated: true)
        }
        c.show(outline: outline)
    }

    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var parent: DrawMapView
        weak var map: MKMapView?
        weak var drawGesture: UIPanGestureRecognizer?
        var lastRequest: UUID?
        private var stroke: [CGPoint] = []
        private var strokeLine: MKPolyline?
        private var outlinePolygon: MKPolygon?
        private var shownOutline: [Double] = []

        init(_ parent: DrawMapView) { self.parent = parent }

        // MARK: Gestures

        @objc func draw(_ g: UIPanGestureRecognizer) {
            guard let map else { return }
            switch g.state {
            case .began:
                map.setUserTrackingMode(.none, animated: false)
                stroke = [g.location(in: map)]
            case .changed:
                guard g.numberOfTouches == 1 else { return cancelStroke() }  // a second finger: they meant to move the map
                let p = g.location(in: map)
                if let last = stroke.last, hypot(p.x - last.x, p.y - last.y) >= 3 {
                    stroke.append(p)
                    showStroke()
                }
            case .ended:
                finishStroke()
            default:
                cancelStroke()
            }
        }

        @objc func move(_ g: UIPanGestureRecognizer) {
            guard let map else { return }
            if g.state == .began {
                cancelStroke()
                map.setUserTrackingMode(.none, animated: false)
            }
            guard g.state == .changed else { return }
            let t = g.translation(in: map)
            let mid = CGPoint(x: map.bounds.midX - t.x, y: map.bounds.midY - t.y)
            map.setCenter(map.convert(mid, toCoordinateFrom: map), animated: false)
            g.setTranslation(.zero, in: map)
        }

        /// Let the two-finger move run alongside MapKit's pinch zoom.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            g !== drawGesture
        }

        // MARK: Strokes

        private func cancelStroke() {
            stroke = []
            if let strokeLine { map?.removeOverlay(strokeLine) }
            strokeLine = nil
            // Reset the draw gesture so the rest of this touch doesn't keep drawing.
            if let drawGesture, drawGesture.state == .changed || drawGesture.state == .began {
                drawGesture.isEnabled = false
                drawGesture.isEnabled = true
            }
        }

        private func showStroke() {
            guard let map else { return }
            let coords = stroke.map { map.convert($0, toCoordinateFrom: map) }
            let line = MKPolyline(coordinates: coords, count: coords.count)
            if let strokeLine { map.removeOverlay(strokeLine) }
            map.addOverlay(line)
            strokeLine = line
        }

        private func finishStroke() {
            guard let map else { return }
            let raw = stroke
            cancelStroke()
            let pts = Self.simplify(raw, maxPoints: DrawMapView.maxPoints)
            let extent = raw.reduce(into: CGRect.null) { $0 = $0.union(CGRect(origin: $1, size: .zero)) }
            guard pts.count >= 3, extent.width > 30 || extent.height > 30 else {
                parent.onDrawn(.failure(.tooShort))
                return
            }
            guard !Self.selfIntersects(pts) else {
                parent.onDrawn(.failure(.crosses))
                return
            }
            parent.onDrawn(.success(pts.map { map.convert($0, toCoordinateFrom: map) }))
        }

        func show(outline: [CLLocationCoordinate2D]) {
            guard let map else { return }
            let key = outline.flatMap { [$0.latitude, $0.longitude] }
            guard key != shownOutline else { return }
            shownOutline = key
            if let outlinePolygon { map.removeOverlay(outlinePolygon) }
            outlinePolygon = nil
            guard outline.count >= 3 else { return }
            let polygon = MKPolygon(coordinates: outline, count: outline.count)
            map.addOverlay(polygon)
            outlinePolygon = polygon
        }

        // MARK: Map delegate

        func mapView(_ map: MKMapView, regionDidChangeAnimated animated: Bool) {
            let region = map.region
            DispatchQueue.main.async { self.parent.onRegionChange(region) }
        }

        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let polygon = overlay as? MKPolygon {
                let r = MKPolygonRenderer(polygon: polygon)
                r.fillColor = UIColor.systemOrange.withAlphaComponent(0.15)
                r.strokeColor = .systemOrange
                r.lineWidth = 3
                return r
            }
            if let line = overlay as? MKPolyline {
                let r = MKPolylineRenderer(polyline: line)
                r.strokeColor = .systemOrange
                r.lineWidth = 4
                r.lineCap = .round
                r.lineJoin = .round
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        // MARK: Geometry (screen points)

        /// Ramer-Douglas-Peucker, loosening the tolerance until the outline fits in `maxPoints` corners.
        /// The outline closes itself, so a final point that lands back near the start is dropped.
        static func simplify(_ pts: [CGPoint], maxPoints: Int) -> [CGPoint] {
            guard pts.count > 2 else { return pts }
            var epsilon: CGFloat = 2
            var out = rdp(pts, epsilon)
            while out.count > maxPoints {
                epsilon *= 1.4
                out = rdp(pts, epsilon)
            }
            if out.count > 3, let first = out.first, let last = out.last, hypot(first.x - last.x, first.y - last.y) < 24 {
                out.removeLast()
            }
            return out
        }

        private static func rdp(_ pts: [CGPoint], _ epsilon: CGFloat) -> [CGPoint] {
            guard pts.count > 2, let a = pts.first, let b = pts.last else { return pts }
            var maxD: CGFloat = 0
            var index = 0
            for i in 1..<(pts.count - 1) {
                let d = distance(pts[i], a, b)
                if d > maxD {
                    maxD = d
                    index = i
                }
            }
            guard maxD > epsilon else { return [a, b] }
            let left = rdp(Array(pts[...index]), epsilon)
            let right = rdp(Array(pts[index...]), epsilon)
            return left.dropLast() + right
        }

        private static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            let dx = b.x - a.x
            let dy = b.y - a.y
            let len2 = dx * dx + dy * dy
            guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
            let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
            return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
        }

        /// True if any two non-adjacent edges of the closed outline cross (the server checks too).
        static func selfIntersects(_ pts: [CGPoint]) -> Bool {
            let n = pts.count
            func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
            for i in 0..<n {
                let a = pts[i]
                let b = pts[(i + 1) % n]
                for j in (i + 1)..<n where (j + 1) % n != i && (i + 1) % n != j {
                    let c = pts[j]
                    let d = pts[(j + 1) % n]
                    if cross(c, d, a) * cross(c, d, b) < 0 && cross(a, b, c) * cross(a, b, d) < 0 { return true }
                }
            }
            return false
        }
    }
}
