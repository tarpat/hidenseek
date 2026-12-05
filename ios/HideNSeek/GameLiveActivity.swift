import ActivityKit
import OSLog
import UIKit

@MainActor
final class GameLiveActivity {
    private typealias GameActivity = Activity<GameActivityAttributes>

    private enum Request {
        case show(String, GameActivityAttributes.ContentState)
        case end
    }

    private let logger = Logger(subsystem: "com.tarunpatanjali.hidenseek", category: "LiveActivity")
    private let startedGameKey = "liveActivity.startedGame"
    private var pending: Request?
    private var syncTask: Task<Void, Never>?

    func sync(gameCode: String, state: GameState, serverNow: Double, now: Date) {
        let timing = state.timing
        let phase: GameActivityAttributes.ContentState.Phase
        let deadline: Double?
        var pingsRemaining: Int?
        if state.paused {
            phase = .paused
            deadline = nil
        } else if serverNow < timing.huntStartsAt {
            phase = .headStart
            deadline = timing.huntStartsAt
        } else if timing.nextPingAt < timing.endsAt {
            phase = .nextPing
            deadline = timing.nextPingAt
            let interval = state.settings.pingIntervalMs
            let scheduled = ceil((timing.endsAt - timing.nextPingAt) / interval)
            // A delayed server tick collapses overdue scheduled pings into one.
            let skipped = floor(max(0, state.serverTime - timing.nextPingAt) / interval)
            pingsRemaining = Int(max(1, scheduled - skipped))
        } else {
            phase = .hunt
            deadline = timing.endsAt
        }

        let start = now.addingTimeInterval((timing.startsAt - serverNow) / 1000)
        let countdown = deadline.map { now.addingTimeInterval(($0 - serverNow) / 1000) }.flatMap { end in
            start < end ? start...end : nil
        }
        enqueue(
            .show(
                gameCode,
                .init(
                    phase: phase, role: state.role.label, hidersLeft: state.hidersLeft,
                    pingsRemaining: pingsRemaining, countdown: countdown)))
    }

    func end() {
        enqueue(.end)
    }

    private func enqueue(_ request: Request) {
        pending = request
        guard syncTask == nil else { return }
        // Keep updates and dismissal ordered even if several WebSocket messages arrive at once.
        syncTask = Task {
            while let request = pending {
                pending = nil
                switch request {
                case .show(let code, let state): await show(gameCode: code, state: state)
                case .end:
                    for activity in GameActivity.activities {
                        await activity.end(nil, dismissalPolicy: .immediate)
                    }
                    UserDefaults.standard.removeObject(forKey: startedGameKey)
                }
            }
            syncTask = nil
        }
    }

    private func show(gameCode: String, state: GameActivityAttributes.ContentState) async {
        let activities = GameActivity.activities
        let existing = activities.first { $0.attributes.gameCode == gameCode && ($0.activityState == .active || $0.activityState == .stale) }
        for activity in activities where activity.id != existing?.id {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        // A newer server update may have arrived while cleaning up an older activity.
        guard pending == nil else { return }

        let content = ActivityContent(state: state, staleDate: state.countdown?.upperBound.addingTimeInterval(5))
        if let existing {
            let previous = existing.content.state
            if previous.phase == state.phase, previous.role == state.role, previous.hidersLeft == state.hidersLeft,
                previous.pingsRemaining == state.pingsRemaining,
                deadlinesMatch(previous.countdown, state.countdown)
            {
                return
            }
            await existing.update(content)
            return
        }

        // A dismissed activity stays dismissed for this game, including after an app relaunch.
        guard UserDefaults.standard.string(forKey: startedGameKey) != gameCode,
            UIApplication.shared.applicationState == .active,
            ActivityAuthorizationInfo().areActivitiesEnabled,
            state.phase == .paused || (state.countdown?.upperBound ?? .distantPast) > .now
        else { return }
        do {
            _ = try GameActivity.request(attributes: .init(gameCode: gameCode), content: content, pushType: nil)
            UserDefaults.standard.set(gameCode, forKey: startedGameKey)
        } catch {
            logger.debug("Could not start Live Activity: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func deadlinesMatch(_ previous: ClosedRange<Date>?, _ next: ClosedRange<Date>?) -> Bool {
        guard let previous, let next else { return previous == next }
        // Ignore small clock corrections caused by ordinary WebSocket latency.
        return abs(previous.upperBound.timeIntervalSince(next.upperBound)) < 0.5
    }
}
