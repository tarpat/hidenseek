import CoreLocation
import Foundation
import UIKit

struct OOBMarker: Equatable {
    let playerId: String
    let lat: Double
    let lng: Double
    let at: Double
    let willConvert: Bool
}

/// The phone's side of the game: WebSocket connection, game state, route tracking, chat, snapshots.
/// The server is the authority. This class only displays what the server says a player may see.
@Observable
@MainActor
final class GameClient {
    // MARK: Observable state
    var gameCode: String?
    var myID: String?
    var state: GameState?
    var avatars: [String: UIImage] = [:]
    var status = "Not connected"
    var lastError: String?
    var banner: String?
    var results: Results?
    var gameOver = false
    var oob: [String: OOBMarker] = [:]
    var myLocation: CLLocation?
    var mySpeed = 0.0
    var myDistanceM = 0.0
    var unread: [String: Int] = [:]
    var activeChannel: String?
    var pendingJoinCode: String?
    var connecting = false
    var locationStatus: CLAuthorizationStatus = .notDetermined
    var preciseLocation = true
    let chat: ChatStore
    let saver: MediaSaver
    @ObservationIgnored var profile: ProfileStore?

    // MARK: Internals
    @ObservationIgnored private var task: URLSessionWebSocketTask?
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var serverURL = ""
    @ObservationIgnored private var firstMessage: [String: Any] = [:]
    @ObservationIgnored private var shouldRun = false
    @ObservationIgnored private var retry = 0
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var wasInBackground = false
    @ObservationIgnored private var lastSent = Date.distantPast
    @ObservationIgnored private var offsetMs = 0.0
    @ObservationIgnored private var connectionTimer: Timer?
    @ObservationIgnored private var locationTimer: Timer?
    @ObservationIgnored private let location = LocationService()
    @ObservationIgnored private let liveActivity = GameLiveActivity()
    @ObservationIgnored private let track = TrackBuffer()
    @ObservationIgnored private var lastTrackCheckpoint = Date.distantPast
    @ObservationIgnored private var trackUploadEnd = 0
    @ObservationIgnored private var lastTrackLoc: CLLocation?
    @ObservationIgnored private var lastTrackAt = Date.distantPast
    @ObservationIgnored private var flushing = false
    @ObservationIgnored private var resultsBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var resultsTimeout: Task<Void, Never>?
    @ObservationIgnored private var lastPong = Date()
    @ObservationIgnored private var bannerTask: Task<Void, Never>?
    @ObservationIgnored private var seenEvents = Set<String>()
    @ObservationIgnored private var downloading = Set<String>()
    private static let sessionKey = "game.session"

    init() {
        let c = ChatStore()
        chat = c
        saver = MediaSaver(chat: c)
        location.onLocation = { [weak self] loc in
            self?.handle(location: loc)
        }
        location.onAuthChange = { [weak self] st in
            self?.locationStatus = st
            self?.preciseLocation = self?.location.isPrecise ?? true
        }
        locationStatus = location.status
        preciseLocation = location.isPrecise
    }

    // MARK: Derived

    var roster: [RosterEntry] { state?.roster ?? [] }
    var me: RosterEntry? { roster.first { $0.id == myID } }
    var myRole: Role { state?.role ?? .unassigned }
    var isLeader: Bool { me?.isLeader ?? false }
    var metric: Bool { profile?.metric ?? false }
    /// Location is allowed but Precise Location is off. Referees don't share a position, so it doesn't matter for them.
    var approximateLocation: Bool { [.authorizedWhenInUse, .authorizedAlways].contains(locationStatus) && !preciseLocation && myRole != .referee }
    var serverNow: Double { Date().timeIntervalSince1970 * 1000 + offsetMs }
    func player(_ id: String?) -> RosterEntry? { roster.first { $0.id == id } }
    func name(_ id: String?) -> String { player(id)?.name ?? "Someone" }

    /// Chat channels this player may see right now. A tagged hider loses the hiders' channel until the game ends.
    var visibleChannels: [String] {
        if state?.status == "ended" || myRole == .referee { return ["all", "seekers", "hiders"] }
        switch myRole {
        case .hider: return ["all", "hiders"]
        // A tagged hider keeps a read-only view of the hiders' chat up to when they were tagged.
        case .seeker: return chat.messages.contains { $0.channel == "hiders" } ? ["all", "seekers", "hiders"] : ["all", "seekers"]
        default: return ["all"]
        }
    }

