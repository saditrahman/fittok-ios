import Combine
import SocketIO
import SwiftUI

struct LiveInvite: Identifiable {
    enum Kind: String, CaseIterable, Identifiable {
        case jog, workout
        var id: Self { self }
        var title: String { self == .jog ? "Shared run" : "Shared eGYM" }
    }
    let id: String
    let kind: Kind
    let peer: String
    let partnerName: String?
    let room: String
    let exercise: String?
    let expiresAt: Date?
}

struct TrainingMetrics: Codable {
    var durationSeconds = 0
    var distanceKm = 0.0
    var steps = 0
    var reps = 0
    var sets = 0
    var exercise = ""
    var paused = false
    var payload: [String: Any] {
        ["durationSeconds": Double(durationSeconds), "distanceKm": distanceKm,
         "steps": steps, "reps": reps, "sets": sets, "exercise": exercise, "paused": paused]
    }

    init() {}
    init(_ values: [String: Any]) {
        func number(_ key: String, max: Double) -> Double {
            let value = (values[key] as? NSNumber)?.doubleValue ?? 0
            return value.isFinite ? min(max, Swift.max(0, value)) : 0
        }
        durationSeconds = Int(number("durationSeconds", max: 28800))
        distanceKm = number("distanceKm", max: 300)
        steps = Int(number("steps", max: 200000))
        reps = Int(number("reps", max: 10000))
        sets = Int(number("sets", max: 200))
        exercise = values["exercise"] as? String ?? ""
        paused = values["paused"] as? Bool ?? false
    }
}

@MainActor
final class LiveSessions: ObservableObject {
    @Published private(set) var connected = false
    @Published private(set) var online: Set<String> = []
    @Published private(set) var account: String?
    let chatEvents = PassthroughSubject<ChatEvent, Never>()
    enum ChatEvent {
        case new(ChatMessage), updated(ChatMessage), cleared(String)
    }
    @Published private(set) var typingConversations: Set<String> = []
    private var typingExpiry: [String: Task<Void, Never>] = [:]
    @Published private(set) var inbound: LiveInvite?
    @Published private(set) var active: LiveInvite?
    @Published private(set) var waiting: LiveInvite?
    @Published private(set) var ended = false
    @Published private(set) var partnerFinishing = false
    @Published private(set) var peerStats = TrainingMetrics()
    @Published private(set) var status: String?
    @Published var workout: TrainingMode?
    var preferredExercise = PoseExercise.squats
    @Published private(set) var peerUpdatedAt: Date?
    private var joinMode: TrainingMode?
    private var pendingLeave: (String, TrainingMetrics?)?
    private var locallyClosedID: String?
    private var manager: SocketManager?
    private var token: String?
    private var requesting = false
    private var timeout: Task<Void, Never>?

