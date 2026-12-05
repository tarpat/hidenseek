import ActivityKit
import SwiftUI
import WidgetKit

@main
struct HideNSeekLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: GameActivityAttributes.self) { context in
            GameActivityView(context: context).lockScreen
                .activityBackgroundTint(Color(red: 0.04, green: 0.08, blue: 0.17))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let view = GameActivityView(context: context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    view.heading
                }
                DynamicIslandExpandedRegion(.trailing) {
                    view.clock.font(.title3.weight(.semibold)).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    view.detail.frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                view.symbol
            } compactTrailing: {
                CompactGameClock(activity: view)
            } minimal: {
                view.symbol
            }
        }
    }
}

private struct CompactGameClock: View {
    @Environment(\.self) private var environment
    let activity: GameActivityView

    var body: some View {
        // isDynamicIslandLimitedInWidth is in the iOS 27 SDK (Xcode 27, Swift 6.4). Older Xcodes,
        // such as the one on GitHub's runners, build without it and always show the clock.
        #if compiler(>=6.4)
            if #available(iOS 27.0, *), environment.isDynamicIslandLimitedInWidth {
                EmptyView()
            } else {
                styledClock
            }
        #else
            styledClock
        #endif
    }

    private var styledClock: some View {
        clock
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .lineLimit(1)
            .dynamicTypeSize(...DynamicTypeSize.large)
    }

    @ViewBuilder private var clock: some View {
        if !activity.context.isStale, let countdown = activity.context.state.countdown {
            // WidgetKit's running timer fills its proposed width. Size the slot with text
            // in the same font so the compact Island reserves only room for the digits.
            let showsHours = countdown.upperBound.timeIntervalSinceNow >= 3_599
            Text(verbatim: showsHours ? "8:88:88" : "88:88")
                .fixedSize(horizontal: true, vertical: false)
                .hidden()
                .overlay(alignment: .trailing) { activity.clock }
        } else {
            activity.clock
        }
    }
}

private struct GameActivityView {
    let context: ActivityViewContext<GameActivityAttributes>

    private var title: String {
        if context.isStale { return "Sync game" }
        switch context.state.phase {
        case .headStart: return "Head start"
        case .nextPing: return "Next ping"
        case .hunt: return "Game ends"
        case .paused: return "Game paused"
        }
    }

    private var icon: String {
        if context.isStale { return "arrow.clockwise" }
        switch context.state.phase {
        case .headStart: return "hourglass"
        case .nextPing: return "dot.radiowaves.left.and.right"
        case .hunt: return "location.circle.fill"
        case .paused: return "pause.fill"
        }
    }

    var symbol: some View {
        Image(systemName: icon)
            .foregroundStyle(context.isStale || context.state.phase == .paused ? .orange : .cyan)
            .accessibilityLabel(title)
    }

    var heading: some View {
        Label(title, systemImage: icon)
            .labelStyle(.titleAndIcon)
            .font(.subheadline.weight(.semibold))
    }

    @ViewBuilder var clock: some View {
        if context.isStale {
            Text("—").accessibilityLabel("Countdown unavailable")
        } else if let countdown = context.state.countdown {
            Text(timerInterval: countdown, countsDown: true)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .foregroundStyle(context.state.phase == .hunt ? Color.red : Color.primary)
        }
    }

    var detail: some View {
        VStack(alignment: .leading, spacing: 4) {
            if context.isStale {
                Text("Open Hide n Seek to refresh")
            } else {
                if let remaining = context.state.pingsRemaining {
                    Text("\(remaining) \(remaining == 1 ? "ping" : "pings") remaining")
                        .foregroundStyle(.primary)
                }
                Text("\(context.state.role) · \(context.state.hidersLeft) \(context.state.hidersLeft == 1 ? "hider" : "hiders") left")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    var lockScreen: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Hide n Seek").font(.caption.weight(.medium)).foregroundStyle(.cyan)
                heading
                detail
            }
            Spacer(minLength: 0)
            clock.font(.title2.weight(.bold)).lineLimit(1)
        }
        .padding(16)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}
