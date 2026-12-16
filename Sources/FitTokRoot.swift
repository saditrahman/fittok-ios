import Combine
import SwiftUI

enum FitPalette {
    static let cream = Color(red: 0.96, green: 0.97, blue: 0.94)
    static let ink = Color(red: 0.08, green: 0.16, blue: 0.12)
    static let lime = Color(red: 0.81, green: 0.95, blue: 0.39)
    static let mint = Color(red: 0.87, green: 0.95, blue: 0.89)
    static let coral = Color(red: 1, green: 0.46, blue: 0.37)
    static let muted = Color(red: 0.32, green: 0.39, blue: 0.34)
    static let softText = Color(red: 0.81, green: 0.90, blue: 0.84)
    static let line = Color(red: 0.87, green: 0.90, blue: 0.86)
    static let error = Color(red: 0.64, green: 0.18, blue: 0.14)
    static let hero = LinearGradient(colors: [
        Color(red: 0.08, green: 0.18, blue: 0.13), Color(red: 0.13, green: 0.30, blue: 0.20)
    ], startPoint: .topLeading, endPoint: .bottomTrailing)
}

struct FitWordmark: View {
    var inverted = false

    var body: some View {
        HStack(spacing: 1) {
            Text("Fit").foregroundStyle(FitPalette.ink)
                .padding(.horizontal, 6).background(FitPalette.lime, in: .rect(cornerRadius: 6))
            Text("Tok").foregroundStyle(inverted ? .white : FitPalette.ink)
        }
        .font(.system(.title2, design: .rounded, weight: .black))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("FitTok")
    }
}

struct FitButton: ButtonStyle {
    var accent = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 12)
            .foregroundStyle(accent ? FitPalette.ink : .white)
            .background((accent ? FitPalette.lime : FitPalette.ink)
                .opacity(enabled ? (configuration.isPressed ? 0.74 : 1) : 0.44),
                in: .rect(cornerRadius: 15))
    }
}

extension View {
    func fitField() -> some View {
        self.padding(.horizontal, 13).padding(.vertical, 13)
            .background(FitPalette.cream, in: .rect(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(FitPalette.line))
    }
}

struct ActivityCard<Detail: View>: View {
    let symbol: String
    let title: String
    let value: String
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(FitPalette.softText)
                Text(value).font(.system(.largeTitle, design: .rounded, weight: .bold)).monospacedDigit()
                detail().font(.footnote).foregroundStyle(FitPalette.softText)
            }
            Spacer(minLength: 0)
            ZStack {
                Circle().strokeBorder(.white.opacity(0.16), lineWidth: 1)
                Circle().inset(by: 7).strokeBorder(FitPalette.lime.opacity(0.22), lineWidth: 1)
                Image(systemName: symbol).font(.system(size: 29, weight: .medium)).foregroundStyle(FitPalette.lime)
            }
            .frame(width: 72, height: 72)
            .accessibilityHidden(true)
        }
        .padding(18)
        .foregroundStyle(.white)
        .background(FitPalette.hero, in: .rect(cornerRadius: 22))
        .accessibilityElement(children: .combine)
    }
}

struct FitTokRoot: View {
    @ObservedObject var session: Session
    @State private var selected = Destination.feed
    @State private var paths: [Destination: NavigationPath] = [:]
    @State private var protectedStackVersion = 0
    private let primaryTabs: [Destination] = [.feed, .calories, .create, .chat, .more]
    @StateObject private var live = LiveSessions()
    @ObservedObject private var push = ApplePush.shared
    @StateObject private var runTracker = RunTracker()
    @StateObject private var training = TrainingLibrary()

    enum Destination: String, CaseIterable, Identifiable {
        case feed = "Feed", calories = "Calories", chat = "Chat", profile = "Profile"
        case create = "Create", run = "Run", gym = "eGYM", more = "More", training = "Training"
        var id: Self { self }

