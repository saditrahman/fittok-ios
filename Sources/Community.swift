import AVKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

struct Conversation: Decodable, Identifiable, Hashable {
    let _id: String
    let participants: [User]?
    let lastMessage: ChatMessage?
    let unread: Int?
    var id: String { _id }
    func title(viewer: String?) -> String {
        let names = (participants ?? []).compactMap { user -> String? in
            if let viewer, user._id?.lowercased() == viewer { return nil }
            return user.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? user.username
        }
        return names.isEmpty ? "Conversation" : names.joined(separator: " · ")
    }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct ChatMessage: Decodable, Identifiable {
    let _id: String
    let text: String?
    let sender: User?
    let type: String?
    private let mediaValue: String?
    let conversation: String?
    let createdAt: String?
    var read: Bool?
    var delivered: Bool?
    var reactions: [String: String]?
    var receipt: String { read == true ? "Seen" : delivered == true ? "Delivered" : "Sent" }
    var date: Date? {
        guard let createdAt else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(createdAt))
            ?? (try? Date.ISO8601FormatStyle().parse(createdAt))
    }
    var mediaUrl: URL? { URL.fitTokMedia(mediaValue) }

    private enum CodingKeys: String, CodingKey {
        case _id, text, sender, type, conversation, createdAt, read, delivered, reactions
        case mediaValue = "mediaUrl"
    }
    var id: String { _id }
}

struct StartConversationScreen: View {
    let api: API
    @State private var query = ""
    @State private var users: [User] = []
    @State private var conversation: Conversation?
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        List {
            if busy { ProgressView() }
            if let error { Text(error).foregroundStyle(.red) }
            ForEach(Array(users.enumerated()), id: \.offset) { _, user in
                if let id = user._id {
                    Button(user.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? user.username ?? "FitTok member") {
                        Task { await start(id: id) }
                    }
                    .disabled(busy)
                }
            }
        }
        .navigationTitle("Find people")
        .searchable(text: $query, prompt: "Username or name")
        .onSubmit(of: .search) { Task { await search() } }
        .navigationDestination(item: $conversation) { item in ChatThread(api: api, conversation: item) }
    }

    private func search() async {
        guard !busy, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            users = try await api.request("users/search", query: [URLQueryItem(name: "q", value: query)])
            if users.isEmpty { error = "No matching people." }
        } catch { self.error = error.localizedDescription }
    }

    private func start(id: String) async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            conversation = try await api.request("messages/conversations", method: "POST", body: ["userId": id])
        } catch { self.error = error.localizedDescription }
    }
}

struct SelectedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { incoming in
            let ext = incoming.file.pathExtension.lowercased() == "mp4" ? "mp4" : "mov"
            let saved = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: incoming.file, to: saved)
            return SelectedMovie(url: saved)
        }
    }
}

struct CreateScreen: View {
    let api: API
    let account: String?
    let recipePublished: () -> Void
    @ObservedObject private var uploads = BackgroundVideoUploads.shared
    @State private var selection: PhotosPickerItem?
    @State private var movie: SelectedMovie?
    @State private var title = ""
    @State private var description = ""
    @State private var isPrivate = false
    @State private var muted = false
    @State private var start = 0.0
    @State private var end = 0.0
    @State private var speed = 1.0
    @State private var rotation = 0
    @State private var overlayText = ""
    @State private var sticker = ""
    @State private var filter = "none"
    @State private var textPosition = "center"
    @State private var showAudioFiles = false
    @State private var audioFile: URL?
    @State private var sound: SoundItem?
    @State private var selectingSound = false
    @State private var editedPreview: URL?
    @State private var socialExport: URL?
    @State private var busy = false
    @State private var importing = false
    @State private var review: VideoReview?
    @State private var uploadError: String?
    @State private var queuing = false
    @State private var uploadID = UUID()
    @State private var status: String?

    private struct VideoReview: Identifiable {
        let id: UUID
        let url: URL
        let fields: [String: String]
    }

    private var canReview: Bool {
        !busy && !importing && movie != nil && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            title.utf16.count <= 100 && description.utf16.count <= 500 && start >= 0 && (end == 0 || end > start)
    }

