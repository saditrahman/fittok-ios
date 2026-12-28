import ActivityKit
import SwiftUI
import UserNotifications

struct SleepTrackerScreen: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var history: SleepHistory
    @State private var showSchedule = false
    @State private var confirmEnd = false
    @State private var entryToDelete: SleepHistory.Entry?
    @State private var startDate = Date.now
    @State private var endDate = Date.now
    @State private var scheduleError: String?
    private let storageKey: String

    init(account: String) {
        storageKey = "fittok.sleep.sessions.\(account)"
        let saved = UserDefaults.standard.data(forKey: storageKey)
        _history = State(initialValue: saved.flatMap { try? JSONDecoder().decode(SleepHistory.self, from: $0) } ?? SleepHistory())
    }

    var body: some View {
        List {
            Section {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    overview(at: timeline.date)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            Section {
                if let session = history.active {
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        if session.start > timeline.date {
                            Button("Cancel scheduled session", systemImage: "calendar.badge.minus", role: .destructive) {
                                update { $0.cancelScheduled(at: .now) }
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 16) { trackedControls(session) }
                                .buttonStyle(.borderless)
                        }
                    }
                } else {
                    Button("Start sleep session", systemImage: "play.circle") { update { $0.start(at: .now) } }
                    Button("Schedule sleep session", systemImage: "calendar.badge.clock", action: openSchedule)
                }
            } footer: {
                Text("Start and end a session in FitTok, or schedule bedtime and wake time in advance. FitTok logs those times automatically. These sessions are estimates of your sleep.")
            }
            Section("Sleep history") {
                if history.entries.isEmpty {
                    Text("Your completed sleep sessions will appear here.").foregroundStyle(.secondary)
                }
                ForEach(history.entries) { entry in
                    entryRow(entry)
                        .swipeActions {
                            Button("Delete", systemImage: "trash", role: .destructive) { entryToDelete = entry }
                        }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(FitPalette.cream)
        .navigationTitle("Sleep tracker")
        .task(id: scenePhase) {
            if scenePhase == .active { update { $0.reconcile(at: .now) } }
        }
        .task(id: history.active?.plannedEnd) {
            guard let end = history.active?.plannedEnd else { return }
            do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) }
            catch { return }
            update { $0.reconcile(at: .now) }
        }
        .sheet(isPresented: $showSchedule) { scheduleForm }
        .confirmationDialog("End this sleep session?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("End sleep session", role: .destructive) { update { $0.end(at: .now) } }
        } message: {
            Text("FitTok saves the start time, end time, and duration in your sleep history.")
        }
        .alert("Delete this sleep session?", isPresented: Binding(
            get: { entryToDelete != nil }, set: { if !$0 { entryToDelete = nil } }
        ), presenting: entryToDelete) { entry in
            Button("Delete", role: .destructive) { update { $0.remove(entry.id) } }
        }
    }

    private func overview(at now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let session = history.active {
                if session.start > now {
                    Label("Sleep scheduled", systemImage: "moon.stars.fill").font(.headline)
                    timeRow("Bedtime", session.start)
                    if let end = session.plannedEnd { timeRow("Wake time", end) }
                } else {
                    Label(session.pausedAt == nil ? "Sleep session running" : "Sleep session paused",
                          systemImage: "moon.stars.fill").font(.headline)
                    Text(duration(session.duration(at: now))).font(.system(.largeTitle, design: .rounded).bold())
                    timeRow("Started", session.start)
                    if let end = session.plannedEnd { timeRow("Scheduled end", end) }
                }
            } else if let latest = history.entries.first {
                Label("Last sleep session", systemImage: "moon.stars.fill").font(.headline)
                Text(duration(latest.duration)).font(.system(.largeTitle, design: .rounded).bold())
                Text(latest.end.formatted(.dateTime.weekday(.wide).day().month()))
            } else {
                Label("Log your sleep", systemImage: "moon.stars.fill").font(.headline)
                Text("Start a session at bedtime or schedule one ahead. Your sleep history is stored in FitTok on this device.")
            }
        }
        .font(.subheadline)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(FitPalette.hero, in: .rect(cornerRadius: 18))
    }

    @ViewBuilder private func trackedControls(_ session: SleepHistory.Session) -> some View {
        if session.pausedAt == nil {
            Button("Pause tracking", systemImage: "pause.circle") { update { $0.pause(at: .now) } }
        } else {
            Button("Resume tracking", systemImage: "play.circle") { update { $0.resume(at: .now) } }
        }
        Button("End sleep session", systemImage: "stop.circle", role: .destructive) { confirmEnd = true }
    }

    private func entryRow(_ entry: SleepHistory.Entry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent(entry.end.formatted(.dateTime.weekday(.abbreviated).day().month()),
                           value: duration(entry.duration)).font(.headline)
            timeRow("Start", entry.start)
            timeRow("End", entry.end)
            if entry.isScheduled {
                Text("Scheduled estimate").font(.caption).foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
        .padding(.vertical, 4)
    }

    private var scheduleForm: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Bedtime", selection: $startDate)
                    DatePicker("Wake time", selection: $endDate)
                } footer: {
                    Text("FitTok will use these times even if the app is closed. This schedules one sleep session.")
                }
                if let scheduleError { Text(scheduleError).foregroundStyle(.red) }
            }
            .fitForm()
            .navigationTitle("Schedule sleep")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showSchedule = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if update({ $0.schedule(start: startDate, end: endDate, now: .now) }) {
                            showSchedule = false
                        } else {
                            scheduleError = "Choose a future bedtime and a wake time after it."
                        }
                    }
                }
            }
        }
    }

    private func openSchedule() {
        let calendar = Calendar.current
        let nextHour = Date.now.addingTimeInterval(3_600)
        startDate = calendar.dateInterval(of: .hour, for: nextHour)?.start ?? nextHour
        endDate = calendar.date(byAdding: .hour, value: 8, to: startDate) ?? startDate.addingTimeInterval(28_800)
        scheduleError = nil
        showSchedule = true
    }

    private func refreshActivity(for state: SleepHistory) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        Task {
            if let session = state.active {
                let content = ActivityContent(state: SleepActivityAttributes.ContentState(
                    startedAt: session.start, pausedAt: session.pausedAt,
                    pausedSeconds: session.pausedDuration, isScheduled: session.isScheduled),
                    staleDate: session.plannedEnd)
                if let activity = Activity<SleepActivityAttributes>.activities.first {
                    await activity.update(content)
                } else {
                    _ = try? Activity.request(attributes: SleepActivityAttributes(title: "FitTok sleep"), content: content, pushType: nil)
                }
            } else {
                for activity in Activity<SleepActivityAttributes>.activities {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
            }
        }
    }

    private func scheduleSleepReminder(for state: SleepHistory) {
        guard let session = state.active, let end = session.plannedEnd, end > .now else { return }
        let content = UNMutableNotificationContent()
        content.title = "FitTok sleep reminder"
        content.body = "Your planned wake time has arrived. Review or stop your sleep session."
        content.sound = .default
        let request = UNNotificationRequest(identifier: "fittok.sleep.(storageKey)", content: content,
                                            trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, end.timeIntervalSinceNow), repeats: false))
        Task {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            try? await UNUserNotificationCenter.current().add(request)
        }
    }

    private func timeRow(_ title: String, _ date: Date) -> some View {
        LabeledContent(title, value: date.formatted(.dateTime.day().month().hour().minute()))
    }

    private func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds) / 60
        if minutes < 1 { return "Under 1 min" }
        return Duration.seconds(Double(minutes) * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    @discardableResult
    private func update<Value>(_ change: (inout SleepHistory) -> Value) -> Value {
        var next = history
        let result = change(&next)
        if next != history, let data = try? JSONEncoder().encode(next) {
            UserDefaults.standard.set(data, forKey: storageKey)
            history = next
            refreshActivity(for: next)
            scheduleSleepReminder(for: next)
        }
        return result
    }
}
