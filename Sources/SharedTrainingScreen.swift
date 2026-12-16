import SwiftUI

struct InviteTrainingScreen: View {
    let api: API
    let kind: LiveInvite.Kind
    @EnvironmentObject private var live: LiveSessions
    @State private var friends: [User] = []
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        List {
            if let status = live.status { Text(status) }
            if let waiting = live.waiting {
                Button("Cancel invitation", role: .destructive) { live.decline(waiting) }
            }
            if loading { ProgressView("Loading people you follow…") }
            if let error { Text(error); Button("Retry") { Task { await load() } } }
            if friends.isEmpty && !loading && error == nil {
                ContentUnavailableView("No training partners", systemImage: "person.2",
                    description: Text("Follow someone in FitTok, then invite them while they’re online."))
            }
            ForEach(friends, id: \._id) { friend in
                if let id = friend._id {
                    Button {
                        live.invite(kind, peer: id)
                    } label: {
                        LabeledContent(friend.displayName ?? friend.username ?? "Member",
                                       value: live.online.contains(id) ? "Invite" : "Offline")
                    }
                    .disabled(!live.online.contains(id) || live.waiting != nil)
                }
            }
        }
        .navigationTitle(kind.title)
        .task { await load() }
        .refreshable { await load() }
    }

    private struct Connections: Decodable { let following: [User] }

    private func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            let account: Authentication = try await api.request("auth/me")
            guard let id = account.user?._id else { throw APIError(message: "Your profile is unavailable.") }
            let connections: Connections = try await api.request("users/\(id)/connections")
            friends = connections.following.filter { $0._id != nil }
        } catch { self.error = error.localizedDescription }
    }
}

