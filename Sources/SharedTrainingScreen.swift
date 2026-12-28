import SwiftUI

struct InviteTrainingScreen: View {
    let api: API
    let kind: LiveInvite.Kind
    var exercise = ""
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
                    description: Text("Follow someone in FitTok to send them a training invitation."))
            }
            ForEach(friends, id: \._id) { friend in
                if let id = friend._id {
                    Button {
                        live.invite(kind, peer: id, exercise: exercise)
                    } label: {
                        LabeledContent(friend.displayName ?? friend.username ?? "Member",
                                       value: live.online.contains(id) ? "Online · Invite" : "Offline · Invite")
                    }
                    .disabled(!live.connected || live.waiting != nil || live.active != nil)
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
