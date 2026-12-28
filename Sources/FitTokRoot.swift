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
    func fitForm() -> some View {
        self.scrollContentBackground(.hidden)
            .background(FitPalette.cream)
            .environment(\.defaultMinListRowHeight, 48)
            .scrollDismissesKeyboard(.interactively)
            .navigationBarTitleDisplayMode(.inline)
    }

    func fitFormAction() -> some View {
        self.buttonStyle(FitButton())
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    func fitField() -> some View {
        self.padding(.horizontal, 13).padding(.vertical, 13)
            .background(FitPalette.cream, in: .rect(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(FitPalette.line))
    }
}

struct FitInput<Content: View>: View {
    let title: String
    var count: Int? = nil
    var limit: Int? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                if let count, let limit {
                    Spacer()
                    Text("\(count)/\(limit)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(count > limit ? FitPalette.error : FitPalette.muted)
                        .accessibilityLabel("\(count) of \(limit) characters")
                }
            }
            content().accessibilityLabel(title)
        }
        .padding(.vertical, 3)
        .foregroundStyle(FitPalette.ink)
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
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var session: Session
    @State private var selected = Destination.feed
    @State private var paths: [Destination: NavigationPath] = [:]
    @State private var protectedStackVersion = 0
    @State private var feedRevision = 0
    private let primaryTabs: [Destination] = [.feed, .calories, .create, .chat, .more]
    @StateObject private var live = LiveSessions()
    @ObservedObject private var push = ApplePush.shared
    @StateObject private var runTracker = RunTracker()
    @StateObject private var training = TrainingLibrary()

    enum Destination: String, CaseIterable, Identifiable {
        case feed = "Feed", calories = "Calories", chat = "Chat", profile = "Profile"
        case create = "Create", run = "Run", gym = "eGYM", more = "More", training = "Training"
        case sleep = "Sleep tracker"
        case recipes = "Recipes", workouts = "Workout history", notifications = "Notifications"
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
            case .sleep: return "moon.stars"
            case .recipes: return "book.closed"
            case .workouts: return "list.bullet.rectangle"
            case .notifications: return "bell"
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
        .onChange(of: session.sessionID) { _, _ in
            live.connect(nil)
            runTracker.reset()
            paths = [:]
            protectedStackVersion += 1
        }
        .environmentObject(live)
        .task(id: scenePhase) {
            if scenePhase == .active {
                session.restoreIfNeeded()
                await session.refreshIfNeeded()
                await BackgroundVideoUploads.shared.reconcileInterruptedUploads()
            }
        }
        .onReceive(BackgroundVideoUploads.shared.$publicationVersion.dropFirst()) { _ in
            if BackgroundVideoUploads.shared.publishedAccount == session.trainingAccountID { feedRevision += 1 }
        }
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
            if let token = session.token {
                await session.refreshIfNeeded()
                guard !Task.isCancelled, session.token == token else { return }
            }
            live.connect(session.token, preserveWorkout: session.token != nil)
            await push.configure(session.api)
            await session.maintainSession()
        }
        .fullScreenCover(item: $live.workout) { mode in
            TrainingWorkoutScreen(api: session.api, mode: mode)
                .environmentObject(live)
                .environmentObject(training)
        }
        .alert("Train with a friend", isPresented: Binding(
            get: { live.inbound != nil && live.workout == nil },
            set: { _ in }
        ), presenting: live.inbound) { invite in
            Button("Decline", role: .cancel) { live.decline(invite) }
            Button("Join with \(live.preferredExercise.rawValue)") {
                live.accept(invite, mode: .exercise(live.preferredExercise))
            }
            Button("Join with outdoor run") { live.accept(invite, mode: .outdoorRun) }
        } message: { invite in
            Text("\(invite.partnerName ?? "A friend") invited you to train. \(invite.exercise ?? invite.kind.title). Camera and microphone may be shared after you join.")
        }
        .task(id: push.trainingInvitationID) {
            if push.trainingInvitationID != nil {
                live.refreshTraining()
                push.consumeTrainingInvitation()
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
                       openTraining: { open(.training, on: .feed) },
                       openShortcut: { open($0, on: .feed) }, revision: feedRevision)
                .id(session.token)
        case .recipes:
            RecipesScreen(api: session.api, feedChanged: { feedRevision += 1 })
        case .more:
            MoreScreen(api: session.api, openProfile: { open(.profile, on: .more) },
                       openRun: { open(.run, on: .more) }, openGym: { open(.gym, on: .more) },
                       openTraining: { open(.training, on: .more) }, openSleep: { open(.sleep, on: .more) },
                       recipesChanged: { feedRevision += 1 })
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
                case .create:
                    CreateScreen(api: session.api, account: session.trainingAccountID, recipePublished: {
                        feedRevision += 1
                        paths[.feed] = NavigationPath()
                        selected = .feed
                    })
                case .run: RunScreen(api: session.api, tracker: runTracker)
                case .gym: GymScreen(api: session.api)
                case .training: TrainingProgressScreen(api: session.api)
                case .workouts: WorkoutScreen(api: session.api)
                case .notifications: NotificationsScreen(api: session.api)
                case .sleep:
                    if let account = session.trainingAccountID {
                        SleepTrackerScreen(account: account).id(account)
                    }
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

    private var actionTitle: String {
        if codeSent { return registering ? "Verify email" : "Reset password" }
        return registering ? "Create account" : "Send reset code"
    }

    private var guidance: String {
        if codeSent { return "Enter the code sent to \(email)." }
        return registering ? "Choose a username and verify your email to join FitTok." :
            "Enter your account email to get a password reset code."
    }

    var body: some View {
        Form {
            HStack(spacing: 14) {
                Image(systemName: codeSent ? "envelope.open" : registering ? "person.badge.plus" : "key")
                    .font(.title2.weight(.semibold)).foregroundStyle(FitPalette.lime)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(codeSent ? "Check your inbox" : registering ? "Join FitTok" : "Recover your account")
                        .font(.headline).foregroundStyle(.white)
                    Text(guidance).font(.subheadline).foregroundStyle(FitPalette.softText)
                }
            }
            .padding(.vertical, 10)
            .listRowBackground(FitPalette.hero)
            Section {
                if registering && !codeSent {
                    FitInput(title: "Username") {
                        TextField("Choose a username", text: $username)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                }
                if codeSent {
                    FitInput(title: "Email code") {
                        TextField("Enter code", text: $code).keyboardType(.numberPad)
                            .textContentType(.oneTimeCode).monospacedDigit()
                    }
                } else {
                    FitInput(title: "Email address") {
                        TextField("you@example.com", text: $email).keyboardType(.emailAddress)
                            .textContentType(.emailAddress).textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
                if registering != codeSent {
                    FitInput(title: registering ? "Password" : "New password") {
                        SecureField("At least 6 characters", text: $password).textContentType(.newPassword)
                    }
                }
            } footer: {
                if registering != codeSent { Text("Use at least 6 characters.") }
            }
            .disabled(busy)
            if let message {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.subheadline).foregroundStyle(FitPalette.error)
            }
            Button(busy ? "Please wait…" : actionTitle) { Task { await submit() } }
            .fitFormAction()
            .disabled(busy || email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                      (registering && !codeSent && username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) ||
                      (registering != codeSent && password.count < 6) || (codeSent && code.isEmpty))
            if codeSent {
                Button("Use another email") {
                    codeSent = false
                    pendingID = nil
                    message = nil
                    password = ""
                    code = ""
                }
                .disabled(busy)
            }
        }
        .fitForm()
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
                        body: ["pendingId": pendingID, "code": code, "persistentSession": "true"])
                    try await session.accept(result)
                    dismiss()
                } else {
                    let result: Authentication = try await session.api.request("auth/register", method: "POST",
                        body: ["email": address, "username": username, "password": password, "persistentSession": "true"])
                    if let pending = result.pendingId {
                        pendingID = pending
                        codeSent = true
                        password = ""
                        message = nil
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
                message = nil
            }
        } catch { message = error.localizedDescription }
    }
}

struct ServerMessage: Decodable { let message: String? }
