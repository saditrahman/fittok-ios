import CoreLocation
import CoreMotion
import SwiftUI

struct JogInput: Encodable {
    let distanceKm: Double
    let durationSeconds: Int
    let steps: Int
    let caloriesBurned: Double
    var clientRunId: String? = nil
    var recordedAt: String? = nil
}

final class RunTracker: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var started: Date?
    private(set) var lastStart: Date?
    @Published private(set) var elapsed = 0
    @Published private(set) var metres = 0.0
    @Published private(set) var steps = 0
    @Published private(set) var locationAvailable = false
    @Published private(set) var samples: [RunSample] = []
    private let location = CLLocationManager()
    private let pedometer = CMPedometer()
    private var previous: CLLocation?
    private var completedSeconds = 0
    private var completedSteps = 0
    var maximumSpeed = 12.0

    override init() {
        super.init()
        location.delegate = self
        location.activityType = .fitness
        location.distanceFilter = 5
        location.desiredAccuracy = kCLLocationAccuracyBest
        locationAvailable = authorized
    }

    private var authorized: Bool {
        location.authorizationStatus == .authorizedAlways || location.authorizationStatus == .authorizedWhenInUse
    }

    func start() {
        guard started == nil else { return }
        let date = Date()
        started = date
        lastStart = date
        elapsed = 0
        metres = 0
        steps = 0
        completedSeconds = 0
        completedSteps = 0
        previous = nil
        samples = []
        beginSegment(at: date)
    }

    private func beginSegment(at date: Date) {
        if authorized { startLocationUpdates() }
        else if location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
        if CMPedometer.isStepCountingAvailable() {
            pedometer.startUpdates(from: date) { [weak self] data, _ in
                guard let count = data?.numberOfSteps.intValue else { return }
                DispatchQueue.main.async {
                    if let self, self.started == date { self.steps = self.completedSteps + count }
                }
            }
        }
    }

    func stop() {
        guard let started else { return }
        elapsed = activeSeconds(at: Date(), since: started)
        completedSeconds = elapsed
        completedSteps = steps
        self.started = nil
        previous = nil
        stopLocationUpdates()
        pedometer.stopUpdates()
    }

    func resume() {
        guard started == nil, lastStart != nil else { return }
        let date = Date()
        started = date
        beginSegment(at: date)
    }

    func restore(_ route: RecordedRun, steps: Int, startedAt: Date) {
        reset()
        lastStart = startedAt
        samples = route.samples
        metres = route.metres
        elapsed = route.seconds
        completedSeconds = route.seconds
        self.steps = steps
        completedSteps = steps
    }

    private func activeSeconds(at date: Date, since start: Date) -> Int {
        completedSeconds + max(0, Int(date.timeIntervalSince(start)))
    }

    func reset() {
        stop()
        elapsed = 0
        completedSeconds = 0
        completedSteps = 0
        metres = 0
        steps = 0
        previous = nil
        samples = []
        lastStart = nil
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        locationAvailable = authorized
        if authorized && started != nil {
            startLocationUpdates()
        } else if !authorized {
            stopLocationUpdates()
            previous = nil
        }
    }

    private func startLocationUpdates() {
        #if !targetEnvironment(simulator)
        if (Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])?.contains("location") == true {
            location.allowsBackgroundLocationUpdates = true
            location.showsBackgroundLocationIndicator = true
        }
        #endif
        location.pausesLocationUpdatesAutomatically = false
        location.startUpdatingLocation()
    }

    private func stopLocationUpdates() {
        location.stopUpdatingLocation()
        #if !targetEnvironment(simulator)
        location.allowsBackgroundLocationUpdates = false
        #endif
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let started else { return }
        for point in locations where point.timestamp >= started && point.horizontalAccuracy >= 0 &&
            point.horizontalAccuracy <= 30 && CLLocationCoordinate2DIsValid(point.coordinate) {
            let elapsed = Double(completedSeconds) + point.timestamp.timeIntervalSince(started)
            var startsSegment = previous == nil
            if let previous {
                let interval = point.timestamp.timeIntervalSince(previous.timestamp)
                guard interval > 0 else { continue }
                let distance = point.distance(from: previous)
                guard distance.isFinite else { continue }
                if interval > 30 || distance > max(30, maximumSpeed * interval) {
                    startsSegment = true
                } else {
                    guard distance >= 3 else { continue }
                    metres += distance
                }
            }
            previous = point
            samples.append(RunSample(latitude: point.coordinate.latitude, longitude: point.coordinate.longitude,
                                     elapsed: elapsed, metres: metres, newSegment: startsSegment))
        }
    }

    deinit {
        location.stopUpdatingLocation()
        pedometer.stopUpdates()
    }
}

