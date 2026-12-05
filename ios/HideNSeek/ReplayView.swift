import MapKit
import SwiftUI

/// Animated playback of a finished game: everyone's position moves along their full route,
/// with the play area shrinking, pings and tags as they happened.
struct ReplayView: View {
    let results: Results
    var avatars: [String: UIImage] = [:]

    /// A player's route, prepared once so each frame only does a binary search.
    private struct Track: Identifiable {
        let id: String
        let name: String
        let colorHex: String
        let startRole: Role
        let convertedAt: Double?
        let coords: [CLLocationCoordinate2D]
        let times: [Double]
        var color: Color { Color(hex: colorHex) }
    }

    /// Something worth calling out while the replay runs.
    private struct Moment: Identifiable {
        let id: String
        let at: Double
        let icon: String
        let tint: Color
        let text: String
        let marker: Bool  // shown as a tick on the timeline
    }

    enum Trail: String, CaseIterable, Identifiable {
        case off = "Off", short = "Short", full = "Full"
        var id: Self { self }
    }

    private static let speeds: [Double] = [15, 30, 60, 120, 300]
    private static let shortTrailMs = 3 * 60_000.0
    private static let pingShowMs = 60_000.0
    private static let momentShowMs = 45_000.0

    private let tracks: [Track]
    private let moments: [Moment]
    private let startAt: Double
    private let endAt: Double
    private let camera: MapCameraPosition

    @State private var t: Double
    @State private var playing = false
    @State private var speed: Double
    @State private var trail: Trail = .short
    @State private var showPings = true
    @State private var hidden = Set<String>()

    init(results: Results, avatars: [String: UIImage] = [:]) {
        self.results = results
        self.avatars = avatars
        let start = results.startsAt
        let end = max(results.endedAt, start + 1000)
        startAt = start
        endAt = end
        _t = State(initialValue: start)
        // Aim for a replay that lasts about a minute.
        let duration = (end - start) / 1000
        _speed = State(initialValue: Self.speeds.first { duration / $0 <= 75 } ?? Self.speeds.last!)

        // Positions the server recorded at pings and out-of-bounds alerts. They fill gaps in a route,
        // and stand in for a route that never finished uploading, so every player can be shown.
        var known: [String: [[Double]]] = [:]
        for ping in results.pings {
            for pos in ping.positions { known[pos.id, default: []].append([pos.lat, pos.lng, 0, pos.at]) }
        }
        for e in results.events where e.type == "oob_start" {
            if let id = e.playerId, let lat = e.lat, let lng = e.lng { known[id, default: []].append([lat, lng, 0, e.at]) }
        }
        let tracks = results.players.map { p in
            let route = p.route.filter { $0.count >= 4 }
            let times = route.map { $0[3] }.sorted()
            let extra = (known[p.id] ?? []).filter { pt in !times.contains { abs($0 - pt[3]) < 30_000 } }
            let pts = (route + extra).sorted { $0[3] < $1[3] }
            return Track(
                id: p.id, name: p.name, colorHex: p.color, startRole: p.startRole, convertedAt: p.convertedAt,
                coords: pts.map { CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) },
                times: pts.map { $0[3] })
        }
        self.tracks = tracks

        let names = Dictionary(results.players.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        func name(_ id: String?) -> String { id.flatMap { names[$0] } ?? "Someone" }
        var list: [Moment] = []
        if results.huntStartsAt > start {
            list.append(Moment(id: "hunt", at: results.huntStartsAt, icon: "flag.checkered", tint: .orange, text: "Head start over. The hunt begins", marker: false))
        }
        for e in results.events {
            switch e.type {
            case "converted":
                let text: String
                switch e.reason {
                case "tag": text = "\(name(e.by)) tagged \(name(e.playerId))"
                case "self_tag": text = "\(name(e.playerId)) was caught"
                case "out_of_bounds": text = "\(name(e.playerId)) stayed out of bounds and became a seeker"
                case "dark": text = "\(name(e.playerId)) went offline and became a seeker"
                default: text = "\(name(e.playerId)) was made a seeker"
                }
                list.append(Moment(id: e.id, at: e.at, icon: "hand.raised.fill", tint: .red, text: text, marker: true))
            case "oob_start":
                list.append(Moment(id: e.id, at: e.at, icon: "exclamationmark.triangle.fill", tint: .orange, text: "\(name(e.playerId)) left the play area", marker: false))
            case "zone_shrink":
                list.append(Moment(id: e.id, at: e.at, icon: "arrow.down.right.and.arrow.up.left", tint: .red, text: "The zone shrank to \(e.pct ?? 0)%", marker: false))
            case "powerup":
                let power = e.power.flatMap(Power.init(rawValue:))?.title ?? "a power-up"
                list.append(Moment(id: e.id, at: e.at, icon: "bolt.fill", tint: .yellow, text: "\(name(e.playerId)) used \(power)", marker: false))
            case "paused":
                list.append(Moment(id: e.id, at: e.at, icon: "pause.fill", tint: .gray, text: "The leader paused the game", marker: false))
            default: break
            }
        }
        for ping in results.pings {
            let text = ping.seekersOnly == true ? "Pulse: seekers saw every hider" : "Ping \(ping.seq): everyone's position was shared"
            list.append(Moment(id: "ping-\(ping.seq)", at: ping.at, icon: "dot.radiowaves.left.and.right", tint: .purple, text: text, marker: true))
        }
        moments = list.filter { $0.at >= start && $0.at <= end }.sorted { $0.at < $1.at }

        camera = Self.fittingCamera(results: results, coords: tracks.flatMap(\.coords))
    }

