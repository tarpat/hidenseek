import MapKit
import SwiftUI

struct LobbyView: View {
    @Environment(GameClient.self) private var client
    @State private var seekers = 1
    @State private var showChat = false
    @State private var confirmLeave = false

    private var roster: [RosterEntry] { client.roster }
    private var problem: String? {
        let roles = roster.map(\.role)
        if roles.contains(.unassigned) { return "Everyone needs a role" }
        if !roles.contains(.hider) { return "Need at least one hider" }
        if !roles.contains(.seeker) { return "Need at least one seeker" }
        return nil
    }
    private var rolePickOn: Bool { client.state?.settings.playersPickRoles ?? false }
    /// Players pick hider or seeker for themselves when the leader allows it. A referee keeps that role,
    /// and the leader already sets their own role from the player list.
    private var canPickOwnRole: Bool { rolePickOn && !client.isLeader && client.myRole != .referee }
    private var roleCounts: String {
        let hiders = roster.filter { $0.role == .hider }.count
        let seekers = roster.filter { $0.role == .seeker }.count
        let open = roster.filter { $0.role == .unassigned }.count
        return "\(hiders) hider\(hiders == 1 ? "" : "s") · \(seekers) seeker\(seekers == 1 ? "" : "s")" + (open > 0 ? " · \(open) undecided" : "")
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        VStack(alignment: .leading) {
                            Text("Join code").font(.caption).foregroundStyle(.secondary)
                            Text(client.gameCode ?? "").font(.system(size: 34, weight: .bold, design: .monospaced))
                        }
                        Spacer()
                        ShareLink(item: "Join my Hide n Seek game! Code: \(client.gameCode ?? "")  hidenseek://join/\(client.gameCode ?? "")") {
                            Image(systemName: "square.and.arrow.up")
                                .font(.title2)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                                .accessibilityLabel("Share join code")
                        }
                    }
                    if canPickOwnRole {
                        Picker("Your role", selection: Binding(get: { client.myRole }, set: { client.chooseRole($0) })) {
                            if client.myRole == .unassigned { Text("Choose…").tag(Role.unassigned) }
                            Text("Hider").tag(Role.hider)
                            Text("Seeker").tag(Role.seeker)
                        }
                        .tint(client.myRole.tint)
                    } else {
                        HStack {
                            Text("Your role")
                            Spacer()
                            Text(client.myRole.label).bold().foregroundStyle(client.myRole.tint)
                        }
                    }
                } footer: {
                    if canPickOwnRole {
                        Text("The leader lets everyone pick a side. They can still change your role.")
                    }
                }

                Section("Players (\(roster.count))") {
                    ForEach(roster) { p in PlayerRow(p: p) }
                }

                if client.isLeader, let s = client.state?.settings {
                    Section {
                        Toggle(
                            "Players choose their roles",
                            isOn: Binding(
                                get: { s.playersPickRoles },
                                set: { on in
                                    var next = s
                                    next.playersPickRoles = on
                                    client.updateSettings(next, from: s)
                                }))
                        Stepper("Seekers: \(seekers)", value: $seekers, in: 1...max(1, roster.count))
                        Button("Randomize roles") { client.assignRandom(seekers: seekers) }
                    } header: {
                        Text("Roles")
                    } footer: {
                        if s.playersPickRoles {
                            Text("Everyone picks hider or seeker. \(roleCounts). You can still change anyone's role.")
                        } else {
                            Text("You assign roles. Turn on to let players pick their own side.")
                        }
                    }
                    Section("Game setup") {
                        NavigationLink {
                            GameSettingsView(initial: s)
                        } label: {
                            LabeledContent("Rules", value: "\(Fmt.duration(s.headStartMs)) head start · \(Fmt.duration(s.durationMs)) hunt")
                        }
                        NavigationLink {
                            GeofenceEditorView(settings: s).equatable()
                        } label: {
                            LabeledContent("Play area", value: s.areaSummary)
                        }
                    }
                    Section {
                        Button("Start game") { client.startGame() }.disabled(problem != nil).bold()
                        if let problem {
                            Text(problem).font(.footnote).foregroundStyle(.secondary)
                        } else if !s.hasArea {
                            Text("No play area is set, so players won't be kept inside a boundary.").font(.footnote).foregroundStyle(.orange)
                        }
                    }
                } else {
                    Section {
                        if rolePickOn { Text(roleCounts).font(.subheadline.bold()) }
                        let pickFirst = rolePickOn && client.myRole == .unassigned
                        Text((pickFirst ? "Pick a role above, then keep" : "Keep") + " the app open until the leader starts the game.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Lobby")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Leave", role: .destructive) { confirmLeave = true }
                        .confirmationDialog("Leave this game?", isPresented: $confirmLeave) {
                            Button("Leave game", role: .destructive) { client.leave() }
                        }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showChat = true
                    } label: {
                        Label("Chat", systemImage: "bubble.left.and.bubble.right")
                    }
                    .badge(client.unread.values.reduce(0, +))
                }
            }
            .sheet(isPresented: $showChat) { ChatView() }
        }
    }
}

