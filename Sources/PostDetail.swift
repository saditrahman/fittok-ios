import SwiftUI

struct VideoComment: Decodable, Identifiable {
    let _id: String
    let text: String?
    let author: User?
    var id: String { _id }
}

struct LikeResult: Decodable {
    let liked: Bool
    let likeCount: Int
}

private struct VideoLikers: Decodable { let users: [User] }

struct PostDetail: View {
    @EnvironmentObject private var live: LiveSessions
    @Environment(\.dismiss) private var dismiss
    let api: API
    let video: Video
    let url: URL?
    @State private var comments: [VideoComment] = []
    @State private var newComment = ""
    @State private var like: LikeResult?
    @State private var error: String?
    @State private var posting = false
    @State private var liking = false
    @State private var showReport = false
    @State private var showDelete = false
    @State private var reason = ""
    @State private var status: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let photos = video.photos, !photos.isEmpty {
                    SlideshowDetail(video: video, photos: photos).frame(height: 300).clipShape(.rect(cornerRadius: 15))
                } else if let url {
                    PlaybackScreen(url: url).modifier(PostStyling(style: video.editor))
                        .frame(height: 300).clipShape(.rect(cornerRadius: 15))
                }
                Text(video.title ?? "Video").font(.title2.bold())
                if let username = video.author?.username {
                    NavigationLink("@\(username)") { PublicProfile(api: api, username: username) }
                }
                if let description = video.description, !description.isEmpty { Text(description) }
                HStack {
                    if api.token != nil {
                        Button {
                            Task { await toggleLike() }
                        } label: {
                            Label((like?.likeCount ?? video.likes?.count ?? 0).formatted(),
                                  systemImage: (like?.liked ?? video.isLiked ?? false) ? "heart.fill" : "heart")
                        }
                        .disabled(liking)
                    }
                    if video.visibility != "private" {
                        ShareLink(item: api.base.appendingPathComponent("videos/\(video.id)/share"))
                    }
                }
                Divider()
                Text("Comments").font(.headline)
                if api.token != nil {
                    HStack {
                        TextField("Write a comment", text: $newComment).textFieldStyle(.roundedBorder)
                        Button("Post") { Task { await post() } }
                            .disabled(posting || newComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                if let status { Text(status).font(.footnote) }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                ForEach(comments) { comment in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(comment.author?.username ?? "FitTok member").font(.caption.bold())
                        Text(comment.text ?? "")
                    }
                }
            }
            .padding(16)
        }
        .background(FitPalette.cream)
        .navigationTitle(video.title ?? "Video")
        .toolbar {
            if api.token != nil {
                Menu("Post actions", systemImage: "ellipsis.circle") {
                    NavigationLink("People who liked this") { likers }
                    if let account = live.account, account == video.author?._id {
                        Button("Delete post", role: .destructive) { showDelete = true }
                    } else {
                        Button("Report post", role: .destructive) { showReport = true }
                    }
                }
            }
        }
        .alert("Report post", isPresented: $showReport) {
            TextField("Reason", text: $reason)
            Button("Submit", role: .destructive) { Task { await report() } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this post?", isPresented: $showDelete) {
            Button("Delete post", role: .destructive) { Task { await remove() } }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadComments() }
        .refreshable { await loadComments() }
    }

    private var likers: some View {
        RemoteList(title: "Likes", load: { () async throws -> [Liker] in
            let result: VideoLikers = try await api.request("videos/\(video.id)/likes")
            return result.users.compactMap { user in user._id.map { Liker(id: $0, user: user) } }
        }) { item in
            if let username = item.user.username {
                NavigationLink(item.user.displayName ?? username) { PublicProfile(api: api, username: username) }
            }
        }
    }

    private struct Liker: Identifiable { let id: String; let user: User }

    private func report() async {
        do {
            let result: ServerMessage = try await api.request("videos/\(video.id)/report", method: "POST", body: ["reason": reason])
            status = result.message
        } catch { self.error = error.localizedDescription }
    }

    private func remove() async {
        do {
            let _: ServerMessage = try await api.request("videos/\(video.id)", method: "DELETE")
            dismiss()
        } catch { self.error = error.localizedDescription }
    }

    private var endpoint: String { "comments/video/\(video.id)" }

    private func loadComments() async {
        do {
            let fresh: [VideoComment] = try await api.request(endpoint)
            if !posting { comments = fresh }
        } catch where !Task.isCancelled { self.error = error.localizedDescription }
        catch {}
    }

    private func post() async {
        guard !posting else { return }
        posting = true
        defer { posting = false }
        do {
            let comment: VideoComment = try await api.request(endpoint, method: "POST",
                body: ["text": newComment.trimmingCharacters(in: .whitespacesAndNewlines)])
            comments.insert(comment, at: 0)
            newComment = ""
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func toggleLike() async {
        guard !liking else { return }
        liking = true
        defer { liking = false }
        do {
            like = try await api.request("videos/\(video.id)/like", method: "POST")
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