        var icon: String {
            switch self {
            case .feed: return "house"
            case .calories: return "fork.knife"
            case .chat: return "bubble.left.and.bubble.right"
            case .profile: return "person.crop.circle"
            case .create: return "plus"
            case .run: return "figure.run"
            case .gym: return "flame"
            case .more: return "ellipsis"
            case .training: return "chart.bar.xaxis"
            }
        }
    }

    var body: some View {
        TabView(selection: $selected) {
            ForEach(primaryTabs) { tab in
                NavigationStack(path: path(for: tab)) {
                    screen(tab)
                        .navigationDestination(for: Conversation.self) { item in
                            if session.token != nil { ChatThread(api: session.api, conversation: item) }
                        }
                        .navigationDestination(for: Destination.self) { destination in
                            screen(destination)
                        }
                }
                .tag(tab)
                .tabItem { Label(tab.rawValue, systemImage: tab.icon) }
            }
        }
        .id(protectedStackVersion)
        .onChange(of: session.token) { previous, token in
            if previous != nil && previous != token {
                live.connect(token)
                runTracker.reset()
                paths = [:]
                protectedStackVersion += 1
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: API.expiredSession).receive(on: RunLoop.main)) { notification in
            guard let id = notification.object as? UUID else { return }
            session.expireIfCurrent(id)
        }
        .environmentObject(live)
        .environmentObject(training)
        .onChange(of: session.trainingAccountID, initial: true) { _, account in
            training.configure(scope: account)
        }
        .task(id: push.conversationID) {
            guard let id = push.conversationID, let token = session.token else { return }
            defer { if push.conversationID == id { push.consumeConversation() } }
            guard let conversations: [Conversation] = try? await session.api.request("messages/conversations"),
                  token == session.token, !Task.isCancelled,
                  let conversation = conversations.first(where: { $0.id == id }) else { return }
            var chatPath = NavigationPath()
            chatPath.append(conversation)
            paths[.chat] = chatPath
            selected = .chat
        }
        .task(id: session.token) {
            live.connect(session.token)
            await push.configure(session.api)
        }
        .fullScreenCover(item: Binding(get: { live.active ?? live.inbound }, set: { _ in })) { invite in
            if live.active?.id == invite.id {
                SharedTrainingScreen(api: session.api, live: live, invite: invite)
                    .environmentObject(training)
            } else {
                VStack(spacing: 18) {
                    Text(invite.kind.title + " invitation").font(.title2.bold())
                    if let name = invite.partnerName { Text("@\(name)") }
                    Text("Camera and microphone are used when you join.")
                    Button(live.connected ? "Accept" : "Connecting…") { live.accept(invite) }
                        .buttonStyle(FitButton()).disabled(!live.connected)
                    Button("Decline", role: .destructive) { live.decline(invite) }
                }
                .padding(24)
                .interactiveDismissDisabled()
            }
        }
    }

    private func path(for tab: Destination) -> Binding<NavigationPath> {
        Binding(get: { paths[tab] ?? NavigationPath() }, set: { paths[tab] = $0 })
    }

    private func open(_ destination: Destination, on tab: Destination) {
        paths[tab, default: NavigationPath()].append(destination)
    }

