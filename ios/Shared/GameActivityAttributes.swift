import ActivityKit
import Foundation

struct GameActivityAttributes: ActivityAttributes {
    let gameCode: String

    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable {
            case headStart, nextPing, hunt, paused
        }

        let phase: Phase
        let role: String
        let hidersLeft: Int
        let pingsRemaining: Int?
        let countdown: ClosedRange<Date>?
    }
}