    var body: some View {
        Form {
            NavigationLink {
                RecipeEditor(api: api, recipe: nil, saved: recipePublished)
            } label: {
                Label("Post a recipe", systemImage: "fork.knife")
            }
            .disabled(busy)
            PhotosPicker(selection: $selection, matching: .videos) {
                Label(movie == nil ? "Choose video" : "Replace video", systemImage: "film")
            }
            .disabled(busy)
            if importing { ProgressView("Importing video…") }
            if let preview = editedPreview {
                PlaybackScreen(url: preview).id(preview).frame(height: 210)
            }
            if let movie {
                VideoTrimTimeline(url: movie.url, start: $start, end: $end).id(movie.url)
            }
            Section("Post") {
                Label("Videos are compressed to 10 MB or less.", systemImage: "arrow.up.circle").font(.footnote).foregroundStyle(FitPalette.muted)
                TextField("Title", text: $title)
                TextField("Caption", text: $description, axis: .vertical).lineLimit(2...5)
                if title.utf16.count > 100 || description.utf16.count > 500 {
                    Text("Use up to 100 characters for the title and 500 for the caption.").foregroundStyle(.red)
                }
                Picker("Audience", selection: $isPrivate) {
                    Label("Everyone", systemImage: "globe").tag(false)
                    Label("Only me", systemImage: "lock").tag(true)
                }
            }
            Section {
                DisclosureGroup("Edit video") { editingTools }
                DisclosureGroup("Post styling") { stylingTools }
                DisclosureGroup("Share a copy") { sharingTools }
            }
            uploadQueue
            if movie == nil, let status { Text(status).font(.subheadline) }
        }
        .safeAreaInset(edge: .bottom) {
            if movie != nil {
                VStack(spacing: 8) {
                    if let status { Text(status).font(.subheadline) }
                    if start < 0 || (end != 0 && end <= start) {
                        Text("Choose an end time after the trim start.").font(.footnote).foregroundStyle(.red)
                    }
                    Button(busy ? "Working…" : "Review video") { Task { await prepareReview() } }
                        .buttonStyle(FitButton())
                        .disabled(!canReview)
                }
                .padding(.horizontal, 18).padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(.regularMaterial)
            }
        }
        .disabled(busy)
        .scrollContentBackground(.hidden)
        .background(FitPalette.cream)
        .navigationTitle("Create")
        .toolbar {
            NavigationLink { PhotoPostScreen(api: api) } label: {
                Label("New slideshow", systemImage: "photo.on.rectangle")
            }
            .disabled(busy)
        }
        .sheet(isPresented: $selectingSound) {
            NavigationStack {
                SoundsScreen(api: api) { sound in
                    self.sound = sound
                    audioFile = nil
                    selectingSound = false
                }
            }
        }
        .sheet(item: $review, onDismiss: { uploadError = nil }) { draft in
            reviewScreen(draft)
                .interactiveDismissDisabled(queuing)
                .onDisappear { try? FileManager.default.removeItem(at: draft.url) }
        }
        .fileImporter(isPresented: $showAudioFiles, allowedContentTypes: [.audio]) { result in
            switch result {
            case .success(let url): audioFile = url; sound = nil
            case .failure(let error): status = error.localizedDescription
            }
        }
        .task(id: selection) { await importVideo() }
        .onChange(of: [start, end]) { _, _ in
            if let editedPreview { try? FileManager.default.removeItem(at: editedPreview) }
            editedPreview = nil
        }
    }

    private var editingTools: some View {
        Group {
            Toggle("Mute original audio", isOn: $muted)
            Picker("Playback speed", selection: $speed) {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { Text("\($0, specifier: "%.2g")×") }
            }
            Picker("Rotation", selection: $rotation) {
                ForEach([0, 90, 180, 270], id: \.self) { Text("\($0)°") }
            }
            Button("Choose replacement audio") { showAudioFiles = true }
            Button("Choose a FitTok sound") { selectingSound = true }
            if let sound {
                Text(sound.title)
                Button("Remove FitTok sound", role: .destructive) { self.sound = nil }
            }
            if let audioFile {
                Text(audioFile.lastPathComponent)
                Button("Remove replacement audio", role: .destructive) { self.audioFile = nil }
            }
            Button("Preview edited video") { Task { await previewEdits() } }.disabled(busy || movie == nil)
        }
    }

