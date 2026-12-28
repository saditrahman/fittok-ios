import SwiftUI

private extension Conversation {
    func peer(_ viewer: String?) -> User? {
        participants?.first { $0._id?.lowercased() != viewer }
    }
}

private extension API {
    func clearChat(_ id: String) async throws {
        let _: ServerMessage = try await request("messages/conversations/\(id)", method: "DELETE")
    }
}

struct ChatScreen: View {
    @EnvironmentObject private var live: LiveSessions
    @Environment(\.scenePhase) private var phase
    let api: API
    @State private var items = [Conversation]()
    @State private var removing: Conversation?
    @State private var error: String?
    @State private var loading = true
    @State private var revision = 0
    @State private var visible = false

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(FitPalette.error) }
            ForEach(items) { item in
                NavigationLink(value: item) { row(item) }
                    .swipeActions(allowsFullSwipe: false) {
                        Button("Remove", systemImage: "trash", role: .destructive) { removing = item }
                    }
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background(FitPalette.cream)
        .overlay {
            if items.isEmpty && error == nil {
                if loading { ProgressView() }
                else {
                    ContentUnavailableView {
                        Label("Your chats", systemImage: "bubble.left.and.bubble.right")
                    } description: {
                        Text("Find a training partner and say hello.")
                    } actions: {
                        NavigationLink("New conversation") { StartConversationScreen(api: api) }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .navigationTitle("Chat")
        .toolbar {
            NavigationLink { StartConversationScreen(api: api) } label: {
                Label("New conversation", systemImage: "square.and.pencil")
            }
        }
        .onAppear { visible = true; revision += 1 }
        .onDisappear { visible = false }
        .onChange(of: phase) { _, value in if value == .active { revision += 1 } }
        .onChange(of: live.connected) { _, value in if value { revision += 1 } }
        .onReceive(live.chatEvents) { event in
            guard visible else { return }
            switch event {
            case .new: revision += 1
            case .cleared(let id): items.removeAll { $0.id == id }; revision += 1
            case .updated: break
            }
        }
        .task(id: revision) {
            guard visible, phase == .active else { return }
            if !loading { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            await reload()
        }
        .refreshable { await reload() }
        .confirmationDialog("Remove this chat for you?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { item in
            Button("Remove chat", role: .destructive) {
                Task {
                    do {
                        try await api.clearChat(item.id)
                        items.removeAll { $0.id == item.id }
                        revision += 1
                    } catch { self.error = error.localizedDescription }
                }
            }
        } message: { _ in Text("Your history will be cleared on your devices. The other person keeps their copy.") }
    }

    private func row(_ item: Conversation) -> some View {
        let name = item.title(viewer: api.accountID)
        let last = item.lastMessage
        let typing = live.typingConversations.contains(item.id)
        let preview = last?.text.flatMap { $0.isEmpty ? nil : $0 }
            ?? (last?.type == "voice" ? "Voice message" : last?.type == "gif" ? "GIF" : "Say hello")
        return HStack(spacing: 12) {
            ChatAvatar(user: item.peer(api.accountID), name: name, size: 48)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(name).font(.headline).lineLimit(1)
                    Spacer()
                    if let date = last?.date {
                        Text(date, style: .relative).font(.caption).foregroundStyle(FitPalette.muted)
                    }
                }
                HStack {
                    Text(typing ? "Typing…" : preview).lineLimit(1).font(.subheadline)
                        .foregroundStyle(typing ? FitPalette.ink : FitPalette.muted)
                    Spacer()
                    if let unread = item.unread, unread > 0 {
                        Text(unread > 99 ? "99+" : String(unread)).font(.caption.bold())
                            .padding(.horizontal, 7).padding(.vertical, 3).background(FitPalette.lime, in: Capsule())
                    }
                }
            }
        }.padding(.vertical, 6)
    }

    private func reload() async {
        let start = revision
        do {
            let result: [Conversation] = try await api.request("messages/conversations")
            guard !Task.isCancelled, start == revision else { return }
            items = result
            error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        if !Task.isCancelled { loading = false }
    }
}

struct ChatThread: View {
    @EnvironmentObject private var live: LiveSessions
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    let api: API
    let conversation: Conversation
    @State private var messages: [ChatMessage] = []
    @State private var updatesDuringLoad: [ChatMessage] = []
    @State private var loading = false
    @State private var text = ""
    @State private var error: String?
    @State private var loadError: String?
    @State private var sending = false
    @State private var lastSendAttempt: (text: String, id: String)?
    @State private var atLatest = true
    @State private var sentMessageID: String?
    @FocusState private var composing: Bool
    @State private var showGIFs = false
    @State private var recordingBusy = false
    @State private var recordingTask: Task<Void, Never>?
    @StateObject private var recorder = VoiceRecorder()
    @State private var visible = false
    @State private var covered = FitTokLockWindow.obscured.value
    @State private var confirmingRemoval = false
    @State private var removed = false
    @State private var clearing = false
    @State private var reacting = Set<String>()
    @State private var lastTyping: Date?
    @State private var stopTask: Task<Void, Never>?
    @State private var theme = ChatTheme.fitTok
    @State private var previewTyping = false

    private var endpoint: String { "messages/conversations/\(conversation.id)/messages" }
    private var viewer: String? { api.accountID ?? live.account?.lowercased() }
    private var title: String { conversation.title(viewer: viewer) }
    private var themeKey: String { "chat.theme.\(viewer ?? "").\(conversation.id)" }
    private var paint: ChatPaint { theme.paint }
    private var typing: Bool { previewTyping || live.typingConversations.contains(conversation.id) }
    private var readable: Bool {
        visible && !covered && phase == .active && !showGIFs && !removed && live.workout == nil
    }

    var body: some View {
        transcript
            .safeAreaInset(edge: .bottom, spacing: 0) { composer }
            .background(theme.wallpaper)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .tabBar)
            .toolbarBackground(paint.top, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(theme.scheme, for: .navigationBar)
            .toolbar { header }
            .tint(paint.accent).environment(\.colorScheme, theme.scheme)
            .onAppear {
                visible = true
                theme = ChatTheme(rawValue: UserDefaults.standard.string(forKey: themeKey) ?? "") ?? .fitTok
            }
            .task(id: readable) {
                guard readable, api.token != nil else { return }
                while !Task.isCancelled {
                    await load()
                    try? await Task.sleep(for: .seconds(12))
                }
            }
            .refreshable { await load() }
            .onReceive(live.chatEvents, perform: receive)
            .onReceive(FitTokLockWindow.obscured.receive(on: DispatchQueue.main)) { covered = $0 }
            .onChange(of: text) { _, _ in signalTyping() }
            .onChange(of: readable) { _, active in
                if !active { stopTyping(); recordingTask?.cancel(); recorder.cancel() }
            }
            .onDisappear { visible = false; stopTyping(); recordingTask?.cancel(); recorder.cancel() }
            .sheet(isPresented: $showGIFs) {
                GIFPicker(api: api) { url in
                    showGIFs = false
                    Task { await sendMedia(url, type: "gif") }
                }
            }
            .confirmationDialog("Remove this chat for you?", isPresented: $confirmingRemoval, titleVisibility: .visible) {
                Button("Remove chat", role: .destructive) { Task { await remove() } }
            } message: { Text("Your history will be cleared on your devices. The other person keeps their copy.") }
    }

    @ToolbarContentBuilder private var header: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            HStack(spacing: 9) {
                ChatAvatar(user: conversation.peer(viewer), name: title, size: 34, color: paint.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.headline).foregroundStyle(paint.text).lineLimit(1)
                    Text(typing ? "Typing…" : theme.rawValue).font(.caption.weight(.medium)).foregroundStyle(paint.accent)
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("Chat theme", selection: Binding(get: { theme }, set: { value in
                    theme = value
                    if api.token != nil { UserDefaults.standard.set(value.rawValue, forKey: themeKey) }
                })) {
                    ForEach(ChatTheme.allCases) { option in Text(option.rawValue).tag(option) }
                }
                Button("Remove chat for me", systemImage: "trash", role: .destructive) { confirmingRemoval = true }
                    .disabled(sending || recordingBusy || clearing || recorder.recording)
            } label: { Label("Chat options", systemImage: "ellipsis") }
        }
    }

    private var transcript: some View {
        let lastOutgoing = messages.last { $0.sender?._id?.lowercased() == viewer }?.id
        return GeometryReader { geometry in
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(messages) { message in
                            ChatBubble(message: message, viewer: viewer, theme: theme, maxWidth: geometry.size.width * 0.75,
                                       showName: (conversation.participants?.count ?? 0) > 2, lastOutgoing: lastOutgoing == message.id) { emoji in
                                Task { await react(emoji, to: message) }
                            }
                        }
                        if typing {
                            Label("Typing…", systemImage: "ellipsis.bubble.fill")
                                .font(.subheadline.weight(.medium)).foregroundStyle(paint.accent)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 38)
                        }
                        Color.clear.frame(height: 1).id("latest").accessibilityHidden(true)
                            .onAppear { atLatest = true }.onDisappear { atLatest = false }
                    }.padding(.horizontal, 16).padding(.vertical, 12)
                }
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
                .overlay {
                    if messages.isEmpty && loading { ProgressView().accessibilityLabel("Loading messages") }
                    else if messages.isEmpty && loadError == nil {
                        ContentUnavailableView("No messages yet", systemImage: "bubble.left.and.bubble.right",
                                               description: Text("Send a message to start the conversation."))
                    }
                }
                .onChange(of: messages.last?.id) { previous, latest in
                    if latest != nil && (previous == nil || atLatest) { scroll.scrollTo("latest", anchor: .bottom) }
                }
                .onChange(of: sentMessageID) { _, _ in scroll.scrollTo("latest", anchor: .bottom) }
                .onChange(of: typing) { _, _ in if atLatest { scroll.scrollTo("latest", anchor: .bottom) } }
                .onChange(of: composing) { _, focused in
                    if focused && atLatest { scroll.scrollTo("latest", anchor: .bottom) }
                    if !focused { stopTyping() }
                }
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let detail = error ?? loadError {
                HStack {
                    Text(detail).font(.footnote).foregroundStyle(theme.scheme == .dark ? FitPalette.coral : FitPalette.error)
                    Spacer()
                    if error != nil { Button("Dismiss") { error = nil } }
                    else { Button("Retry") { Task { await load() } } }
                }
            }
            HStack(alignment: .bottom, spacing: 4) {
                Button("GIF") { showGIFs = true }.font(.caption.bold()).frame(width: 44, height: 44)
                    .disabled(sending || recordingBusy || recorder.recording)
                Button(recorder.recording ? "Stop and send" : "Record voice message",
                       systemImage: recorder.recording ? "stop.circle.fill" : "mic.fill") {
                    recordingTask = Task { await record() }
                }.labelStyle(.iconOnly).frame(width: 44, height: 44)
                    .foregroundStyle(recorder.recording ? FitPalette.coral : paint.accent)
                    .disabled(recordingBusy || sending)
                if recorder.recording {
                    Text("Recording…").font(.subheadline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    Button("Cancel") { recorder.cancel() }.frame(minHeight: 44)
                } else {
                    TextField("Message", text: $text, axis: .vertical)
                        .lineLimit(1...4).focused($composing).foregroundStyle(paint.text)
                        .padding(.horizontal, 15).padding(.vertical, 11)
                        .background(paint.text.opacity(0.075), in: .rect(cornerRadius: 22))
                    Button("Send", systemImage: "arrow.up") { Task { await send() } }
                        .labelStyle(.iconOnly).font(.headline.bold()).frame(width: 44, height: 44)
                        .foregroundStyle(canSend ? paint.surface : paint.accent)
                        .background(paint.accent.opacity(canSend ? 1 : 0.12), in: Circle()).disabled(!canSend)
                }
            }
            if draft.utf16.count > 1000 {
                Text("Messages can contain up to 1,000 characters.").font(.caption)
            }
        }
        .disabled(clearing || removed)
        .buttonStyle(.plain).foregroundStyle(paint.accent)
        .padding(.horizontal, 10).padding(.vertical, 9)
        .background(paint.surface).overlay(alignment: .top) { Divider() }
    }

    private var draft: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSend: Bool { !sending && !recordingBusy && (1...1000).contains(draft.utf16.count) }

    private func signalTyping() {
        guard readable, composing, !draft.isEmpty, live.connected else { stopTyping(); return }
        if lastTyping == nil || Date().timeIntervalSince(lastTyping ?? .distantPast) > 1.5 {
            lastTyping = Date()
            live.signalTyping(true, in: conversation.id)
        }
        stopTask?.cancel()
        stopTask = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            stopTyping()
        }
    }

    private func stopTyping() {
        stopTask?.cancel()
        stopTask = nil
        if lastTyping != nil { live.signalTyping(false, in: conversation.id) }
        lastTyping = nil
    }

    private func receive(_ event: LiveSessions.ChatEvent) {
        guard !removed else { return }
        switch event {
        case .new(let message) where message.conversation == conversation.id:
            merge(message)
            if readable && message.sender?._id?.lowercased() != viewer { live.acknowledge(message, seen: true) }
        case .updated(let message) where message.conversation == conversation.id:
            if messages.contains(where: { $0.id == message.id }) || loading { merge(message, allowNew: false) }
        case .cleared(let id) where id == conversation.id:
            removed = true
            messages.removeAll()
            if visible { dismiss() }
        default: break
        }
    }

    private func merge(_ message: ChatMessage, allowNew: Bool = true) {
        guard !removed else { return }
        if loading { updatesDuringLoad.append(message) }
        if let index = messages.firstIndex(where: { $0.id == message.id }) {
            messages[index] = message.mergingReceipts(from: messages[index])
        } else if allowNew { messages.append(message) }
    }

    private func load() async {
        guard readable, api.token != nil, !loading else { return }
        loading = true
        updatesDuringLoad = []
        defer { loading = false; updatesDuringLoad = [] }
        do {
            var received: [ChatMessage] = try await api.request(endpoint)
            guard !Task.isCancelled, !removed else { return }
            for update in updatesDuringLoad {
                if let index = received.firstIndex(where: { $0.id == update.id }) {
                    received[index] = update.mergingReceipts(from: received[index])
                } else if messages.contains(where: { $0.id == update.id }) { received.append(update) }
            }
            messages = received
            loadError = nil
        } catch { if !Task.isCancelled { loadError = error.localizedDescription } }
    }

    private func react(_ emoji: String, to message: ChatMessage) async {
        guard !removed, reacting.insert(message.id).inserted else { return }
        defer { reacting.remove(message.id) }
        do {
            let result: ChatMessage = try await api.request("\(endpoint)/\(message.id)/reaction",
                                                            method: "PUT", body: ["emoji": emoji])
            merge(result, allowNew: false)
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func remove() async {
        guard !clearing, !removed else { return }
        clearing = true
        defer { clearing = false }
        do {
            try await api.clearChat(conversation.id)
            if !removed { removed = true; dismiss() }
        } catch { self.error = error.localizedDescription }
    }

    private func record() async {
        guard !recordingBusy else { return }
        recordingBusy = true
        defer { recordingBusy = false }
        do {
            if let (url, duration) = recorder.finish() {
                defer { try? FileManager.default.removeItem(at: url) }
                guard (1...600).contains(duration) else { throw APIError(message: "Record a voice message up to 10 minutes long.") }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= API.maxUploadBytes else { throw APIError(message: "Voice messages must be 10 MB or less.") }
                let audio: VoiceUpload = try await api.uploadFile("messages/media/audio", field: "audio",
                    filename: "voice.m4a", mime: "audio/mp4", file: Data(contentsOf: url))
                try Task.checkCancellation()
                await sendMedia(audio.url, type: "voice", duration: duration)
            } else { try await recorder.start() }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func sendMedia(_ url: URL, type: String, duration: Int = 0) async {
        guard !sending, !removed else { return }
        sending = true
        defer { sending = false }
        do {
            let payload: [String: Any] = ["type": type, "mediaUrl": url.absoluteString,
                                          "duration": duration, "clientMessageId": UUID().uuidString]
            let message: ChatMessage = try await api.request(endpoint, method: "POST",
                payload: JSONSerialization.data(withJSONObject: payload))
            merge(message)
            sentMessageID = message.id
            error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func send() async {
        guard canSend else { return }
        let original = text
        let outgoing = draft
        stopTyping()
        sending = true
        defer { sending = false }
        do {
            let id = lastSendAttempt.flatMap { $0.text == outgoing ? $0.id : nil } ?? UUID().uuidString
            lastSendAttempt = (outgoing, id)
            let message: ChatMessage = try await api.request(endpoint, method: "POST",
                body: ["text": outgoing, "clientMessageId": id])
            lastSendAttempt = nil
            if !messages.contains(where: { $0.id == message.id }) { merge(message) }
            sentMessageID = message.id
            if text == original { text = "" }
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

private extension ChatMessage {
    func mergingReceipts(from previous: ChatMessage) -> ChatMessage {
        var result = self
        if previous.read == true { result.read = true }
        if previous.delivered == true { result.delivered = true }
        return result
    }
}
