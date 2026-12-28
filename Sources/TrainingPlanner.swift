import SwiftUI

struct TrainingPlannerScreen: View {
    @EnvironmentObject private var library: TrainingLibrary
    @State private var editing: ScheduledTraining?
    @State private var removing: ScheduledTraining?
    @State private var error: String?

    private var outstanding: [ScheduledTraining] {
        library.journal.plans.filter { !$0.completed }.sorted { $0.date < $1.date }
    }

    private var completed: [ScheduledTraining] {
        library.journal.plans.filter(\.completed).sorted { $0.date > $1.date }
    }

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(FitPalette.error) }
            if let error = library.storageError { Text(error).foregroundStyle(FitPalette.error) }
            Section("Upcoming") {
                if outstanding.isEmpty {
                    ContentUnavailableView("Nothing planned", systemImage: "calendar.badge.plus",
                                           description: Text("Add a run or strength session to your schedule."))
                }
                ForEach(outstanding) { plan in row(plan) }
            }
            if !completed.isEmpty {
                Section("Completed") { ForEach(completed) { plan in row(plan) } }
            }
        }
        .scrollContentBackground(.hidden)
        .background(FitPalette.cream)
        .navigationTitle("Training planner")
        .toolbar {
            Button("Add planned session", systemImage: "plus") { editing = ScheduledTraining() }
                .disabled(library.storageError != nil)
        }
        .sheet(item: $editing) { plan in TrainingPlanEditor(plan: plan) }
        .confirmationDialog("Delete planned session?", isPresented: Binding(get: { removing != nil },
            set: { if !$0 { removing = nil } }), presenting: removing) { plan in
                Button("Delete", role: .destructive) {
                    do { try library.removePlan(plan.id); error = nil }
                    catch { self.error = error.localizedDescription }
                }
            }
    }

    private func row(_ plan: ScheduledTraining) -> some View {
        Button { editing = plan } label: {
            HStack(spacing: 12) {
                Image(systemName: plan.completed ? "checkmark.circle.fill" : plan.sport.icon)
                    .foregroundStyle(FitPalette.ink)
                    .frame(width: 37, height: 37)
                    .background(FitPalette.mint, in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(plan.title).font(.headline)
                    Text(plan.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()) +
                         " · \(plan.minutes) min")
                        .font(.caption).foregroundStyle(FitPalette.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(FitPalette.muted)
            }
        }
        .buttonStyle(.plain)
        .swipeActions {
            Button("Delete", role: .destructive) { removing = plan }
            Button(plan.completed ? "Reopen" : "Complete",
                   systemImage: plan.completed ? "arrow.uturn.backward" : "checkmark") {
                var edited = plan
                edited.completed.toggle()
                do { try library.savePlan(edited); error = nil }
                catch { self.error = error.localizedDescription }
            }
            .tint(FitPalette.ink)
        }
    }
}

private struct TrainingPlanEditor: View {
    @EnvironmentObject private var library: TrainingLibrary
    @Environment(\.dismiss) private var dismiss
    @State var plan: ScheduledTraining
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Workout") {
                    FitInput(title: "Session name", count: plan.title.count, limit: 80) {
                        TextField("Morning run", text: $plan.title)
                    }
                    Picker("Activity", selection: $plan.sport) {
                        ForEach(TrainingSport.allCases) { Text($0.title).tag($0) }
                    }
                }
                Section {
                    DatePicker("Start", selection: $plan.date)
                    Stepper("Duration · \(plan.minutes) min", value: $plan.minutes, in: 5...720, step: 5)
                    Toggle("Completed", isOn: $plan.completed)
                } header: {
                    Text("Schedule")
                } footer: {
                    Text("Plans are saved on this iPhone. Marking a plan complete leaves your recorded activity history as is.")
                }
                if let error { Text(error).foregroundStyle(FitPalette.error) }
            }
            .fitForm()
            .navigationTitle("Plan a session")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do { try library.savePlan(plan); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                    .disabled(plan.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || plan.title.count > 80)
                }
            }
        }
    }
}
