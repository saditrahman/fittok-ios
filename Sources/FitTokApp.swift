import AVKit
import Security
import SwiftUI

@main
struct FitTokApp: App {
    @UIApplicationDelegateAdaptor(ApplePush.self) private var pushDelegate
    @StateObject private var session = Session()

    var body: some Scene {
        WindowGroup {
            FitTokRoot(session: session)
                .tint(FitPalette.ink)
                .preferredColorScheme(.light)
        }
    }
}

@MainActor
final class Session: ObservableObject {
    @Published private(set) var token: String?
    @Published private(set) var restoring = false
    private var restoringTask: Task<Void, Never>?
    private var sessionID = UUID()
    private var storageTransition = false
    @Published private(set) var signInNotice: String?

    var api: API { API(token: token, sessionID: token == nil ? nil : sessionID) }

    var trainingAccountID: String? {
        // The API still authenticates every request. This claim only namespaces on-device files.
        guard let token, let payload = token.split(separator: ".").dropFirst().first else { return nil }
        var base64 = payload.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64), let claims = try? JSONDecoder().decode(AccountClaims.self, from: data),
              claims.userId.count == 24, claims.userId.utf8.allSatisfy({ (48...57).contains($0) ||
                  (65...70).contains($0) || (97...102).contains($0) }) else { return nil }
        return claims.userId.lowercased()
    }

    private struct AccountClaims: Decodable { let userId: String }

    init() {
        #if !targetEnvironment(simulator)
        restoring = true
        restoringTask = Task { [weak self] in
            guard let self else { return }
            defer { restoring = false }
            guard let stored = await Self.keychainRead(), !Task.isCancelled else { return }
            do {
                let _: Authentication = try await API(token: stored).request("auth/me")
            } catch let error as APIError where error.status == 401 {
                if !Task.isCancelled { try? await Self.keychainWrite(nil) }
                return
            } catch {
                // A temporary service or network outage should leave the saved session intact.
            }
            if !Task.isCancelled { token = stored }
        }
        #endif
    }

    func signIn(email: String, password: String) async throws {
        let result: SessionReceipt = try await API(token: nil).request("auth/login", method: "POST", body: [
            "email": email.trimmingCharacters(in: .whitespacesAndNewlines),
            "password": password
        ])
        try await accept(token: result.token, verificationRequired: result.emailVerificationRequired)
    }

    func accept(_ result: Authentication) async throws {
        try await accept(token: result.token, verificationRequired: result.emailVerificationRequired)
    }

    private func accept(token: String?, verificationRequired: Bool?) async throws {
        guard verificationRequired != true else {
            throw APIError(message: "Verify your email before signing in to FitTok.")
        }
        guard let token, !token.isEmpty else {
            throw APIError(message: "FitTok did not return a sign-in session. Try again.")
        }
        guard !storageTransition else { throw APIError(message: "Please wait for FitTok to finish signing out.") }
        storageTransition = true
        defer { storageTransition = false }
        restoringTask?.cancel()
        #if !targetEnvironment(simulator)
        try await Self.keychainWrite(token)
        #endif
        sessionID = UUID()
        signInNotice = nil
        self.token = token
    }

    func signOut() async throws {
        guard !storageTransition else { return }
        storageTransition = true
        defer { storageTransition = false }
        restoringTask?.cancel()
        #if !targetEnvironment(simulator)
        try await Self.keychainWrite(nil)
        #endif
        sessionID = UUID()
        signInNotice = nil
        token = nil
    }

    func expireIfCurrent(_ id: UUID) {
        guard id == sessionID, token != nil, !storageTransition else { return }
        storageTransition = true
        sessionID = UUID()
        signInNotice = "Your session expired. Sign in again to continue."
        token = nil
        Task {
            #if !targetEnvironment(simulator)
            try? await Self.keychainWrite(nil)
            #endif
            storageTransition = false
        }
    }

    private struct SessionReceipt: Decodable {
        let token: String?
        let emailVerificationRequired: Bool?
    }

    #if !targetEnvironment(simulator)
    nonisolated private static var keychainQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.fittok.mobile.ios",
         kSecAttrAccount as String: "session"]
    }

    nonisolated private static func keychainRead() async -> String? {
        await Task.detached(priority: .userInitiated) {
            var query = keychainQuery
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
                  let data = result as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }.value
    }

    nonisolated private static func keychainWrite(_ token: String?) async throws {
        try await Task.detached(priority: .userInitiated) {
            let query = keychainQuery
            guard let token else {
                let status = SecItemDelete(query as CFDictionary)
                guard status == errSecSuccess || status == errSecItemNotFound else {
                    throw APIError(message: "FitTok couldn’t clear the saved session. Unlock your iPhone and try again.")
                }
                return
            }
            let data = Data(token.utf8)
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
    #endif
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
    @State private var videos: [Video] = []
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                HStack {
                    FitWordmark()
                    Spacer()
                    Button(api.token == nil ? "Sign in" : "Profile",
                           systemImage: api.token == nil ? "person" : "person.crop.circle", action: openProfile)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 13).padding(.vertical, 9)
                        .background(.white, in: Capsule())
                        .overlay(Capsule().strokeBorder(FitPalette.line))
                        .accessibilityIdentifier("feed-profile")
                }
                trainingPanel
                HStack {
                    Text("For you").font(.system(.title, weight: .bold))
                    Spacer()
                    NavigationLink {
                        VideoSearchScreen(api: api)
                    } label: {
                        Label("Search", systemImage: "magnifyingglass").font(.subheadline.weight(.semibold))
                    }
                }
                .padding(.top, 6)
                if error != nil || videos.isEmpty {
                    LoadStatus(loading: loading, error: error, empty: "No videos yet", retry: load)
                        .frame(maxWidth: .infinity, minHeight: 115)
                }
                ForEach(videos) { video in
                    let url = URL.fitTokMedia(video.videoUrl)
                    if url != nil || video.photos?.isEmpty == false {
                        NavigationLink {
                            PostDetail(api: api, video: video, url: url)
                        } label: {
                            VideoCard(video: video)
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
        .task(id: api.token) { await load() }
        .refreshable { await load() }
    }

    private var trainingPanel: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .firstTextBaseline) {
                Text("Train today").font(.system(.title2, weight: .bold))
                Spacer(minLength: 5)
                Button(action: openTraining) {
                    Label("Progress", systemImage: "chart.bar.xaxis")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(FitPalette.lime)
                }
                .buttonStyle(.plain)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { trainingActions }
                VStack(alignment: .leading, spacing: 8) { trainingActions }
            }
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
                .accessibilityHidden(true)
        }
        .clipShape(.rect(cornerRadius: 23))
    }

    @ViewBuilder private var trainingActions: some View {
        Button("Track a run", systemImage: "figure.run", action: openRun)
            .font(.subheadline.weight(.bold))
            .padding(.vertical, 9).padding(.horizontal, 12)
            .foregroundStyle(FitPalette.ink)
            .background(FitPalette.lime, in: Capsule())
        Button("Open eGYM", systemImage: "figure.strengthtraining.traditional", action: openGym)
            .font(.subheadline.weight(.semibold))
            .padding(.vertical, 9).padding(.horizontal, 12)
            .foregroundStyle(.white)
            .background(.white.opacity(0.13), in: Capsule())
    }

    private func load() async {
        loading = true
        error = nil
        do {
            let result: [Video] = try await api.request("videos/feed")
            guard !Task.isCancelled else { return }
            videos = result
        } catch where !Task.isCancelled { self.error = error.localizedDescription }
        catch {}
        if !Task.isCancelled { loading = false }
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
    @State private var showAddFood = false
    @State private var showGoal = false
    @State private var goal = 2000
    @State private var changing = false
    @State private var mutationError: String?
    @State private var export: String?
    @State private var edit: FoodEditTarget?
    @State private var loadID = UUID()
    private let meals = ["breakfast", "lunch", "dinner", "snacks"]

    private var day: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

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
            Button("Add food", systemImage: "plus") { showAddFood = true }
        }
        .sheet(isPresented: $showAddFood, onDismiss: { export = nil; Task { await load(day) } }) {
            AddFoodScreen(api: api, day: day, meals: meals)
        }
        .sheet(item: $edit) { item in
            EditFoodScreen(api: api, target: item) { updated in
                if day == item.day { applyMutation(updated) }
            }
        }
        .sheet(isPresented: $showGoal) {
            NavigationStack {
                Form {
                    TextField("Daily calorie goal", value: $goal, format: .number.grouping(.never))
                        .keyboardType(.numberPad)
                    Button("Save goal") {
                        let path = "calories/\(day)/goal"
                        let payload = try? JSONEncoder().encode(["calorieGoal": goal])
                        showGoal = false
                        Task { await mutate(path, method: "PUT", payload: payload) }
                    }
                    .disabled(!(500...10000).contains(goal))
                }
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
    let day: String
    let meals: [String]
    @State private var meal = "breakfast"
    @State private var name = ""
    @State private var calories: Double?
    @State private var protein: Double?
    @State private var error: String?
    @State private var saving = false
    @State private var scanning = false
    @State private var barcode = ""
    @State private var imageURL = ""

    var body: some View {
        NavigationStack {
            Form {
                Picker("Meal", selection: $meal) {
                    ForEach(meals, id: \.self) { Text($0.capitalized).tag($0) }
                }
                NavigationLink("Search food database") {
                    FoodSearchScreen(api: api, day: day, meal: meal, onSaved: { dismiss() })
                }
                Button("Scan food barcode", systemImage: "barcode.viewfinder") { scanning = true }
                TextField("Food name", text: $name)
                TextField("Calories (kcal)", value: $calories, format: .number)
                    .keyboardType(.decimalPad)
                TextField("Protein (g, optional)", value: $protein, format: .number)
                    .keyboardType(.decimalPad)
                if let error { Text(error).foregroundStyle(.red) }
                Button(saving ? "Saving…" : "Save food") { Task { await save() } }
                    .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        calories == nil || (calories ?? 0) < 0 || (protein ?? 0) < 0)
            }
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
            let item = try await BarcodeProduct.lookup(code)
            name = item.product_name ?? ""
            calories = item.nutriments?["energy-kcal_100g"]
            protein = item.nutriments?["proteins_100g"]
            imageURL = item.image_front_url ?? ""
            barcode = code
        } catch { self.error = error.localizedDescription }
    }

    private func save() async {
        guard !saving, let calories, calories.isFinite, calories >= 0 else { return }
        let grams = protein ?? 0
        guard grams.isFinite, grams >= 0 else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            let food = NewFood(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                               calories: calories, protein: grams, barcode: barcode, imageUrl: imageURL,
                               servingSize: barcode.isEmpty ? 1 : 100, servingUnit: barcode.isEmpty ? "serving" : "g")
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
                    TextField("Display name", text: $displayName)
                    TextField("Bio", text: $bio, axis: .vertical)
                    Button(isSaving ? "Saving…" : "Save profile") { Task { await save() } }
                        .disabled(isSaving || displayName.count > 50 || bio.count > 200 ||
                                  (displayName == (user.displayName ?? "") && bio == (user.bio ?? "")))
                }
                if let username = user.username { LabeledContent("Username", value: username) }
                if let email = user.email { LabeledContent("Email", value: email) }
            }
            if let error {
                Text(error).foregroundStyle(.red)
                Button("Retry") { Task { await load() } }
            }
            Section {
                NavigationLink("Profile photos") { ProfileMediaScreen(api: session.api, updated: apply) }
                NavigationLink("Food and meal preferences") { NutritionPreferencesScreen(api: session.api) }
                NavigationLink("Account settings") { AccountSettingsScreen(session: session, updated: apply) }
                NavigationLink("Push notifications") { PushSettingsScreen() }
                NavigationLink("Blocked accounts") { BlockedPeopleScreen(api: session.api) }
                if let id = user?._id {
                    NavigationLink("Followers and following") { ConnectionsScreen(api: session.api, id: id) }
                }
            }
            Button("Sign out", role: .destructive) {
                Task {
                    do {
                        try await ApplePush.shared.remove()
                        try await session.signOut()
                    } catch { self.error = error.localizedDescription }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(FitPalette.cream)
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