    @ViewBuilder private func screen(_ tab: Destination) -> some View {
        switch tab {
        case .feed:
            FeedScreen(api: session.api, openProfile: { open(.profile, on: .feed) },
                       openRun: { open(.run, on: .feed) }, openGym: { open(.gym, on: .feed) },
                       openTraining: { open(.training, on: .feed) })
        case .more:
            MoreScreen(api: session.api, openProfile: { open(.profile, on: .more) },
                       openRun: { open(.run, on: .more) }, openGym: { open(.gym, on: .more) },
                       openTraining: { open(.training, on: .more) })
        default:
            if session.restoring {
                ProgressView("Restoring session…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(FitPalette.cream)
            } else if session.token == nil {
                SignInScreen(session: session)
            } else {
                switch tab {
                case .calories: CaloriesScreen(api: session.api)
                case .chat: ChatScreen(api: session.api)
                case .profile: ProfileScreen(session: session)
                case .create: CreateScreen(api: session.api)
                case .run: RunScreen(api: session.api, tracker: runTracker)
                case .gym: GymScreen(api: session.api)
                case .training: TrainingProgressScreen(api: session.api)
                default: EmptyView()
                }
            }
        }
    }
}

struct VideoCard: View {
    let video: Video

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(1.78, contentMode: .fit)
                .overlay {
                    GeometryReader { geometry in
                        AsyncImage(url: URL.fitTokMedia(video.thumbnail)) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Image(systemName: "film")
                                .font(.system(size: 36, weight: .light))
                                .foregroundStyle(FitPalette.muted)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(FitPalette.mint)
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: video.photos?.isEmpty == false ? "photo.on.rectangle" : "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background(FitPalette.ink.opacity(0.83), in: Circle())
                        .padding(12)
                }
                .accessibilityHidden(true)
            HStack(alignment: .top, spacing: 11) {
                let name = video.author?.username ?? ""
                Text(name.first.map { String($0).uppercased() } ?? "F")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(FitPalette.ink)
                    .frame(width: 35, height: 35)
                    .background(FitPalette.mint, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(video.title ?? "FitTok post").font(.headline)
                    if !name.isEmpty { Text("@\(name)").font(.caption.weight(.medium)).foregroundStyle(FitPalette.muted) }
                    if let description = video.description, !description.isEmpty {
                        Text(description).font(.subheadline).foregroundStyle(FitPalette.muted).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(15)
        }
        .foregroundStyle(FitPalette.ink)
        .background(.white)
        .clipShape(.rect(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(FitPalette.line))
    }
}

struct AccountFlow: View {
    @ObservedObject var session: Session
    let registering: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var username = ""
    @State private var password = ""
    @State private var code = ""
    @State private var pendingID: String?
    @State private var codeSent = false
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        Form {
            if registering && !codeSent {
                TextField("Username", text: $username).textInputAutocapitalization(.never)
            }
            TextField("Email", text: $email).keyboardType(.emailAddress)
                .textInputAutocapitalization(.never).disabled(codeSent)
            if codeSent { TextField("Email code", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode) }
            if registering != codeSent { SecureField("Password", text: $password).textContentType(.newPassword) }
            Button(codeSent ? (registering ? "Verify email" : "Reset password") :
                    (registering ? "Create account" : "Send reset code")) {
                Task { await submit() }
            }
            .disabled(busy || email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                      (registering && !codeSent && username.isEmpty) ||
                      (registering != codeSent && password.count < 6) || (codeSent && code.isEmpty))
            if let message { Text(message).font(.subheadline) }
        }
        .navigationTitle(registering ? "Create account" : "Reset password")
    }

    private func submit() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if registering {
                if let pendingID {
                    let result: Authentication = try await session.api.request("auth/verify-email", method: "POST",
                        body: ["pendingId": pendingID, "code": code])
                    try await session.accept(result)
                    dismiss()
                } else {
                    let result: Authentication = try await session.api.request("auth/register", method: "POST",
                        body: ["email": address, "username": username, "password": password])
                    if let pending = result.pendingId {
                        pendingID = pending
                        codeSent = true
                        password = ""
                        message = "Check your email for the verification code."
                    } else {
                        try await session.accept(result)
                        dismiss()
                    }
                }
            } else if codeSent {
                let _: ServerMessage = try await session.api.request("auth/reset-password", method: "POST",
                    body: ["email": address, "code": code, "newPassword": password])
                dismiss()
            } else {
                let _: ServerMessage = try await session.api.request("auth/forgot-password", method: "POST",
                    body: ["email": address])
                codeSent = true
                message = "Check your email for a reset code."
            }
        } catch { message = error.localizedDescription }
    }
}

struct ServerMessage: Decodable { let message: String? }