    @ViewBuilder private var uploadQueue: some View {
        if let account {
            let items = uploads.uploads.filter { $0.account == account }
            if !items.isEmpty {
                Section("Video uploads") {
                    ForEach(items) { upload in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(upload.title).font(.headline)
                            switch upload.state {
                            case .uploading:
                                let fraction = uploads.fractions[upload.id] ?? 0
                                ProgressView(fraction < 1 ? "Uploading in background" : "Publishing", value: fraction)
                                if fraction < 1 {
                                    Button("Cancel upload", role: .destructive) {
                                        Task { await uploads.cancel(upload.id, account: account) }
                                    }
                                    .buttonStyle(.borderless)
                                }
                            case .failed:
                                Text(upload.error ?? "Upload couldn’t finish.").font(.footnote)
                                HStack {
                                    Button("Retry") {
                                        do { try uploads.retry(upload.id, account: account, api: api) }
                                        catch { status = error.localizedDescription }
                                    }
                                    Button("Remove", role: .destructive) { uploads.remove(upload.id, account: account) }
                                }
                                .buttonStyle(.borderless)
                            case .published:
                                Label("Published", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            }
                        }
                    }
                }
            }
        }
    }

    private var stylingTools: some View {
        Group {
            TextField("Overlay text", text: $overlayText)
            TextField("Sticker", text: $sticker)
            Picker("Text position", selection: $textPosition) {
                ForEach(["top", "center", "bottom"], id: \.self) { Text($0.capitalized) }
            }
            Picker("Filter", selection: $filter) {
                ForEach(["none", "vivid", "warm", "mono"], id: \.self) { Text($0.capitalized) }
            }
        }
    }

    private var sharingTools: some View {
        Group {
            Button("Prepare watermarked video") { Task { await prepareSocialExport() } }
                .disabled(busy || movie == nil)
            if let socialExport { ShareLink(item: socialExport) { Label("Share FitTok video", systemImage: "square.and.arrow.up") } }
        }
    }

    private func importVideo() async {
        guard let selection else { return }
        importing = true
        defer { if !Task.isCancelled { importing = false } }
        do {
            let incoming = try await selection.loadTransferable(type: SelectedMovie.self)
            guard !Task.isCancelled else {
                if let incoming { try? FileManager.default.removeItem(at: incoming.url) }
                return
            }
            if let movie { try? FileManager.default.removeItem(at: movie.url) }
            movie = incoming
            start = 0
            end = 0
            uploadID = UUID()
            if let socialExport { try? FileManager.default.removeItem(at: socialExport) }
            socialExport = nil
            if let editedPreview { try? FileManager.default.removeItem(at: editedPreview) }
            editedPreview = nil
            status = incoming == nil ? "Could not import this video." : nil
        } catch where !Task.isCancelled { status = error.localizedDescription }
        catch {}
    }

    private func reviewScreen(_ draft: VideoReview) -> some View {
        NavigationStack {
            List {
                PlaybackScreen(url: draft.url)
                    .modifier(PostStyling(style: PostStyle(overlayText: draft.fields["overlayText"],
                        sticker: draft.fields["sticker"], filter: draft.fields["filter"], textPosition: draft.fields["textPosition"])))
                    .frame(height: 280)
                Section {
                    Text(draft.fields["title"] ?? "").font(.headline)
                    if let caption = draft.fields["description"], !caption.isEmpty { Text(caption) }
                    let isPrivate = draft.fields["visibility"] == "private"
                    Label(isPrivate ? "Only me" : "Everyone", systemImage: isPrivate ? "lock" : "globe")
                }
                if queuing {
                    ProgressView("Preparing background upload…")
                } else {
                    if let uploadError { Text(uploadError).foregroundStyle(.red) }
                    Button("Upload in background") {
                        Task { await queue(draft) }
                    }
                    .buttonStyle(FitButton())
                }
            }
            .navigationTitle("Review video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !queuing { Button("Back to editing") { review = nil } }
            }
        }
    }

    private func prepareSocialExport() async {
        guard let movie, !busy else { return }
        busy = true
        status = "Preparing share copy…"
        defer { busy = false }
        do {
            let profile: Authentication = try await api.request("auth/me")
            let handle = profile.user?.username.map { " · @\($0)" } ?? ""
            if let socialExport { try? FileManager.default.removeItem(at: socialExport) }
            socialExport = nil
            socialExport = try await export(movie, watermark: "FitTok" + handle)
            status = "Share copy ready."
        } catch { status = error.localizedDescription }
    }