struct SharedTrainingScreen: View {
    let api: API
    @ObservedObject var live: LiveSessions
    let invite: LiveInvite
    @EnvironmentObject private var library: TrainingLibrary
    @StateObject private var tracker = RunTracker()
    @State private var start = Date()
    @State private var exercise = PoseExercise.squats
    @State private var exercises: [String: Int] = [:]
    @State private var final: TrainingMetrics?
    @State private var saving = false
    @State private var saved = false
    @State private var message: String?
    @State private var endConfirmation = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let final {
                        statsCard("Your stats", metrics: final)
                        statsCard("Partner stats", metrics: live.peerStats)
                        if invite.kind == .jog, tracker.samples.count > 1 {
                            RunRouteMap(samples: tracker.samples).frame(height: 260)
                                .clipShape(.rect(cornerRadius: 12))
                        }
                        if let message { Text(message).font(.footnote) }
                        if !saved {
                            Button(saving ? "Saving…" : "Save workout") { Task { await save(final) } }
                                .buttonStyle(FitButton(accent: true)).disabled(saving)
                        }
                        Button("Done") { live.dismissResult() }.buttonStyle(.bordered)
                    } else {
                        TrainingVideoPanel(api: api, room: invite.room)
                        if invite.kind == .jog {
                            RunRouteMap(samples: tracker.samples).frame(height: 220)
                                .clipShape(.rect(cornerRadius: 13))
                            if !tracker.locationAvailable {
                                Text("Allow location access in Settings to record your route.").font(.footnote)
                            }
                        } else {
                            Picker("Exercise", selection: $exercise) {
                                ForEach(PoseExercise.strength) { Text($0.rawValue).tag($0) }
                            }
                            ExerciseAnimation(exercise: exercise).frame(height: 110)
                            Text(exercise.cue).font(.footnote)
                            Stepper("\(exercises[exercise.rawValue, default: 0]) reps", value: Binding(
                                get: { exercises[exercise.rawValue, default: 0] },
                                set: { exercises[exercise.rawValue] = $0 }
                            ), in: 0...1000)
                        }
                        TimelineView(.periodic(from: .now, by: 1)) { _ in statsCard("Your stats", metrics: metrics) }
                        statsCard("Partner stats", metrics: live.peerStats)
                        if !live.connected { Text("Partner updates are reconnecting.").font(.footnote) }
                        Button("Finish session", role: .destructive) { endConfirmation = true }
                            .buttonStyle(.bordered)
                    }
                }
                .padding(16)
            }
            .background(FitPalette.cream)
            .navigationTitle(final == nil ? invite.kind.title : "Session summary")
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Finish training for both participants?", isPresented: $endConfirmation) {
                Button("Finish session", role: .destructive) {
                    finishLocally()
                    if let final { live.finish(final) }
                }
            }
        }
        .interactiveDismissDisabled()
        .task {
            start = .now
            if invite.kind == .jog { tracker.start() }
            defer { tracker.stop() }
            while !Task.isCancelled, final == nil {
                live.updateStats(metrics)
                do { try await Task.sleep(for: .seconds(6)) } catch { break }
            }
        }
        .onChange(of: live.ended, initial: true) { _, ended in if ended { finishLocally() } }
        .onChange(of: live.partnerFinishing, initial: true) { _, finishing in
            if finishing {
                finishLocally()
                if let final { live.finish(final) }
            }
        }
    }

    private var metrics: TrainingMetrics {
        var value = TrainingMetrics()
        value.durationSeconds = max(1, Int(Date.now.timeIntervalSince(start)))
        value.distanceKm = tracker.metres / 1000
        value.steps = tracker.steps
        value.reps = exercises.values.reduce(0, +)
        return value
    }

    private func finishLocally() {
        if final == nil {
            final = metrics
            tracker.stop()
        }
    }

    private func statsCard(_ title: String, metrics: TrainingMetrics) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            LabeledContent("Time", value: Duration.seconds(metrics.durationSeconds).formatted(.time(pattern: .minuteSecond)))
            if invite.kind == .jog {
                LabeledContent("Distance", value: metrics.distanceKm.formatted(.number.precision(.fractionLength(2))) + " km")
                LabeledContent("Steps", value: metrics.steps.formatted())
                if metrics.distanceKm >= 0.1 {
                    let pace = Duration.seconds(Int(Double(metrics.durationSeconds) / metrics.distanceKm))
                    LabeledContent("Pace", value: pace.formatted(.time(pattern: .minuteSecond)) + " / km")
                }
            } else {
                LabeledContent("Reps", value: metrics.reps.formatted())
            }
        }
        .padding(14).background(.white, in: .rect(cornerRadius: 14))
    }

    private func save(_ result: TrainingMetrics) async {
        guard !saving, let scope = library.scope else { return }
        saving = true
        defer { saving = false }
        do {
            let workout: Workout
            if invite.kind == .jog {
                let input = JogInput(distanceKm: result.distanceKm, durationSeconds: result.durationSeconds,
                                     steps: result.steps, caloriesBurned: result.distanceKm * 60,
                                     clientRunId: invite.id, recordedAt: start.formatted(.iso8601))
                workout = try await api.request("workouts/jog-sessions", method: "POST", payload: JSONEncoder().encode(input))
            } else {
                let sets = exercises.filter { $0.value > 0 }.map { GymInput.Exercise(exercise: $0.key, reps: $0.value) }
                guard !sets.isEmpty else { message = "Log at least one rep to save an eGYM session."; return }
                let input = GymInput(exercises: sets, totalReps: result.reps, totalExercises: sets.count,
                                     durationSeconds: result.durationSeconds)
                workout = try await api.request("workouts/sessions", method: "POST", payload: JSONEncoder().encode(input))
            }
            guard library.scope == scope else { return }
            library.add(workout)
            saved = true
            message = "Workout saved."
            if invite.kind == .jog {
                do {
                    try library.saveRoute(RecordedRun(samples: tracker.samples, metres: tracker.metres, seconds: result.durationSeconds), for: workout)
                } catch { message = "Workout saved. This device couldn’t store the route." }
            }
        } catch { message = error.localizedDescription }
    }
}
