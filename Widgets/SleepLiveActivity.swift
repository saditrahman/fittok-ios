import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

struct SleepLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SleepActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 10) {
                Label(context.attributes.title, systemImage: "moon.stars.fill")
                    .font(.headline)
                if context.state.pausedAt == nil {
                    Text(context.state.startedAt, style: .timer)
                        .font(.system(.title, design: .rounded).bold())
                } else {
                    Label("Tracking paused", systemImage: "pause.circle.fill")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button(intent: ToggleSleepPauseIntent()) {
                        Label(context.state.pausedAt == nil ? "Pause" : "Resume",
                              systemImage: context.state.pausedAt == nil ? "pause.fill" : "play.fill")
                    }
                    Button(intent: StopSleepIntent()) {
                        Label("Stop", systemImage: "stop.fill")
                    }
                }.buttonStyle(.borderedProminent)
            }
            .padding()
            .activityBackgroundTint(Color(red: 0.08, green: 0.18, blue: 0.13))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Label("Sleep", systemImage: "moon.stars.fill") }
                DynamicIslandExpandedRegion(.center) {
                    if context.state.pausedAt == nil { Text(context.state.startedAt, style: .timer) }
                    else { Text("Paused") }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Button(intent: ToggleSleepPauseIntent()) { Image(systemName: context.state.pausedAt == nil ? "pause.fill" : "play.fill") }
                        Button(intent: StopSleepIntent()) { Image(systemName: "stop.fill") }
                    }
                }
            } compactLeading: { Image(systemName: "moon.stars.fill") }
              compactTrailing: { Text(context.state.startedAt, style: .timer) }
              minimal: { Image(systemName: "moon.stars.fill") }
        }
    }
}

struct ToggleSleepPauseIntent: AppIntent {
    static var title: LocalizedStringResource = "Pause or resume sleep tracking"
    func perform() async throws -> some IntentResult {
        for activity in Activity<SleepActivityAttributes>.activities {
            let state = activity.content.state
            let now = Date()
            let next = SleepActivityAttributes.ContentState(
                startedAt: state.startedAt,
                pausedAt: state.pausedAt == nil ? now : nil,
                pausedSeconds: state.pausedSeconds + (state.pausedAt.map { now.timeIntervalSince($0) } ?? 0),
                isScheduled: state.isScheduled)
            await activity.update(ActivityContent(state: next, staleDate: nil))
        }
        return .result()
    }
}

struct StopSleepIntent: AppIntent {
    static var title: LocalizedStringResource = "Stop sleep tracking"
    func perform() async throws -> some IntentResult {
        for activity in Activity<SleepActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        return .result()
    }
}

@main
struct SleepLiveActivityBundle: WidgetBundle {
    var body: some Widget { SleepLiveActivity() }
}
