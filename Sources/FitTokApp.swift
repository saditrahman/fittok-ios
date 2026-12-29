import AVKit
import Security
import SwiftUI

@main
struct FitTokApp: App {
    @UIApplicationDelegateAdaptor(ApplePush.self) private var pushDelegate
    @StateObject private var session = Session()

    var body: some Scene {
        WindowGroup {
            content
                .tint(FitPalette.ink)
                .preferredColorScheme(.light)
        }
    }

    @ViewBuilder private var content: some View {
        #if DEBUG && targetEnvironment(simulator)
        if let demo = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--training-preview=") }) {
            let preview = TrainingPreview.make(String(demo.dropFirst("--training-preview=".count)))
            TrainingWorkoutScreen(api: API(token: nil), mode: preview.draft.mode, preview: preview)
                .environmentObject(LiveSessions()).environmentObject(TrainingLibrary())
        } else {
            FitTokRoot(session: session)
                .background(FitTokLockWindow(session: session).allowsHitTesting(false))
        }
        #else
        FitTokRoot(session: session)
            .background(FitTokLockWindow(session: session).allowsHitTesting(false))
        #endif
    }
}

@MainActor
final class Session: ObservableObject {
    @Published private(set) var token: String?
    @Published private(set) var restoring = false
    @Published private(set) var sessionID = UUID()
    @Published private(set) var signInNotice: String?
    @Published var faceIDEnabled = UserDefaults.standard.bool(forKey: "fitTokFaceIDEnabled") {
        didSet { UserDefaults.standard.set(faceIDEnabled, forKey: "fitTokFaceIDEnabled") }
    }

    private var credential: Credential?
    private var renewal: Task<String, Error>?
    private var restoringTask: Task<Void, Never>?
    private var storageTransition = false

    var api: API {
        guard token != nil else { return API(token: nil) }
        let id = sessionID
        return API(token: token, accountID: trainingAccountID, resolveToken: { [weak self] rejected in
            guard let self else { throw APIError(message: "Sign in again to continue.") }
            return try await self.currentToken(for: id, rejected: rejected)
        })
    }

    var trainingAccountID: String? {
        // This claim identifies the local account for presentation and storage. The server authenticates every request.
        guard let token, let claims = Self.claims(token),
              claims.userId.count == 24, claims.userId.utf8.allSatisfy({ (48...57).contains($0) ||
                  (65...70).contains($0) || (97...102).contains($0) }) else { return nil }
        return claims.userId.lowercased()
    }

    private struct AccountClaims: Decodable { let userId: String; let exp: TimeInterval? }
    private struct Credential: Codable, Sendable { let token: String; let refreshToken: String? }