    /// Channels you can send to. The server enforces the same rule.
    func canPost(in channel: String) -> Bool {
        if channel == "all" || myRole == .referee { return true }
        return channel == (myRole == .hider ? "hiders" : myRole == .seeker ? "seekers" : "")
    }

    // MARK: Session start / resume

    func resumeIfNeeded() {
        guard gameCode == nil else { return }
        guard let s = UserDefaults.standard.dictionary(forKey: Self.sessionKey) as? [String: String],
            let code = s["code"], let tok = s["token"], let server = s["server"]
        else {
            liveActivity.end()
            return
        }
        gameCode = code
        token = tok
        serverURL = server
        myID = s["id"]
        shouldRun = true
        beginLocalGame(code: code)
        connect()
    }

    func create(server: String) {
        begin(server: server, first: ["type": "create"])
    }

    func join(code: String, server: String) {
        begin(server: server, first: ["type": "join", "code": code.uppercased()])
    }

    private func begin(server: String, first: [String: Any]) {
        serverURL = server
        firstMessage = first
        shouldRun = true
        connecting = true
        retry = 0
        lastError = nil
        location.requestPermission()
        Notifier.requestPermission()
        connect()
    }

    private func identity() -> [String: Any] {
        var d: [String: Any] = ["name": profile?.displayName ?? "Player", "color": profile?.colorHex ?? "#3478F6"]
        if let a = profile?.avatarBase64 { d["avatar"] = a }
        return d
    }

    func leave(tellServer: Bool = true) {
        let old = task
        task = nil  // the receive loop ignores sockets that aren't current
        if tellServer, state?.status != "ended", let data = try? JSONSerialization.data(withJSONObject: ["type": "leave"]), let s = String(data: data, encoding: .utf8) {
            old?.send(.string(s)) { _ in old?.cancel(with: .goingAway, reason: nil) }  // close only after it's sent
        } else {
            old?.cancel(with: .goingAway, reason: nil)
        }
        shouldRun = false
        connecting = false
        reconnectTask?.cancel()
        reconnectTask = nil
        connectionTimer?.invalidate()
        connectionTimer = nil
        stopGameLocation()
        endResultsBackgroundTask()
        liveActivity.end()
        if let code = gameCode {
            chat.reset()
            track.saveIfNeeded()
            if !GameFiles.hasResults(code) { GameFiles.delete(code) } else { SnapshotStore.delete(code: code) }
        }
        track.reset()
        trackUploadEnd = 0
        gameCode = nil
        token = nil
        myID = nil
        state = nil
        results = nil
        gameOver = false
        oob = [:]
        avatars = [:]
        unread = [:]
        seenEvents = []
        location.resetPreciseAsk()
        flushing = false
        myDistanceM = 0
        status = "Not connected"
        UserDefaults.standard.removeObject(forKey: Self.sessionKey)
    }

    private func beginLocalGame(code: String) {
        chat.load(code: code)
        track.load(code: code)
    }

    // MARK: Connection

    private func connect() {
        guard shouldRun else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        guard let url = URL(string: serverURL), url.scheme == "ws" || url.scheme == "wss" else {
            lastError = "Invalid server URL (must start with ws:// or wss://)"
            leave(tellServer: false)
            return
        }
        status = retry == 0 ? "Connecting…" : "Reconnecting…"
        let t = URLSession.shared.webSocketTask(with: url)
        task?.cancel(with: .goingAway, reason: nil)
        task = t
        t.maximumMessageSize = 4 * 1024 * 1024
        t.resume()
        if let code = gameCode, let token {
            var m = identity()
            m["type"] = "rejoin"
            m["code"] = code
            m["token"] = token
            send(m)
        } else {
            var m = identity()
            for (k, v) in firstMessage { m[k] = v }
            send(m)
        }
        Task { await receiveLoop(t) }
    }

    private func receiveLoop(_ t: URLSessionWebSocketTask) async {
        while true {
            do {
                let msg = try await t.receive()
                guard task === t else { return }
                switch msg {
                case .string(let s): receive(Data(s.utf8))
                case .data(let d): receive(d)
                @unknown default: break
                }
            } catch {
                guard task === t else { return }
                scheduleReconnect()
                return
            }
        }
    }