struct RunScreen: View {
    let api: API
    @ObservedObject var tracker: RunTracker
    @EnvironmentObject private var library: TrainingLibrary
    @EnvironmentObject private var live: LiveSessions
    @State private var saving = false
    @State private var status: String?
    @State private var lastRun: Workout?
    @State private var temporaryDraft: RunDraft?
    @State private var confirmDiscard = false

    private var pending: RunDraft? { library.journal.draft ?? temporaryDraft }
    private var distance: Double { pending?.route.metres ?? tracker.metres }
    private var stepCount: Int { pending?.steps ?? tracker.steps }
    private var estimatedCalories: Double { distance / 1000 * 60 }

    var body: some View {
        List {
            Section {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let seconds = tracker.started.map { max(0, Int(context.date.timeIntervalSince($0))) } ?? (pending?.route.seconds ?? tracker.elapsed)
                    ActivityCard(symbol: "figure.run", title: "Elapsed time",
                                 value: Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))) {
                        if distance >= 100 {
                            let pace = Int(Double(seconds) / (distance / 1000))
                            Text(Duration.seconds(pace).formatted(.time(pattern: .minuteSecond)) + " / km pace")
                        } else {
                            Text(tracker.started == nil ? "Track a run with GPS and Motion." : "Pace appears after 100 m.")
                        }
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                LabeledContent("Distance", value: "\((distance / 1000).formatted(.number.precision(.fractionLength(2)))) km")
                LabeledContent("Steps", value: stepCount.formatted())
                LabeledContent("Estimated calories", value: estimatedCalories.formatted(.number.precision(.fractionLength(0))) + " kcal")
                if tracker.started != nil && !tracker.locationAvailable {
                    Text("Allow location access to measure distance.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                if tracker.started != nil {
                    Button("Finish run", systemImage: "stop.fill", action: finish)
                        .buttonStyle(FitButton(accent: true))
                } else if pending != nil {
                    Button(saving ? "Saving…" : "Save run", systemImage: "checkmark") { Task { await save() } }
                        .buttonStyle(FitButton(accent: true)).disabled(saving)
                    Button("Discard run", role: .destructive) { confirmDiscard = true }.disabled(saving)
                } else {
                    Button(library.journal.cameraDraft == nil ? "Start run" : "Open current workout", systemImage: "play.fill") {
                        live.workout = library.journal.cameraDraft?.mode ?? .outdoorRun
                    }
                        .buttonStyle(FitButton(accent: true))
                }
                if let status { Text(status) }
                if let lastRun {
                    NavigationLink { TrainingActivityScreen(workout: lastRun) } label: {
                        Label("View saved run", systemImage: "chart.bar")
                    }
                }
                if tracker.started != nil || pending != nil {
                    let samples = pending?.route.samples ?? tracker.samples
                    if !samples.isEmpty {
                        RunRouteMap(samples: samples).frame(height: 190).allowsHitTesting(false)
                    }
                    NavigationLink {
                        if let pending {
                            RunRouteMap(samples: pending.route.samples).navigationTitle("Run route")
                        } else { LiveRunRoute(tracker: tracker) }
                    } label: {
                        Label("Route map", systemImage: "map")
                    }
                }
                NavigationLink("Workout history") { WorkoutScreen(api: api) }
            }
        }
        .scrollContentBackground(.hidden)
        .background(FitPalette.cream)
        .navigationTitle("Run")
        .confirmationDialog("Discard this unsaved run?", isPresented: $confirmDiscard) {
            Button("Discard run", role: .destructive) {
                do {
                    if library.journal.draft != nil { try library.saveDraft(nil) }
                    temporaryDraft = nil
                    tracker.reset()
                    status = nil
                } catch { status = error.localizedDescription }
            }
        }
    }

    private func finish() {
        tracker.stop()
        let draft = RunDraft(id: UUID(), started: tracker.lastStart ?? .now,
            route: RecordedRun(samples: tracker.samples, metres: tracker.metres, seconds: tracker.elapsed),
            steps: tracker.steps)
        do {
            try library.saveDraft(draft)
            status = "Run saved on this iPhone. Save it to your account when you’re ready."
        } catch {
            temporaryDraft = draft
            status = "Couldn’t save the draft to this iPhone. Keep FitTok open and try saving again."
        }
    }

