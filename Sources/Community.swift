import AVKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct Conversation: Decodable, Identifiable, Hashable {
    let _id: String
    let participants: [User]?
    let lastMessage: ChatMessage?
    var id: String { _id }
    var title: String { participants?.compactMap(\.username).joined(separator: " · ") ?? "Conversation" }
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
    var mediaUrl: URL? { URL.fitTokMedia(mediaValue) }

    private enum CodingKeys: String, CodingKey {
        case _id, text, sender, type, conversation
        case mediaValue = "mediaUrl"
    }
    var id: String { _id }
}

struct ChatScreen: View {
    let api: API

    var body: some View {
        RemoteList(title: "Chat", load: { () async throws -> [Conversation] in try await api.request("messages/conversations") }) { item in
            NavigationLink {
                ChatThread(api: api, conversation: item)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: item.participants?.count ?? 0 > 2 ? "person.2.fill" : "person.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 42, height: 42)
                        .background(FitPalette.mint, in: Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(.headline)
                        if let last = item.lastMessage {
                            let preview = last.text.flatMap { $0.isEmpty ? nil : $0 }
                                ?? (last.type == "voice" ? "Voice message" : last.type == "gif" ? "GIF" : "Message")
                            Text(preview).lineLimit(1).foregroundStyle(FitPalette.muted).font(.subheadline)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .scrollContentBackground(.hidden)
        .background(FitPalette.cream)
        .toolbar {
            NavigationLink {
                StartConversationScreen(api: api)
            } label: {
                Label("New conversation", systemImage: "square.and.pencil")
            }
        }
    }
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

struct ChatThread: View {
    @EnvironmentObject private var live: LiveSessions
    let api: API
    let conversation: Conversation
    @State private var messages: [ChatMessage] = []
    @State private var updatesDuringLoad: [ChatMessage] = []
    @State private var loadingMessages = false
    @State private var text = ""
    @State private var error: String?
    @State private var sending = false
    @State private var lastSendAttempt: (text: String, id: String)?
    @State private var showGIFs = false
    @State private var recordingBusy = false
    @State private var recordingTask: Task<Void, Never>?
    @StateObject private var recorder = VoiceRecorder()

    private var endpoint: String { "messages/conversations/\(conversation.id)/messages" }
    var body: some View {
        List(messages) { message in
            VStack(alignment: .leading) {
                Text(message.sender?.username ?? "FitTok member").font(.caption.bold())
                if let url = message.mediaUrl, url.scheme == "https", message.type == "gif" {
                    AsyncImage(url: url) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }
                        .frame(maxHeight: 160)
                } else if let url = message.mediaUrl, url.scheme == "https", message.type == "voice" {
                    NavigationLink("Play voice message") { PlaybackScreen(url: url).navigationTitle("Voice message") }
                } else {
                    Text(message.text.flatMap { $0.isEmpty ? nil : $0 } ?? "Attachment")
                }
            }
        }
        .navigationTitle(conversation.title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading) {
                if let status = live.status { Text(status).font(.caption) }
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
                HStack {
                    Button("GIF") { showGIFs = true }.disabled(!live.connected)
                    Button(recorder.recording ? "Stop and send" : "Record", systemImage: recorder.recording ? "stop.circle.fill" : "mic") {
                        recordingTask = Task { await record() }
                    }
                    .labelStyle(.iconOnly).disabled(recordingBusy || !live.connected)
                    TextField("Message", text: $text).textFieldStyle(.roundedBorder)
                    Button("Send") { Task { await send() } }
                        .disabled(sending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.count > 1000)
                }
                if text.count > 1000 { Text("Messages can contain up to 1,000 characters.").font(.caption).foregroundStyle(FitPalette.error) }
            }
            .padding()
            .background(.white)
        }
        .task {
            while !Task.isCancelled {
                await load()
                // Match the read rate to the server's shared REST budget.
                try? await Task.sleep(for: .seconds(12))
            }
        }
        .refreshable { await load() }
        .sheet(isPresented: $showGIFs) {
            GIFPicker(api: api) { url in
                showGIFs = false
                do { try live.sendMedia(url, type: "gif", conversation: conversation.id) }
                catch { self.error = error.localizedDescription }
            }
        }
        .onReceive(live.$newestMessage) { message in
            guard let message, message.conversation == conversation.id else { return }
            addMessage(message)
        }
        .onDisappear {
            recordingTask?.cancel()
            recorder.cancel()
        }
    }

    private func record() async {
        guard !recordingBusy else { return }
        recordingBusy = true
        defer { recordingBusy = false }
        do {
            if let (url, duration) = recorder.finish() {
                defer { try? FileManager.default.removeItem(at: url) }
                let audio: VoiceUpload = try await api.uploadFile("messages/media/audio", field: "audio",
                    filename: "voice.m4a", mime: "audio/mp4", file: Data(contentsOf: url))
                try Task.checkCancellation()
                try live.sendMedia(audio.url, type: "voice", duration: duration, conversation: conversation.id)
            } else { try await recorder.start() }
        } catch { self.error = error.localizedDescription }
    }

    private func addMessage(_ message: ChatMessage) {
        if loadingMessages && !updatesDuringLoad.contains(where: { $0.id == message.id }) {
            updatesDuringLoad.append(message)
        }
        if !messages.contains(where: { $0.id == message.id }) { messages.append(message) }
    }

    private func load() async {
        guard !loadingMessages else { return }
        loadingMessages = true
        updatesDuringLoad = []
        defer { loadingMessages = false; updatesDuringLoad = [] }
        do {
            let received: [ChatMessage] = try await api.request(endpoint)
            guard !Task.isCancelled else { return }
            var seen = Set<String>()
            messages = (received + updatesDuringLoad).filter { seen.insert($0.id).inserted }
        } catch where !Task.isCancelled { self.error = error.localizedDescription }
        catch {}
    }

    private func send() async {
        let draft = text
        let outgoing = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sending, !outgoing.isEmpty, outgoing.count <= 1000 else { return }
        sending = true
        defer { sending = false }
        do {
            let id = lastSendAttempt.flatMap { $0.text == outgoing ? $0.id : nil } ?? UUID().uuidString
            lastSendAttempt = (outgoing, id)
            let message: ChatMessage = try await api.request(endpoint, method: "POST",
                body: ["text": outgoing, "clientMessageId": id])
            lastSendAttempt = nil
            addMessage(message)
            if text == draft { text = "" }
            error = nil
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
    @State private var uploadProgress: Double?
    @State private var uploadID = UUID()
    @State private var uploadTask: Task<Void, Never>?
    @State private var status: String?

    var body: some View {
        Form {
            PhotosPicker(selection: $selection, matching: .videos) {
                Label(movie == nil ? "Choose video" : "Replace video", systemImage: "film")
            }
            .disabled(busy)
            if let preview = editedPreview ?? movie?.url {
                PlaybackScreen(url: preview).id(preview).frame(height: 210)
            }
            Section("Post") {
                TextField("Title", text: $title)
                TextField("Description", text: $description)
                Toggle("Private", isOn: $isPrivate)
            }
            Section("Edit") {
                TextField("Start time in seconds", value: $start, format: .number).keyboardType(.decimalPad)
                TextField("End time in seconds (0 for full length)", value: $end, format: .number).keyboardType(.decimalPad)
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
            Section("Share a copy") {
                Button("Prepare watermarked video") { Task { await prepareSocialExport() } }
                    .disabled(busy || movie == nil)
                if let socialExport { ShareLink(item: socialExport) { Label("Share FitTok video", systemImage: "square.and.arrow.up") } }
            }
            Section("Post styling") {
                TextField("Overlay text", text: $overlayText)
                TextField("Sticker", text: $sticker)
                Picker("Text position", selection: $textPosition) {
                    ForEach(["top", "center", "bottom"], id: \.self) { Text($0.capitalized) }
                }
                Picker("Filter", selection: $filter) {
                    ForEach(["none", "vivid", "warm", "mono"], id: \.self) { Text($0.capitalized) }
                }
            }
            Button(busy ? "Working…" : "Upload video") { uploadTask = Task { await upload() } }
                .disabled(busy || movie == nil || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          title.count > 100 || start < 0 || (end != 0 && end <= start))
            if let uploadProgress {
                ProgressView(uploadProgress < 1 ? "Uploading video" : "Publishing video", value: uploadProgress)
                if uploadProgress < 1 { Button("Cancel upload") { uploadTask?.cancel() } }
            }
            if let status { Text(status).font(.subheadline) }
        }
        .scrollContentBackground(.hidden)
        .background(FitPalette.cream)
        .navigationTitle("Create")
        .toolbar {
            NavigationLink { PhotoPostScreen(api: api) } label: {
                Label("New slideshow", systemImage: "photo.on.rectangle")
            }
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
        .fileImporter(isPresented: $showAudioFiles, allowedContentTypes: [.audio]) { result in
            switch result {
            case .success(let url): audioFile = url; sound = nil
            case .failure(let error): status = error.localizedDescription
            }
        }
        .onDisappear {
            if let editedPreview { try? FileManager.default.removeItem(at: editedPreview) }
        }
        .task(id: selection) {
            guard let selection else { return }
            do {
                let incoming = try await selection.loadTransferable(type: SelectedMovie.self)
                guard !Task.isCancelled else {
                    if let incoming { try? FileManager.default.removeItem(at: incoming.url) }
                    return
                }
                if let movie { try? FileManager.default.removeItem(at: movie.url) }
                movie = incoming
                uploadID = UUID()
                if let socialExport { try? FileManager.default.removeItem(at: socialExport) }
                socialExport = nil
                if let editedPreview { try? FileManager.default.removeItem(at: editedPreview) }
                editedPreview = nil
                status = incoming == nil ? "Could not import this video." : nil
            } catch where !Task.isCancelled { status = error.localizedDescription }
            catch {}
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

    private func export(_ movie: SelectedMovie, watermark: String? = nil) async throws -> URL {
        let scoped = audioFile?.startAccessingSecurityScopedResource() ?? false
        defer { if scoped { audioFile?.stopAccessingSecurityScopedResource() } }
        return try await VideoEdits(start: start, end: end, speed: speed, rotation: rotation,
            muted: muted, replacementAudio: audioFile ?? sound?.audioUrl).export(movie.url, watermark: watermark)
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

    private func upload() async {
        guard let movie, !busy else { return }
        busy = true
        defer { busy = false; uploadProgress = nil; uploadTask = nil }
        do {
            status = "Exporting edited video…"
            let file = try await export(movie)
            defer { try? FileManager.default.removeItem(at: file) }
            try Task.checkCancellation()
            uploadProgress = 0
            status = nil
            let _: Video = try await api.upload(file, fields: [
                "clientUploadId": uploadID.uuidString, "title": title, "description": description, "visibility": isPrivate ? "private" : "public",
                "overlayText": overlayText, "sticker": sticker, "filter": filter,
                "textPosition": textPosition, "soundId": sound?.id ?? "", "soundTitle": sound?.title ?? ""
            ], progress: { progress in
                Task { @MainActor in if uploadProgress != nil { uploadProgress = progress } }
            })
            try? FileManager.default.removeItem(at: movie.url)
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
            if let editedPreview { try? FileManager.default.removeItem(at: editedPreview) }
            editedPreview = nil
            status = "Video uploaded."
        } catch { status = Task.isCancelled ? "Upload cancelled. Your edits are still here." : error.localizedDescription }
    }
}

extension API {
    func upload(_ movie: URL, fields: [String: String], progress: (@Sendable (Double) -> Void)? = nil) async throws -> Video {
        let size = try movie.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= 100 * 1024 * 1024 else {
            throw APIError(message: "Choose a video under 100 MB.")
        }
        let mp4 = movie.pathExtension == "mp4"
        return try await uploadFile("videos/upload", field: "video", filename: mp4 ? "fittok.mp4" : "fittok.mov",
                                    mime: mp4 ? "video/mp4" : "video/quicktime",
                                    file: Data(contentsOf: movie, options: .mappedIfSafe), fields: fields, progress: progress)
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
    let openProfile: () -> Void
    let openRun: () -> Void
    let openGym: () -> Void
    let openTraining: () -> Void

    var body: some View {
        List {
            Section {
                Button(action: openProfile) {
                    HStack(spacing: 13) {
                        Image(systemName: "person.crop.circle")
                            .font(.title2)
                            .frame(width: 44, height: 44)
                            .background(FitPalette.lime, in: Circle())
                            .foregroundStyle(FitPalette.ink)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(api.token == nil ? "Sign in to FitTok" : "Your profile")
                                .font(.headline).foregroundStyle(.white)
                            Text("Account and preferences").font(.subheadline).foregroundStyle(FitPalette.softText)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(FitPalette.softText)
                    }
                    .padding(15)
                    .background(FitPalette.hero, in: .rect(cornerRadius: 20))
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            Section("Training") {
                Button(action: openTraining) { Label("Training progress", systemImage: "chart.bar.xaxis") }
                Button(action: openRun) { Label("Track a run", systemImage: "figure.run") }
                Button(action: openGym) { Label("eGYM", systemImage: "figure.strengthtraining.traditional") }
                if api.token != nil {
                    entry("Workout history", icon: "chart.bar") { WorkoutScreen(api: api) }
                }
            }
            Section("Community") {
                entry("Recipes", icon: "fork.knife") { RecipesScreen(api: api) }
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