struct PlayerRow: View {
    @Environment(GameClient.self) private var client
    let p: RosterEntry

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(image: client.avatars[p.id], colorHex: p.color, initial: p.name, size: 36, ring: p.role.tint)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(p.name + (p.id == client.myID ? " (you)" : ""))
                    if p.isLeader { Image(systemName: "crown.fill").foregroundStyle(.yellow).font(.caption) }
                }
                if !p.connected { Text("offline").font(.caption).foregroundStyle(.orange) }
            }
            Spacer()
            if client.isLeader {
                Menu {
                    ForEach([Role.hider, .seeker, .referee], id: \.self) { r in Button(r.label) { client.setRole(p.id, r) } }
                    if p.id != client.myID { Button("Remove from game", role: .destructive) { client.kick(p.id) } }
                } label: {
                    Text(p.role == .unassigned ? "Choose role" : p.role.label).foregroundStyle(p.role.tint).bold()
                }
            } else {
                Text(p.role == .unassigned ? "—" : p.role.label).foregroundStyle(p.role.tint).bold()
            }
        }
    }
}

struct GameSettingsView: View {
    @Environment(GameClient.self) private var client
    @State private var s: GameSettings
    @State private var editingDuration: GameDurationSetting?

    init(initial: GameSettings) { _s = State(initialValue: initial) }

    private func durationRow(_ setting: GameDurationSetting) -> some View {
        let value = s[keyPath: setting.keyPath]
        let summary = setting == .offlineHider && value == 0 ? "Off" : Fmt.duration(value)
        return Button {
            editingDuration = setting
        } label: {
            LabeledContent(setting.rawValue, value: summary)
                .foregroundStyle(.primary)
                .contentShape(Rectangle())
        }
    }

    private var powerupSummary: String {
        guard s.powerupsOn else { return "Off" }
        let n = s.enabledPowers.count
        return "\(n) of \(Power.allCases.count) · \(s.powerMode.title)"
    }

    /// e.g. "500 m → 375 m → 281 m … over 4 shrinks", based on the current hunt length.
    private var shrinkSummary: String {
        let available = s.durationMs - s.zoneShrinkStart
        guard available > 0 else { return "The first shrink is after the hunt ends, so the zone won't shrink." }
        let count = Int(((available - 1) / s.zoneShrinkInterval).rounded(.down)) + 1
        var radii = [s.radiusM]
        while radii.count <= count {
            let next = max(min(s.zoneMinRadius, s.radiusM), (s.radiusM * pow(1 - s.zoneShrinkPct / 100, Double(radii.count))).rounded())
            if next >= radii.last! { break }
            radii.append(next)
        }
        let path = radii.map { "\(Int($0)) m" }.joined(separator: " → ")
        if s.areaShape != .circle {
            let pct = radii.map { "\(Int(($0 / s.radiusM * 100).rounded()))%" }.joined(separator: " → ")
            return "First shrink \(Fmt.duration(s.zoneShrinkStart)) into the hunt, then every \(Fmt.duration(s.zoneShrinkInterval)). "
                + "Your shape shrinks toward its middle, keeping its outline: \(pct) of its original size. The next zone shows as a dashed red outline."
        }
        return "First shrink \(Fmt.duration(s.zoneShrinkStart)) into the hunt, then every \(Fmt.duration(s.zoneShrinkInterval)). \(path). The next zone shows as a dashed red circle."
    }

