import SwiftUI

/// "How to play", reachable from the Home screen. Short cards that a new player can skim in a
/// minute. Timings are the defaults; the leader can change them per game.
struct RulesView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                quickStart
                RuleCard(icon: "person.2.fill", color: .purple, title: "The teams") {
                    TeamRow(role: .hider, text: "Hide inside the play area and stay free until the clock runs out.")
                    TeamRow(role: .seeker, text: "Hunt the hiders down on foot and tag them in person.")
                    TeamRow(role: .referee, text: "Optional. The leader can sit out and watch everyone live.")
                }
                RuleCard(icon: "dot.radiowaves.left.and.right", color: .orange, title: "Pings") {
                    Bullet("Every **5 minutes**, a ping shows **everyone's location to everyone**.")
                    Bullet("The first ping fires when the head start ends.")
                    Bullet("Between pings you only see your own team live.")
                    Bullet("The top bar counts down to the next ping.")
                }
                RuleCard(icon: "hand.tap.fill", color: .red, title: "Tagging") {
                    Bullet("Catch a hider in person, then tap **Tag** and pick their name.")
                    Bullet("Tagged hiders **join the seekers** right away.")
                    Bullet("Caught but nobody tagged you? Tap **I'm out** to be honest.")
                }
                RuleCard(icon: "circle.dashed", color: .orange, title: "Stay in bounds") {
                    Bullet("The play area is drawn on the map: a circle, a rectangle or a custom shape.")
                    Bullet("Hiders who leave have **60 seconds** to get back, or they become seekers.")
                    Bullet("Everyone gets an alert showing where you left.")
                    Bullet("Hiders who stop sharing their location for **2 minutes** become seekers too.")
                }
                RuleCard(icon: "arrow.down.right.and.arrow.up.left", color: .red, title: "Shrinking zone", tag: "If the leader turns it on") {
                    Bullet("The play area gets smaller in steps during the hunt.")
                    Bullet("The next zone shows as a **dashed red outline**, with a countdown.")
                    Bullet("Be inside it before it shrinks.")
                }
                powerups
                RuleCard(icon: "trophy.fill", color: .yellow, title: "Winning") {
                    TeamRow(role: .seeker, text: "Win by tagging **every hider** before time runs out.")
                    TeamRow(role: .hider, text: "Win if **at least one hider** is still free when the clock ends.")
                    Bullet("After the game, see everyone's route, stats and awards.")
                }
                RuleCard(icon: "exclamationmark.shield.fill", color: .green, title: "Play safe") {
                    Bullet("Stay off roads and private property.")
                    Bullet("Agree on the boundary out loud before you start.")
                    Bullet("Keep the app open until the game starts, then you can lock your phone.")
                }
                Text("Times shown are the defaults. The game leader can change them, and any change shows up as a banner for everyone.")
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Rules")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Hide n Seek").font(.largeTitle.bold())
            Text("Real-world hide and seek. Hiders hide, seekers hunt, and pings give everyone away every few minutes.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
    }

    private var quickStart: some View {
        RuleCard(icon: "bolt.fill", color: .blue, title: "Quick start") {
            Step(1, "**Create** a game, or **join** with a 6-letter code.")
            Step(2, "The leader picks **roles** and draws the **play area**.")
            Step(3, "Hiders get a **5-minute head start** to hide. Seekers wait.")
            Step(4, "Seekers hunt for **30 minutes**. Pings reveal everyone.")
            Step(5, "Tagged hiders become seekers. **Last hider standing wins.**")
        }
    }

    private var powerups: some View {
        RuleCard(icon: "bolt.circle.fill", color: .indigo, title: "Power-ups", tag: "If the leader turns them on") {
            Bullet("Tap ⚡ to use one. Each use costs a **charge**, then you wait a minute.")
            Bullet("Everyone is told when a power-up is used.")
            ForEach([Role.hider, .seeker], id: \.self) { role in
                Text("\(role.label)s").font(.subheadline.bold()).foregroundStyle(role.tint).padding(.top, 4)
                ForEach(Power.allCases.filter { $0.role == role }) { p in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: p.icon).foregroundStyle(role.tint).frame(width: 22)
                        Text("**\(p.title):** \(p.detail)").font(.subheadline)
                    }
                }
            }
        }
    }
}

// MARK: Building blocks

private struct RuleCard<Content: View>: View {
    let icon: String
    let color: Color
    let title: String
    var tag: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.headline).foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(color.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                Text(title).font(.title3.bold())
                Spacer(minLength: 0)
            }
            if let tag {
                Text(tag).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color(.tertiarySystemFill), in: Capsule())
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

private struct Bullet: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(.secondary).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
            Text(text).font(.subheadline)
        }
    }
}

private struct Step: View {
    let number: Int
    let text: LocalizedStringKey
    init(_ number: Int, _ text: LocalizedStringKey) {
        self.number = number
        self.text = text
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)").font(.subheadline.bold()).foregroundStyle(.white)
                .frame(width: 24, height: 24).background(.blue, in: Circle())
            Text(text).font(.subheadline).padding(.top, 2)
        }
    }
}

private struct TeamRow: View {
    let role: Role
    let text: LocalizedStringKey

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(role.label.uppercased()).font(.caption.bold()).foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(role.tint, in: Capsule())
                .frame(width: 84, alignment: .leading)
            Text(text).font(.subheadline)
        }
    }
}
