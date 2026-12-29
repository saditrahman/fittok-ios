import SwiftUI

private struct ProfileResult: Decodable { let user: User; let videos: [Video] }
private struct FollowResult: Decodable { let following: Bool }
private struct Connections: Decodable { let followers: [User]; let following: [User] }

struct PeopleSearchScreen: View {
    let api: API
    @State private var query = ""
    @State private var people: [User] = []
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        List {
            if busy { ProgressView() }
            if let error { Text(error).foregroundStyle(.red) }
            PeopleRows(api: api, people: people)
        }
        .searchable(text: $query, prompt: "Username or name")
        .onSubmit(of: .search) { Task { await load() } }
        .navigationTitle("Search people")
    }

    private func load() async {
        guard !busy, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        busy = true; defer { busy = false }
        do {
            people = try await api.request("users/search", query: [.init(name: "q", value: query)])
            error = people.isEmpty ? "No matching people." : nil
        } catch { self.error = error.localizedDescription }
    }
}

private struct PeopleRows: View {
    let api: API
    let people: [User]
    var body: some View {
        ForEach(Array(people.enumerated()), id: \.offset) { _, person in
            if let name = person.username {
                NavigationLink(person.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? name) {
                    PublicProfile(api: api, username: name)
                }
            }
        }
    }
}

struct PublicProfile: View {
    @EnvironmentObject private var live: LiveSessions
    let api: API
    let username: String
    @State private var profile: ProfileResult?
    @State private var conversation: Conversation?
    @State private var workouts: [Workout] = []
    @State private var following = false
    @State private var busy = false
    @State private var confirmBlock = false
    @State private var confirmReport = false
    @State private var reason = ""
    @State private var status: String?

    private var isOwnProfile: Bool {
        guard let profileID = profile?.user._id, let accountID = live.account else { return false }
        return profileID.caseInsensitiveCompare(accountID) == .orderedSame
    }

    var body: some View {
        List {
            if let profile {
                HStack(spacing: 14) {
                    AsyncImage(url: profile.user.avatar) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Text(String((profile.user.username ?? username).prefix(1)).uppercased())
                            .font(.title2.bold()).foregroundStyle(FitPalette.ink)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(FitPalette.mint)
                    }
                    .frame(width: 72, height: 72).clipShape(Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        Text(profile.user.displayName ?? username).font(.title2.bold())
                        Text("@\(username)").font(.subheadline).foregroundStyle(FitPalette.muted)
                        Text("\(profile.user.followers?.count ?? 0) followers · \(profile.videos.count) videos")
                            .font(.caption).foregroundStyle(FitPalette.muted)
                    }
                }
                if let cover = profile.user.coverPhoto, cover.scheme == "https" {
                    AsyncImage(url: cover) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }.frame(maxHeight: 150)
                }
                if let bio = profile.user.bio, !bio.isEmpty { Text(bio) }
                if let id = profile.user._id {
                    NavigationLink("Followers and following") { ConnectionsScreen(api: api, id: id) }
                    if api.token != nil, live.account != id {
                        Button(following ? "Unfollow" : "Follow") { Task { await follow(id) } }.disabled(busy)
                        Button("Message") { Task { await startChat(id) } }.disabled(busy)
                    }
                }
                if !profile.videos.isEmpty {
                    Section("Videos") {
                        ForEach(profile.videos) { video in
                            if let link = video.videoUrl, let url = URL(string: link), url.scheme == "https" {
                                NavigationLink(video.title ?? "Video") { PostDetail(api: api, video: video, url: url) }
                            }
                        }
                    }
                }
                if isOwnProfile && !workouts.isEmpty {
                    Section("Workouts") {
                        ForEach(workouts) { workout in
                            LabeledContent(workout.type?.capitalized ?? "Workout",
                                value: Duration.seconds(workout.durationSeconds ?? 0).formatted(.time(pattern: .minuteSecond)))
                        }
                    }
                }
            } else if status == nil { ProgressView() }
            if let status { Text(status) }
        }
        .navigationTitle("@\(username)")
        .navigationDestination(item: $conversation) { ChatThread(api: api, conversation: $0) }
        .toolbar {
            if let id = profile?.user._id, api.token != nil, id != live.account {
                Menu("Profile actions", systemImage: "ellipsis.circle") {
                    Button("Report profile", role: .destructive) { confirmReport = true }
                    Button("Block or unblock", role: .destructive) { confirmBlock = true }
                }
            }
        }
        .alert("Report profile", isPresented: $confirmReport) {
            TextField("Reason", text: $reason)
            Button("Submit", role: .destructive) { Task { await moderate("report", body: ["reason": reason]) } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Change block status for this profile?", isPresented: $confirmBlock) {
            Button("Confirm", role: .destructive) { Task { await moderate("block") } }
        }
        .task {
            guard username.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else { return }
            do {
                let value: ProfileResult = try await api.request("users/\(username)")
                profile = value
                following = live.account.map { value.user.followers?.contains($0) == true } ?? false
                if value.user._id?.caseInsensitiveCompare(live.account ?? "") == .orderedSame {
                    let history: WorkoutHistory? = try? await api.request("workouts/public/\(username)")
                    workouts = history?.sessions ?? []
                } else {
                    workouts = []
                }
            } catch { status = error.localizedDescription }
        }
    }

    private func follow(_ id: String) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do {
            let result: FollowResult = try await api.request("users/\(id)/follow", method: "POST")
            following = result.following
        } catch { status = error.localizedDescription }
    }

    private func startChat(_ id: String) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do { conversation = try await api.request("messages/conversations", method: "POST", body: ["userId": id]) }
        catch { status = error.localizedDescription }
    }

    private func moderate(_ action: String, body: [String: String]? = nil) async {
        guard !busy, let id = profile?.user._id else { return }
        busy = true; defer { busy = false }
        do {
            let result: ServerMessage = try await api.request("users/\(id)/\(action)", method: "POST", body: body)
            status = result.message
        } catch { status = error.localizedDescription }
    }
}

struct ConnectionsScreen: View {
    let api: API
    let id: String
    @State private var connections: Connections?
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            if let connections {
                Section("Followers") { PeopleRows(api: api, people: connections.followers) }
                Section("Following") { PeopleRows(api: api, people: connections.following) }
            } else if error == nil { ProgressView() }
        }
        .navigationTitle("Connections")
        .task {
            do { connections = try await api.request("users/\(id)/connections") }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct BlockedPeopleScreen: View {
    let api: API
    @State private var people: [User] = []
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            ForEach(Array(people.enumerated()), id: \.offset) { _, person in
                if let id = person._id {
                    HStack {
                        Text(person.displayName ?? person.username ?? "Member")
                        Spacer()
                        Button("Unblock") { Task { await unblock(id) } }
                    }
                }
            }
        }
        .navigationTitle("Blocked accounts")
        .task {
            do { people = try await api.request("users/me/blocked") }
            catch { self.error = error.localizedDescription }
        }
    }

    private func unblock(_ id: String) async {
        do {
            let _: ServerMessage = try await api.request("users/\(id)/block", method: "POST")
            people.removeAll { $0._id == id }
        } catch { self.error = error.localizedDescription }
    }
}
