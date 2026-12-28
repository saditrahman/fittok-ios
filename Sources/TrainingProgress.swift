import Charts
import SwiftUI

struct TrainingProgressScreen: View {
    let api: API
    @EnvironmentObject private var library: TrainingLibrary
    @State private var weekOffset = 0

    private var week: TrainingWeek {
        let date = Calendar.current.date(byAdding: .weekOfYear, value: weekOffset, to: .now) ?? .now
        return TrainingWeek(date: date, workouts: library.workouts)
    }

    var body: some View {
        List {
            ActivityCard(symbol: "chart.bar.xaxis", title: "Training time",
                         value: Duration.seconds(week.seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))) {
                Text("\(week.workouts.count) sessions · \(week.distanceKm.formatted(.number.precision(.fractionLength(1)))) km")
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            Section {
                HStack {
                    Button("Previous week", systemImage: "chevron.left") { weekOffset -= 1 }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                        .disabled(weekOffset <= -520)
                    Spacer()
                    let start = week.interval.start
                    let end = Calendar.current.date(byAdding: .day, value: 6, to: start) ?? start
                    Text(start.formatted(.dateTime.month(.abbreviated).day()) +
                         " – " + end.formatted(.dateTime.month(.abbreviated).day()))
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("Next week", systemImage: "chevron.right") { weekOffset += 1 }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                        .disabled(weekOffset == 0)
                }
                if library.loading && !library.historyLoaded {
                    ProgressView("Loading workout history…")
                } else if week.workouts.isEmpty {
                    Text("No workouts logged this week.")
                        .font(.subheadline).foregroundStyle(FitPalette.muted)
                } else {
                    chart
                    ForEach(week.workouts) { workout in
                        NavigationLink { TrainingActivityScreen(workout: workout) } label: {
                            TrainingActivityRow(workout: workout)
                        }
                    }
                }
                if let error = library.historyError {
                    Text(error).font(.footnote).foregroundStyle(FitPalette.error)
                    Button("Retry history") { Task { await library.refresh(api: api) } }
                }
            } header: { Text("Weekly activity") }

            Section("Tools") {
                NavigationLink { TrainingGoalsScreen() } label: { Label("Weekly goals", systemImage: "target") }
                NavigationLink { TrainingRecordsScreen() } label: { Label("Personal records", systemImage: "trophy") }
                NavigationLink { TrainingPlannerScreen() } label: { Label("Training planner", systemImage: "calendar") }
            }
            if let storageError = library.storageError {
                Text(storageError).font(.footnote).foregroundStyle(FitPalette.error)
            }
        }
        .scrollContentBackground(.hidden)
        .background(FitPalette.cream)
        .navigationTitle("Training")
        .task(id: library.scope) { await library.refresh(api: api) }
        .refreshable { await library.refresh(api: api) }
    }

    private var chart: some View {
        Chart {
            ForEach(week.chart) { day in
                BarMark(x: .value("Day", day.date, unit: .day), y: .value("Minutes", day.runMinutes))
                    .foregroundStyle(by: .value("Activity", "Run"))
                BarMark(x: .value("Day", day.date, unit: .day), y: .value("Minutes", day.strengthMinutes))
                    .foregroundStyle(by: .value("Activity", "Strength"))
                BarMark(x: .value("Day", day.date, unit: .day), y: .value("Minutes", day.cardioMinutes))
                    .foregroundStyle(by: .value("Activity", "Cardio"))
            }
        }
        .chartForegroundStyleScale(["Run": FitPalette.ink, "Strength": FitPalette.lime, "Cardio": Color.teal])
        .chartXAxis {
            AxisMarks(values: .stride(by: .day)) { AxisValueLabel(format: .dateTime.weekday(.narrow)) }
        }
        .chartYScale(domain: .automatic(includesZero: true))
        .frame(height: 150)
        .padding(.vertical, 5)
        .accessibilityLabel("Training minutes by day")
    }
}

struct TrainingActivityRow: View {
    let workout: Workout

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: workout.sport.icon)
                .frame(width: 37, height: 37)
                .foregroundStyle(FitPalette.ink)
                .background(workout.sport == .run ? FitPalette.mint : FitPalette.lime.opacity(0.40), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text((workout.cardioMode?.title ?? workout.sport.title)).font(.headline)
                if let date = workout.activityDate {
                    Text(date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                        .font(.caption).foregroundStyle(FitPalette.muted)
                }
            }
            Spacer()
            if (workout.sport == .run || workout.cardioMode != nil), workout.distance > 0 {
                Text(workout.distance.formatted(.number.precision(.fractionLength(2))) + " km").font(.subheadline.weight(.medium))
            } else if workout.repetitions > 0 {
                Text("\(workout.repetitions) reps").font(.subheadline.weight(.medium))
            } else {
                Text(Duration.seconds(workout.seconds).formatted(.time(pattern: .minuteSecond)))
                    .font(.subheadline.weight(.medium))
            }
        }
    }
}