    private func save() async {
        guard !saving, let account = library.scope, let pending else { return }
        saving = true
        defer { saving = false }
        do {
            if library.journal.draft?.id != pending.id { try library.saveDraft(pending) }
            let data = try JSONEncoder().encode(JogInput(distanceKm: pending.route.metres / 1000,
                durationSeconds: pending.route.seconds, steps: pending.steps, caloriesBurned: estimatedCalories,
                clientRunId: pending.id.uuidString, recordedAt: pending.started.formatted(.iso8601)))
            let workout: Workout = try await api.request("workouts/jog-sessions", method: "POST", payload: data)
            guard library.scope == account else { return }
            try library.completeDraft(pending, workout: workout)
            lastRun = workout
            temporaryDraft = nil
            tracker.reset()
            status = "Run saved to your account."
        } catch { status = error.localizedDescription }
    }

}

private struct LiveRunRoute: View {
    @ObservedObject var tracker: RunTracker

    var body: some View {
        RunRouteMap(samples: tracker.samples)
            .navigationTitle("Run route")
            .navigationBarTitleDisplayMode(.inline)
    }
}

struct GymInput: Encodable {
    struct Exercise: Encodable {
        let exercise: String
        let reps: Int
        var steps: Int? = nil
    }
    let exercises: [Exercise]
    let totalReps: Int
    let totalExercises: Int
    let durationSeconds: Int
    var clientRunId: String? = nil
}

struct GymScreen: View {
    let api: API
    @EnvironmentObject private var live: LiveSessions
    @EnvironmentObject private var library: TrainingLibrary
    @AppStorage(PosePreferences.advancedTrackingKey) private var advancedPose = false
    @State private var exercise = PoseExercise.squats
    @State private var reps = 10
    @State private var sets: [GymInput.Exercise] = []
    @State private var started = Date()
    @State private var busy = false
    @State private var status: String?

    var body: some View {
        Form {
            Section {
                ActivityCard(symbol: "figure.strengthtraining.traditional", title: "Session reps",
                             value: sets.reduce(0) { $0 + $1.reps }.formatted()) {
                    Text(sets.isEmpty ? "Start with a camera set or log reps below." :
                         String(localized: "\(sets.count) sets logged"))
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                Picker("Exercise", selection: $exercise) {
                    ForEach(PoseExercise.allCases) { Text($0.rawValue).tag($0) }
                }
                .onChange(of: exercise, initial: true) { _, selection in live.preferredExercise = selection }
                Button(library.journal.cameraDraft == nil ? "Train with camera on" : "Open current workout",
                       systemImage: "camera.viewfinder") {
                    live.workout = library.journal.cameraDraft?.mode ?? .exercise(exercise)
                }.buttonStyle(FitButton(accent: true))
            }
            Section {
                Toggle("Advanced pose estimation", systemImage: "figure.arms.open", isOn: $advancedPose)
            } footer: {
                Text("Adds live joint guides and estimated angles during camera workouts. You can change this while training.")
            }
            Section {
                NavigationLink { CardioScreen(api: api) } label: {
                    Label("Cardio", systemImage: "figure.indoor.cycle")
                }
            }
            Section("Exercise demo and manual log") {
                ExerciseAnimation(exercise: exercise).frame(height: 145)
                Text(exercise.cue).font(.footnote)
                Stepper("\(reps) \(exercise.unit)", value: $reps, in: 1...250)
                Button("Add set") { sets.append(.init(exercise: exercise.rawValue, reps: reps)) }.disabled(busy)
            }
            Section("Session") {
                ForEach(sets.indices, id: \.self) { index in
                    LabeledContent(sets[index].exercise, value: "\(sets[index].reps) reps")
                }
                .onDelete { if !busy { sets.remove(atOffsets: $0) } }
                Button(busy ? "Saving…" : "Save session") { Task { await save() } }
                    .disabled(sets.isEmpty || busy)
                if let status { Text(status) }
            }
        }
        .scrollContentBackground(.hidden)
        .background(FitPalette.cream)
        .navigationTitle("eGYM")
    }

    private func save() async {
        guard !busy, !sets.isEmpty, let account = library.scope else { return }
        busy = true
        defer { busy = false }
        do {
            let data = try JSONEncoder().encode(GymInput(exercises: sets, totalReps: sets.reduce(0) { $0 + $1.reps },
                                                        totalExercises: sets.count,
                                                        durationSeconds: Int(Date().timeIntervalSince(started))))
            let workout: Workout = try await api.request("workouts/sessions", method: "POST", payload: data)
            guard library.scope == account else { return }
            library.add(workout)
            sets.removeAll()
            started = Date()
            status = "Session saved."
        } catch { status = error.localizedDescription }
    }
}

enum CardioMode: String, Codable, CaseIterable, Identifiable {
    case treadmill, indoorBike, outdoorRide