    private func export(_ movie: SelectedMovie, watermark: String? = nil, forUpload: Bool = false) async throws -> URL {
        let scoped = audioFile?.startAccessingSecurityScopedResource() ?? false
        defer { if scoped { audioFile?.stopAccessingSecurityScopedResource() } }
        return try await VideoEdits(start: start, end: end, speed: speed, rotation: rotation,
            muted: muted, replacementAudio: audioFile ?? sound?.audioUrl).export(movie.url, watermark: watermark, forUpload: forUpload)
    }

    private func previewEdits() async {
        guard let movie, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let result = try await export(movie)
            if let editedPreview { try? FileManager.default.removeItem(at: editedPreview) }
            editedPreview = result
            status = nil
        } catch { status = error.localizedDescription }
    }

    private func prepareReview() async {
        guard let movie, canReview else { return }
        busy = true
        defer { busy = false }
        do {
            status = "Compressing and preparing your preview…"
            let file = try await export(movie, forUpload: true)
            review = VideoReview(id: uploadID, url: file, fields: [
                "clientUploadId": uploadID.uuidString, "title": title.trimmingCharacters(in: .whitespacesAndNewlines),
                "description": description, "visibility": isPrivate ? "private" : "public",
                "overlayText": String(decoding: overlayText.trimmingCharacters(in: .whitespacesAndNewlines).utf16.prefix(80), as: UTF16.self),
                "sticker": String(decoding: sticker.trimmingCharacters(in: .whitespacesAndNewlines).utf16.prefix(8), as: UTF16.self),
                "filter": filter, "textPosition": textPosition,
                "soundId": sound?.id ?? "", "soundTitle": sound?.title ?? ""
            ])
            status = nil
        } catch { status = error.localizedDescription }
    }

    private func queue(_ draft: VideoReview) async {
        guard !queuing, let account else { return }
        queuing = true
        uploadError = nil
        defer { queuing = false }
        do {
            let notifications = UNUserNotificationCenter.current()
            if await notifications.notificationSettings().authorizationStatus == .notDetermined {
                _ = try? await notifications.requestAuthorization(options: [.alert, .sound])
            }
            try await uploads.enqueue(movie: draft.url, fields: draft.fields, id: draft.id, account: account, api: api)
            review = nil
            if let movie { try? FileManager.default.removeItem(at: movie.url) }
            self.movie = nil
            uploadID = UUID()
            selection = nil
            title = ""
            description = ""
            start = 0
            end = 0
            muted = false
            speed = 1
            rotation = 0
            audioFile = nil
            sound = nil
            isPrivate = false
            overlayText = ""
            sticker = ""
            filter = "none"
            textPosition = "center"
            if let socialExport { try? FileManager.default.removeItem(at: socialExport) }
            socialExport = nil
            if let editedPreview { try? FileManager.default.removeItem(at: editedPreview) }
            editedPreview = nil
            status = "Video queued. You can leave Create while it uploads."
        } catch { uploadError = error.localizedDescription }
    }
}


struct RemoteList<Item: Identifiable, Row: View>: View {
    let title: String
    let load: () async throws -> [Item]
    @ViewBuilder let row: (Item) -> Row
    @State private var items: [Item] = []
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        List(items, rowContent: row)
            .navigationTitle(title)
            .overlay {
                if items.isEmpty {
                    LoadStatus(loading: loading, error: error, empty: "Nothing here yet", retry: reload)
                }
            }
            .task { await reload() }
            .refreshable { await reload() }
    }

    private func reload() async {
        loading = true
        defer { loading = false }
        do {
            items = try await load()
            error = nil
        } catch where !Task.isCancelled { self.error = error.localizedDescription }
        catch {}
    }
}

struct MoreScreen: View {
    let api: API
    @ObservedObject var session: Session
    let recipesChanged: () -> Void
    @State private var viewer: User?
    @StateObject private var runTracker = RunTracker()
    @State private var route: Route?

    private enum Route: String, Identifiable {
        case profile, progress, run, gym, sleep
        var id: String { rawValue }
    }