    var body: some View {
        Form {
            Section("Timing") {
                durationRow(.headStart)
                durationRow(.hunt)
                durationRow(.ping)
            }
            Section {
                durationRow(.grace)
                Toggle("Warn seekers who leave the area", isOn: $s.warnSeekers)
                durationRow(.offlineHider)
            } header: {
                Text("Rules")
            } footer: {
                Text("Hiders who stay outside the play area past the grace period, or who stop sharing their location, become seekers.")
            }
            Section {
                Toggle("Shrinking zone", isOn: $s.zoneShrinks)
                if s.zoneShrinks {
                    durationRow(.shrinkStart)
                    durationRow(.shrinkInterval)
                    Stepper("Each shrink: -\(Int(s.zoneShrinkPct))% radius", value: $s.zoneShrinkPct, in: 5...75, step: 5)
                    Stepper("Smallest zone: \(Int(s.zoneMinRadius)) m", value: $s.zoneMinRadius, in: 10...1000, step: 10)
                }
            } header: {
                Text("Shrinking zone")
            } footer: {
                if s.zoneShrinks {
                    Text(shrinkSummary)
                } else {
                    Text("The play area gets smaller during the hunt, pushing hiders toward the middle.")
                }
            }
            Section {
                NavigationLink {
                    PowerupSettingsView(s: $s)
                } label: {
                    LabeledContent("Power-ups", value: powerupSummary)
                }
            }
            Section("Players") {
                Toggle("Hiders can mark themselves tagged", isOn: $s.hiderSelfTag)
                Toggle("Allow joining after the game starts", isOn: $s.allowLateJoin)
                if s.allowLateJoin {
                    Picker("Late joiners become", selection: $s.lateJoinRole) {
                        Text("Seekers").tag("seeker")
                        Text("Hiders").tag("hider")
                    }
                }
                Toggle("Seekers see each other live", isOn: $s.seekersSeeEachOther)
                Toggle("Hiders see seekers live", isOn: $s.showSeekersToHiders)
                Toggle("Show teammates' speed", isOn: $s.showTeamSpeed)
            }
            Section("Chat & results") {
                Toggle("Chat", isOn: $s.chatEnabled)
                Toggle("Photos & videos", isOn: $s.mediaEnabled).disabled(!s.chatEnabled)
                Toggle("End-of-game awards", isOn: $s.awards)
            }
        }
        .navigationTitle("Game rules")
        .onChange(of: s) { old, new in client.updateSettings(new, from: old) }
        .sheet(item: $editingDuration) { setting in
            GameDurationPicker(
                title: setting.rawValue, maximumHours: setting.maximumHours, allowsZero: setting.allowsZero,
                note: setting == .offlineHider ? "Set to zero to turn off offline conversion." : nil,
                milliseconds: s[keyPath: setting.keyPath]
            ) { milliseconds in
                s[keyPath: setting.keyPath] = milliseconds
            }
            .presentationDetents([.height(330), .large])
        }
    }
}

private enum GameDurationSetting: String, Identifiable {
    case headStart = "Head start"
    case hunt = "Hunt length"
    case ping = "Ping interval"
    case grace = "Out-of-bounds grace"
    case offlineHider = "Offline hider conversion"
    case shrinkStart = "First shrink after"
    case shrinkInterval = "Shrink every"

    var id: Self { self }
    var allowsZero: Bool { self != .hunt && self != .ping && self != .shrinkInterval }
    var maximumHours: Int { self == .hunt || self == .shrinkStart ? 6 : 1 }

    var keyPath: WritableKeyPath<GameSettings, Double> {
        switch self {
        case .headStart: return \.headStartMs
        case .hunt: return \.durationMs
        case .ping: return \.pingIntervalMs
        case .grace: return \.graceMs
        case .offlineHider: return \.darkHiderMs
        case .shrinkStart: return \.zoneShrinkStart
        case .shrinkInterval: return \.zoneShrinkInterval
        }
    }
}

/// Hours, minutes and seconds wheels for a duration setting. Also used for power-up cooldowns.
struct GameDurationPicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var seconds: Int
    private let title: String
    private let maximumHours: Int
    private let allowsZero: Bool
    private let note: String?
    private let initialSeconds: Int
    private let save: (Double) -> Void

    init(title: String, maximumHours: Int, allowsZero: Bool, note: String? = nil, milliseconds: Double, save: @escaping (Double) -> Void) {
        self.title = title
        self.maximumHours = maximumHours
        self.allowsZero = allowsZero
        self.note = note
        self.save = save
        initialSeconds = Int((milliseconds / 1000).rounded())
        _seconds = State(initialValue: initialSeconds)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 4) {
                HStack(spacing: 0) {
                    wheel("Hours", unitSeconds: 3600, values: 0...maximumHours)
                    wheel("Minutes", unitSeconds: 60, values: 0...lastSubhourValue)
                    wheel("Seconds", unitSeconds: 1, values: 0...lastSubhourValue)
                }
                if let note {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Set") {
                        if seconds != initialSeconds { save(Double(seconds) * 1000) }
                        dismiss()
                    }
                    .disabled(seconds == 0 && !allowsZero)
                }
            }
        }
    }

    private var lastSubhourValue: Int { seconds / 3600 == maximumHours ? 0 : 59 }

    private func wheel(_ title: String, unitSeconds: Int, values: ClosedRange<Int>) -> some View {
        let selection = Binding {
            unitSeconds == 3600 ? seconds / unitSeconds : (seconds / unitSeconds) % 60
        } set: { value in
            let current = unitSeconds == 3600 ? seconds / unitSeconds : (seconds / unitSeconds) % 60
            seconds = min(maximumHours * 3600, seconds + (value - current) * unitSeconds)
        }
        return VStack(spacing: 0) {
            Text(title).font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            Picker(title, selection: selection) {
                ForEach(values, id: \.self) { Text($0.formatted()).monospacedDigit().tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.wheel)
            .frame(height: 180)
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .clipped()
        .contentShape(Rectangle())
    }
}
