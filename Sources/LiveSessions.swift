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
}

struct TrainingMetrics: Codable {
    var durationSeconds = 0
    var distanceKm = 0.0
    var steps = 0
    var reps = 0
    var payload: [String: Double] {
        ["durationSeconds": Double(durationSeconds), "distanceKm": distanceKm,
         "steps": Double(steps), "reps": Double(reps)]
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
    }
}

@MainActor
final class LiveSessions: ObservableObject {
    @Published private(set) var connected = false
    @Published private(set) var online: Set<String> = []
    @Published private(set) var account: String?
    @Published private(set) var newestMessage: ChatMessage?
    @Published private(set) var inbound: LiveInvite?
    @Published private(set) var active: LiveInvite?
    @Published private(set) var waiting: LiveInvite?
    @Published private(set) var ended = false
    @Published private(set) var partnerFinishing = false
    @Published private(set) var peerStats = TrainingMetrics()
    @Published private(set) var status: String?
    private var manager: SocketManager?
    private var token: String?
    private var requesting = false
    private var timeout: Task<Void, Never>?

    func connect(_ newToken: String?) {
        guard token != newToken else { return }
        token = newToken
        manager?.disconnect()
        manager = nil
        connected = false
        account = nil
        newestMessage = nil
        online = []
        inbound = nil
        active = nil
        waiting = nil
        ended = false
        partnerFinishing = false
        requesting = false
        status = nil
        peerStats = TrainingMetrics()
        timeout?.cancel()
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
            if let active = self.active, !self.ended { self.emit("training_resume", id: active.id) }
        }
        socket.on(clientEvent: .disconnect) { [weak self] _, _ in
            guard let self, self.token == newToken else { return }
            self.connected = false
            self.online = []
        }
        for event in ["online_users_list", "user_online", "user_offline", "training_waiting", "training_incoming",
                      "training_started", "training_stats", "training_finishing", "training_ended", "training_error"] {
            socket.on(event) { [weak self] values, _ in
                guard let self, self.token == newToken, let data = values.first as? [String: Any] else { return }
                self.receive(event, data)
            }
        }
        socket.on("new_message") { [weak self] items, _ in
            guard let self, self.token == newToken, let item = items.first as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: item),
                  let message = try? JSONDecoder().decode(ChatMessage.self, from: data) else { return }
            self.newestMessage = message
        }
        socket.connect(withPayload: ["token": newToken])
    }

    func sendMedia(_ url: URL, type: String, duration: Int = 0, conversation: String) throws {
        guard connected else { throw APIError(message: "Connect to FitTok before sending media.") }
        manager?.defaultSocket.emit("send_message", [
            "conversationId": conversation, "type": type, "mediaUrl": url.absoluteString, "duration": duration
        ])
    }

    func invite(_ kind: LiveInvite.Kind, peer: String) {
        guard connected else { status = "Still connecting to FitTok."; return }
        guard !requesting, waiting == nil, inbound == nil, active == nil else {
            status = "Finish the current invitation or session first."
            return
        }
        status = "Sending invitation…"
        requesting = true
        manager?.defaultSocket.emit("training_invite", ["targetUserId": peer, "kind": kind.rawValue])
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(65)) } catch { return }
            guard let self, self.active == nil, self.requesting || self.waiting != nil else { return }
            if let waiting = self.waiting { self.emit("training_finish", id: waiting.id) }
            self.waiting = nil
            self.requesting = false
            self.status = "The invitation expired."
        }
    }

    func accept(_ invite: LiveInvite) {
        guard connected, inbound?.id == invite.id else { return }
        emit("training_accept", id: invite.id)
    }

    func decline(_ invite: LiveInvite) {
        guard inbound?.id == invite.id || waiting?.id == invite.id else { return }
        emit("training_finish", id: invite.id)
        inbound = nil
        waiting = nil
        requesting = false
        timeout?.cancel()
        status = "Invitation cancelled."
    }

    func finish(_ metrics: TrainingMetrics) {
        guard let active, !ended else { return }
        emit("training_finish", id: active.id, stats: metrics)
        ended = true
        status = connected ? "Session finished." : "Session finished on this iPhone."
    }

    func dismissResult() {
        guard ended else { return }
        active = nil
        ended = false
    }

    func updateStats(_ stats: TrainingMetrics) {
        if let active, connected, !ended { emit("training_stats", id: active.id, stats: stats) }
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
        switch event {
        case "training_waiting", "training_incoming", "training_started":
            guard let raw = data["kind"] as? String, let kind = LiveInvite.Kind(rawValue: raw),
                  let peer = data["peerId"] as? String else { return }
            let invite = LiveInvite(id: id, kind: kind, peer: peer, partnerName: data["partnerName"] as? String,
                                    room: data["roomName"] as? String ?? "")
            if event == "training_waiting" {
                requesting = false
                waiting = invite
                status = "Waiting for your partner…"
            } else if event == "training_incoming", active == nil {
                inbound = invite
            } else if event == "training_started", inbound?.id == id || waiting?.id == id,
                      invite.room == "training-" + id {
                active = invite
                inbound = nil
                waiting = nil
                status = nil
                ended = false
                partnerFinishing = false
                peerStats = TrainingMetrics()
                timeout?.cancel()
            }
        case "training_stats":
            if active?.id == id, let stats = data["stats"] as? [String: Any] { peerStats = TrainingMetrics(stats) }
        case "training_finishing":
            if active?.id == id { partnerFinishing = true }
        case "training_ended":
            if active?.id == id {
                if let stats = data["peerStats"] as? [String: Any] { peerStats = TrainingMetrics(stats) }
                ended = true
            }
            if waiting?.id == id || inbound?.id == id {
                waiting = nil
                inbound = nil
                requesting = false
                status = data["reason"] as? String == "expired" ? "Invitation expired." : "Invitation ended."
                timeout?.cancel()
            }
        default: break
        }
    }
}