    private static func claims(_ token: String) -> AccountClaims? {
        guard let payload = token.split(separator: ".").dropFirst().first else { return nil }
        var base64 = payload.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64) else { return nil }
        return try? JSONDecoder().decode(AccountClaims.self, from: data)
    }

    init() { restoreIfNeeded() }

    func restoreIfNeeded() {
        guard !restoring, token == nil, !storageTransition else { return }
        restoring = true
        restoringTask = Task { [weak self] in
            guard let self else { return }
            defer { restoring = false }
            guard let stored = await Self.keychainRead(), !Task.isCancelled else { return }
            credential = stored
            token = stored.token
        }
    }

    func signIn(email: String, password: String) async throws {
        let result: Authentication = try await API(token: nil).request("auth/login", method: "POST", body: [
            "email": email.trimmingCharacters(in: .whitespacesAndNewlines),
            "password": password,
            "persistentSession": "true"
        ])
        try await accept(result)
    }

    func accept(_ result: Authentication) async throws {
        guard result.emailVerificationRequired != true else {
            throw APIError(message: "Verify your email before signing in to FitTok.")
        }
        guard let token = result.token, !token.isEmpty else {
            throw APIError(message: "FitTok did not return a sign-in session. Try again.")
        }
        guard !storageTransition else { throw APIError(message: "Please wait for FitTok to finish signing out.") }
        storageTransition = true
        defer { storageTransition = false }
        restoringTask?.cancel()
        let next = Credential(token: token, refreshToken: result.refreshToken)
        try await Self.keychainWrite(next)
        renewal?.cancel()
        renewal = nil
        sessionID = UUID()
        signInNotice = nil
        credential = next
        self.token = token
    }

    func maintainSession() async {
        while !Task.isCancelled, credential?.refreshToken != nil,
              let token, let expiry = Self.claims(token)?.exp {
            let delay = max(30, expiry - Date().timeIntervalSince1970 - 90)
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            await refreshIfNeeded()
        }
    }

    func refreshIfNeeded() async {
        guard let token else { return }
        if credential?.refreshToken == nil,
           let expiry = Self.claims(token)?.exp, expiry <= Date().timeIntervalSince1970 {
            await clearExpiredSession()
            return
        }
        _ = try? await currentToken(for: sessionID, rejected: nil)
    }

    private func currentToken(for id: UUID, rejected: String?) async throws -> String {
        guard id == sessionID, let accessToken = token, !storageTransition else {
            throw APIError(message: "Sign in again to continue.")
        }
        if let rejected, rejected != accessToken { return accessToken }
        let expiresSoon = Self.claims(accessToken)?.exp.map { $0 <= Date().timeIntervalSince1970 + 90 } ?? false
        guard rejected != nil || expiresSoon else { return accessToken }
        guard let refreshToken = credential?.refreshToken else {
            if rejected != nil { await clearExpiredSession() }
            return accessToken
        }
        if let renewal { return try await renewal.value }
        let task = Task<String, Error> {
            defer { if sessionID == id { renewal = nil } }
            let response: Authentication
            do {
                response = try await API(token: nil).request("auth/refresh", method: "POST", body: ["refreshToken": refreshToken])
            } catch let error as APIError where error.status == 401 {
                if sessionID == id && !storageTransition { await clearExpiredSession() }
                throw error
            }
            try Task.checkCancellation()
            guard sessionID == id, !storageTransition, let refreshed = response.token else {
                throw APIError(message: "FitTok couldn’t renew this session.")
            }
            token = refreshed
            return refreshed
        }
        renewal = task
        return try await task.value
    }

    func signOut() async throws {
        guard !storageTransition else { return }
        storageTransition = true
        defer { storageTransition = false }
        restoringTask?.cancel()
        try await Self.keychainWrite(nil)
        let previous = credential
        let pushRegistration = ApplePush.shared.detachAccount()
        let signOutAPI = API(token: token)
        let account = trainingAccountID
        clearInMemory(notice: nil)
        faceIDEnabled = false
        if let account { await BackgroundVideoUploads.shared.cancelForSignOut(account: account) }
        if let pushRegistration {
            let _: ServerMessage? = try? await signOutAPI.request("auth/apple-push-device", method: "DELETE",
                body: ["token": pushRegistration])
        }
        if let refreshToken = previous?.refreshToken {
            let _: ServerMessage? = try? await API(token: nil).request("auth/logout", method: "POST",
                body: ["refreshToken": refreshToken])
        }
    }

    private func clearExpiredSession() async {
        guard !storageTransition else { return }
        storageTransition = true
        defer { storageTransition = false }
        let account = trainingAccountID
        clearInMemory(notice: "Your session expired. Sign in again to continue.")
        faceIDEnabled = false
        try? await Self.keychainWrite(nil)
        if let account { await BackgroundVideoUploads.shared.cancelForSignOut(account: account) }
    }

    private func clearInMemory(notice: String?) {
        renewal?.cancel()
        renewal = nil
        credential = nil
        sessionID = UUID()
        signInNotice = notice
        token = nil
    }

    nonisolated private static var keychainQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.fittok.mobile.ios",
         kSecAttrAccount as String: "session"]
    }

    nonisolated private static func keychainRead() async -> Credential? {
        await Task.detached(priority: .userInitiated) {
            var query = keychainQuery
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
                  let data = result as? Data else { return nil }
            if let saved = try? JSONDecoder().decode(Credential.self, from: data) { return saved }
            // Previous builds stored only the access token.
            return String(data: data, encoding: .utf8).map { Credential(token: $0, refreshToken: nil) }
        }.value
    }

    nonisolated private static func keychainWrite(_ credential: Credential?) async throws {
        try await Task.detached(priority: .userInitiated) {
            let query = keychainQuery
            guard let credential else {
                let status = SecItemDelete(query as CFDictionary)
                guard status == errSecSuccess || status == errSecItemNotFound else {
                    throw APIError(message: "FitTok couldn’t clear the saved session. Unlock your iPhone and try again.")
                }
                return
            }
            let data = try JSONEncoder().encode(credential)
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            var status = SecItemAdd(item as CFDictionary, nil)
            if status == errSecDuplicateItem {
                status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            }
            guard status == errSecSuccess else {
                throw APIError(message: "FitTok couldn’t save the session. Unlock your iPhone and try again.")
            }
        }.value
    }
}

