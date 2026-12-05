import MapKit
import SwiftUI

/// Leader's power-up rules, pushed from Game rules. Edits flow back through the binding,
/// and GameSettingsView sends them to the server.
struct PowerupSettingsView: View {
    @Binding var s: GameSettings
    @State private var editingCooldown: Power?

    var body: some View {
        Form {
            Section {
                Toggle("Power-ups", isOn: $s.powerupsOn)
            } footer: {
                Text("Give players one-shot abilities that bend the rules for a moment. Everyone is told whenever one is used. The server checks every use, so they can't be faked.")
            }
            if s.powerupsOn {
                Section {
                    Picker("Players get charges", selection: $s.powerMode) {
                        ForEach(PowerupMode.allCases) { Text($0.title).tag($0) }
                    }
                    if s.powerMode == .charges {
                        Stepper("Starting charges: \(s.startingCharges)", value: $s.startingCharges, in: 1...10)
                    }
                } header: {
                    Text("Charges")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(s.powerMode.detail)
                        if s.powerMode == .pickups && !s.hasArea {
                            Text("Set a play area first, or no spots will appear.").foregroundStyle(.orange)
                        }
                        if s.powerMode == .charges {
                            Text("Changing this during a game gives everyone the difference, or takes it away.")
                        }
                        Text("Each use costs one charge. After using a power-up, a player waits out its cooldown before using that one again.")
                    }
                }
                powerSection("Hider power-ups", role: .hider)
                powerSection("Seeker power-ups", role: .seeker)
            }
        }
        .navigationTitle("Power-ups")
        .sheet(item: $editingCooldown) { power in
            GameDurationPicker(
                title: "\(power.title) cooldown", maximumHours: 1, allowsZero: true, note: "Set to zero for no cooldown.",
                milliseconds: s.cooldown(power)
            ) { ms in
                s.setCooldown(power, ms)
            }
            .presentationDetents([.height(330), .large])
        }
    }

    private func powerSection(_ title: String, role: Role) -> some View {
        Section {
            ForEach(Power.allCases.filter { $0.role == role }) { power in
                Toggle(
                    isOn: Binding(
                        get: { s.enabledPowers.contains(power) },
                        set: { on in
                            var set = s.enabledPowers
                            if on { set.insert(power) } else { set.remove(power) }
                            s.enabledPowers = set
                        }
                    )
                ) {
                    PowerLabel(power: power)
                }
                if s.enabledPowers.contains(power) {
                    Button {
                        editingCooldown = power
                    } label: {
                        LabeledContent("Cooldown", value: s.cooldown(power) == 0 ? "None" : Fmt.duration(s.cooldown(power)))
                            .padding(.leading, 42)
                    }
                    .foregroundStyle(.primary)
                }
            }
        } header: {
            Text(title)
        } footer: {
            if role == .hider && s.enabledPowers.contains(.zone_delay) && !s.zoneShrinks {
                Text("Zone delay only works when the shrinking zone is on.")
            }
        }
    }
}

