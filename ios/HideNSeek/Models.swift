import CoreLocation
import Foundation

enum Role: String, Codable {
    case unassigned, hider, seeker, referee
    var label: String { rawValue.capitalized }
}

struct LatLng: Codable, Equatable {
    var lat: Double
    var lng: Double
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lng) }
}

struct GameSettings: Codable, Equatable {
    var durationMs: Double
    var headStartMs: Double
    var pingIntervalMs: Double
    var graceMs: Double
    var warnSeekers: Bool
    var darkHiderMs: Double
    var hiderSelfTag: Bool
    var center: LatLng?
    var radiusM: Double
    var shape: String?
    var polygon: [LatLng]?
    var allowLateJoin: Bool
    var lateJoinRole: String
    var rolePick: Bool?  // players choose their own role in the lobby. Optional so older servers still decode.
    var chatEnabled: Bool
    var mediaEnabled: Bool
    var showTeamSpeed: Bool
    var seekersSeeEachOther: Bool
    var hidersSeeSeekers: Bool?
    var awards: Bool
    // Shrinking zone. Optional so older servers and snapshots still decode.
    var shrinkEnabled: Bool?
    var shrinkStartMs: Double?
    var shrinkIntervalMs: Double?
    var shrinkPct: Double?
    var shrinkMinRadiusM: Double?
    // Power-ups. Optional for the same reason.
    var powerupsEnabled: Bool?
    var powerups: [String]?
    var powerupMode: String?
    var powerupCharges: Double?
    var powerupCooldownsMs: [String: Double]?  // per power-up, in ms

    var areaShape: AreaShape { AreaShape(rawValue: shape ?? "") ?? .circle }
    var hasArea: Bool { areaShape == .circle ? center != nil : (polygon?.count ?? 0) >= 3 }
    var areaSummary: String {
        guard hasArea else { return "Not set" }
        switch areaShape {
        case .circle: return "Circle · \(Int(radiusM)) m radius"
        case .rectangle: return "Rectangle"
        case .polygon: return "Custom shape · \(polygon?.count ?? 0) points"
        }
    }

    var playersPickRoles: Bool {
        get { rolePick ?? false }
        set { rolePick = newValue }
    }
    var showSeekersToHiders: Bool {
        get { hidersSeeSeekers ?? false }
        set { hidersSeeSeekers = newValue }
    }
    var zoneShrinks: Bool {
        get { shrinkEnabled ?? false }
        set { shrinkEnabled = newValue }
    }
    var zoneShrinkStart: Double {
        get { shrinkStartMs ?? 10 * 60_000 }
        set { shrinkStartMs = newValue }
    }
    var zoneShrinkInterval: Double {
        get { shrinkIntervalMs ?? 5 * 60_000 }
        set { shrinkIntervalMs = newValue }
    }
    var zoneShrinkPct: Double {
        get { shrinkPct ?? 25 }
        set { shrinkPct = newValue }
    }
    var zoneMinRadius: Double {
        get { shrinkMinRadiusM ?? 50 }
        set { shrinkMinRadiusM = newValue }
    }
    var powerupsOn: Bool {
        get { powerupsEnabled ?? false }
        set { powerupsEnabled = newValue }
    }
    var enabledPowers: Set<Power> {
        get { Set((powerups ?? Power.allCases.map(\.rawValue)).compactMap(Power.init(rawValue:))) }
        set { powerups = Power.allCases.filter(newValue.contains).map(\.rawValue) }
    }
    var powerMode: PowerupMode {
        get { PowerupMode(rawValue: powerupMode ?? "") ?? .charges }
        set { powerupMode = newValue.rawValue }
    }
    var startingCharges: Int {
        get { Int(powerupCharges ?? 2) }
        set { powerupCharges = Double(newValue) }
    }
    /// How long a player waits after using this power-up before it works again. The server defaults to a minute.
    func cooldown(_ power: Power) -> Double { powerupCooldownsMs?[power.rawValue] ?? 60_000 }
    mutating func setCooldown(_ power: Power, _ ms: Double) {
        var all = powerupCooldownsMs ?? [:]
        all[power.rawValue] = ms
        powerupCooldownsMs = all
    }

