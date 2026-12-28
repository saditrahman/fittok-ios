import AVKit
import SwiftUI

enum TrainingMode: Codable, Equatable, Identifiable {
    case outdoorRun
    case exercise(PoseExercise)

    var id: String { title }
    var title: String { exercise?.rawValue ?? "Outdoor run" }
    var exercise: PoseExercise? {
        if case .exercise(let value) = self { return value }
        return nil
    }
    var isOutdoor: Bool { self == .outdoorRun }
    var isSteps: Bool { exercise == .jog || isOutdoor }
    var kind: LiveInvite.Kind { isOutdoor ? .jog : .workout }
}

struct TrainingWorkoutDraft: Codable {
    let id: UUID
    let mode: TrainingMode
    let started: Date
    var route = RecordedRun(samples: [], metres: 0, seconds: 0)
    var steps = 0
    var counts: [Int] = []
    var currentCount = 0
    var setsTarget = 3
    var repsTarget = 10
    var finished = false
    var partner: TrainingMetrics?

    init(mode: TrainingMode) {
        id = UUID()
        self.mode = mode
        started = .now
    }

    var totalCount: Int { counts.reduce(currentCount, +) }
}

struct TrainingWorkoutScreen: View {
    let api: API
    let preview: TrainingPreview?
    @EnvironmentObject private var live: LiveSessions
    @EnvironmentObject private var library: TrainingLibrary
    @Environment(\.scenePhase) private var scene
    @StateObject private var pose = PoseCamera()
    @StateObject private var run = RunTracker()
    @StateObject private var call = CallController()
    @State private var draft: TrainingWorkoutDraft
    @State private var activeSince: Date?
    @State private var baseSeconds = 0
    @State private var cameraCount = 0
    @State private var owner: String?
    @State private var inviting = false
    @State private var finishing = false
    @State private var showShare = false
    @State private var saved = false
    @State private var syncing = false
    @State private var status: String?
    @State private var reconnect = 0
    @State private var tileRight = true
    @AppStorage(PosePreferences.advancedTrackingKey) private var advancedPose = false
    @AppStorage(PosePreferences.restTimerKey) private var restSeconds = 0
    @State private var restUntil: Date?
    @State private var showWorkoutSettings = false

    init(api: API, mode: TrainingMode, preview: TrainingPreview? = nil) {
        self.api = api
        self.preview = preview
        _draft = State(initialValue: preview?.draft ?? TrainingWorkoutDraft(mode: mode))
    }

    private var mode: TrainingMode { draft.mode }
    private var room: String? { live.active?.room }
    private var inviteIsPresented: Binding<Bool> {
        Binding(get: { live.inbound != nil }, set: { _ in })
    }