struct TrainingGoalsScreen: View {
    @EnvironmentObject private var library: TrainingLibrary
    @State private var editing = false

    private var week: TrainingWeek { TrainingWeek(date: .now, workouts: library.workouts) }

    var body: some View {
        List {
            Section("This week") {
                goal("Run distance", icon: "figure.run", value: week.distanceKm, target: library.journal.goals.distanceKm, unit: "km")
                goal("Sessions", icon: "checkmark.circle", value: Double(week.workouts.count), target: Double(library.journal.goals.sessions), unit: "sessions")
                goal("Training time", icon: "timer", value: Double(week.seconds) / 60, target: Double(library.journal.goals.minutes), unit: "min")
            }
            if let error = library.historyError { Text(error).foregroundStyle(FitPalette.error) }
            if let error = library.storageError { Text(error).foregroundStyle(FitPalette.error) }
        }
        .scrollContentBackground(.hidden)
        .background(FitPalette.cream)
        .navigationTitle("Weekly goals")
        .toolbar { Button("Edit goals") { editing = true }.disabled(library.storageError != nil) }
        .sheet(isPresented: $editing) { TrainingGoalsEditor(goals: library.journal.goals) }
    }

    private func goal(_ title: String, icon: String, value: Double, target: Double, unit: String) -> some View {
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1))
        return VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.headline)
            Text("\(value.formatted(format)) / \(target.formatted(format)) \(unit)")
                .font(.subheadline).foregroundStyle(FitPalette.muted)
            ProgressView(value: min(value, target), total: target)
                .tint(value >= target ? FitPalette.ink : FitPalette.muted)
            if value >= target { Label("Goal reached", systemImage: "checkmark.seal.fill").font(.caption.bold()) }
        }
        .padding(.vertical, 5)
    }
}

private struct TrainingGoalsEditor: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: TrainingLibrary
    @State var goals: WeeklyTrainingGoals
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Run distance") {
                        TextField("Distance", value: $goals.distanceKm, format: .number).keyboardType(.decimalPad)
                        Text("km")
                    }
                    LabeledContent("Sessions") {
                        TextField("Sessions", value: $goals.sessions, format: .number).keyboardType(.numberPad)
                    }
                    LabeledContent("Training time") {
                        TextField("Duration", value: $goals.minutes, format: .number).keyboardType(.numberPad)
                        Text("min")
                    }
                } footer: {
                    Text("Weekly targets reset at the start of your calendar week and are saved on this iPhone.")
                }
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                if let error { Text(error).foregroundStyle(FitPalette.error) }
            }
            .fitForm()
            .navigationTitle("Edit weekly goals")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do { try library.saveGoals(goals); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                }
            }
        }
    }
}

struct TrainingRecordsScreen: View {
    @EnvironmentObject private var library: TrainingLibrary
    private var records: TrainingRecords {
        TrainingRecords(workouts: library.workouts, runs: library.journal.runs)
    }

    var body: some View {
        List {
            Section("Running") {
                record("Longest run", icon: "point.topleft.down.to.point.bottomright.curvepath",
                       workout: records.longestRun, value: records.longestRun.map {
                    $0.distance.formatted(.number.precision(.fractionLength(2))) + " km"
                })
                record("Fastest 1 km split", icon: "bolt",
                       workout: records.fastestKilometre?.workout, value: records.fastestKilometre.map {
                    Duration.seconds(Int($0.split.seconds.rounded())).formatted(.time(pattern: .minuteSecond))
                })
                Text("Kilometre records use qualifying GPS splits saved on this iPhone.")
                    .font(.footnote).foregroundStyle(FitPalette.muted)
            }
            Section("Training") {
                record("Longest session", icon: "timer", workout: records.longestSession, value: records.longestSession.map {
                    Duration.seconds($0.seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
                })
                record("Most reps in a session", icon: "dumbbell", workout: records.mostReps, value: records.mostReps.map {
                    "\($0.repetitions) reps"
                })
            }
        }
        .scrollContentBackground(.hidden)
        .background(FitPalette.cream)
        .navigationTitle("Personal records")
    }

    @ViewBuilder private func record(_ title: String, icon: String, workout: Workout?, value: String?) -> some View {
        if let workout, let value {
            NavigationLink { TrainingActivityScreen(workout: workout) } label: {
                LabeledContent { Text(value).font(.subheadline.weight(.semibold)) } label: {
                    Label(title, systemImage: icon)
                }
            }
        } else {
            LabeledContent { Text("No record yet") } label: { Label(title, systemImage: icon) }
        }
    }
}