    var id: Self { self }
    var title: String {
        switch self {
        case .treadmill: return "Treadmill"
        case .indoorBike: return "Indoor bike"
        case .outdoorRide: return "Outdoor ride"
        }
    }
}

struct CardioScreen: View {
    let api: API
    @EnvironmentObject private var library: TrainingLibrary
    @StateObject private var tracker = RunTracker()
    @State private var mode = CardioMode.treadmill
    @State private var started: Date?
    @State private var elapsed = 0
    @State private var distance: Double?
    @State private var sessionID = UUID()
    @State private var saving = false
    @State private var saved = false
    @State private var message: String?

    var body: some View {
        Form {
            Picker("Activity", selection: $mode) {
                ForEach(CardioMode.allCases) { Text($0.title).tag($0) }
            }
            .disabled(started != nil || elapsed > 0)
            TimelineView(.periodic(from: .now, by: 1)) { time in
                let seconds = started.map { Int(max(0, time.date.timeIntervalSince($0))) } ?? elapsed
                LabeledContent("Time", value: Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond)))
            }
            if mode == .outdoorRide {
                LabeledContent("GPS distance", value: (tracker.metres / 1000).formatted(.number.precision(.fractionLength(2))) + " km")
                if tracker.samples.isEmpty && started != nil { Text("Waiting for a GPS fix…") }
                if !tracker.samples.isEmpty { RunRouteMap(samples: tracker.samples).frame(height: 200) }
            } else if elapsed > 0 {
                LabeledContent("Machine distance") {
                    TextField("Optional", value: $distance, format: .number)
                        .multilineTextAlignment(.trailing).monospacedDigit()
                        .keyboardType(.decimalPad).disabled(saving || saved)
                    Text("km")
                }
            }
            if started != nil {
                Button("Finish workout") { finish() }
            } else if elapsed > 0 {
                Button(saved ? "Saved" : saving ? "Saving…" : "Save workout") { Task { await save() } }
                    .disabled(saved || saving || (distance.map { !$0.isFinite || $0 < 0 || $0 > 1000 } ?? false))
                Button(saved ? "New workout" : "Reset", role: saved ? nil : .destructive) { reset() }
                    .disabled(saving)
            } else {
                Button("Start workout") {
                    tracker.maximumSpeed = 30
                    started = .now
                    if mode == .outdoorRide { tracker.start() }
                }
            }
            if let message { Text(message) }
        }
        .fitForm()
        .navigationTitle("Cardio")
        .onDisappear { if started != nil { finish() } }
    }

    private func finish() {
        guard let started else { return }
        elapsed = max(1, Int(Date.now.timeIntervalSince(started)))
        self.started = nil
        tracker.stop()
        if mode == .outdoorRide, tracker.metres > 0 { distance = tracker.metres / 1000 }
    }

    private func reset() {
        tracker.reset()
        elapsed = 0
        distance = nil
        sessionID = UUID()
        saved = false
        message = nil
    }

    private func save() async {
        struct Input: Encodable {
            let cardioMode: CardioMode
            let durationSeconds: Int
            let distanceKm: Double?
            let clientRunId: UUID
        }
        guard let account = library.scope, !saving, !saved else { return }
        saving = true
        defer { saving = false }
        do {
            let payload = try JSONEncoder().encode(Input(cardioMode: mode, durationSeconds: elapsed,
                                                         distanceKm: distance, clientRunId: sessionID))
            let workout: Workout = try await api.request("workouts/cardio-sessions", method: "POST", payload: payload)
            guard account == library.scope else { return }
            library.add(workout)
            saved = true
            message = "Workout saved."
            if mode == .outdoorRide, !tracker.samples.isEmpty {
                try library.saveRoute(RecordedRun(samples: tracker.samples, metres: tracker.metres, seconds: elapsed), for: workout)
            }
        } catch { message = saved ? "Workout saved. The route could not be stored." : error.localizedDescription }
    }
}