    func connect(_ newToken: String?, preserveWorkout: Bool = false) {
        guard token != newToken else { return }
        token = newToken
        manager?.disconnect()
        manager = nil
        connected = false
        online = []
        resetTyping()
        if !preserveWorkout {
            account = nil
            inbound = nil
            active = nil
            waiting = nil
            ended = false
            partnerFinishing = false
            requesting = false
            status = nil
            peerStats = TrainingMetrics()
            timeout?.cancel()
            workout = nil
            preferredExercise = .squats
            joinMode = nil
            peerUpdatedAt = nil
            pendingLeave = nil
            locallyClosedID = nil
        }
        guard let newToken else { return }
        let api = API(token: newToken)
        Task {
            let response: Authentication? = try? await api.request("auth/me")
            if token == newToken { account = response?.user?._id }
        }
        let manager = SocketManager(socketURL: api.base.deletingLastPathComponent(),
                                    config: [.forceWebsockets(true), .reconnects(true), .handleQueue(.main)])
        self.manager = manager
        let socket = manager.defaultSocket
        socket.on(clientEvent: .connect) { [weak self] _, _ in
            guard let self, self.token == newToken else { return }
            self.connected = true
            self.refreshTraining()
        }
        socket.on(clientEvent: .disconnect) { [weak self] _, _ in
            guard let self, self.token == newToken else { return }
            self.connected = false
            self.online = []
            self.resetTyping()
        }
        for event in ["online_users_list", "user_online", "user_offline", "training_waiting", "training_incoming",
                      "training_started", "training_stats", "training_finishing", "training_ended", "training_error"] {
            socket.on(event) { [weak self] values, _ in
                guard let self, self.token == newToken, let data = values.first as? [String: Any] else { return }
                self.receive(event, data)
            }
        }
        for event in ["new_message", "message_updated"] {
            socket.on(event) { [weak self] items, _ in
                guard let self, self.token == newToken, let item = items.first as? [String: Any],
                      let data = try? JSONSerialization.data(withJSONObject: item),
                      let message = try? JSONDecoder().decode(ChatMessage.self, from: data) else { return }
                if event == "new_message" {
                    if let id = message.conversation, message.sender?._id != self.account {
                        self.setTyping(false, in: id)
                        self.acknowledge(message, seen: false)
                    }
                    self.chatEvents.send(.new(message))
                } else {
                    self.chatEvents.send(.updated(message))
                }
            }
        }
        for event in ["user_typing", "user_stopped_typing", "conversation_cleared"] {
            socket.on(event) { [weak self] items, _ in
                guard let self, self.token == newToken, let item = items.first as? [String: Any],
                      let id = item["conversationId"] as? String else { return }
                if event == "conversation_cleared" {
                    self.setTyping(false, in: id)
                    self.chatEvents.send(.cleared(id))
                } else if let user = item["userId"] as? String, user != self.account {
                    self.setTyping(event == "user_typing", in: id)
                }
            }
        }
        socket.connect(withPayload: ["token": newToken])
    }

    func acknowledge(_ message: ChatMessage, seen: Bool) {
        guard connected, let id = message.conversation, message.sender?._id != account else { return }
        manager?.defaultSocket.emit(seen ? "message_seen" : "message_delivered",
                                    ["conversationId": id, "messageId": message.id])
    }

    func signalTyping(_ active: Bool, in id: String) {
        guard connected else { return }
        manager?.defaultSocket.emit(active ? "typing_start" : "typing_stop", ["conversationId": id])
    }

