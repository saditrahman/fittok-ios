import SwiftUI

private struct WorkoutTotals: Decodable {
    let totalSessions: Int?
    let totalReps: Int?
    let totalDuration: Int?
    let totalSteps: Int?
    let totalKm: Double?
    let totalCals: Double?
}

private struct ExerciseTotal: Decodable, Identifiable {
    let _id: String
    let totalReps: Int
    var id: String { _id }
}

private struct WorkoutStatsResponse: Decodable {
    let summary: WorkoutTotals
    let topExercises: [ExerciseTotal]
}

struct WorkoutStatsScreen: View {
    let api: API
    @State private var stats: WorkoutStatsResponse?
    @State private var error: String?

    var body: some View {
        List {
            if let totals = stats?.summary {
                Section("Totals") {
                    LabeledContent("Sessions", value: (totals.totalSessions ?? 0).formatted())
                    LabeledContent("Reps", value: (totals.totalReps ?? 0).formatted())
                    LabeledContent("Steps", value: (totals.totalSteps ?? 0).formatted())
                    LabeledContent("Distance", value: (totals.totalKm ?? 0).formatted(.number.precision(.fractionLength(2))) + " km")
                    LabeledContent("Duration", value: Duration.seconds(totals.totalDuration ?? 0).formatted(.time(pattern: .hourMinuteSecond)))
                    LabeledContent("Calories burned", value: (totals.totalCals ?? 0).formatted(.number.precision(.fractionLength(0))))
                }
            }
            if let stats, !stats.topExercises.isEmpty {
                Section("Top exercises") {
                    ForEach(stats.topExercises) { exercise in
                        LabeledContent(exercise.id, value: "\(exercise.totalReps) reps")
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            if stats == nil && error == nil { ProgressView() }
        }
        .navigationTitle("Workout stats")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do { stats = try await api.request("workouts/stats"); error = nil }
        catch { self.error = error.localizedDescription }
    }
}