    var body: some View {
        VStack(spacing: 10) {
            ZStack(alignment: .top) {
                map
                    .frame(height: 400)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                hud.padding(8)
            }
            controls
            options
            legend
        }
        .task(id: playing) { await run() }
    }

    // MARK: Playback

    private func run() async {
        guard playing else { return }
        var last = Date()
        while playing && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(33))
            let now = Date()
            let next = t + now.timeIntervalSince(last) * 1000 * speed
            last = now
            if next >= endAt {
                t = endAt
                playing = false
            } else {
                t = next
            }
        }
    }

    private func togglePlay() {
        if !playing && t >= endAt { t = startAt }
        playing.toggle()
    }

    private func jump(by ms: Double) { t = min(endAt, max(startAt, t + ms)) }

    // MARK: Positions at time t

    /// Index of the first sample later than `time`.
    private func upper(_ times: [Double], _ time: Double) -> Int {
        var lo = 0
        var hi = times.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if times[mid] <= time { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Where a player is at `time`. Before their first known position they wait at it.
    private func position(_ k: Track, at time: Double) -> CLLocationCoordinate2D? {
        guard let first = k.times.first else { return nil }
        if time < first { return k.coords.first }
        let i = upper(k.times, time)
        if i >= k.coords.count { return k.coords.last }
        let a = k.coords[i - 1]
        let b = k.coords[i]
        let span = k.times[i] - k.times[i - 1]
        let f = span > 0 ? (time - k.times[i - 1]) / span : 0
        return CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * f, longitude: a.longitude + (b.longitude - a.longitude) * f)
    }

    private func trailCoords(_ k: Track, head: CLLocationCoordinate2D) -> [CLLocationCoordinate2D] {
        let from = trail == .full ? -Double.infinity : t - Self.shortTrailMs
        let lo = upper(k.times, from)
        let hi = upper(k.times, t)
        guard lo < hi else { return [] }
        return Array(k.coords[lo..<hi]) + [head]
    }

    private func role(_ k: Track, at time: Double) -> Role {
        if let c = k.convertedAt, time >= c { return .seeker }
        return k.startRole
    }

    /// The zone at time t: the last shrink that has happened, scaled from the original shape.
    private var zoneRadius: Double? {
        guard let g = results.geofence else { return nil }
        let shrink = results.events.last { $0.type == "zone_shrink" && $0.at <= t }
        return shrink?.radiusM ?? g.radiusM
    }

    private func scaled(_ poly: [LatLng], toward c: LatLng, by f: Double) -> [CLLocationCoordinate2D] {
        poly.map { CLLocationCoordinate2D(latitude: c.lat + ($0.lat - c.lat) * f, longitude: c.lng + ($0.lng - c.lng) * f) }
    }

    private var currentPing: PingMsg? {
        guard showPings else { return nil }
        return results.pings.last { $0.at <= t && t - $0.at <= Self.pingShowMs }
    }

    private var currentMoment: Moment? {
        moments.last { $0.at <= t && t - $0.at <= max(Self.momentShowMs, speed * 3000) }
    }

    // MARK: Map

    private var map: some View {
        Map(initialPosition: camera) {
            if let g = results.geofence, let r = zoneRadius {
                let shrunk = r < g.radiusM - 0.5
                if let poly = g.polygon, poly.count >= 3 {
                    MapPolygon(coordinates: poly.map(\.coordinate)).foregroundStyle(.orange.opacity(shrunk ? 0.03 : 0.06)).stroke(.orange.opacity(shrunk ? 0.4 : 1), lineWidth: 2)
                    if shrunk {
                        MapPolygon(coordinates: scaled(poly, toward: g.center, by: r / g.radiusM)).foregroundStyle(.red.opacity(0.06)).stroke(.red, lineWidth: 2)
                    }
                } else {
                    MapCircle(center: g.center.coordinate, radius: g.radiusM).foregroundStyle(.orange.opacity(shrunk ? 0.03 : 0.06)).stroke(.orange.opacity(shrunk ? 0.4 : 1), lineWidth: 2)
                    if shrunk {
                        MapCircle(center: g.center.coordinate, radius: r).foregroundStyle(.red.opacity(0.06)).stroke(.red, lineWidth: 2)
                    }
                }
            }
            if let ping = currentPing {
                ForEach(ping.positions.filter { !hidden.contains($0.id) }, id: \.id) { pos in
                    let k = tracks.first { $0.id == pos.id }
                    Annotation("", coordinate: pos.coordinate) {
                        Circle().strokeBorder(k?.color ?? .purple, style: StrokeStyle(lineWidth: 2, dash: [3, 3]))
                            .frame(width: 22, height: 22)
                            .opacity(1 - (t - ping.at) / Self.pingShowMs * 0.7)
                    }
                }
            }
            ForEach(shownTracks) { k in
                if let head = position(k, at: t) {
                    if trail != .off {
                        let c = trailCoords(k, head: head)
                        if c.count > 1 { MapPolyline(coordinates: c).stroke(k.color.opacity(0.75), lineWidth: 3) }
                    }
                    Annotation(k.name, coordinate: head) {
                        AvatarView(image: avatars[k.id], colorHex: k.colorHex, initial: k.name, size: 26, ring: role(k, at: t).tint)
                            .opacity(t < (k.times.first ?? 0) ? 0.45 : 1)
                    }
                }
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
    }

    private var hud: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                let hunting = t >= results.huntStartsAt
                Text(hunting ? "Hunt" : "Head start").font(.caption.bold())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(hunting ? Color.red : Color.orange, in: Capsule()).foregroundStyle(.white)
                Text(Fmt.clock(t - startAt)).font(.subheadline.bold()).monospacedDigit()
                Spacer()
                let free = tracks.filter { $0.startRole == .hider && role($0, at: t) == .hider }.count
                Label("\(free) free", systemImage: "eye.slash").font(.caption.bold()).foregroundStyle(.blue)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            if let m = currentMoment {
                Label(m.text, systemImage: m.icon)
                    .font(.caption.bold()).foregroundStyle(m.tint)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .transition(.opacity)
                    .id(m.id)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: currentMoment?.id)
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .leading) {
                GeometryReader { geo in
                    ForEach(moments.filter(\.marker)) { m in
                        Rectangle().fill(m.tint.opacity(0.8)).frame(width: 2, height: 10)
                            .offset(x: geo.size.width * (m.at - startAt) / (endAt - startAt) - 1, y: 0)
                    }
                    if results.huntStartsAt > startAt && results.huntStartsAt < endAt {
                        Rectangle().fill(.orange).frame(width: 2, height: 10)
                            .offset(x: geo.size.width * (results.huntStartsAt - startAt) / (endAt - startAt) - 1, y: 0)
                    }
                }
                .frame(height: 10)
                .padding(.horizontal, 2)
                .offset(y: -14)
                .allowsHitTesting(false)
                Slider(
                    value: Binding(get: { t }, set: { t = $0 }), in: startAt...endAt,
                    onEditingChanged: { editing in if editing { playing = false } })
            }
            .padding(.top, 12)
            HStack {
                Text(Fmt.clock(t - startAt)).monospacedDigit()
                Spacer()
                Text(Fmt.clock(endAt - startAt)).monospacedDigit()
            }
            .font(.caption2).foregroundStyle(.secondary)
            HStack(spacing: 22) {
                Button {
                    jump(by: -60_000)
                } label: {
                    Image(systemName: "gobackward.60")
                }
                .accessibilityLabel("Back one minute")
                Button(action: togglePlay) {
                    Image(systemName: playing ? "pause.circle.fill" : (t >= endAt ? "arrow.counterclockwise.circle.fill" : "play.circle.fill"))
                        .font(.system(size: 44))
                }
                .accessibilityLabel(playing ? "Pause" : "Play")
                Button {
                    jump(by: 60_000)
                } label: {
                    Image(systemName: "goforward.60")
                }
                .accessibilityLabel("Forward one minute")
                Menu {
                    ForEach(Self.speeds, id: \.self) { s in
                        Button {
                            speed = s
                        } label: {
                            if s == speed { Label("\(Int(s))×", systemImage: "checkmark") } else { Text("\(Int(s))×") }
                        }
                    }
                } label: {
                    Text("\(Int(speed))×").font(.subheadline.bold()).monospacedDigit()
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color(.secondarySystemBackground), in: Capsule())
                }
                .accessibilityLabel("Playback speed")
            }
            .font(.title2)
        }
    }

    private var shownTracks: [Track] { tracks.filter { !hidden.contains($0.id) } }

    private func show(_ ids: [String]) { hidden = Set(tracks.map(\.id)).subtracting(ids) }

    private var playerPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip("All", on: hidden.isEmpty) { hidden = [] }
                chip("Hiders", on: false) { show(tracks.filter { $0.startRole == .hider }.map(\.id)) }
                chip("Seekers", on: false) { show(tracks.filter { role($0, at: t) == .seeker }.map(\.id)) }
                ForEach(tracks) { k in
                    Button {
                        if hidden.contains(k.id) { hidden.remove(k.id) } else { hidden.insert(k.id) }
                    } label: {
                        HStack(spacing: 5) {
                            Circle().fill(k.color).frame(width: 12, height: 12)
                                .overlay(Circle().stroke(role(k, at: t).tint, lineWidth: 2))
                            Text(k.name).font(.caption.bold())
                            if k.coords.isEmpty { Image(systemName: "location.slash").font(.caption2).foregroundStyle(.secondary) }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Color(.secondarySystemBackground), in: Capsule())
                        .opacity(hidden.contains(k.id) ? 0.4 : 1)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(hidden.contains(k.id) ? "Show" : "Hide") \(k.name)")
                }
            }
        }
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.caption.bold()).padding(.horizontal, 10).padding(.vertical, 6)
                .background(on ? Color.accentColor.opacity(0.25) : Color(.secondarySystemBackground), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var options: some View {
        VStack(spacing: 8) {
            playerPicker
            Picker("Trails", selection: $trail) {
                ForEach(Trail.allCases) { Text("Trail: \($0.rawValue)").tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("Show pings", isOn: $showPings).font(.subheadline)
        }
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !moments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(moments.filter(\.marker)) { m in
                            Button {
                                playing = false
                                t = max(startAt, m.at - 5000)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: m.icon).foregroundStyle(m.tint)
                                    Text(Fmt.clock(m.at - startAt)).monospacedDigit()
                                }
                                .font(.caption.bold())
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(Color(.secondarySystemBackground), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Jump to \(m.text)")
                        }
                    }
                }
            }
            Text(
                "Everyone is shown by default. Tap a player to hide or show them. Rings show each player's role at that moment: blue hider, red seeker. "
                    + "Faded players haven't sent a position yet. Dashed circles are the latest ping. Tap a moment to jump to it."
            )
            .font(.caption2).foregroundStyle(.secondary)
        }
    }

    // MARK: Camera

    private static func fittingCamera(results: Results, coords: [CLLocationCoordinate2D]) -> MapCameraPosition {
        var points = coords
        if let g = results.geofence {
            if let poly = g.polygon, poly.count >= 3 {
                points += poly.map(\.coordinate)
            } else {
                let dLat = g.radiusM / 111_320
                let dLng = g.radiusM / (111_320 * max(0.01, cos(g.center.lat * .pi / 180)))
                points += [
                    CLLocationCoordinate2D(latitude: g.center.lat - dLat, longitude: g.center.lng - dLng),
                    CLLocationCoordinate2D(latitude: g.center.lat + dLat, longitude: g.center.lng + dLng),
                ]
            }
        }
        guard !points.isEmpty else { return .automatic }
        var rect = MKMapRect.null
        for p in points {
            let mp = MKMapPoint(p)
            rect = rect.union(MKMapRect(x: mp.x, y: mp.y, width: 0, height: 0))
        }
        let pad = max(rect.width, rect.height) * 0.08 + 200
        return .rect(rect.insetBy(dx: -pad, dy: -pad))
    }
}