    func describeChanges(_ keys: [String]) -> [String] {
        func toggle(_ name: String, _ enabled: Bool) -> String {
            "\(name): \(enabled ? "on" : "off")"
        }

        var details = keys.compactMap { key -> String? in
            switch key {
            case "durationMs": return "Hunt length: \(Fmt.duration(durationMs))"
            case "headStartMs": return "Head start: \(Fmt.duration(headStartMs))"
            case "pingIntervalMs": return "Ping interval: \(Fmt.duration(pingIntervalMs))"
            case "graceMs": return "Out-of-bounds grace: \(Fmt.duration(graceMs))"
            case "warnSeekers": return toggle("Warn seekers who leave the area", warnSeekers)
            case "darkHiderMs": return darkHiderMs == 0 ? "Offline hider conversion: off" : "Offline hider conversion: after \(Fmt.duration(darkHiderMs))"
            case "hiderSelfTag": return toggle("Hider self-tagging", hiderSelfTag)
            case "allowLateJoin": return toggle("Late joining", allowLateJoin)
            case "lateJoinRole": return "Late joiners become \(lateJoinRole)s"
            case "rolePick": return playersPickRoles ? "Players choose their own role" : "The leader assigns roles"
            case "chatEnabled": return toggle("Chat", chatEnabled)
            case "mediaEnabled": return toggle("Photos and videos", mediaEnabled)
            case "showTeamSpeed": return toggle("Teammate speed", showTeamSpeed)
            case "seekersSeeEachOther": return toggle("Seekers see each other live", seekersSeeEachOther)
            case "hidersSeeSeekers": return toggle("Hiders see seekers live", showSeekersToHiders)
            case "awards": return toggle("End-of-game awards", awards)
            case "shrinkEnabled": return toggle("Shrinking zone", zoneShrinks)
            case "shrinkStartMs": return "First zone shrink: \(Fmt.duration(zoneShrinkStart)) into the hunt"
            case "shrinkIntervalMs": return "Zone shrinks every \(Fmt.duration(zoneShrinkInterval))"
            case "shrinkPct": return "Each shrink: -\(Int(zoneShrinkPct))% radius"
            case "shrinkMinRadiusM": return "Smallest zone: \(Int(zoneMinRadius)) m"
            case "powerupsEnabled": return toggle("Power-ups", powerupsOn)
            case "powerupMode": return "Power-ups: \(powerMode.title.lowercased())"
            case "powerupCharges": return "Starting power-up charges: \(startingCharges)"
            case "powerupCooldownsMs":
                let list = Power.allCases.filter(enabledPowers.contains).map { "\($0.title) \(Fmt.duration(cooldown($0)))" }
                return "Power-up cooldowns: \(list.joined(separator: ", "))"
            case "powerups":
                let names = Power.allCases.filter(enabledPowers.contains).map(\.title)
                return names.isEmpty ? "No power-ups allowed" : "Power-ups allowed: \(names.joined(separator: ", "))"
            default: return nil
            }
        }
        if areaShape != .circle, keys.contains(where: { ["shape", "polygon", "center"].contains($0) }) {
            details.insert("Play area changed to a \(areaShape == .rectangle ? "rectangle" : "custom shape").", at: 0)
        } else if keys.contains("center") || keys.contains("shape") {
            details.insert("Play area changed. Radius is \(radiusM.formatted()) m.", at: 0)
        } else if keys.contains("radiusM") {
            details.insert("Play area radius changed to \(radiusM.formatted()) m", at: 0)
        }
        return details
    }
}

struct Timing: Codable, Equatable {
    var startsAt: Double
    var huntStartsAt: Double
    var endsAt: Double
    var nextPingAt: Double
}

enum AreaShape: String, CaseIterable, Identifiable {
    case circle, rectangle, polygon
    var id: String { rawValue }
    var title: String {
        switch self {
        case .circle: "Circle"
        case .rectangle: "Rectangle"
        case .polygon: "Draw"
        }
    }
}