struct PowerLabel: View {
    let power: Power

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: power.icon)
                .font(.title3)
                .foregroundStyle(power.role.tint)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(power.title)
                Text(power.detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// The in-game power-up picker for the player's current role.
struct PowerupSheet: View {
    @Environment(GameClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var confirm: Power?
    @State private var placingDecoy = false

    var body: some View {
        NavigationStack {
            List {
                if let p = client.state?.powerups, let s = client.state?.settings {
                    Section {
                        LabeledContent("Charges", value: "\(p.charges)")
                    } footer: {
                        Text(s.powerMode.detail)
                    }
                    Section("\(client.myRole.label) power-ups") {
                        // Zone delay does nothing without a shrinking zone, so it isn't offered.
                        let powers = Power.allCases.filter {
                            $0.role == client.myRole && s.enabledPowers.contains($0) && ($0 != .zone_delay || s.zoneShrinks)
                        }
                        ForEach(powers) { power in
                            // Each row has its own clock: a TimelineView around the whole List doesn't reliably
                            // refresh List rows, so "Ready in" stayed frozen until the sheet was reopened.
                            TimelineView(.periodic(from: .now, by: 1)) { _ in
                                row(power, state: p)
                            }
                        }
                        if powers.isEmpty { Text("The leader hasn't allowed any power-ups for your team.").foregroundStyle(.secondary) }
                    }
                }
            }
            .navigationTitle("Power-ups")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close") { dismiss() } } }
            .navigationDestination(isPresented: $placingDecoy) { DecoyPicker { dismiss() } }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ power: Power, state p: PowerState) -> some View {
        let blocked = blockedReason(power, state: p)
        return VStack(alignment: .trailing, spacing: 4) {
            HStack {
                PowerLabel(power: power)
                Spacer(minLength: 8)
                Button("Use") { if power == .decoy { placingDecoy = true } else { confirm = power } }
                    .buttonStyle(.borderedProminent)
                    .tint(power.role.tint)
                    .disabled(blocked != nil)
                    .confirmationDialog(
                        "Use \(power.title)?", isPresented: Binding(get: { confirm == power }, set: { if !$0 { confirm = nil } })
                    ) {
                        Button("Use \(power.title)") {
                            client.usePowerup(power)
                            dismiss()
                        }
                    } message: {
                        Text(power.detail + " Everyone will be told you used it.")
                    }
            }
            if let blocked { Text(blocked).font(.caption2).foregroundStyle(.orange) }
        }
    }

    /// Mirrors the server's checks so the button state is honest. The server still has the final say.
    private func blockedReason(_ power: Power, state p: PowerState) -> String? {
        guard let s = client.state else { return "Not connected" }
        let now = client.serverNow
        if s.paused { return "Game is paused" }
        if now < s.timing.huntStartsAt { return "Unlocks when the head start ends" }
        if p.charges < 1 { return "No charges" }
        if p.readyAt(power) > now { return "Ready in \(Fmt.clock(p.readyAt(power) - now))" }
        switch power {
        case .ghost:
            if p.ghostUsed { return "Already used this game" }
        case .decoy:
            if p.decoyPending || p.ghostPending { return "Already set for the next ping" }
        case .zone_delay:
            if s.zone?.nextShrinkAt == nil { return "No zone shrink coming" }
        case .freeze:
            if p.freezeUntil > now { return "Already active" }
        case .sense:
            if client.myLocation == nil { return "Waiting for your location" }
        default: break
        }
        return nil
    }
}

/// Small status chips under the HUD for active power-up effects.
struct PowerupStatus: View {
    @Environment(GameClient.self) private var client

    var body: some View {
        if let p = client.state?.powerups, client.state?.paused == false {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let now = client.serverNow
                let chips = chips(p, now: now)
                if !chips.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(chips, id: \.text) { chip in
                            Label(chip.text, systemImage: chip.icon)
                                .font(.caption.bold()).monospacedDigit()
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(chip.color, in: Capsule()).foregroundStyle(.white)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private struct Chip {
        let text: String
        let icon: String
        let color: Color
        init(_ text: String, _ icon: String, _ color: Color) {
            self.text = text
            self.icon = icon
            self.color = color
        }
    }

    private func chips(_ p: PowerState, now: Double) -> [Chip] {
        var out: [Chip] = []
        if p.freezeUntil > now {
            let text = client.myRole == .hider ? "Seekers see you \(Fmt.clock(p.freezeUntil - now))" : "Freeze \(Fmt.clock(p.freezeUntil - now))"
            out.append(Chip(text, "snowflake", client.myRole == .hider ? .red : .cyan))
        }
        if p.radarUntil > now { out.append(Chip("Radar \(Fmt.clock(p.radarUntil - now))", "scope", .blue)) }
        if p.ghostPending { out.append(Chip("Ghost ready", "eye.slash.fill", .indigo)) }
        if p.decoyPending { out.append(Chip("Decoy ready", "person.2.wave.2.fill", .indigo)) }
        return out
    }
}

extension GameClient {
    /// Banner text for a power-up use. Everyone is told; only seekers get Proximity sense's answer.
    func powerupText(_ power: Power, _ e: GameEventMsg, mine: Bool, who: String) -> String {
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
}

/// Map for placing a Decoy: tap where seekers should see you at the next ping. Must be inside the zone.
struct DecoyPicker: View {
    @Environment(GameClient.self) private var client
    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var spot: CLLocationCoordinate2D?
    let done: () -> Void

    var body: some View {
        let inside = spot.map { client.state?.zoneContains($0) ?? true } ?? false
        VStack(spacing: 0) {
            MapReader { proxy in
                Map(position: $camera) {
                    UserAnnotation()
                    ZoneContent(state: client.state)
                    if let spot {
                        Annotation("Decoy", coordinate: spot) { DecoyMarker() }
                    }
                }
                .mapStyle(.standard(pointsOfInterest: .excludingAll))
                .onTapGesture { point in
                    if let c = proxy.convert(point, from: .local) { spot = c }
                }
            }
            VStack(spacing: 8) {
                Text(spot == nil ? "Tap the map where seekers should see you at the next ping." : inside ? "Seekers will see you here at the next ping." : "Pick a spot inside the play area.")
                    .font(.footnote).foregroundStyle(spot != nil && !inside ? .orange : .secondary).multilineTextAlignment(.center)
                Button {
                    if let spot { client.usePowerup(.decoy, at: spot) }
                    done()
                } label: {
                    Text("Place decoy").font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(Role.hider.tint).controlSize(.large)
                .disabled(!inside)
                Text("Everyone will be told you used it, but not where it is.").font(.caption2).foregroundStyle(.secondary)
            }
            .padding()
        }
        .navigationTitle("Place your decoy")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct DecoyMarker: View {
    var body: some View {
        Image(systemName: "person.2.wave.2.fill").font(.callout.bold()).foregroundStyle(.white)
            .padding(7).background(Role.hider.tint.opacity(0.8), in: Circle())
            .overlay(Circle().stroke(.white, style: StrokeStyle(lineWidth: 2, dash: [3, 3])))
    }
}

extension GameState {
    /// Mirrors the server's check that a spot is inside the current zone. With no play area set, anywhere counts.
    func zoneContains(_ c: CLLocationCoordinate2D) -> Bool {
        if settings.areaShape != .circle {
            guard let poly = zone?.polygon ?? settings.polygon, poly.count >= 3 else { return true }
            var inside = false
            var j = poly.count - 1
            for i in poly.indices {
                let a = poly[i]
                let b = poly[j]
                if (a.lat > c.latitude) != (b.lat > c.latitude), c.longitude < (b.lng - a.lng) * (c.latitude - a.lat) / (b.lat - a.lat) + a.lng {
                    inside.toggle()
                }
                j = i
            }
            return inside
        }
        guard let center = settings.center else { return true }
        let d = CLLocation(latitude: c.latitude, longitude: c.longitude).distance(from: CLLocation(latitude: center.lat, longitude: center.lng))
        return d <= zone?.radiusM ?? settings.radiusM
    }
}
