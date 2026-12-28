import SwiftUI

@MainActor
final class TrainingLibrary: ObservableObject {
    @Published private(set) var workouts: [Workout] = []
    @Published private(set) var journal = TrainingJournal()
    @Published private(set) var loading = false
    @Published private(set) var historyError: String?
    @Published private(set) var storageError: String?
    @Published private(set) var historyLoaded = false

    @Published private(set) var scope: String?
    private var file: URL?
    private var revision = 0

    func configure(scope newScope: String?) {
        guard scope != newScope else { return }
        scope = newScope
        revision += 1
        file = nil
        workouts = []
        journal = TrainingJournal()
        loading = false
        historyLoaded = false
        historyError = nil
        storageError = nil
        guard let newScope else { return }
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            let destination = support.appendingPathComponent("Training", isDirectory: true)
                .appendingPathComponent(newScope).appendingPathExtension("json")
            journal = try TrainingJournal.load(from: destination)
            file = destination
            if let cached = journal.cachedWorkouts { workouts = cached; historyLoaded = true }
        } catch {
            storageError = "FitTok couldn’t open training data on this device."
        }
    }

    func refresh(api: API) async {
        guard api.token != nil, scope != nil, !loading else { return }
        let current = revision
        loading = true
        historyError = nil
        defer { if current == revision { loading = false } }
        do {
            var entries: [Workout] = []
            var seen = Set<String>()
            let limit = 50
            var page = 1
            while true {
                let result: WorkoutHistory = try await api.request("workouts/sessions", query: [
                    .init(name: "page", value: String(page)), .init(name: "limit", value: String(limit))
                ])
                try Task.checkCancellation()
                let fresh = result.sessions.filter { seen.insert($0.id).inserted }
                entries.append(contentsOf: fresh)
                let complete = result.total.map { entries.count >= $0 } ?? (result.sessions.count < limit)
                if complete || fresh.isEmpty { break }
                page += 1
            }
            guard current == revision else { return }
            workouts = entries.sorted { ($0.activityDate ?? .distantPast) > ($1.activityDate ?? .distantPast) }
            historyLoaded = true
            try? update { $0.cachedWorkouts = workouts }
        } catch where !Task.isCancelled {
            if current == revision { historyError = error.localizedDescription }
        } catch {}
    }

    func add(_ workout: Workout) {
        guard scope != nil else { return }
        revision += 1
        loading = false
        workouts.removeAll { $0.id == workout.id }
        workouts.insert(workout, at: 0)
        try? update { $0.cachedWorkouts = workouts }
    }

    func remove(_ workout: Workout) throws {
        revision += 1
        loading = false
        workouts.removeAll { $0.id == workout.id }
        try update {
            $0.runs[workout.id] = nil
            $0.cachedWorkouts = workouts
        }
    }

    func saveRoute(_ run: RecordedRun, for workout: Workout) throws {
        guard !run.samples.isEmpty else { return }
        try update { $0.runs[workout.id] = run }
    }

    func saveDraft(_ draft: RunDraft?) throws {
        try update { $0.draft = draft }
    }

    func saveCameraDraft(_ draft: TrainingWorkoutDraft?) throws {
        try update { $0.cameraDraft = draft }
    }

    func completeCameraDraft(_ draft: TrainingWorkoutDraft, workout: Workout) throws {
        guard journal.cameraDraft?.id == draft.id else { return }
        let updated = [workout] + workouts.filter { $0.id != workout.id }
        try update {
            if !draft.route.samples.isEmpty { $0.runs[workout.id] = draft.route }
            $0.cachedWorkouts = updated
            $0.cameraDraft = nil
        }
        revision += 1
        loading = false
        workouts = updated
    }

    func completeDraft(_ draft: RunDraft, workout: Workout) throws {
        guard journal.draft?.id == draft.id else { return }
        let updated = [workout] + workouts.filter { $0.id != workout.id }
        try update {
            if !draft.route.samples.isEmpty { $0.runs[workout.id] = draft.route }
            $0.cachedWorkouts = updated
            $0.draft = nil
        }
        revision += 1
        loading = false
        workouts = updated
    }

    func saveGoals(_ goals: WeeklyTrainingGoals) throws {
        guard goals.distanceKm.isFinite, (0.5...200).contains(goals.distanceKm),
              (1...30).contains(goals.sessions), (5...1800).contains(goals.minutes) else {
            throw APIError(message: "Enter goals within the displayed ranges.")
        }
        try update { $0.goals = goals }
    }

    func savePlan(_ plan: ScheduledTraining) throws {
        let title = plan.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 80, (5...720).contains(plan.minutes) else {
            throw APIError(message: "Enter a title and a duration between 5 and 720 minutes.")
        }
        var edited = plan
        edited.title = title
        try update { state in
            state.plans.removeAll { $0.id == plan.id }
            state.plans.append(edited)
        }
    }

    func removePlan(_ id: UUID) throws {
        try update { $0.plans.removeAll { $0.id == id } }
    }

    private func update(_ change: (inout TrainingJournal) -> Void) throws {
        guard let file else { throw APIError(message: "Training storage is unavailable on this device.") }
        var updated = journal
        change(&updated)
        try updated.save(to: file)
        journal = updated
    }
}
