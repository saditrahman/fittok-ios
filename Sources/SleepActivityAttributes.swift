import ActivityKit
import Foundation

struct SleepActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var startedAt: Date
        var pausedAt: Date?
        var pausedSeconds: TimeInterval
        var isScheduled: Bool
    }

    var title: String
}