enum Power: String, CaseIterable, Identifiable, Codable {
    case decoy, ghost, radar, zone_delay, pulse, sense, freeze
    var id: String { rawValue }
    var role: Role { [.pulse, .sense, .freeze].contains(self) ? .seeker : .hider }
    var title: String {
        switch self {
        case .decoy: "Decoy"
        case .ghost: "Ghost"
        case .radar: "Radar"
        case .zone_delay: "Zone delay"
        case .pulse: "Pulse"
        case .sense: "Proximity sense"
        case .freeze: "Freeze"
        }
    }
    var icon: String {
        switch self {
        case .decoy: "person.2.wave.2.fill"
        case .ghost: "eye.slash.fill"
        case .radar: "scope"
        case .zone_delay: "hourglass"
        case .pulse: "dot.radiowaves.left.and.right"
        case .sense: "sensor.tag.radiowaves.forward.fill"
        case .freeze: "snowflake"
        }
    }
    var detail: String {
        switch self {
        case .decoy: "Tap the map to pick a spot. At the next ping, seekers see you there instead of where you really are."
        case .ghost: "You're left out of the next ping seekers see. Once per game."
        case .radar: "See every seeker's live location for 30 seconds."
        case .zone_delay: "Push the next zone shrink back 2 minutes."
        case .pulse: "A ping right now that only seekers see. Hiders are told you used it, but not where they showed up."
        case .sense: "Find out whether any hider is within 150 m of you. Only seekers see the answer."
        case .freeze: "Every hider's live location shows to seekers for 60 seconds. Hiders are warned."
        }
    }
}

enum PowerupMode: String, CaseIterable, Identifiable {
    case charges, earned, pickups
    var id: String { rawValue }
    var title: String {
        switch self {
        case .charges: "Starting charges"
        case .earned: "Earned"
        case .pickups: "Map pickups"
        }
    }
    var detail: String {
        switch self {
        case .charges: "Everyone starts with the same number of charges."
        case .earned: "Seekers earn a charge for each tag. Hiders earn one for every ping they survive."
        case .pickups: "Power-up spots appear inside the play area. Walk within 20 m of one to grab a charge. Needs a play area."
        }
    }
}

struct PickupPos: Codable, Identifiable, Equatable {
    var id: String
    var lat: Double
    var lng: Double
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lng) }
}

struct PowerState: Codable, Equatable {
    var charges: Int
    var cooldownUntil: Double  // older servers: one shared cooldown
    var cooldowns: [String: Double]?  // per power-up
    var decoyAt: LatLng?  // where your armed Decoy will show you to seekers
    var ghostUsed: Bool
    var ghostPending: Bool
    var decoyPending: Bool
    var radarUntil: Double
    var freezeUntil: Double
    var pickups: [PickupPos]

    func readyAt(_ power: Power) -> Double { cooldowns?[power.rawValue] ?? cooldownUntil }
}

struct Zone: Codable, Equatable {
    var step: Int
    var radiusM: Double
    var nextRadiusM: Double?
    var nextShrinkAt: Double?
    var polygon: [LatLng]?
    var nextPolygon: [LatLng]?
}

struct RosterEntry: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var color: String
    var role: Role
    var isLeader: Bool
    var connected: Bool
}

struct LivePos: Codable, Identifiable, Equatable {
    var id: String
    var lat: Double
    var lng: Double
    var speed: Double?
    var at: Double
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lng) }
}

struct PingPos: Codable, Equatable {
    var id: String
    var lat: Double
    var lng: Double
    var at: Double
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lng) }
}

struct PingMsg: Codable, Equatable {
    var seq: Int
    var at: Double
    var seekersOnly: Bool?
    var positions: [PingPos]
}

struct GameState: Codable {
    var serverTime: Double
    var epoch: Int
    var status: String  // lobby | active | ended
    var role: Role
    var paused: Bool
    var timing: Timing
    var settings: GameSettings
    var zone: Zone?
    var roster: [RosterEntry]
    var hidersLeft: Int
    var live: [LivePos]
    var lastPing: PingMsg?
    var winner: String?
    var powerups: PowerState?
}

