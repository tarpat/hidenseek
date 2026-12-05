import MapKit
import SwiftUI

/// Leader's play-area editor: a circle, a rectangle (tap two opposite corners, then drag a corner
/// to resize or the middle handle to move it) or a boundary drawn
/// with a finger. Circles save as you edit; rectangles and drawn shapes save with the Save
/// button, so other players aren't spammed with a change for every tap or stroke.
struct GeofenceEditorView: View {
    @Environment(GameClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var shape: AreaShape
    @State private var center: CLLocationCoordinate2D?
    @State private var radius: Double
    @State private var corners: [CLLocationCoordinate2D]  // rectangle: up to 2 opposite corners
    @State private var points: [CLLocationCoordinate2D]  // drawn boundary
    @State private var drawIssue: DrawIssue?
    @State private var rectDrag: RectDrag?  // the rectangle as it was when the current drag began
    @State private var region: MKCoordinateRegion?  // last visible region, shared between the two maps
    @State private var drawRequest: RegionRequest?
    @State private var dirty = false
    @State private var camera: MapCameraPosition
    @State private var locating = false
    @State private var locationError = false

    init(settings s: GameSettings) {
        _shape = State(initialValue: s.areaShape)
        _center = State(initialValue: s.areaShape == .circle ? s.center?.coordinate : nil)
        _radius = State(initialValue: min(3000, max(50, s.radiusM)))
        let poly = (s.polygon ?? []).map(\.coordinate)
        _corners = State(initialValue: s.areaShape == .rectangle && poly.count == 4 ? [poly[0], poly[2]] : [])
        _points = State(initialValue: s.areaShape == .polygon ? poly : [])
        var start: MKCoordinateRegion?
        if s.areaShape != .circle, !poly.isEmpty {
            start = Self.region(fitting: poly)
        } else if let c = s.center {
            start = MKCoordinateRegion(center: c.coordinate, latitudinalMeters: s.radiusM * 3, longitudinalMeters: s.radiusM * 3)
        }
        _region = State(initialValue: start)
        _camera = State(initialValue: start.map { .region($0) } ?? .automatic)
    }

    var body: some View {
        VStack(spacing: 0) {
            if shape == .polygon {
                DrawMapView(outline: points, initialRegion: region, request: drawRequest) {
                    region = $0
                } onDrawn: { result in
                    switch result {
                    case .success(let pts):
                        points = pts
                        drawIssue = nil
                        dirty = true
                    case .failure(let issue):
                        drawIssue = issue
                    }
                }
            } else {
                MapReader { proxy in
                    Map(position: $camera) { mapContent(proxy) }
                        .mapControls { MapCompass() }
                        .onTapGesture { point in
                            if let c = proxy.convert(point, from: .local) { tapped(c) }
                        }
                        .onMapCameraChange(frequency: .onEnd) { region = $0.region }
                }
            }
            controls
                .padding()
                .background(.regularMaterial)
        }
        .navigationTitle("Play area")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: locating) {
            guard locating else { return }
            let coordinate = await client.requestPlayAreaLocation()
            guard !Task.isCancelled, locating else { return }
            locating = false
            guard let coordinate else {
                locationError = true
                return
            }
            let here = MKCoordinateRegion(center: coordinate, latitudinalMeters: radius * 3, longitudinalMeters: radius * 3)
            camera = .region(here)
            drawRequest = RegionRequest(region: here)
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
            EmptyMapContent()  // drawn on DrawMapView instead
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
            .onChange(of: shape) { _, new in
                dirty = true
                drawIssue = nil
                if new != .polygon, let region { camera = .region(region) }  // keep the view when switching maps
            }

            Text(instructions).font(.subheadline.bold()).multilineTextAlignment(.center)
                .foregroundStyle(shape == .polygon && drawIssue != nil ? .orange : .primary)

            if shape == .circle {
                Slider(value: $radius, in: 50...3000, step: 10) { editing in if !editing { commitCircle() } }
            } else {
                HStack {
                    Button("Clear", systemImage: "trash", role: .destructive) {
                        if shape == .rectangle { corners = [] } else { points = [] }
                        drawIssue = nil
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
            if let drawIssue { return drawIssue.rawValue }
            return points.count < 3
                ? "Draw around the area with one finger. Use two fingers to move and zoom the map."
                : "Happy with it? Tap Save area, or draw again to replace it."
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
            break  // drawn with a finger on DrawMapView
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
        case .polygon: return points.count >= 3 ? points : nil
        }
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
