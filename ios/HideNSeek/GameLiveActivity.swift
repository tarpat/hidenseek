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
        let hiding = serverNow < timing.huntStartsAt
        let phase: GameActivityAttributes.ContentState.Phase = state.paused ? .paused : (hiding ? .headStart : .hunt)
        let start = now.addingTimeInterval(((hiding ? timing.startsAt : timing.huntStartsAt) - serverNow) / 1000)
        let end = now.addingTimeInterval(((hiding ? timing.huntStartsAt : timing.endsAt) - serverNow) / 1000)
        let countdown = phase != .paused && start < end ? start...end : nil
        enqueue(.show(gameCode, .init(phase: phase, role: state.role.label, hidersLeft: state.hidersLeft, countdown: countdown)))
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
                case let .show(code, state): await show(gameCode: code, state: state)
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
               deadlinesMatch(previous.countdown, state.countdown) { return }
            await existing.update(content)
            return
        }

        // A dismissed activity stays dismissed for this game, including after an app relaunch.
        guard UserDefaults.standard.string(forKey: startedGameKey) != gameCode,
              UIApplication.shared.applicationState == .active,
              ActivityAuthorizationInfo().areActivitiesEnabled,
              state.phase == .paused || (state.countdown?.upperBound ?? .distantPast) > .now else { return }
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