    var body: some View {
        NavigationStack {
            Group {
                if draft.finished { summary } else { workout }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .interactiveDismissDisabled()
        .task {
            guard preview == nil else { return }
            initialize()
            if draft.finished { await sync() }
            while !Task.isCancelled {
                if !draft.finished {
                    persist()
                    live.updateStats(metrics)
                }
                do { try await Task.sleep(for: .seconds(4)) } catch { break }
            }
        }
        .task(id: (room ?? "") + String(reconnect)) {
            guard preview == nil, !draft.finished, let room else { return }
            pose.start()
            await call.start(api: api, roomName: room, source: pose.workoutVideo)
        }
        .onChange(of: room) { old, new in
            if old != nil {
                call.stop()
                if new == nil && mode.isOutdoor { pose.stop() }
            }
        }
        .onChange(of: scene) { _, value in
            guard preview == nil else { return }
            if value == .background {
                if !mode.isOutdoor && !draft.finished && activeSince != nil { pause() }
                else { persist() }
            }
            if value == .active && !draft.finished && (!mode.isOutdoor || room != nil) { pose.start() }
        }
        .onChange(of: pose.count) { _, count in
            let difference = max(0, count - cameraCount)
            cameraCount = count
            guard preview == nil, !mode.isOutdoor, activeSince != nil, !draft.finished, difference > 0 else { return }
            draft.currentCount = min(250, draft.currentCount + difference)
            persist()
        }
        .onChange(of: advancedPose, initial: true) { _, enabled in
            if preview == nil && !mode.isOutdoor { pose.setAdvanced(enabled) }
        }
        .onDisappear { pose.stop(); run.stop(); call.stop() }
        .sheet(isPresented: $inviting) {
            NavigationStack {
                InviteTrainingScreen(api: api, kind: mode.kind, exercise: mode.title)
                    .toolbar { Button("Done") { inviting = false } }
            }
        }
        .sheet(isPresented: $showWorkoutSettings) { workoutSettings }
        .onChange(of: room) { _, value in if value != nil { inviting = false } }
        .onChange(of: live.peerUpdatedAt) { _, value in
            if value != nil && !draft.finished {
                draft.partner = live.peerStats
                persist()
            }
        }
        .alert("Training invitation", isPresented: inviteIsPresented, presenting: live.inbound) { invite in
            Button("Decline", role: .cancel) { live.decline(invite) }
            if !draft.finished { Button("Accept") { live.accept(invite) } }
        } message: { invite in
            Text("\(invite.partnerName ?? "A friend") invited you to train. \(invite.exercise ?? invite.kind.title). Camera and microphone may be shared when you accept.")
        }
        .confirmationDialog("Stop this workout?", isPresented: $finishing, titleVisibility: .visible) {
            Button("Stop and save", role: .destructive) { Task { await finish() } }
        } message: {
            Text("FitTok will keep your completed and partial sets or run progress.")
        }
        .sheet(isPresented: $showShare) { NavigationStack { WorkoutShareSheet(draft: draft) } }
    }

    private var workout: some View {
        GeometryReader { proxy in
            ZStack {
                if mode.isOutdoor {
                    if preview != nil { TrainingDemoRoute() } else { RunRouteMap(samples: run.samples) }
                } else if preview != nil {
                    FitPalette.hero
                    ExerciseAnimation(exercise: mode.exercise ?? .curls).frame(maxWidth: 320, maxHeight: 370)
                        .accessibilityHidden(true)
                } else {
                    Color.black
                    CameraPreview(capture: pose.capture)
                    if advancedPose && activeSince != nil {
                        PoseLandmarkOverlay(display: pose.advancedDisplay)
                    }
                }

                LinearGradient(colors: [.black.opacity(0.8), .clear, .clear, .black.opacity(0.88)],
                               startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
                VStack(spacing: 12) {
                    header
                    if let waiting = live.waiting { invitationStatus(waiting) }
                    if let peer = preview?.peer {
                        partnerTile(peer, name: "Training partner").frame(maxWidth: .infinity, alignment: .trailing)
                    } else if let active = live.active {
                        partnerTile(live.peerStats, name: active.partnerName ?? "Training partner")
                            .frame(maxWidth: .infinity, alignment: tileRight ? .trailing : .leading)
                    } else if let status = live.status {
                        Text(status).font(.caption).padding(8).background(.black.opacity(0.68), in: Capsule())
                    }
                    Spacer(minLength: 10)
                    if !mode.isOutdoor && preview == nil && activeSince != nil {
                        if advancedPose { PoseAngleReadout(display: pose.advancedDisplay) }
                        Text(pose.status).font(.caption).multilineTextAlignment(.center)
                            .padding(8).background(.black.opacity(0.56), in: Capsule())
                    }
                    if mode.isOutdoor && !run.locationAvailable && preview == nil {
                        Text("Allow location access in Settings to record distance.").font(.caption)
                            .padding(8).background(.black.opacity(0.65), in: Capsule())
                    }
                    controlPanel
                }
                .padding(.horizontal, 18).padding(.top, proxy.safeAreaInsets.top + 8)
                .padding(.bottom, proxy.safeAreaInsets.bottom + 12)
            }
            .ignoresSafeArea()
        }
        .foregroundStyle(.white)
        .background(.black)
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Label(mode.isOutdoor ? "RUN" : "eGYM", systemImage: mode.isOutdoor ? "figure.run" : "dumbbell")
                    .font(.caption.weight(.heavy)).foregroundStyle(FitPalette.lime)
                Text(mode.title).font(.title2.bold()).lineLimit(2)
                if !mode.isOutdoor {
                    Button { showWorkoutSettings = true } label: {
                        Label(advancedPose ? "Advanced pose on" : "Camera settings",
                              systemImage: advancedPose ? "figure.arms.open" : "slider.horizontal.3")
                            .font(.caption.weight(.semibold))
                            .padding(7).background(.black.opacity(0.62), in: Capsule())
                    }.buttonStyle(.plain)
                }
            }
            Spacer(minLength: 8)
            if room == nil && preview?.peer == nil {
                Button { inviting = true } label: {
                    Label("Train with a friend", systemImage: "person.2").font(.caption.bold())
                        .padding(10).background(.black.opacity(0.65), in: Capsule())
                }.buttonStyle(.plain)
            } else {
                Menu {
                    Button(call.muted ? "Unmute" : "Mute") { call.toggleMute() }
                    Button(call.videoEnabled ? "Turn camera off" : "Turn camera on") { call.toggleCamera() }
                    Button("Reconnect video") { call.stop(); reconnect += 1 }
                    Button("Leave shared training", role: .destructive) { live.leave(metrics) }
                } label: {
                    Label("Training together", systemImage: "person.2.fill").font(.caption.bold())
                        .foregroundStyle(FitPalette.ink).padding(10).background(FitPalette.lime, in: Capsule())
                }
            }
        }
    }

    private func invitationStatus(_ invite: LiveInvite) -> some View {
        HStack {
            Text(live.status ?? "Invitation pending")
            Spacer()
            if let expiresAt = invite.expiresAt { Text(expiresAt, style: .timer).monospacedDigit() }
            Button("Cancel") { live.decline(invite) }.fontWeight(.bold)
        }
        .font(.caption).padding(10).background(.black.opacity(0.76), in: Capsule())
    }

    private func partnerTile(_ peer: TrainingMetrics, name: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if call.hasPeer && preview == nil {
                CallVideoSurface(view: call.remoteView).frame(height: 100).clipShape(.rect(cornerRadius: 8))
            }
            Label(name, systemImage: "person.fill").font(.caption.bold()).lineLimit(1)
            if !peer.exercise.isEmpty { Text(peer.exercise).font(.caption2).lineLimit(1) }
            if peer.exercise == "Outdoor run" {
                Text("\(peer.distanceKm.formatted(.number.precision(.fractionLength(2)))) km · \(peer.steps) steps")
                    .font(.caption2.monospacedDigit())
            } else if peer.exercise == PoseExercise.jog.rawValue {
                Text("\(peer.steps) steps · \(peer.sets) sets").font(.caption2.monospacedDigit())
            } else {
                Text("\(peer.reps) reps · \(peer.sets) sets").font(.caption2.monospacedDigit())
            }
            if peer.paused { Text("On a break").font(.caption2).foregroundStyle(FitPalette.lime) }
            if preview == nil {
                TimelineView(.periodic(from: .now, by: 4)) { context in
                    let stale = live.peerUpdatedAt.map { context.date.timeIntervalSince($0) > 16 } ?? false
                    if !live.connected || stale {
                        Text("Updates reconnecting").font(.caption2).foregroundStyle(FitPalette.lime)
                    } else if !call.hasPeer {
                        Text(call.status).font(.caption2).lineLimit(2)
                    }
                }
            }
        }
        .padding(10).frame(width: 148, alignment: .leading)
        .background(.black.opacity(0.80), in: .rect(cornerRadius: 14))
        .gesture(DragGesture().onEnded { if abs($0.translation.width) > 30 { tileRight = $0.translation.width > 0 } })
    }