struct SignInScreen: View {
    @ObservedObject var session: Session
    @State private var email = ""
    @State private var password = ""
    @State private var error: String?
    @State private var loading = false
    @State private var reveal = false
    @FocusState private var focus: Field?
    private enum Field { case email, password }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                signInHeader
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Email address").font(.subheadline.weight(.semibold))
                        TextField("you@example.com", text: $email)
                            .accessibilityLabel("Email address")
                            .accessibilityIdentifier("signin-email")
                            .textContentType(.username)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.next)
                            .focused($focus, equals: .email)
                            .onSubmit { focus = .password }
                            .fitField()
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Password").font(.subheadline.weight(.semibold))
                        HStack {
                            Group {
                                if reveal { TextField("Enter your password", text: $password) }
                                else { SecureField("Enter your password", text: $password) }
                            }
                            .accessibilityLabel("Password")
                            .accessibilityIdentifier("signin-password")
                            .textContentType(.password)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focus, equals: .password)
                            .submitLabel(.go)
                            .onSubmit(submit)
                            Button(reveal ? "Hide password" : "Show password", systemImage: reveal ? "eye.slash" : "eye") {
                                reveal.toggle()
                            }
                            .labelStyle(.iconOnly)
                            .foregroundStyle(FitPalette.muted)
                            .buttonStyle(.plain)
                        }
                        .fitField()
                    }
                    if let message = error ?? session.signInNotice {
                        Label(message, systemImage: "exclamationmark.circle")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(FitPalette.error)
                            .accessibilityIdentifier("signin-error")
                    }
                    Button(action: submit) {
                        HStack(spacing: 8) {
                            if loading { ProgressView().tint(FitPalette.ink) }
                            Text(loading ? "Signing in…" : "Sign in")
                            if !loading { Image(systemName: "arrow.right") }
                        }
                    }
                    .buttonStyle(FitButton(accent: true))
                    .accessibilityIdentifier("signin-submit")
                    .disabled(!canSubmit)
                }
                .padding(20)
                .background(.white, in: .rect(cornerRadius: 25))
                .overlay(RoundedRectangle(cornerRadius: 25).strokeBorder(FitPalette.line))
                ViewThatFits(in: .horizontal) {
                    HStack {
                        recoveryLinks
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        recoveryLinks
                    }
                }
                .font(.subheadline.weight(.semibold))
            }
            .frame(maxWidth: 500)
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(FitPalette.cream)
        .navigationTitle("FitTok account")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var signInHeader: some View {
        VStack(alignment: .leading, spacing: 11) {
            FitWordmark(inverted: true)
            Text("Welcome back")
                .font(.system(.largeTitle, design: .default, weight: .bold))
            Text("Sign in to track meals, log workouts, and connect with friends.")
                .font(.subheadline)
                .foregroundStyle(FitPalette.softText)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(25)
        .background(alignment: .trailing) {
            FitPalette.hero
            Image(systemName: "waveform.path")
                .font(.system(size: 144, weight: .thin))
                .rotationEffect(.degrees(-24))
                .offset(x: 43, y: 24)
                .foregroundStyle(FitPalette.lime.opacity(0.14))
                .accessibilityHidden(true)
        }
        .clipShape(.rect(cornerRadius: 27))
    }

    @ViewBuilder private var recoveryLinks: some View {
        NavigationLink("Forgot password?") { AccountFlow(session: session, registering: false) }
        Spacer(minLength: 12)
        NavigationLink("Create an account") { AccountFlow(session: session, registering: true) }
    }

    private var canSubmit: Bool {
        !loading && !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
    }

    private func submit() {
        guard canSubmit else { return }
        loading = true
        error = nil
        focus = nil
        Task {
            defer { loading = false }
            do { try await session.signIn(email: email, password: password) }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct FeedScreen: View {
    let api: API
    let openProfile: () -> Void
    let openRun: () -> Void
    let openGym: () -> Void
    let openTraining: () -> Void
    let openShortcut: (FitTokRoot.Destination) -> Void
    let revision: Int
    @State private var videos: [Video] = []
    @State private var recipes: [RecipeEntry] = []
    @State private var error: String?
    @State private var loading = true
    @State private var loadID = UUID()
    @State private var viewer: User?
    @State private var presentedRoute: LocalRoute?
    @StateObject private var localRunTracker = RunTracker()

    private enum LocalRoute: Identifiable {
        case search
        case training, run, gym, sleep, recipes, workouts, notifications
        case video(Video), recipe(RecipeEntry)

        var id: String {
            switch self {
            case .search: return "search"
            case .training: return "training"
            case .run: return "run"
            case .gym: return "gym"
            case .sleep: return "sleep"
            case .recipes: return "recipes"
            case .workouts: return "workouts"
            case .notifications: return "notifications"
            case .video(let video): return "video/\(video.id)"
            case .recipe(let recipe): return "recipe/\(recipe.id)"
            }
        }

        init?(rawValue destination: FitTokRoot.Destination) {
            switch destination {
            case .sleep: self = .sleep
            case .recipes: self = .recipes
            case .workouts: self = .workouts
            case .notifications: self = .notifications
            default: return nil
            }
        }
    }

    private enum FeedItem: Identifiable {
        case video(Video), recipe(RecipeEntry)

        var id: String {
            switch self {
            case .video(let video): return "video/\(video.id)"
            case .recipe(let recipe): return "recipe/\(recipe.id)"
            }
        }

        var timestamp: String {
            switch self {
            case .video(let video): return video.createdAt ?? ""
            case .recipe(let recipe): return recipe.createdAt ?? ""
            }
        }
    }

    private var posts: [FeedItem] {
        let playable = videos.filter { URL.fitTokMedia($0.videoUrl) != nil || $0.photos?.isEmpty == false }
        return (playable.map(FeedItem.video) + recipes.map(FeedItem.recipe)).sorted {
            $0.timestamp == $1.timestamp ? $0.id > $1.id : $0.timestamp > $1.timestamp
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                HStack {
                    FitWordmark()
                    Spacer()
                    Button(action: openProfile) {
                        HStack(spacing: 7) {
                            if api.token != nil {
                                AsyncImage(url: viewer?.avatar) { phase in
                                    if let image = phase.image { image.resizable().scaledToFill() }
                                    else { Image(systemName: "person.crop.circle").resizable().scaledToFit().padding(2) }
                                }
                                .frame(width: 25, height: 25).clipShape(Circle())
                            } else {
                                Image(systemName: "person")
                            }
                            Text(api.token == nil ? "Sign in" : "Profile")
                        }
                    }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 13).padding(.vertical, 9)
                        .background(.white, in: Capsule())
                        .overlay(Capsule().strokeBorder(FitPalette.line))
                        .accessibilityIdentifier("feed-profile")
                }
                trainingPanel
                shortcuts
                HStack {
                    Text("For you").font(.system(.title, weight: .bold))
                    Spacer()
                    Button { presentedRoute = .search } label: {
                        Label("Search", systemImage: "magnifyingglass").font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("feed-video-search")
                }
                .padding(.top, 6)
                if error != nil || posts.isEmpty {
                    LoadStatus(loading: loading, error: error, empty: "No posts yet", retry: load)
                        .frame(maxWidth: .infinity, minHeight: 115)
                }
                ForEach(posts) { post in
                    switch post {
                    case .video(let video):
                        Button { presentedRoute = .video(video) } label: {
                            VideoCard(video: video)
                        }
                        .buttonStyle(.plain)
                    case .recipe(let recipe):
                        Button { presentedRoute = .recipe(recipe) } label: {
                            RecipeFeedCard(recipe: recipe)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxWidth: 650)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
        }
        .background(FitPalette.cream)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: revision) { await load() }
        .task(id: api.token) { await loadViewer() }
        .refreshable { await load() }
        .fullScreenCover(item: $presentedRoute) { route in
            NavigationStack {
                routeScreen(route)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Close", systemImage: "xmark") {
                                presentedRoute = nil
                            }
                            .accessibilityIdentifier("home-route-close")
                        }
                    }
            }
        }
    }

    private var shortcuts: some View {
        let destinations: [FitTokRoot.Destination] = api.token == nil
            ? [.recipes] : [.sleep, .recipes, .workouts, .notifications]
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], spacing: 8) {
            ForEach(destinations) { destination in
                Button { presentedRoute = LocalRoute(rawValue: destination) } label: {
                    Label(destination.rawValue, systemImage: destination.icon)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(FitPalette.ink)
                        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                        .padding(10)
                        .background(.white, in: .rect(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(FitPalette.line))
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
                .accessibilityIdentifier("home-shortcut-\(destination.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"))")
            }
        }
    }

    private var trainingPanel: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .firstTextBaseline) {
                Text("Train today").font(.system(.title2, weight: .bold))
                Spacer(minLength: 5)
                Button { presentedRoute = .training } label: {
                    Label("Progress", systemImage: "chart.bar.xaxis")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(FitPalette.lime)
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 8) { trainingActions }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(alignment: .trailing) {
            FitPalette.hero
            Image(systemName: "figure.run")
                .font(.system(size: 119, weight: .light))
                .foregroundStyle(.white.opacity(0.085))
                .offset(x: 14, y: 14)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .clipShape(.rect(cornerRadius: 23))
    }

    @ViewBuilder private var trainingActions: some View {
        Button("Track a run", systemImage: "figure.run") { presentedRoute = .run }
            .font(.subheadline.weight(.bold))
            .padding(.vertical, 9).padding(.horizontal, 12)
            .foregroundStyle(FitPalette.ink)
            .background(FitPalette.lime, in: Capsule())
        Button("Open eGYM", systemImage: "figure.strengthtraining.traditional") { presentedRoute = .gym }
            .font(.subheadline.weight(.semibold))
            .padding(.vertical, 9).padding(.horizontal, 12)
            .foregroundStyle(.white)
            .background(.white.opacity(0.13), in: Capsule())
    }

    @ViewBuilder private func routeScreen(_ route: LocalRoute) -> some View {
        switch route {
        case .search:
            VideoSearchScreen(api: api)
        case .training:
            TrainingProgressScreen(api: api)
        case .run:
            RunScreen(api: api, tracker: localRunTracker)
        case .gym:
            GymScreen(api: api)
        case .sleep:
            if let account = api.accountID, !account.isEmpty {
                SleepTrackerScreen(account: account)
            } else {
                Text("Sign in to use Sleep tracker")
            }
        case .recipes:
            RecipesScreen(api: api, feedChanged: {})
        case .workouts:
            WorkoutScreen(api: api)
        case .notifications:
            NotificationsScreen(api: api)
        case .video(let video):
            PostDetail(api: api, video: video, url: URL.fitTokMedia(video.videoUrl))
        case .recipe(let recipe):
            RecipeDetails(api: api, recipe: recipe, refresh: { Task { await load() } })
        }
    }

    private func load() async {
        let id = UUID()
        loadID = id
        loading = true
        error = nil
        async let videoResult: [Video] = api.request("videos/feed")
        async let recipeResult: RecipePage = api.request("recipes/feed")
        var failed: [String] = []
        do {
            let result = try await videoResult
            guard !Task.isCancelled, loadID == id else { return }
            videos = result
        } catch { failed.append("videos") }
        do {
            let result = try await recipeResult
            guard !Task.isCancelled, loadID == id else { return }
            recipes = result.recipes
        } catch { failed.append("recipes") }
        guard !Task.isCancelled, loadID == id else { return }
        if !failed.isEmpty { error = "Couldn’t load \(failed.joined(separator: " or "))." }
        loading = false
    }

    private func loadViewer() async {
        guard api.token != nil else { viewer = nil; return }
        let result: Authentication? = try? await api.request("auth/me")
        guard !Task.isCancelled else { return }
        viewer = result?.user
    }
}