    private func setTyping(_ active: Bool, in id: String) {
        typingExpiry.removeValue(forKey: id)?.cancel()
        guard active else { typingConversations.remove(id); return }
        typingConversations.insert(id)
        typingExpiry[id] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.typingConversations.remove(id)
            self?.typingExpiry[id] = nil
        }
    }

    private func resetTyping() {
        typingExpiry.values.forEach { $0.cancel() }
        typingExpiry.removeAll()
        typingConversations.removeAll()
    }

    func sendMedia(_ url: URL, type: String, duration: Int = 0, conversation: String) throws {
        guard connected else { throw APIError(message: "Connect to FitTok before sending media.") }
        manager?.defaultSocket.emit("send_message", [
            "conversationId": conversation, "type": type, "mediaUrl": url.absoluteString, "duration": duration
        ])
    }

    func invite(_ kind: LiveInvite.Kind, peer: String, exercise: String = "") {
        guard connected else { status = "Still connecting to FitTok."; return }
        guard !requesting, waiting == nil, inbound == nil, active == nil else {
            status = "Finish the current invitation or session first."
            return
        }
        status = "Sending invitation…"
        requesting = true
        manager?.defaultSocket.emit("training_invite", ["targetUserId": peer, "kind": kind.rawValue, "exercise": exercise])
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard let self, self.requesting else { return }
            self.requesting = false
            self.status = "Couldn’t confirm the invitation. Reconnecting…"
            self.refreshTraining()
        }
    }

    func refreshTraining() {
        guard connected else { return }
        if let (id, metrics) = pendingLeave {
            emit("training_finish", id: id, stats: metrics)
            pendingLeave = nil
        }
        manager?.defaultSocket.emit("training_resume", [
            "sessionId": active?.id ?? waiting?.id ?? inbound?.id ?? ""
        ])
    }

    func accept(_ invite: LiveInvite, mode: TrainingMode? = nil) {
        guard connected, inbound?.id == invite.id else { return }
        joinMode = mode ?? workout
        emit("training_accept", id: invite.id)
    }

    func decline(_ invite: LiveInvite) {
        guard inbound?.id == invite.id || waiting?.id == invite.id else { return }
        locallyClosedID = invite.id
        if connected { emit("training_finish", id: invite.id) }
        else { pendingLeave = (invite.id, nil) }
        joinMode = nil
        inbound = nil
        waiting = nil
        requesting = false
        timeout?.cancel()
        status = "Invitation cancelled."
    }

    func leave(_ metrics: TrainingMetrics) {
        if let active {
            locallyClosedID = active.id
            if connected { emit("training_finish", id: active.id, stats: metrics) }
            else { pendingLeave = (active.id, metrics) }
            status = "You left shared training."
        }
        if let waiting { decline(waiting) }
        active = nil
        ended = false
    }

    func finish(_ metrics: TrainingMetrics) { leave(metrics) }
    func dismissResult() { active = nil; ended = false }

    func updateStats(_ stats: TrainingMetrics) {
        if let active, connected { emit("training_stats", id: active.id, stats: stats) }
    }

    private func expireLocally(_ invite: LiveInvite) {
        timeout?.cancel()
        guard let deadline = invite.expiresAt else { return }
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) } catch { return }
            guard let self, self.waiting?.id == invite.id || self.inbound?.id == invite.id else { return }
            self.waiting = nil
            self.inbound = nil
            self.requesting = false
            self.joinMode = nil
            self.status = "Invitation expired. You can keep training."
        }
    }

    private func emit(_ name: String, id: String, stats: TrainingMetrics? = nil) {
        var payload: [String: Any] = ["sessionId": id]
        if let stats { payload["stats"] = stats.payload }
        manager?.defaultSocket.emit(name, payload)
    }

    private func receive(_ event: String, _ data: [String: Any]) {
        if event == "online_users_list" { online = Set(data["userIds"] as? [String] ?? []); return }
        if let id = data["userId"] as? String {
            if event == "user_online" { online.insert(id) }
            if event == "user_offline" { online.remove(id) }
        }
        if event == "training_error" {
            requesting = false
            status = data["message"] as? String
            return
        }
        guard let id = data["sessionId"] as? String else { return }
        if id == locallyClosedID && event != "training_ended" { return }
        switch event {
        case "training_waiting", "training_incoming", "training_started":
            guard let raw = data["kind"] as? String, let kind = LiveInvite.Kind(rawValue: raw),
                  let peer = data["peerId"] as? String else { return }
            let expiry = (data["expiresAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
            let invite = LiveInvite(id: id, kind: kind, peer: peer, partnerName: data["partnerName"] as? String,
                                    room: data["roomName"] as? String ?? "", exercise: data["exercise"] as? String,
                                    expiresAt: expiry)
            guard expiry.map({ $0 > .now }) ?? true else { return }
            if event == "training_waiting" {
                requesting = false
                waiting = invite
                status = (data["peerOnline"] as? Bool) == false
                    ? "Friend offline · invitation pending" : "Waiting for your friend…"
                expireLocally(invite)
            } else if event == "training_incoming", active == nil {
                inbound = invite
                expireLocally(invite)
            } else if event == "training_started", invite.room == "training-" + id {
                if workout == nil, let joinMode { workout = joinMode }
                if let stats = data["stats"] as? [String: Any] {
                    peerStats = TrainingMetrics(stats)
                    peerUpdatedAt = .now
                } else if active?.id != id {
                    peerStats = TrainingMetrics()
                    peerUpdatedAt = nil
                }
                active = invite
                inbound = nil
                waiting = nil
                status = nil
                ended = false
                timeout?.cancel()
                joinMode = nil
            }
        case "training_stats":
            if active?.id == id, let stats = data["stats"] as? [String: Any] {
                peerStats = TrainingMetrics(stats)
                peerUpdatedAt = .now
            }
        case "training_finishing":
            if active?.id == id { partnerFinishing = true }
        case "training_ended":
            if active?.id == id {
                if let stats = data["peerStats"] as? [String: Any] { peerStats = TrainingMetrics(stats) }
                active = nil
                ended = true
                status = "Shared training ended. You can keep training."
            }
            if waiting?.id == id || inbound?.id == id {
                waiting = nil
                inbound = nil
                requesting = false
                joinMode = nil
                status = data["reason"] as? String == "expired" ? "Invitation expired." : "Invitation ended."
                timeout?.cancel()
            }
        default: break
        }
    }
}