    private var controlPanel: some View {
        VStack(spacing: 12) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let elapsed = seconds(at: context.date)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top) {
                        readout(mode.isOutdoor ? (distance / 1000).formatted(.number.precision(.fractionLength(2))) : draft.currentCount.formatted(),
                                mode.isOutdoor ? "KILOMETRES" : mode.isSteps ? "STEPS THIS SET" : "REPS THIS SET")
                        Spacer()
                        readout(mode.isOutdoor ? steps.formatted() : "\(draft.counts.count)/\(draft.setsTarget)",
                                mode.isOutdoor ? "STEPS" : "SETS LOGGED")
                        Spacer()
                        readout(displayTime(elapsed), "ACTIVE TIME")
                    }
                    if mode.isOutdoor && distance >= 100 && elapsed > 0 {
                        Text(displayTime(Int((Double(elapsed) / (distance / 1000)).rounded())) + " / km average pace")
                            .font(.caption.weight(.medium)).foregroundStyle(FitPalette.softText)
                    }
                }
            }
            if !mode.isOutdoor { setControls }
            if let restUntil, activeSince == nil {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let remaining = Int(ceil(restUntil.timeIntervalSince(context.date)))
                    Label(remaining > 0 ? "Rest · \(displayTime(remaining))" : "Rest complete · resume when ready",
                          systemImage: "timer")
                        .font(.footnote.weight(.semibold)).foregroundStyle(FitPalette.lime)
                }
            }
            HStack(spacing: 10) {
                Button(activeSince == nil && preview == nil ? "Resume" : "Pause",
                       systemImage: activeSince == nil && preview == nil ? "play.fill" : "pause.fill") {
                    activeSince == nil ? resume() : pause()
                }
                .buttonStyle(FitButton(accent: true))
                Button("Stop", systemImage: "stop.fill") { finishing = true }
                    .buttonStyle(FitButton())
            }
            if let status { Text(status).font(.caption).multilineTextAlignment(.center) }
        }
        .padding(15)
        .background(FitPalette.ink.opacity(0.96), in: .rect(cornerRadius: 23))
        .overlay(RoundedRectangle(cornerRadius: 23).strokeBorder(.white.opacity(0.15)))
    }

    private var setControls: some View {
        VStack(spacing: 10) {
            Button {
                showWorkoutSettings = true
            } label: {
                HStack {
                    Text("Target \(draft.repsTarget) \(mode.isSteps ? "steps" : "reps")")
                    Spacer()
                    Label("\(draft.setsTarget) sets", systemImage: "slider.horizontal.3")
                }
                .font(.caption.bold()).foregroundStyle(FitPalette.lime)
            }
            .buttonStyle(.plain)
            HStack {
                Button("Fewer", systemImage: "minus.circle") { adjust(-1) }.disabled(draft.currentCount == 0)
                Button("More", systemImage: "plus.circle") { adjust(1) }.disabled(draft.currentCount >= 250)
                Spacer()
                Button("Log set", systemImage: "checkmark.circle") {
                    draft.counts.append(draft.currentCount)
                    draft.currentCount = 0
                    if restSeconds > 0 && activeSince != nil && draft.counts.count < draft.setsTarget {
                        restUntil = .now.addingTimeInterval(Double(restSeconds))
                        pause()
                    } else {
                        pose.setCounting(activeSince != nil)
                        persist()
                    }
                }
                .disabled(draft.currentCount == 0 || draft.counts.count >= 49)
            }
            .font(.subheadline.bold()).buttonStyle(.borderless)
        }
    }

    private var workoutSettings: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Advanced pose estimation", systemImage: "figure.arms.open", isOn: $advancedPose)
                } footer: {
                    Text("FitTok analyses camera frames on this iPhone. Joint angles are estimates from a single camera view.")
                }
                Section("Set targets") {
                    Stepper("\(draft.repsTarget) \(mode.isSteps ? "steps" : "reps") per set", value: $draft.repsTarget, in: 1...250)
                    Stepper("\(draft.setsTarget) sets", value: $draft.setsTarget, in: 1...49)
                    Picker("Rest after logging a set", selection: $restSeconds) {
                        Text("Off").tag(0)
                        ForEach([30, 45, 60, 90, 120], id: \.self) { value in
                            Text(displayTime(value)).tag(value)
                        }
                    }
                }
            }
            .fitForm()
            .navigationTitle("Workout settings")
            .toolbar { Button("Done") { persist(); showWorkoutSettings = false } }
        }
        .onDisappear { persist() }
    }

    private var summary: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                Label("Workout complete", systemImage: "checkmark.circle.fill").font(.largeTitle.bold())
                WorkoutShareGraphic(draft: draft, route: []).frame(maxWidth: 500)
                if !mode.isOutdoor && !draft.counts.isEmpty {
                    ForEach(Array(draft.counts.enumerated()), id: \.offset) { index, count in
                        LabeledContent("Set \(index + 1)", value: "\(count) \(mode.isSteps ? "steps" : "reps")")
                    }
                }
                if let peer = draft.partner {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Training partner’s last update").font(.headline)
                        if !peer.exercise.isEmpty { LabeledContent("Exercise", value: peer.exercise) }
                        if peer.exercise == "Outdoor run" {
                            LabeledContent("Distance", value: peer.distanceKm.formatted(.number.precision(.fractionLength(2))) + " km")
                            LabeledContent("Steps", value: peer.steps.formatted())
                        } else if peer.exercise == PoseExercise.jog.rawValue {
                            LabeledContent("Steps", value: peer.steps.formatted())
                            LabeledContent("Sets", value: peer.sets.formatted())
                        } else {
                            LabeledContent("Reps", value: peer.reps.formatted())
                            LabeledContent("Sets", value: peer.sets.formatted())
                        }
                        LabeledContent("Active time", value: displayTime(peer.durationSeconds))
                    }
                    .padding(14).background(.white, in: .rect(cornerRadius: 14))
                }
                if let status { Text(status).foregroundStyle(FitPalette.muted) }
                if syncing { ProgressView("Syncing workout…") }
                else if !saved && preview == nil && hasData {
                    Button("Retry sync", systemImage: "arrow.clockwise") { Task { await sync() } }
                }
                Button("Share card", systemImage: "square.and.arrow.up") { showShare = true }
                    .buttonStyle(FitButton(accent: true))
                Button("Done") { live.workout = nil }.buttonStyle(FitButton()).disabled(syncing)
            }
            .frame(maxWidth: 500, alignment: .leading).padding(18)
            .frame(maxWidth: .infinity)
        }
        .background(FitPalette.cream)
    }

    private var distance: Double { preview != nil ? draft.route.metres : run.metres }
    private var steps: Int { preview != nil ? draft.steps : run.steps }
    private var hasData: Bool { draft.route.seconds > 0 || draft.totalCount > 0 || draft.steps > 0 }

    private var metrics: TrainingMetrics {
        var value = TrainingMetrics()
        value.durationSeconds = seconds(at: .now)
        value.distanceKm = distance / 1000
        value.steps = mode.isOutdoor ? steps : mode.isSteps ? draft.totalCount : 0
        value.reps = mode.isSteps ? 0 : draft.totalCount
        value.sets = draft.counts.count
        value.exercise = mode.title
        value.paused = activeSince == nil
        return value
    }

    private func seconds(at date: Date) -> Int {
        if preview != nil || draft.finished { return draft.route.seconds }
        return baseSeconds + (activeSince.map { max(0, Int(date.timeIntervalSince($0))) } ?? 0)
    }

    private func initialize() {
        owner = library.scope
        if let existing = library.journal.cameraDraft {
            draft = existing
            baseSeconds = existing.route.seconds
            if mode.isOutdoor { run.restore(existing.route, steps: existing.steps, startedAt: existing.started) }
            else if !existing.finished { pose.select(mode.exercise ?? .squats); pose.setCounting(false); pose.start() }
            return
        }
        if let exercise = mode.exercise { pose.select(exercise) }
        resume()
    }

    private func adjust(_ value: Int) {
        draft.currentCount = min(250, max(0, draft.currentCount + value))
        persist()
    }

    private func pause() {
        baseSeconds = seconds(at: .now)
        activeSince = nil
        pose.setCounting(false)
        if mode.isOutdoor { run.stop() }
        persist()
        live.updateStats(metrics)
    }

    private func resume() {
        guard activeSince == nil, !draft.finished, preview == nil else { return }
        restUntil = nil
        activeSince = .now
        let outdoor = mode.isOutdoor
        pose.setCounting(!outdoor)
        if !outdoor || room != nil { pose.start() }
        if outdoor {
            if run.lastStart == nil { run.start() } else { run.resume() }
        }
        persist()
        live.updateStats(metrics)
    }

    @discardableResult private func persist() -> Bool {
        guard preview == nil, let owner, owner == library.scope else { return false }
        var snapshot = draft
        if !draft.finished {
            snapshot.route = RecordedRun(samples: run.samples, metres: distance, seconds: seconds(at: .now))
            snapshot.steps = steps
        }
        do { try library.saveCameraDraft(snapshot); return true }
        catch {
            status = "FitTok couldn’t save this workout on this iPhone. Keep the screen open and retry."
            return false
        }
    }

    private func finish() async {
        guard !draft.finished else { return }
        pause()
        live.leave(metrics)
        pose.stop()
        call.stop()
        if draft.currentCount > 0 {
            draft.counts.append(draft.currentCount)
            draft.currentCount = 0
        }
        draft.route = RecordedRun(samples: run.samples, metres: distance, seconds: baseSeconds)
        draft.steps = steps
        draft.finished = true
        if hasData {
            await sync()
        } else {
            status = "No activity was recorded."
            if let owner, owner == library.scope { try? library.saveCameraDraft(nil) }
        }
    }

    private func sync() async {
        guard !syncing, !saved, hasData, let owner, owner == library.scope else { return }
        guard persist() else { return }
        syncing = true
        defer { syncing = false }
        do {
            let workout: Workout
            if mode.isOutdoor {
                let input = JogInput(distanceKm: draft.route.metres / 1000, durationSeconds: max(1, draft.route.seconds),
                    steps: draft.steps, caloriesBurned: draft.route.metres / 1000 * 60,
                    clientRunId: draft.id.uuidString, recordedAt: draft.started.formatted(.iso8601))
                workout = try await api.request("workouts/jog-sessions", method: "POST", payload: JSONEncoder().encode(input))
            } else {
                let counts = draft.counts.isEmpty ? [0] : draft.counts
                let exercises = counts.map {
                    GymInput.Exercise(exercise: mode.title, reps: mode.isSteps ? 0 : $0, steps: mode.isSteps ? $0 : nil)
                }
                let input = GymInput(exercises: exercises, totalReps: mode.isSteps ? 0 : draft.totalCount, totalExercises: exercises.count,
                    durationSeconds: draft.route.seconds, clientRunId: draft.id.uuidString)
                workout = try await api.request("workouts/sessions", method: "POST", payload: JSONEncoder().encode(input))
            }
            guard owner == library.scope else { return }
            try library.completeCameraDraft(draft, workout: workout)
            saved = true
            status = "Saved to your workout history."
        } catch {
            status = "Saved on this iPhone. Couldn’t sync to your account. \(error.localizedDescription)"
        }
    }

    private func readout(_ value: String, _ title: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(value).font(.system(.title2, design: .rounded, weight: .heavy)).monospacedDigit()
            Text(title).font(.system(size: 9, weight: .bold)).foregroundStyle(FitPalette.lime)
        }
    }
}

func displayTime(_ seconds: Int) -> String {
    Duration.seconds(max(0, seconds)).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
}