    private func scheduleReconnect() {
        guard shouldRun, reconnectTask == nil else { return }
        if gameCode == nil, retry >= 3 {  // a fresh create/join that can't reach the server
            leave(tellServer: false)
            lastError = "Couldn't reach the server. Check the server address in Profile & Settings, and your connection."
            return
        }
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        status = "Reconnecting…"
        retry += 1
        let delay = min(pow(2.0, Double(retry)), 15)
        reconnectTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.reconnectTask = nil
            self?.connect()
        }
    }

    func send(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: data, encoding: .utf8) else { return }
        task?.send(.string(s)) { _ in }
    }

    // MARK: Incoming messages

    private struct Head: Decodable { let type: String }
    private struct Joined: Decodable {
        let code: String
        let playerId: String
        let token: String
        let epoch: Int
    }
    private struct AvatarsMsg: Decodable { let avatars: [String: String] }
    private struct EventMsg: Decodable { let event: GameEventMsg }
    private struct ChatMsg: Decodable { let msg: ChatEnvelope }
    private struct IdMsg: Decodable { let id: String }
    private struct TrackAck: Decodable {
        let epoch: Int
        let count: Int
    }
    private struct SnapMsg: Decodable {
        let version: Int
        let blob: String
    }
    private struct ResultsMsg: Decodable {
        let version: Int
        let results: Results
    }
    private struct ErrorMsg: Decodable {
        let message: String
        let fatal: Bool?
    }

    private func receive(_ data: Data) {
        let dec = JSONDecoder()
        guard let head = try? dec.decode(Head.self, from: data) else { return }
        lastPong = Date()  // any message from the server shows the connection is alive
        switch head.type {
        case "joined":
            if let m = try? dec.decode(Joined.self, from: data) { onJoined(m) }
        case "avatars":
            if let m = try? dec.decode(AvatarsMsg.self, from: data) {
                for (id, b64) in m.avatars { if let d = Data(base64Encoded: b64), let img = UIImage(data: d) { avatars[id] = img } }
            }
        case "state":
            if let s = try? dec.decode(GameState.self, from: data) { apply(state: s) }
        case "event":
            if let m = try? dec.decode(EventMsg.self, from: data) { handle(event: m.event) }
        case "chat":
            if let m = try? dec.decode(ChatMsg.self, from: data) { onChat(m.msg) }
        case "chat_ack":
            if let m = try? dec.decode(IdMsg.self, from: data) { chat.update(m.id) { $0.status = "sent" } }
        case "track_ack":
            if let m = try? dec.decode(TrackAck.self, from: data) { onTrackAck(m.count) }
        case "snapshot":
            if let m = try? dec.decode(SnapMsg.self, from: data), let code = gameCode { SnapshotStore.save(code: code, version: m.version, blob: m.blob) }
        case "need_restore":
            sendRestore()
        case "game_over":
            onGameOver()
        case "results":
            if let m = try? dec.decode(ResultsMsg.self, from: data) { onResults(m.results) }
        case "error":
            if let m = try? dec.decode(ErrorMsg.self, from: data) { onError(m) }
        default:
            break
        }
    }

    private func onJoined(_ m: Joined) {
        let isNewGame = gameCode != m.code
        gameCode = m.code
        myID = m.playerId
        token = m.token
        retry = 0
        connecting = false
        status = "Connected"
        lastPong = Date()
        UserDefaults.standard.set(["code": m.code, "token": m.token, "server": serverURL, "id": m.playerId], forKey: Self.sessionKey)
        if isNewGame { beginLocalGame(code: m.code) }
        location.requestPermission()
        startConnectionTimer()
        resendOutbox()
        track.sentCount = 0  // the server's ack tells us what it really has (it may have restarted)
        if gameOver {
            flushTrack()
            send(["type": "get_results"])
        } else {
            uploadTrack()
        }
    }

    private func onError(_ m: ErrorMsg) {
        lastError = m.message
        if m.fatal == true {
            leave(tellServer: false)
            lastError = m.message
        } else {
            showBanner(m.message)
        }
    }

    private func sendRestore() {
        guard let code = gameCode, let token else { return }
        var m: [String: Any] = ["type": "restore", "code": code, "token": token]
        if let s = SnapshotStore.load(code: code) {
            m["version"] = s.version
            m["blob"] = s.blob
        }
        if let a = profile?.avatarBase64 { m["avatar"] = a }
        send(m)
    }

    private func apply(state s: GameState) {
        let now = Date()
        offsetMs = s.serverTime - now.timeIntervalSince1970 * 1000
        let oldRole = state?.role
        let oldCharges = state?.powerups?.charges
        let enteringGame = state?.status != "active" && s.status == "active"
        state = s
        if oldRole != s.role {
            // A converted hider loses the hiders channel: drop its unread count so the badge doesn't stick.
            for c in unread.keys where !visibleChannels.contains(c) { unread[c] = nil }
        }
        if let oldCharges, let charges = s.powerups?.charges, charges > oldCharges, s.status == "active" {
            showBanner(charges - oldCharges == 1 ? "You got a power-up charge! (\(charges) total)" : "You got \(charges - oldCharges) power-up charges! (\(charges) total)")
            Notifier.haptic(.success)
        }
        switch s.status {
        case "active":
            if enteringGame { lastTrackCheckpoint = now }
            // The server never shows a referee's position, so referees don't run GPS. Roles can change mid-game.
            if s.role == .referee { stopGameLocation() } else { startGameLocation() }
            updateLocationAccuracy()
            refreshLiveActivity(now: now)
        case "ended": onGameOver()
        default:
            stopGameLocation()
            liveActivity.end()
        }
    }

    func didEnterBackground() {
        wasInBackground = true
        track.saveIfNeeded()
    }

    func didBecomeActive() {
        let returningFromBackground = wasInBackground
        wasInBackground = false
        if returningFromBackground, shouldRun, gameCode != nil,
            state?.status == "lobby" || task == nil || Date().timeIntervalSince(lastPong) > 35
        {
            connect()
            return
        }
        startGameLocation()
        askForPreciseIfNeeded()
        refreshLiveActivity()
    }

    func requestPlayAreaLocation() async -> CLLocationCoordinate2D? {
        await location.requestFix()?.coordinate
    }

    func refreshLiveActivity(now: Date = .now) {
        guard let gameCode, let state, state.status == "active", !gameOver else { return }
        let serverNow = now.timeIntervalSince1970 * 1000 + offsetMs
        liveActivity.sync(gameCode: gameCode, state: state, serverNow: serverNow, now: now)
    }

    // MARK: Events

    private func handle(event e: GameEventMsg) {
        guard seenEvents.insert(e.id).inserted else { return }
        let who = name(e.playerId)
        let mine = e.playerId == myID
        var text: String?
        var haptic: UINotificationFeedbackGenerator.FeedbackType = .warning
        switch e.type {
        case "settings_changed":
            guard e.by != myID, let settings = e.settings, let keys = e.changedKeys else { return }
            let details = settings.describeChanges(keys)
            text = details.isEmpty ? "Game settings changed" : details.joined(separator: "\n")
        case "started":
            let hs = state?.settings.headStartMs ?? 0
            text = hs > 0 ? "Game on! Hiders have \(Fmt.duration(hs)) to hide." : "Game on!"
            haptic = .success
        case "ping":
            text =
                e.seekersOnly == true
                ? "Pulse: hiders' locations are on the map (hiders weren't told)"
                : "Ping #\(e.number ?? e.seq ?? 0): everyone's location is on the map"
        case "powerup":
            guard let power = e.power.flatMap(Power.init(rawValue:)) else { return }
            text = powerupText(power, e, mine: mine, who: who)
            haptic = (power == .freeze && myRole == .hider) ? .error : .success
        case "pickup_claimed":
            if mine { return }  // the charge banner covers it
            text = "\(who) grabbed a power-up"
        case "pickups_spawned":
            text = (e.count ?? 1) == 1 ? "A power-up appeared on the map" : "\(e.count ?? 0) power-ups appeared on the map"
            haptic = .success
        case "oob_start":
            if let id = e.playerId, let lat = e.lat, let lng = e.lng {
                oob[id] = OOBMarker(playerId: id, lat: lat, lng: lng, at: e.at, willConvert: e.willConvert ?? false)
            }
            text = mine ? "You left the play area! Get back inside." : "\(who) left the play area"
            haptic = mine ? .error : .warning
        case "oob_return":
            if let id = e.playerId { oob[id] = nil }
            text = "\(who) is back in the play area"
        case "converted":
            if let id = e.playerId { oob[id] = nil }
            switch e.reason {
            case "tag": text = "\(who) was tagged by \(name(e.by))"
            case "self_tag": text = "\(who) tagged themselves out"
            case "out_of_bounds": text = "\(who) stayed out of bounds and is now a seeker"
            case "dark": text = "\(who) went offline and is now a seeker"
            default: text = "\(who) is now a seeker"
            }
            if mine {
                text = "You're now a seeker!"
                haptic = .error
            }
        case "zone_shrink":
            if state?.settings.areaShape ?? .circle != .circle, let pct = e.pct {
                text = "The zone shrank to \(pct)% of its original size. Stay inside!"
                if let next = e.nextShrinkAt { text! += " Next shrink in \(Fmt.duration(next - e.at))." }
            } else if let r = e.radiusM {
                text = "The zone shrank to \(Fmt.dist(r, metric: metric)). Stay inside!"
                if let next = e.nextShrinkAt, let nr = e.nextRadiusM {
                    text! += " Next: \(Fmt.dist(nr, metric: metric)) in \(Fmt.duration(next - e.at))."
                }
            }
        case "paused": text = "Game paused"
        case "resumed": text = "Game resumed"
        case "ended":
            text = e.winner == "seekers" ? "Seekers win!" : "Hiders win!"
            haptic = .success
        default: break
        }
        guard let text else { return }
        showBanner(text)
        Notifier.haptic(haptic)
        Notifier.post(e.type == "settings_changed" ? "Game settings changed" : "Hide n Seek", text)
        if ["started", "ping", "zone_shrink", "powerup", "oob_start", "converted", "ended", "settings_changed"].contains(e.type) {
            chat.add(
                LocalMessage(
                    id: "sys-\(e.id)", channel: "all", senderId: "", senderName: "", kind: "system", body: text, mime: nil, mediaFile: nil,
                    mediaId: nil, size: nil, at: e.at, mine: false, status: "sent"))
        }
    }

    /// Banner text for a power-up use. Everyone is told; only seekers get Proximity sense's answer.
    private func powerupText(_ power: Power, _ e: GameEventMsg, mine: Bool, who: String) -> String {
        let actor = mine ? "You" : who
        switch power {
        case .decoy: return "\(actor) set a decoy for the next ping"
        case .ghost: return "\(actor) will be hidden from the next ping"
        case .radar: return mine ? "Radar on: seekers are visible for 30 seconds" : "\(who) is using Radar"
        case .zone_delay:
            let next = e.nextShrinkAt.map { ". Next shrink in \(Fmt.duration(max(0, $0 - e.at)))." } ?? ""
            return "\(actor) delayed the zone shrink by 2 minutes" + next
        case .pulse:
            return myRole == .hider ? "\(who) sent a Pulse: seekers just saw where everyone is" : "\(actor) sent a Pulse"
        case .sense:
            guard let near = e.near else { return "\(who) used Proximity sense" }
            let result = near ? "a hider is within 150 m" : "no hiders within 150 m"
            return mine ? "Proximity sense: \(result)" : "\(who)'s sense: \(result)"
        case .freeze:
            return myRole == .hider ? "\(who) used Freeze! Seekers can see you live for 60 seconds." : "\(actor) used Freeze: hiders are visible for 60 seconds"
        }
    }

    func showBanner(_ text: String) {
        banner = text
        bannerTask?.cancel()
        bannerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { self?.banner = nil }
        }
    }

    // MARK: Leader & player commands

    func setRole(_ id: String, _ role: Role) { send(["type": "set_role", "playerId": id, "role": role.rawValue]) }
    func chooseRole(_ role: Role) { send(["type": "choose_role", "role": role.rawValue]) }
    func assignRandom(seekers: Int) { send(["type": "assign_random", "seekers": seekers]) }
    func startGame() { send(["type": "start"]) }
    func endGame() { send(["type": "end"]) }
    func pause() { send(["type": "pause"]) }
    func resume() { send(["type": "resume"]) }
    func manualPing() { send(["type": "manual_ping"]) }
    func kick(_ id: String) { send(["type": "kick", "playerId": id]) }
    func forceSeeker(_ id: String) { send(["type": "force_seeker", "playerId": id]) }
    func tag(_ id: String) { send(["type": "tag", "hiderId": id]) }
    func selfTag() { send(["type": "self_tag"]) }
    func usePowerup(_ p: Power) { send(["type": "use_powerup", "power": p.rawValue]) }
    func setGeofence(center: CLLocationCoordinate2D, radius: Double) {
        send(["type": "set_geofence", "shape": "circle", "lat": center.latitude, "lng": center.longitude, "radius": radius])
    }
    /// A rectangle (4 corners) or a drawn boundary. The server validates it and works out its center and size.
    func setGeofence(shape: AreaShape, points: [CLLocationCoordinate2D]) {
        send(["type": "set_geofence", "shape": shape.rawValue, "points": points.map { ["lat": $0.latitude, "lng": $0.longitude] }])
    }
    func updateSettings(_ settings: GameSettings, from previous: GameSettings) {
        let encoder = JSONEncoder()
        guard let oldData = try? encoder.encode(previous), let data = try? encoder.encode(settings),
            let old = (try? JSONSerialization.jsonObject(with: oldData)) as? [String: NSObject],
            let current = (try? JSONSerialization.jsonObject(with: data)) as? [String: NSObject]
        else { return }
        let patch = current.filter { key, value in
            !["center", "radiusM", "shape", "polygon"].contains(key) && old[key] != value
        }
        if !patch.isEmpty { send(["type": "update_settings", "patch": patch]) }
    }

    // MARK: Location & track

    private func handle(location loc: CLLocation) {
        guard state?.status == "active", !gameOver else { return }
        myLocation = loc
        mySpeed = max(0, loc.speed)
        recordTrack(loc)
        sendLocation(loc)
    }

    private func sendLocation(_ loc: CLLocation) {
        let now = Date()
        guard gameCode != nil, status == "Connected", now.timeIntervalSince(lastSent) >= 5 else { return }
        lastSent = now
        send([
            "type": "location", "lat": loc.coordinate.latitude, "lng": loc.coordinate.longitude,
            "acc": max(0, loc.horizontalAccuracy), "speed": max(0, loc.speed),
        ])
    }

    private func recordTrack(_ loc: CLLocation) {
        guard state?.status == "active", loc.horizontalAccuracy >= 0 else { return }
        track.append([serverNow, loc.coordinate.latitude, loc.coordinate.longitude, max(0, loc.speed), loc.horizontalAccuracy])
        lastTrackAt = Date()
        if let prev = lastTrackLoc {
            let d = loc.distance(from: prev)
            let dt = loc.timestamp.timeIntervalSince(prev.timestamp)
            if loc.horizontalAccuracy <= 25, d >= 3, dt > 0, d / dt <= 12 {
                myDistanceM += d
                lastTrackLoc = loc
            }
        } else if loc.horizontalAccuracy <= 25 {
            lastTrackLoc = loc
        }
    }

    private func startGameLocation() {
        guard state?.status == "active", !gameOver, myRole != .referee, locationTimer == nil,
            UIApplication.shared.applicationState != .background || location.status == .authorizedAlways
        else { return }
        location.start()
        askForPreciseIfNeeded()
        // Keepalive: CoreLocation sends nothing while you stand still, so re-send the last fix.
        locationTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.state?.status == "active", !self.gameOver else { return }
                self.updateLocationAccuracy()
                guard let loc = self.myLocation else { return }
                if Date().timeIntervalSince(self.lastSent) >= 15 { self.sendLocation(loc) }
                // While standing still, still record a track point so "still time" is measured.
                if Date().timeIntervalSince(self.lastTrackAt) >= 5 {
                    self.track.append([self.serverNow, loc.coordinate.latitude, loc.coordinate.longitude, 0, max(0, loc.horizontalAccuracy)])
                    self.lastTrackAt = Date()
                }
            }
        }
    }

    /// Asks once per game while the game runs on screen (iOS can't prompt from the background). The banner asks again.
    private func askForPreciseIfNeeded() {
        if approximateLocation, state?.status == "active", !gameOver, UIApplication.shared.applicationState == .active { location.requestPrecise(once: true) }
    }
    func requestPreciseLocation() { location.requestPrecise() }

    /// Coarse GPS while nothing needs a precise position: the game is paused, or a seeker is waiting out the
    /// head start. Seekers switch back 30 s before the hunt so the first ping has a precise position.
    private func updateLocationAccuracy() {
        guard let s = state else { return }
        let waiting = myRole == .seeker && serverNow < s.timing.huntStartsAt - 30_000
        location.setAccuracy(s.paused || waiting ? kCLLocationAccuracyHundredMeters : kCLLocationAccuracyNearestTenMeters)
    }

    private func stopGameLocation() {
        guard let locationTimer else { return }
        location.stop()
        locationTimer.invalidate()
        self.locationTimer = nil
        myLocation = nil
        mySpeed = 0
        lastSent = .distantPast
        lastTrackAt = .distantPast
        lastTrackLoc = nil
    }

    private func startConnectionTimer() {
        connectionTimer?.invalidate()
        connectionTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                // The server's own messages count as liveness; only ping when it has been quiet for 15 s,
                // which leaves a pong about 20 s to arrive before the 35 s reconnect.
                let silence = Date().timeIntervalSince(self.lastPong)
                if silence > 35, self.shouldRun, self.status == "Connected" {
                    self.scheduleReconnect()
                } else if silence >= 15 {
                    self.send(["type": "ping"])
                }
                let now = Date()
                if self.state?.status == "active", !self.gameOver, now.timeIntervalSince(self.lastTrackCheckpoint) >= 30 {
                    self.lastTrackCheckpoint = now
                    self.track.saveIfNeeded()
                    self.uploadTrack()
                }
            }
        }
    }

    private func uploadTrack() {
        trackUploadEnd = track.points.count
        sendNextTrackBatch()
    }

    private func sendNextTrackBatch() {
        guard status == "Connected", track.sentCount < trackUploadEnd else { return }
        let batch = Array(track.points[track.sentCount..<min(trackUploadEnd, track.sentCount + 300)])
        send(["type": "track_batch", "from": track.sentCount, "points": batch])
    }

    private func onTrackAck(_ count: Int) {
        let previous = track.sentCount
        track.sentCount = min(max(0, count), track.points.count)
        if track.sentCount < trackUploadEnd {
            if previous != track.sentCount { sendNextTrackBatch() }
        } else {
            finishTrackUpload()
        }
    }

    // MARK: Game over & results

    private func flushTrack() {
        flushing = true
        uploadTrack()
        if track.sentCount >= trackUploadEnd { finishTrackUpload() }
    }

    private func finishTrackUpload() {
        guard flushing else { return }
        flushing = false
        send(["type": "track_done"])
        if results != nil { endResultsBackgroundTask() }
    }

    private func onGameOver() {
        guard !gameOver else { return }
        gameOver = true
        resultsBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Finish game route") { [weak self] in
            self?.endResultsBackgroundTask()
        }
        stopGameLocation()
        liveActivity.end()
        if let code = gameCode { SnapshotStore.delete(code: code) }
        track.saveIfNeeded()
        // Flush the rest of the route so the results map is complete, then tell the server we're done.
        flushTrack()
        resultsTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            self?.endResultsBackgroundTask()
        }
    }

    private func endResultsBackgroundTask() {
        resultsTimeout?.cancel()
        resultsTimeout = nil
        guard resultsBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(resultsBackgroundTask)
        resultsBackgroundTask = .invalid
    }

    private func onResults(_ r: Results) {
        results = r
        if let code = gameCode {
            HistoryStore.save(results: r, code: code)
            chat.saveNow()
        }
        stopGameLocation()
        if !flushing { endResultsBackgroundTask() }
        if profile?.autoSaveMedia == true { Task { await saver.save() } }
    }

    // MARK: Chat

    private func endpoint() -> Endpoint? {
        guard let code = gameCode, let token else { return nil }
        return Endpoint(serverURL: serverURL, code: code, token: token)
    }

    func endpointForGifs() -> Endpoint? { endpoint() }

    private func newMessage(channel: String, kind: String, body: String?, mime: String? = nil, file: String? = nil, size: Double? = nil, status: String = "sending") -> LocalMessage {
        LocalMessage(
            id: UUID().uuidString, channel: channel, senderId: myID ?? "", senderName: me?.name ?? "Me", kind: kind, body: body, mime: mime,
            mediaFile: file, mediaId: nil, size: size, at: serverNow, mine: true, status: status)
    }

    func sendText(_ text: String, channel: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let m = newMessage(channel: channel, kind: "text", body: t)
        chat.add(m)
        transmit(m)
    }

    func sendGif(url: String, channel: String) {
        let m = newMessage(channel: channel, kind: "gif", body: url)
        chat.add(m)
        transmit(m)
    }

    func sendPhoto(data: Data, channel: String) async {
        guard let code = gameCode else { return }
        do {
            let p = try MediaTools.preparePhoto(data: data, into: GameFiles.mediaDir(code))
            await sendPrepared(p, channel: channel)
        } catch { showBanner(error.localizedDescription) }
    }

    func sendVideo(file: URL, channel: String) async {
        guard let code = gameCode else { return }
        do {
            let p = try await MediaTools.prepareVideo(source: file, into: GameFiles.mediaDir(code))
            await sendPrepared(p, channel: channel)
        } catch { showBanner(error.localizedDescription) }
    }

    private func sendPrepared(_ p: PreparedMedia, channel: String) async {
        let m = newMessage(channel: channel, kind: p.kind, body: nil, mime: p.mime, file: p.url.lastPathComponent, size: p.size)
        chat.add(m)
        await uploadAndSend(m)
    }

    func retry(_ m: LocalMessage) {
        chat.update(m.id) { $0.status = "sending" }
        if m.kind == "photo" || m.kind == "video" { Task { await uploadAndSend(m) } } else { transmit(m) }
    }

    private func uploadAndSend(_ m: LocalMessage) async {
        guard let ep = endpoint(), let url = chat.mediaURL(m), let mime = m.mime else { return chat.update(m.id) { $0.status = "failed" } }
        do {
            let mediaId = try await Transfer.upload(file: url, mime: mime, endpoint: ep)
            chat.update(m.id) { $0.mediaId = mediaId }
            if let updated = chat.messages.first(where: { $0.id == m.id }) { transmit(updated) }
        } catch {
            chat.update(m.id) { $0.status = "failed" }
            showBanner(error.localizedDescription)
        }
    }

    private func transmit(_ m: LocalMessage) {
        var o: [String: Any] = ["type": "chat", "id": m.id, "channel": m.channel, "kind": m.kind]
        if let b = m.body { o["body"] = b }
        if let id = m.mediaId { o["mediaId"] = id }
        if let mime = m.mime { o["mime"] = mime }
        if let s = m.size { o["size"] = s }
        send(o)
    }

    /// After a reconnect, re-send anything the server never acknowledged. Text and GIFs only; media can be retried by hand.
    private func resendOutbox() {
        for m in chat.messages where m.mine && m.status == "sending" && (m.kind == "text" || m.kind == "gif" || m.mediaId != nil) { transmit(m) }
    }

    private func onChat(_ e: ChatEnvelope) {
        if chat.has(e.id) {
            send(["type": "chat_received", "id": e.id])
            return
        }
        let kind = e.kind
        var m = LocalMessage(
            id: e.id, channel: e.channel, senderId: e.senderId, senderName: name(e.senderId), kind: kind, body: e.body, mime: e.mime,
            mediaFile: nil, mediaId: e.mediaId, size: e.size, at: e.at, mine: false,
            status: (kind == "photo" || kind == "video") ? "pending" : "sent")
        if kind == "photo" || kind == "video" {
            m.mediaFile = "\(e.id).\(MediaTools.ext(forMime: e.mime ?? "", kind: kind))"
        }
        chat.add(m)
        if activeChannel != e.channel || state?.status == "ended" { unread[e.channel, default: 0] += 1 }
        if kind == "text" || kind == "gif" {
            send(["type": "chat_received", "id": e.id])
            Notifier.post(m.senderName, kind == "gif" ? "sent a GIF" : (e.body ?? ""))
        } else if kind == "photo" {
            download(m)  // photos download automatically, videos on tap
            Notifier.post(m.senderName, "sent a photo")
        } else {
            Notifier.post(m.senderName, "sent a video")
        }
    }

    func download(_ m: LocalMessage) {
        guard let ep = endpoint(), let mediaId = m.mediaId, let dest = chat.mediaURL(m), downloading.insert(m.id).inserted else { return }
        chat.update(m.id) { $0.status = "downloading" }
        Task {
            defer { downloading.remove(m.id) }
            do {
                try await Transfer.download(mediaId: mediaId, endpoint: ep, to: dest)
                chat.update(m.id) { $0.status = "downloaded" }
                send(["type": "chat_received", "id": m.id])
            } catch MediaError.expired {
                chat.update(m.id) { $0.status = "expired" }
            } catch {
                chat.update(m.id) { $0.status = "pending" }
                showBanner("Download failed. Tap to try again.")
            }
        }
    }
}