    var body: some View {
        List {
            Section {
                Button { route = .profile } label: {
                    HStack(spacing: 13) {
                        AsyncImage(url: viewer?.avatar) { phase in
                            if let image = phase.image { image.resizable().scaledToFill() }
                            else { Image(systemName: "person.crop.circle").resizable().scaledToFit().padding(8) }
                        }
                        .frame(width: 44, height: 44)
                        .background(FitPalette.lime, in: Circle())
                        .foregroundStyle(FitPalette.ink)
                        .clipShape(Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(api.token == nil ? "Sign in to FitTok" : (viewer?.displayName ?? viewer?.username ?? "Your profile"))
                                .font(.headline).foregroundStyle(.white)
                            Text("Account and preferences").font(.subheadline).foregroundStyle(FitPalette.softText)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(FitPalette.softText)
                    }
                    .padding(15)
                    .background(FitPalette.hero, in: .rect(cornerRadius: 20))
                }
                .contentShape(Rectangle())
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            Section("Training") {
                actionRow("Training progress", icon: "chart.bar.xaxis", route: .progress)
                actionRow("Track a run", icon: "figure.run", route: .run)
                actionRow("eGYM", icon: "figure.strengthtraining.traditional", route: .gym)
                if let account = api.accountID, !account.isEmpty {
                    actionRow("Sleep tracker", icon: "moon.stars", route: .sleep)
                }
                if api.token != nil { entry("Workout history", icon: "chart.bar") { WorkoutScreen(api: api) } }
            }
            Section("Community") {
                entry("Recipes", icon: "fork.knife") { RecipesScreen(api: api, feedChanged: recipesChanged) }
                entry("Search people", icon: "person.2") { PeopleSearchScreen(api: api) }
                entry("Search videos", icon: "magnifyingglass") { VideoSearchScreen(api: api) }
                if api.token != nil { entry("Notifications", icon: "bell") { NotificationsScreen(api: api) } }
                entry("Sounds", icon: "music.note") { SoundsScreen(api: api) }
                entry("Open shared achievement", icon: "trophy") { SharedAchievementScreen(api: api) }
            }
            Section("Support") {
                entry("Privacy policy", icon: "lock.shield") {
                    Text("FitTok stores account, nutrition, workout, media, and messaging data to provide the services you request. You can manage your profile and delete your account in Account settings.")
                        .padding().navigationTitle("Privacy policy")
                }
                entry("Terms and conditions", icon: "doc.text") {
                    Text("Use FitTok responsibly, respect other members, and only upload content you have the right to share. FitTok may remove content that violates these rules.")
                        .padding().navigationTitle("Terms and conditions")
                }
                Link(destination: URL(string: "mailto:support@fittok.app")!) {
                    Label("Support inbox", systemImage: "envelope")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(FitPalette.cream)
        .navigationTitle("More")
        .task(id: api.token) { await loadViewer() }
        .navigationDestination(item: $route) { destination in
            switch destination {
            case .profile: ProfileScreen(session: session)
            case .progress: TrainingProgressScreen(api: api)
            case .run: RunScreen(api: api, tracker: runTracker)
            case .gym: GymScreen(api: api)
            case .sleep:
                if let account = api.accountID { SleepTrackerScreen(account: account) }
                else { Text("Sign in to use Sleep tracker") }
            }
        }
    }

    private func actionRow(_ title: String, icon: String, route: Route) -> some View {
        Button { self.route = route } label: {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func loadViewer() async {
        guard api.token != nil else { viewer = nil; return }
        let result: Authentication? = try? await api.request("auth/me")
        guard !Task.isCancelled else { return }
        viewer = result?.user
    }

    private func entry<Screen: View>(_ title: String, icon: String, @ViewBuilder screen: () -> Screen) -> some View {
        NavigationLink(destination: screen) { Label(title, systemImage: icon) }
    }
}

struct VideoSearchScreen: View {
    let api: API
    @State private var query = ""
    @State private var results: [Video] = []
    @State private var error: String?
    @State private var searching = false

    var body: some View {
        List {
            if searching { ProgressView() }
            if let error { Text(error).foregroundStyle(.red) }
            ForEach(results) { video in
                let url = URL.fitTokMedia(video.videoUrl)
                if url != nil || video.photos?.isEmpty == false {
                    NavigationLink(video.title ?? "Post") { PostDetail(api: api, video: video, url: url) }
                }
            }
        }
        .navigationTitle("Search videos")
        .searchable(text: $query)
        .onSubmit(of: .search) { Task { await search() } }
    }

    private func search() async {
        guard !searching, !query.isEmpty else { return }
        searching = true
        error = nil
        defer { searching = false }
        do {
            results = try await api.request("videos/search", query: [URLQueryItem(name: "q", value: query)])
        } catch { self.error = error.localizedDescription }
    }
}