struct PlaybackScreen: View {
    @State private var player: AVPlayer

    init(url: URL) {
        _player = State(initialValue: AVPlayer(url: url))
    }

    var body: some View {
        VideoPlayer(player: player)
            .onAppear { player.play() }
            .onDisappear { player.pause() }
    }
}

struct CaloriesScreen: View {
    let api: API
    @State private var date = Date()
    @State private var log: CalorieLog?
    @State private var error: String?
    @State private var loading = true
    @State private var addFoodDay: CalorieLogDay?
    @State private var showGoal = false
    @State private var goal: Int? = 2000
    @State private var changing = false
    @State private var mutationError: String?
    @State private var export: String?
    @State private var edit: FoodEditTarget?
    @State private var loadID = UUID()
    private let meals = ["breakfast", "lunch", "dinner", "snacks"]

    private var day: String { CalorieLogDay(date).id }

    var body: some View {
        List {
            DatePicker("Day", selection: $date, displayedComponents: .date)
            if loading {
                ProgressView()
            } else if let error {
                Text(error).foregroundStyle(.red)
                Button("Retry") { Task { await load(day) } }
            } else if let log {
                let total = meals.flatMap { log.entries(for: $0) }.reduce(0.0) { $0 + $1.totalCalories }
                Section("Daily goal") {
                    calorieSummary(total: total, goal: max(1, log.calorieGoal ?? 2000))
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    Button("Edit goal") {
                        goal = log.calorieGoal ?? 2000
                        showGoal = true
                    }
                    .disabled(changing)
                    if let export {
                        ShareLink(item: export) { Label("Share calorie CSV", systemImage: "square.and.arrow.up") }
                    } else {
                        Button("Prepare calorie CSV") { Task { await prepareExport() } }
                            .disabled(changing)
                    }
                }
                if let mutationError { Text(mutationError).foregroundStyle(.red) }
                ForEach(meals, id: \.self) { meal in
                    Section(meal.capitalized) {
                        let entries = log.entries(for: meal)
                        if entries.isEmpty { Text("No foods logged").foregroundStyle(.secondary) }
                        ForEach(entries) { food in
                            Button {
                                edit = FoodEditTarget(meal: meal, day: day, food: food)
                            } label: {
                                HStack {
                                    if let image = food.imageUrl, image.scheme == "https" {
                                        AsyncImage(url: image) { $0.resizable().scaledToFill() } placeholder: {
                                            Image(systemName: "fork.knife").foregroundStyle(.secondary)
                                        }
                                        .frame(width: 40, height: 40).clipShape(.rect(cornerRadius: 7))
                                    }
                                    VStack(alignment: .leading) {
                                        Text(food.name ?? "Food")
                                        if let protein = food.protein {
                                            Text(((food.servings ?? 1) * protein).formatted(.number.precision(.fractionLength(0))) + " g protein")
                                                .foregroundStyle(.secondary).font(.caption)
                                        }
                                    }
                                    Spacer()
                                    Text(food.totalCalories.formatted(.number.precision(.fractionLength(0))) + " kcal")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .swipeActions {
                                Button("Delete", role: .destructive) {
                                    Task { await mutate("calories/\(day)/\(meal)/\(food.id)", method: "DELETE") }
                                }
                                .disabled(changing)
                            }
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(FitPalette.cream)
        .navigationTitle("Calories")
        .accessibilityIdentifier("calories-screen")
        .toolbar {
            Button("Add food", systemImage: "plus") { addFoodDay = CalorieLogDay(date) }
        }
        .sheet(item: $addFoodDay, onDismiss: { export = nil; Task { await load(day) } }) { selectedDay in
            AddFoodScreen(api: api, day: selectedDay, meals: meals)
        }
        .sheet(item: $edit) { item in
            EditFoodScreen(api: api, target: item) { updated in
                if day == item.day { applyMutation(updated) }
            }
        }
        .sheet(isPresented: $showGoal) {
            NavigationStack {
                Form {
                    Section {
                        LabeledContent("Daily target") {
                            TextField("Required", value: $goal, format: .number.grouping(.never))
                                .keyboardType(.numberPad).multilineTextAlignment(.trailing).monospacedDigit()
                            Text("kcal").foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text("Choose a daily target between 500 and 10,000 kcal.")
                    }
                    Button("Save goal") {
                        guard let goal else { return }
                        let path = "calories/\(day)/goal"
                        let payload = try? JSONEncoder().encode(["calorieGoal": goal])
                        showGoal = false
                        Task { await mutate(path, method: "PUT", payload: payload) }
                    }
                    .fitFormAction()
                    .disabled(!(500...10000).contains(goal ?? 0))
                }
                .fitForm()
                .navigationTitle("Daily goal")
                .toolbar { Button("Cancel") { showGoal = false } }
            }
            .presentationDetents([.medium])
        }
        .task(id: day) { mutationError = nil; export = nil; await load(day) }
        .refreshable { await load(day) }
    }

    private func calorieSummary(total: Double, goal: Int) -> some View {
        let remaining = Double(goal) - total
        let ratio = max(0, min(total / Double(goal), 1))
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(total.formatted(.number.precision(.fractionLength(0))))
                    .font(.system(.largeTitle, design: .rounded, weight: .bold)).monospacedDigit()
                Text("of \(goal.formatted()) kcal")
                    .font(.subheadline.weight(.medium)).foregroundStyle(FitPalette.softText)
                Text(abs(remaining).formatted(.number.precision(.fractionLength(0))) +
                     (remaining >= 0 ? " kcal remaining" : " kcal above goal"))
                    .font(.caption.weight(.semibold)).foregroundStyle(FitPalette.softText)
            }
            Spacer(minLength: 0)
            ZStack {
                Circle().strokeBorder(.white.opacity(0.17), lineWidth: 7)
                Circle().trim(from: 0, to: ratio)
                    .stroke(FitPalette.lime, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(4)
                Image(systemName: "fork.knife").font(.title3).foregroundStyle(FitPalette.lime)
            }
            .frame(width: 70, height: 70)
            .accessibilityHidden(true)
        }
        .padding(17)
        .foregroundStyle(.white)
        .background(FitPalette.hero, in: .rect(cornerRadius: 21))
        .accessibilityElement(children: .combine)
    }

    private func prepareExport() async {
        guard !changing else { return }
        let requestedDay = day
        changing = true
        mutationError = nil
        defer { changing = false }
        do {
            let csv = try await api.exportCalories(day: requestedDay)
            if requestedDay == day { export = csv }
        } catch {
            if requestedDay == day { mutationError = error.localizedDescription }
        }
    }

    private func mutate(_ path: String, method: String, payload: Data? = nil) async {
        guard !changing else { return }
        let requestedDay = day
        changing = true
        mutationError = nil
        defer { changing = false }
        do {
            let updated: CalorieLog = try await api.request(path, method: method, payload: payload)
            if requestedDay == day { applyMutation(updated) }
        } catch {
            if requestedDay == day { mutationError = error.localizedDescription }
        }
    }

    private func applyMutation(_ updated: CalorieLog) {
        loadID = UUID()
        loading = false
        error = nil
        log = updated
        export = nil
    }

    private func load(_ requestedDay: String) async {
        let id = UUID()
        loadID = id
        loading = true
        error = nil
        defer { if id == loadID { loading = false } }
        do {
            let result: CalorieLog = try await api.request("calories/\(requestedDay)")
            if id == loadID && requestedDay == day && !Task.isCancelled { log = result }
        } catch {
            if id == loadID && requestedDay == day && !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

struct AddFoodScreen: View {
    @Environment(\.dismiss) private var dismiss
    let api: API
    let day: CalorieLogDay
    let meals: [String]
    @State private var meal = "breakfast"
    @State private var name = ""
    @State private var calories: Double?
    @State private var protein: Double?
    @State private var carbs: Double?
    @State private var fat: Double?
    @State private var fiber: Double?
    @State private var sugar: Double?
    @State private var sodium: Double?
    @State private var servingSize: Double = 1
    @State private var servingUnit = "serving"
    @State private var servings: Double? = 1
    @State private var brand = ""
    @State private var foodSource = "custom"
    @State private var error: String?
    @State private var saving = false
    @State private var scanning = false
    @State private var barcode = ""
    @State private var imageURL = ""
    @State private var missingLabelCalories = false

    private var nutritionError: String? {
        if let servings, servings <= 0 || servings > 100 { return "Enter more than zero and up to 100 servings." }
        if let calories, !(0...10000).contains(calories) { return "Enter 0 to 10,000 kcal per serving." }
        if [protein, carbs, fat, fiber, sugar].compactMap({ $0 }).contains(where: { !(0...1000).contains($0) }) {
            return "Enter 0 to 1,000 g for each nutrient."
        }
        if let sodium, !(0...100000).contains(sodium) { return "Enter 0 to 100,000 mg of sodium." }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        FoodSearchScreen(api: api) { apply($0, source: "search") }
                    } label: {
                        Label("Search food database", systemImage: "magnifyingglass")
                    }
                    Button("Scan food barcode", systemImage: "barcode.viewfinder") { scanning = true }
                }
                Section("Food and portion") {
                    Picker("Meal", selection: $meal) {
                        ForEach(meals, id: \.self) { Text($0.capitalized).tag($0) }
                    }
                    FitInput(title: "Food name") { TextField("Enter food name", text: $name) }
                    if !brand.isEmpty { LabeledContent("Brand", value: brand) }
                    LabeledContent("One serving", value: "\(servingSize.formatted()) \(servingUnit)")
                    FoodValueField(title: "Servings eaten", value: $servings)
                }
                Section("Per serving") {
                    FoodValueField(title: "Calories", value: $calories, unit: "kcal")
                    FoodValueField(title: "Protein", value: $protein, unit: "g", optional: true)
                    DisclosureGroup("More nutrients") {
                        FoodValueField(title: "Carbs", value: $carbs, unit: "g", optional: true)
                        FoodValueField(title: "Fat", value: $fat, unit: "g", optional: true)
                        FoodValueField(title: "Fibre", value: $fiber, unit: "g", optional: true)
                        FoodValueField(title: "Sugar", value: $sugar, unit: "g", optional: true)
                        FoodValueField(title: "Sodium", value: $sodium, unit: "mg", optional: true)
                    }
                }
                if missingLabelCalories && calories == nil {
                    Label("This product has no calories on file. Enter the calories from its label.", systemImage: "info.circle")
                        .font(.subheadline).foregroundStyle(FitPalette.muted)
                }
                if let message = nutritionError ?? error {
                    Label(message, systemImage: "exclamationmark.circle")
                        .font(.subheadline).foregroundStyle(FitPalette.error)
                }
                FoodTotalRow(calories: calories, servings: servings)
                Button(saving ? "Please wait…" : "Save food") { Task { await save() } }
                    .fitFormAction()
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              calories == nil || servings == nil || nutritionError != nil)
            }
            .fitForm()
            .disabled(saving)
            .navigationTitle("Add food")
            .sheet(isPresented: $scanning) {
                FoodBarcodeScreen { code in Task { await lookup(code) } }
            }
            .interactiveDismissDisabled(saving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
            }
        }
    }

    private func lookup(_ code: String) async {
        guard !saving else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            apply(try await OpenFoodLookup.barcode(code), source: "barcode")
        } catch { self.error = error.localizedDescription }
    }

    private func apply(_ food: SearchFood, source: String) {
        foodSource = source
        name = food.name
        brand = food.brand ?? ""
        calories = food.calories
        protein = food.protein
        carbs = food.carbs
        fat = food.fat
        fiber = food.fiber
        sugar = food.sugar
        sodium = food.sodium
        servingSize = food.servingSize.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 1
        servingUnit = food.servingUnit ?? "serving"
        servings = 1
        barcode = food.barcode ?? ""
        imageURL = food.imageUrl ?? ""
        missingLabelCalories = food.calories == nil
        error = nil
    }

    private func save() async {
        guard !saving, nutritionError == nil, let calories, let servings,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            let food = SearchFood(name: name.trimmingCharacters(in: .whitespacesAndNewlines), brand: brand,
                imageUrl: imageURL, barcode: barcode, source: foodSource,
                calories: calories, protein: protein, carbs: carbs, fat: fat, fiber: fiber,
                sugar: sugar, sodium: sodium, servingSize: servingSize, servingUnit: servingUnit, servings: servings)
            _ = try await api.addFood(food, day: day, meal: meal)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct WorkoutScreen: View {
    @EnvironmentObject private var library: TrainingLibrary
    let api: API
    @State private var sessions: [Workout] = []
    @State private var error: String?
    @State private var loading = true
    @State private var selected: Workout?
    @State private var removing = false

    var body: some View {
        List(sessions) { workout in
            NavigationLink { TrainingActivityScreen(workout: workout) } label: {
                TrainingActivityRow(workout: workout)
            }
            .swipeActions {
                Button("Delete", role: .destructive) { selected = workout }.disabled(removing)
            }
        }
        .navigationTitle("Workout history")
        .toolbar { NavigationLink("Stats") { WorkoutStatsScreen(api: api) } }
        .confirmationDialog("Delete workout?", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }),
                            presenting: selected) { workout in
            Button("Delete workout", role: .destructive) { Task { await remove(workout) } }
        }
        .safeAreaInset(edge: .top) {
            if let error, !sessions.isEmpty { Text(error).font(.footnote).foregroundStyle(.red).padding(8) }
        }
        .overlay {
            if sessions.isEmpty {
                LoadStatus(loading: loading, error: error, empty: "No workouts yet", retry: load)
            }
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private func remove(_ workout: Workout) async {
        guard !removing, let account = library.scope else { return }
        removing = true; defer { removing = false }
        do {
            let _: ServerMessage = try await api.request("workouts/sessions/\(workout.id)", method: "DELETE")
            guard library.scope == account else { return }
            sessions.removeAll { $0.id == workout.id }
            try library.remove(workout)
        } catch { self.error = error.localizedDescription }
    }

    private func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            let result: WorkoutHistory = try await api.request("workouts/sessions")
            sessions = result.sessions
        } catch is CancellationError {}
        catch { self.error = error.localizedDescription }
    }
}

struct ProfileScreen: View {
    @ObservedObject var session: Session
    @State private var user: User?
    @State private var error: String?
    @State private var loading = true
    @State private var displayName = ""
    @State private var bio = ""
    @State private var isSaving = false

    var body: some View {
        Form {
            if loading { ProgressView() }
            if let user {
                profileHeader(user)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                Section("Public profile") {
                    FitInput(title: "Display name", count: displayName.count, limit: 50) {
                        TextField("Your name", text: $displayName).textContentType(.name)
                    }
                    FitInput(title: "Bio", count: bio.count, limit: 200) {
                        TextField("Share your fitness goals", text: $bio, axis: .vertical).lineLimit(2...5)
                    }
                }
                .disabled(isSaving)
                if displayName != (user.displayName ?? "") || bio != (user.bio ?? "") {
                    Button(isSaving ? "Saving…" : "Save profile") { Task { await save() } }
                        .fitFormAction()
                        .disabled(isSaving || displayName.count > 50 || bio.count > 200)
                }
            }
            Section("Account") {
                if let username = user?.username { LabeledContent("Username", value: username) }
                if let email = user?.email { LabeledContent("Email", value: email) }
                NavigationLink { AccountSettingsScreen(session: session, updated: apply) } label: {
                    Label("Account settings", systemImage: "person.badge.key")
                }
            }
            if let error {
                Text(error).foregroundStyle(.red)
                Button("Retry") { Task { await load() } }
            }
            Section("Preferences and privacy") {
                NavigationLink { ProfileMediaScreen(api: session.api, updated: apply) } label: { Label("Profile photos", systemImage: "photo") }
                NavigationLink { NutritionPreferencesScreen(api: session.api) } label: { Label("Food and meal preferences", systemImage: "fork.knife") }
                NavigationLink { PushSettingsScreen() } label: { Label("Push notifications", systemImage: "bell") }
                NavigationLink { BlockedPeopleScreen(api: session.api) } label: { Label("Blocked accounts", systemImage: "person.crop.circle.badge.minus") }
                if let id = user?._id {
                    NavigationLink { ConnectionsScreen(api: session.api, id: id) } label: { Label("Followers and following", systemImage: "person.2") }
                }
            }
            Button("Sign out", role: .destructive) {
                Task {
                    do {
                        try await session.signOut()
                    } catch { self.error = error.localizedDescription }
                }
            }
        }
        .fitForm()
        .navigationTitle("Profile")
        .task { await load() }
    }

    private func profileHeader(_ user: User) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            ZStack {
                Circle().fill(FitPalette.lime)
                Text((user.displayName ?? user.username ?? "F").prefix(1).uppercased())
                    .font(.title2.bold()).foregroundStyle(FitPalette.ink)
                if let avatar = user.avatar {
                    AsyncImage(url: avatar) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
                }
            }
            .frame(width: 58, height: 58)
            .clipShape(Circle())
            Text(user.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? user.username ?? "FitTok member")
                .font(.title2.bold())
            if let username = user.username {
                Text("@\(username)").font(.subheadline).foregroundStyle(FitPalette.softText)
                    .accessibilityIdentifier("signed-in-username")
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background {
            FitPalette.hero
            if let cover = user.coverPhoto {
                Color.clear.overlay {
                    AsyncImage(url: cover) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
                }
                .clipped()
                .overlay(FitPalette.ink.opacity(0.68))
            }
        }
        .clipShape(.rect(cornerRadius: 21))
    }

    private func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            let result: Authentication = try await session.api.request("auth/me")
            guard let profile = result.user else { throw APIError(message: "FitTok returned no profile.") }
            apply(profile)
        } catch is CancellationError {}
        catch { self.error = error.localizedDescription }
    }

    private func apply(_ profile: User) {
        user = profile
        displayName = profile.displayName ?? ""
        bio = profile.bio ?? ""
    }

    private func save() async {
        guard !isSaving else { return }
        isSaving = true
        error = nil
        defer { isSaving = false }
        do {
            let result: Authentication = try await session.api.request("users/me/update", method: "PUT",
                body: ["displayName": displayName, "bio": bio])
            guard let profile = result.user else { throw APIError(message: "FitTok returned no profile.") }
            apply(profile)
        } catch { self.error = error.localizedDescription }
    }
}

struct LoadStatus: View {
    let loading: Bool
    let error: String?
    let empty: String
    let retry: () async -> Void

    var body: some View {
        if loading {
            ProgressView("Loading…").foregroundStyle(FitPalette.muted)
        } else if let error {
            ContentUnavailableView {
                Label("Couldn’t load", systemImage: "wifi.exclamationmark")
            } description: {
                Text(error)
            } actions: {
                Button("Try again") { Task { await retry() } }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView(empty, systemImage: "tray")
        }
    }
}
