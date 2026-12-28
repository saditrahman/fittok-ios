import Foundation

enum TrainingSport: String, Codable, CaseIterable, Identifiable {
    case run, strength, cardio
    var id: Self { self }

    var title: String {
        switch self {
        case .run: return "Run"
        case .strength: return "Strength"
        case .cardio: return "Cardio"
        }
    }

    var icon: String {
        switch self {
        case .run: return "figure.run"
        case .strength: return "dumbbell"
        case .cardio: return "bicycle"
        }
    }
}

struct RunSample: Codable, Equatable {
    let latitude: Double
    let longitude: Double
    let elapsed: Double
    let metres: Double
    let newSegment: Bool
}

struct RunSplit: Identifiable, Equatable {
    let kilometre: Int
    let seconds: Double
    let qualifiesForRecord: Bool
    var id: Int { kilometre }
}

struct RecordedRun: Codable, Equatable {
    let samples: [RunSample]
    let metres: Double
    let seconds: Int

    var splits: [RunSplit] {
        var output: [RunSplit] = []
        var boundary = 1000.0
        var lastSplitTime = 0.0
        var interrupted = false
        for (previous, point) in zip(samples, samples.dropFirst()) {
            if point.newSegment { interrupted = true }
            guard point.metres.isFinite, point.elapsed.isFinite, point.metres > previous.metres,
                  point.elapsed >= previous.elapsed else { continue }
            while point.metres >= boundary {
                let fraction = (boundary - previous.metres) / (point.metres - previous.metres)
                let time = previous.elapsed + (point.elapsed - previous.elapsed) * fraction
                if fraction >= 0, time > lastSplitTime {
                    output.append(RunSplit(kilometre: Int(boundary / 1000), seconds: time - lastSplitTime,
                                           qualifiesForRecord: !interrupted))
                }
                interrupted = false
                lastSplitTime = time
                boundary += 1000
            }
        }
        return output
    }

    var segments: [[RunSample]] {
        var segments: [[RunSample]] = []
        for sample in samples {
            if sample.newSegment || segments.isEmpty { segments.append([]) }
            segments[segments.count - 1].append(sample)
        }
        return segments
    }
}

struct WeeklyTrainingGoals: Codable, Equatable {
    var distanceKm = 15.0
    var sessions = 4
    var minutes = 120
}

struct ScheduledTraining: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var sport: TrainingSport
    var date: Date
    var minutes: Int
    var completed: Bool

    init(id: UUID = UUID(), title: String = "", sport: TrainingSport = .run,
         date: Date = .now, minutes: Int = 30, completed: Bool = false) {
        self.id = id
        self.title = title
        self.sport = sport
        self.date = date
        self.minutes = minutes
        self.completed = completed
    }
}

struct RunDraft: Codable {
    let id: UUID
    let started: Date
    let route: RecordedRun
    let steps: Int
}

struct TrainingJournal: Codable {
    var goals = WeeklyTrainingGoals()
    var plans: [ScheduledTraining] = []
    var runs: [String: RecordedRun] = [:]
    var draft: RunDraft?
    var cachedWorkouts: [Workout]?
    var cameraDraft: TrainingWorkoutDraft?

    static func load(from url: URL) throws -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

struct TrainingWeek {
    let interval: DateInterval
    let workouts: [Workout]
    let calendar: Calendar

    init(date: Date, workouts: [Workout], calendar: Calendar = .current) {
        self.calendar = calendar
        let bounds = calendar.dateInterval(of: .weekOfYear, for: date)
            ?? DateInterval(start: calendar.startOfDay(for: date), duration: 7 * 86400)
        interval = bounds
        self.workouts = workouts.filter {
            guard let started = $0.activityDate else { return false }
            return started >= bounds.start && started < bounds.end
        }
    }

    var distanceKm: Double { workouts.reduce(0) { $0 + $1.distance } }
    var seconds: Int { workouts.reduce(0) { $0 + $1.seconds } }
    var reps: Int { workouts.reduce(0) { $0 + $1.repetitions } }

    var chart: [TrainingDay] {
        (0..<7).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: interval.start) else { return nil }
            let sessions = workouts.filter { $0.activityDate.map { calendar.isDate($0, inSameDayAs: day) } == true }
            return TrainingDay(date: day, runMinutes: minutes(sessions, .run), strengthMinutes: minutes(sessions, .strength),
                               cardioMinutes: minutes(sessions, .cardio))
        }
    }

    private func minutes(_ sessions: [Workout], _ sport: TrainingSport) -> Double {
        Double(sessions.filter { $0.sport == sport }.reduce(0) { $0 + $1.seconds }) / 60
    }
}

struct TrainingDay: Identifiable {
    let date: Date
    let runMinutes: Double
    let strengthMinutes: Double
    let cardioMinutes: Double
    var id: Date { date }
}

struct TrainingRecords {
    let longestRun: Workout?
    let longestSession: Workout?
    let mostReps: Workout?
    let fastestKilometre: (workout: Workout, split: RunSplit)?

    init(workouts: [Workout], runs: [String: RecordedRun]) {
        longestRun = workouts.filter { $0.sport == .run && $0.distance > 0 }.max { $0.distance < $1.distance }
        longestSession = workouts.filter { $0.seconds > 0 }.max { $0.seconds < $1.seconds }
        mostReps = workouts.filter { $0.sport == .strength && $0.repetitions > 0 }.max { $0.repetitions < $1.repetitions }
        fastestKilometre = workouts.compactMap { workout -> (Workout, RunSplit)? in
            guard workout.sport == .run, let split = runs[workout.id]?.splits.filter(\.qualifiesForRecord).min(by: { $0.seconds < $1.seconds }) else { return nil }
            return (workout, split)
        }.min { $0.1.seconds < $1.1.seconds }
    }
}
