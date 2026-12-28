import Foundation

struct SleepHistory: Codable, Equatable {
    struct Session: Codable, Equatable {
        let start: Date
        let plannedEnd: Date?
        var pausedAt: Date?
        var pausedDuration: TimeInterval = 0

        var isScheduled: Bool { plannedEnd != nil }

        func duration(at date: Date) -> TimeInterval {
            let end = min(date, pausedAt ?? date, plannedEnd ?? date)
            return max(0, end.timeIntervalSince(start) - pausedDuration)
        }
    }

    struct Entry: Codable, Identifiable, Equatable {
        let id: UUID
        let start: Date
        let end: Date
        let duration: TimeInterval
        let isScheduled: Bool
    }

    private(set) var active: Session?
    private(set) var entries: [Entry] = []

    mutating func start(at now: Date) {
        reconcile(at: now)
        guard active == nil else { return }
        active = Session(start: now, plannedEnd: nil)
    }

    @discardableResult
    mutating func schedule(start: Date, end: Date, now: Date) -> Bool {
        reconcile(at: now)
        guard active == nil, start >= now, end > start else { return false }
        active = Session(start: start, plannedEnd: end)
        return true
    }

    mutating func pause(at now: Date) {
        reconcile(at: now)
        guard let session = active, now >= session.start, session.pausedAt == nil else { return }
        active?.pausedAt = now
    }

    mutating func resume(at now: Date) {
        reconcile(at: now)
        guard let pausedAt = active?.pausedAt, now >= pausedAt else { return }
        active?.pausedDuration += now.timeIntervalSince(pausedAt)
        active?.pausedAt = nil
    }

    mutating func end(at now: Date) {
        reconcile(at: now)
        guard let session = active, now >= session.start else { return }
        finish(session, at: now)
    }

    mutating func cancelScheduled(at now: Date) {
        guard let session = active, session.isScheduled, now < session.start else { return }
        active = nil
    }

    mutating func reconcile(at now: Date) {
        guard let session = active, let end = session.plannedEnd, now >= end else { return }
        finish(session, at: end)
    }

    mutating func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
    }

    private mutating func finish(_ session: Session, at end: Date) {
        let duration = session.duration(at: end)
        if duration > 0 {
            let entry = Entry(id: UUID(), start: session.start, end: end, duration: duration,
                              isScheduled: session.isScheduled)
            entries.insert(entry, at: 0)
        }
        active = nil
    }
}