struct GameEventMsg: Codable, Identifiable {
    var type: String
    var at: Double
    var seq: Int?
    var playerId: String?
    var lat: Double?
    var lng: Double?
    var willConvert: Bool?
    var reason: String?
    var by: String?
    var winner: String?
    var changeId: String?
    var changedKeys: [String]?
    var settings: GameSettings?
    var step: Int?
    var radiusM: Double?
    var nextRadiusM: Double?
    var nextShrinkAt: Double?
    var number: Int?
    var pct: Int?
    var seekersOnly: Bool?
    var power: String?
    var until: Double?
    var near: Bool?
    var pickupId: String?
    var count: Int?
    var id: String { changeId ?? "\(type)-\(at)-\(playerId ?? "")" }
}

struct ChatEnvelope: Codable {
    var id: String
    var channel: String
    var senderId: String
    var kind: String
    var body: String?
    var mediaId: String?
    var mime: String?
    var size: Double?
    var at: Double
}

/// A chat message as stored on this phone. Chat and media live only on the devices.
struct LocalMessage: Codable, Identifiable, Equatable {
    var id: String
    var channel: String  // all | seekers | hiders
    var senderId: String
    var senderName: String
    var kind: String  // text | photo | video | gif | system
    var body: String?
    var mime: String?
    var mediaFile: String?  // file name inside the game's media folder
    var mediaId: String?
    var size: Double?
    var at: Double
    var mine: Bool
    var status: String  // sending | sent | failed | pending | downloading | downloaded | expired
    var saved: Bool?
}

// MARK: Results

struct PlayerStats: Codable {
    var distanceM: Double
    var hiderDistanceM: Double
    var seekerDistanceM: Double
    var topSpeedMps: Double
    var avgMovingSpeedMps: Double
    var movingMs: Double
    var stillMs: Double
    var points: Int
}

struct PlayerResult: Codable, Identifiable {
    var id: String
    var name: String
    var color: String
    var startRole: Role
    var finalRole: Role
    var convertedAt: Double?
    var left: Bool
    var survivedMs: Double
    var tagsMade: Int
    var stats: PlayerStats
    var route: [[Double]]  // [lat, lng, speed, t]
    var speedSeries: [[Double]]  // [t, speed]
}

struct Award: Codable, Identifiable {
    var id: String
    var title: String
    var playerIds: [String]
    var value: Double?
}

struct Geofence: Codable {
    var center: LatLng
    var radiusM: Double
    var finalRadiusM: Double?
    var shape: String?
    var polygon: [LatLng]?
    var finalPolygon: [LatLng]?
}

struct Results: Codable {
    var winner: String?
    var endReason: String?
    var startsAt: Double
    var huntStartsAt: Double
    var endsAt: Double
    var endedAt: Double
    var geofence: Geofence?
    var pings: [PingMsg]
    var events: [GameEventMsg]
    var players: [PlayerResult]
    var awards: [Award]
}

// MARK: Formatting

enum Fmt {
    static func duration(_ ms: Double) -> String {
        Duration.seconds(ms / 1000).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
    }
    static func speed(_ mps: Double, metric: Bool) -> String {
        metric ? String(format: "%.1f km/h", mps * 3.6) : String(format: "%.1f mph", mps * 2.23694)
    }
    static func dist(_ m: Double, metric: Bool) -> String {
        if metric { return m >= 1000 ? String(format: "%.2f km", m / 1000) : String(format: "%.0f m", m) }
        let ft = m * 3.28084
        return ft >= 1000 ? String(format: "%.2f mi", m / 1609.344) : String(format: "%.0f ft", ft)
    }
    /// Long-distance format for results: miles or km only.
    static func longDist(_ m: Double, metric: Bool) -> String {
        let v = metric ? m / 1000 : m / 1609.344
        return String(format: v < 1 ? "%.2f %@" : "%.1f %@", v, metric ? "km" : "mi")
    }
    static func clock(_ ms: Double) -> String {
        let s = max(0, Int((ms / 1000).rounded(.up)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
    static func minutes(_ ms: Double) -> String {
        let m = ms / 60_000
        return m == m.rounded() ? "\(Int(m)) min" : String(format: "%.1f min", m)
    }
    static func ago(_ ms: Double) -> String {
        let s = Int(max(0, ms) / 1000)
        return s < 60 ? "\(s)s ago" : "\(s / 60)m ago"
    }
}
