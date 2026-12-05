import MapKit
import SwiftUI

/// Leader's play-area editor: a circle, a rectangle (tap two opposite corners, then drag a corner
/// to resize or the middle handle to move it) or a drawn boundary (tap to place each corner).
/// Circles save as you edit; rectangles and drawn shapes save with the Save button, so other
/// players aren't spammed with a change for every tap.
struct GeofenceEditorView: View, Equatable {
    @Environment(GameClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var shape: AreaShape
    @State private var center: CLLocationCoordinate2D?
    @State private var radius: Double
    @State private var corners: [CLLocationCoordinate2D]  // rectangle: up to 2 opposite corners
    @State private var points: [CLLocationCoordinate2D]  // drawn boundary
    @State private var rectDrag: RectDrag?  // the rectangle as it was when the current drag began
    @State private var dirty = false
    @State private var camera: MapCameraPosition
    @State private var locating = false
    @State private var locationError = false

    private let hadArea: Bool

    static let maxPoints = 50
    /// With no area yet, the editor opens on about a 1 mile × 1 mile view around you.
    static let startSpanM: Double = 1609

    /// `settings` is only read once, to seed the editor. Treating every copy as equal stops the
    /// editor (and its map) from re-rendering each time the server sends new game state.
    static func == (_: Self, _: Self) -> Bool { true }

    init(settings s: GameSettings) {
        _shape = State(initialValue: s.areaShape)
        _center = State(initialValue: s.areaShape == .circle ? s.center?.coordinate : nil)
        _radius = State(initialValue: min(3000, max(50, s.radiusM)))
        let poly = (s.polygon ?? []).map(\.coordinate)
        _corners = State(initialValue: s.areaShape == .rectangle && poly.count == 4 ? [poly[0], poly[2]] : [])
        _points = State(initialValue: s.areaShape == .polygon ? poly : [])
        hadArea = s.hasArea
        if s.areaShape != .circle, !poly.isEmpty {
            _camera = State(initialValue: .region(Self.region(fitting: poly)))
        } else if let c = s.center {
            _camera = State(initialValue: .region(MKCoordinateRegion(center: c.coordinate, latitudinalMeters: s.radiusM * 3, longitudinalMeters: s.radiusM * 3)))
        } else {
            _camera = State(initialValue: .automatic)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            MapReader { proxy in
                Map(position: $camera) {
                    UserAnnotation()
                    mapContent(proxy)
                }
                // Flat, without points of interest: much lighter than 3D terrain and buildings, and
                // easier to read when marking out an area.
                .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
                .mapControls { MapCompass() }
                .onTapGesture { point in
                    if let c = proxy.convert(point, from: .local) { tapped(c) }
                }
            }
            controls
                .padding()
                .background(.regularMaterial)
        }
        .navigationTitle("Play area")
        .navigationBarTitleDisplayMode(.inline)
        .task { await centerOnMeIfNew() }
        .task(id: locating) {
            guard locating else { return }
            let coordinate = await client.requestPlayAreaLocation()
            guard !Task.isCancelled, locating else { return }
            locating = false
            guard let coordinate else {
                locationError = true
                return
            }
            let span = shape == .circle ? radius * 3 : Self.startSpanM
            camera = .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: span, longitudinalMeters: span))
            if shape == .circle {
                center = coordinate
                commitCircle()
            }
        }
        .alert("Location unavailable", isPresented: $locationError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check location access in Settings or tap the map instead.")
        }
    }

    /// No area set yet: show about a square mile around the player. Uses the last known location
    /// right away, then a fresh fix, unless the leader has already started placing the area.
    private func centerOnMeIfNew() async {
        guard !hadArea else { return }
        func show(_ c: CLLocationCoordinate2D) {
            guard center == nil, corners.isEmpty, points.isEmpty else { return }
            camera = .region(MKCoordinateRegion(center: c, latitudinalMeters: Self.startSpanM, longitudinalMeters: Self.startSpanM))
        }
        if let known = client.myLocation?.coordinate { show(known) }
        if let fresh = await client.requestPlayAreaLocation(), !Task.isCancelled { show(fresh) }
    }

    // MARK: Map

    @MapContentBuilder
    private func mapContent(_ proxy: MapProxy) -> some MapContent {
        switch shape {
        case .circle:
            if let c = center {
                MapCircle(center: c, radius: radius).foregroundStyle(.orange.opacity(0.15)).stroke(.orange, lineWidth: 3)
                Marker("Center", coordinate: c).tint(.orange)
            }
        case .rectangle:
            if let rect = rectangle {
                MapPolygon(coordinates: rect).foregroundStyle(.orange.opacity(0.15)).stroke(.orange, lineWidth: 3)
            }
            ForEach(Array(corners.enumerated()), id: \.offset) { i, c in
                Annotation("", coordinate: c, anchor: .center) {
                    handle().gesture(rectDragGesture(.corner(i), proxy))
                }
            }
            if let rect = rectangle {
                Annotation("", coordinate: midpoint(rect[0], rect[2]), anchor: .center) {
                    Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                        .font(.callout.bold()).foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(.orange, in: Circle())
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                        .shadow(radius: 2)
                        .gesture(rectDragGesture(.whole, proxy))
                }
            }
        case .polygon:
            if points.count >= 3 {
                MapPolygon(coordinates: points).foregroundStyle(.orange.opacity(0.15)).stroke(crosses ? .red : .orange, lineWidth: 3)
            } else if points.count == 2 {
                MapPolyline(coordinates: points).stroke(.orange, lineWidth: 3)
            }
            ForEach(Array(points.enumerated()), id: \.offset) { i, c in
                Annotation("", coordinate: c, anchor: .center) { numbered(i + 1) }
            }
        }
    }

    /// A corner dot with a bigger invisible touch area, so it's easy to grab with a finger.
    private func handle() -> some View {
        Circle().fill(.orange).frame(width: 22, height: 22)
            .overlay(Circle().stroke(.white, lineWidth: 3))
            .shadow(radius: 2)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }

    /// A numbered corner of a drawn boundary, so the tapping order is clear.
    private func numbered(_ n: Int) -> some View {
        Text("\(n)").font(.caption2.bold()).foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(.orange, in: Circle())
            .overlay(Circle().stroke(.white, lineWidth: 2))
    }

    private enum RectPart {
        case corner(Int)
        case whole
    }

    private struct RectDrag {
        let corners: [CLLocationCoordinate2D]
        let finger: CLLocationCoordinate2D
    }

    /// Dragging a corner resizes the rectangle (the opposite corner stays put); dragging the
    /// middle handle moves the whole rectangle. Both follow the finger's movement on the map.
    private func rectDragGesture(_ part: RectPart, _ proxy: MapProxy) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { v in
                if rectDrag == nil, let start = proxy.convert(v.startLocation, from: .global) {
                    rectDrag = RectDrag(corners: corners, finger: start)
                }
                guard let start = rectDrag, let now = proxy.convert(v.location, from: .global) else { return }
                let dLat = now.latitude - start.finger.latitude
                let dLng = now.longitude - start.finger.longitude
                func shifted(_ c: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
                    CLLocationCoordinate2D(latitude: c.latitude + dLat, longitude: c.longitude + dLng)
                }
                switch part {
                case .corner(let i) where i < start.corners.count:
                    var moved = start.corners
                    moved[i] = shifted(moved[i])
                    corners = moved
                case .whole:
                    corners = start.corners.map(shifted)
                default:
                    break
                }
            }
            .onEnded { _ in
                rectDrag = nil
                dirty = true
            }
    }

    private func midpoint(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: (a.latitude + b.latitude) / 2, longitude: (a.longitude + b.longitude) / 2)
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 10) {
            Picker("Shape", selection: $shape) {
                ForEach(AreaShape.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: shape) { dirty = true }

            Text(instructions).font(.subheadline.bold()).multilineTextAlignment(.center)
                .foregroundStyle(shape == .polygon && crosses ? .red : .primary)

            if shape == .circle {
                Slider(value: $radius, in: 50...3000, step: 10) { editing in if !editing { commitCircle() } }
            } else {
                HStack {
                    if shape == .polygon {
                        Button("Undo", systemImage: "arrow.uturn.backward") {
                            points.removeLast()
                            dirty = true
                        }
                        .disabled(points.isEmpty)
                    }
                    Button("Clear", systemImage: "trash", role: .destructive) {
                        if shape == .rectangle { corners = [] } else { points = [] }
                        dirty = true
                    }
                    .disabled(shape == .rectangle ? corners.isEmpty : points.isEmpty)
                    Spacer()
                }
                .buttonStyle(.bordered)
            }

            HStack {
                Button(locating ? "Finding your location…" : (shape == .circle ? "Use my location" : "Go to my location")) { locating = true }
                    .buttonStyle(.bordered)
                    .disabled(locating)
                Spacer()
                if shape != .circle && dirty {
                    Button("Save area") { commitShape() }
                        .buttonStyle(.borderedProminent)
                        .disabled(shapePoints == nil)
                } else {
                    Button("Done") { dismiss() }.buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private var instructions: String {
        switch shape {
        case .circle:
            return center == nil ? "Tap the map to place the center" : "Radius: \(Int(radius)) m"
        case .rectangle:
            switch corners.count {
            case 0: return "Tap one corner of the rectangle"
            case 1: return "Now tap the opposite corner"
            default: return "Drag a corner to resize, or the middle to move it. Clear to start over."
            }
        case .polygon:
            if crosses { return "Two edges cross. Undo and place the corners in order around the area." }
            if points.count >= Self.maxPoints { return "That's the most corners a boundary can have" }
            return points.count < 3 ? "Tap the map to place at least 3 corners, in order" : "\(points.count) corners. Keep tapping to add more."
        }
    }

    // MARK: Editing

    private func tapped(_ c: CLLocationCoordinate2D) {
        locating = false
        switch shape {
        case .circle:
            center = c
            commitCircle()
        case .rectangle:
            guard corners.count < 2 else { return }  // once placed, adjust by dragging
            corners.append(c)
            dirty = true
        case .polygon:
            guard points.count < Self.maxPoints else { return }
            points.append(c)
            dirty = true
        }
    }

    /// The 4 corners of the north-up rectangle spanned by the two tapped corners.
    private var rectangle: [CLLocationCoordinate2D]? {
        guard corners.count == 2 else { return nil }
        let a = corners[0]
        let b = corners[1]
        return [a, CLLocationCoordinate2D(latitude: a.latitude, longitude: b.longitude), b, CLLocationCoordinate2D(latitude: b.latitude, longitude: a.longitude)]
    }

    private var shapePoints: [CLLocationCoordinate2D]? {
        switch shape {
        case .circle: return nil
        case .rectangle: return rectangle
        case .polygon: return points.count >= 3 && !crosses ? points : nil
        }
    }

    /// True if two non-adjacent edges of the closed boundary cross. The server rejects those too.
    /// Treats latitude/longitude as flat, which is fine at play-area sizes.
    private var crosses: Bool {
        let n = points.count
        guard n >= 4 else { return false }
        func cross(_ o: CLLocationCoordinate2D, _ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
            (a.longitude - o.longitude) * (b.latitude - o.latitude) - (a.latitude - o.latitude) * (b.longitude - o.longitude)
        }
        for i in 0..<n {
            let a = points[i]
            let b = points[(i + 1) % n]
            for j in (i + 1)..<n where (j + 1) % n != i && (i + 1) % n != j {
                let c = points[j]
                let d = points[(j + 1) % n]
                if cross(c, d, a) * cross(c, d, b) < 0 && cross(a, b, c) * cross(a, b, d) < 0 { return true }
            }
        }
        return false
    }

    private func commitCircle() {
        guard let c = center else { return }
        client.setGeofence(center: c, radius: radius)
        dirty = false
    }

    private func commitShape() {
        guard let pts = shapePoints else { return }
        client.setGeofence(shape: shape, points: pts)
        dirty = false
    }

    static func region(fitting pts: [CLLocationCoordinate2D]) -> MKCoordinateRegion {
        let lats = pts.map(\.latitude)
        let lngs = pts.map(\.longitude)
        let center = CLLocationCoordinate2D(latitude: (lats.min()! + lats.max()!) / 2, longitude: (lngs.min()! + lngs.max()!) / 2)
        return MKCoordinateRegion(
            center: center,
            span: MKCoordinateSpan(
                latitudeDelta: max(0.002, (lats.max()! - lats.min()!) * 1.6),
                longitudeDelta: max(0.002, (lngs.max()! - lngs.min()!) * 1.6)))
    }
}
