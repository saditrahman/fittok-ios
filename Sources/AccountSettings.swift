import PhotosUI
import SwiftUI
import UserNotifications

struct AccountSettingsScreen: View {
    @ObservedObject var session: Session
    let updated: (User) -> Void
    @State private var action = Action.username
    @State private var value = ""
    @State private var password = ""
    @State private var code = ""
    @State private var sent = false
    @State private var busy = false
    @State private var confirm = false
    @State private var message: String?
    @State private var faceIDMessage: String?
    @State private var settingFaceID = false

    private enum Action: String, CaseIterable {
        case username = "Username", email = "Email", password = "Password", delete = "Delete account"
    }

    var body: some View {
        Form {
            if session.faceIDEnabled || FaceIDUnlock.isAvailable {
                Section {
                    Toggle("Unlock with Face ID", systemImage: "faceid", isOn: Binding(
                        get: { session.faceIDEnabled },
                        set: { enabled in Task { await setFaceID(enabled) } }
                    ))
                    .disabled(settingFaceID)
                    if let faceIDMessage { Text(faceIDMessage).font(.footnote) }
                } header: {
                    Text("App lock")
                } footer: {
                    Text("Require Face ID or your iPhone passcode when you return to FitTok.")
                }
            }
            Section("Account details") {
                Picker("Update", selection: $action) {
                    ForEach(Action.allCases, id: \.self) { Text($0.rawValue) }
                }
                .onChange(of: action) { _, _ in
                    value = ""; password = ""; code = ""; sent = false; message = nil
                }
                if action != .email {
                    FitInput(title: "Current password") {
                        SecureField("Enter your password", text: $password).textContentType(.password)
                    }
                }
                updateFields
            }
            .disabled(busy)
            if let message { Text(message).font(.subheadline) }
            if action == .delete {
                Button("Delete account", systemImage: "trash", role: .destructive) { confirm = true }
                    .disabled(busy || password.isEmpty)
            } else {
                Button(busy ? "Please wait…" : label) { Task { await submit() } }
                    .fitFormAction()
                    .disabled(busy || (action != .email && password.isEmpty) ||
                              (action == .password ? value.count < 6 : value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) ||
                              (sent && code.isEmpty))
            }
        }
        .fitForm()
        .navigationTitle("Account settings")
        .confirmationDialog("Permanently delete your account?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Delete account", role: .destructive) { Task { await submit() } }
        }
    }

    @ViewBuilder private var updateFields: some View {
        switch action {
        case .username:
            FitInput(title: "New username") {
                TextField("Choose a username", text: $value)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
        case .email:
            FitInput(title: "New email address") {
                TextField("you@example.com", text: $value)
                    .textContentType(.emailAddress).keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(sent)
            }
            if sent {
                FitInput(title: "Verification code") {
                    TextField("Enter code", text: $code).textContentType(.oneTimeCode).keyboardType(.numberPad)
                }
                Button("Change email address") { sent = false; code = ""; message = nil }
            }
        case .password:
            FitInput(title: "New password") {
                SecureField("At least 6 characters", text: $value).textContentType(.newPassword)
            }
        case .delete:
            Label("Deleting your FitTok account is permanent.", systemImage: "exclamationmark.triangle")
                .font(.subheadline).foregroundStyle(FitPalette.error)
        }
    }

    private func setFaceID(_ enabled: Bool) async {
        guard !settingFaceID else { return }
        faceIDMessage = nil
        guard enabled else {
            session.faceIDEnabled = false
            return
        }
        settingFaceID = true
        defer { settingFaceID = false }
        let id = session.sessionID
        do {
            try await FaceIDUnlock.enable()
            if session.sessionID == id && session.token != nil { session.faceIDEnabled = true }
        } catch let error as APIError {
            faceIDMessage = error.message
        } catch {
            faceIDMessage = "Face ID setup did not finish. Try again."
        }
    }

    private var label: String {
        switch action {
        case .email: return sent ? "Verify email" : "Send verification code"
        case .delete: return "Delete account"
        default: return "Save"
        }
    }

    private func submit() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let api = session.api
        do {
            let response: AccountUpdate
            switch action {
            case .username:
                response = try await api.request("users/me/change-username", method: "POST",
                    body: ["username": value, "currentPassword": password])
            case .email:
                if sent {
                    response = try await api.request("users/me/confirm-email-change", method: "POST", body: ["code": code])
                    code = ""; sent = false
                } else {
                    response = try await api.request("users/me/request-email-change", method: "POST", body: ["newEmail": value])
                    sent = true
                }
            case .password:
                response = try await api.request("auth/change-password", method: "POST",
                    body: ["currentPassword": password, "newPassword": value])
                value = ""
            case .delete:
                response = try await api.request("auth/delete-account", method: "DELETE", body: ["password": password])
                try await session.signOut()
            }
            if let user = response.user { updated(user) }
            message = response.message
            password = ""
        } catch { message = error.localizedDescription }
    }
}

struct AccountUpdate: Decodable {
    let message: String?
    let user: User?
}

struct NutritionPreferences: Codable {
    struct Meals: Codable { var breakfast = false; var lunch = false; var dinner = false }
    var completed = false
    var diet = "none"
    var goal = "maintain"
    var cuisines: Set<String> = []
    var caloriePreference = 2000
    var organic = false
    var processed = true
    var mealRoutine = Meals()

    init() {}

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        completed = try data.decodeIfPresent(Bool.self, forKey: .completed) ?? completed
        diet = try data.decodeIfPresent(String.self, forKey: .diet) ?? diet
        goal = try data.decodeIfPresent(String.self, forKey: .goal) ?? goal
        cuisines = try data.decodeIfPresent(Set<String>.self, forKey: .cuisines) ?? cuisines
        caloriePreference = try data.decodeIfPresent(Int.self, forKey: .caloriePreference) ?? caloriePreference
        organic = try data.decodeIfPresent(Bool.self, forKey: .organic) ?? organic
        processed = try data.decodeIfPresent(Bool.self, forKey: .processed) ?? processed
        mealRoutine = try data.decodeIfPresent(Meals.self, forKey: .mealRoutine) ?? mealRoutine
    }
}

struct NutritionPreferencesScreen: View {
    let api: API
    @State private var values = NutritionPreferences()
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        Form {
            Section {
                Picker("Diet", selection: $values.diet) {
                    ForEach(["none", "halal", "kosher", "vegan", "vegetarian"], id: \.self) { Text($0.capitalized) }
                }
                Picker("Goal", selection: $values.goal) {
                    ForEach(["loss", "maintain", "gain"], id: \.self) { Text($0.capitalized) }
                }
                LabeledContent("Daily calories") {
                    TextField("Goal", value: $values.caloriePreference, format: .number.grouping(.never))
                        .keyboardType(.numberPad).multilineTextAlignment(.trailing).monospacedDigit()
                    Text("kcal").foregroundStyle(.secondary)
                }
            } header: {
                Text("Nutrition goals")
            } footer: {
                if !(800...10000).contains(values.caloriePreference) {
                    Text("Enter a goal between 800 and 10,000 kcal.").foregroundStyle(FitPalette.error)
                }
            }
            Section("Food choices") {
                Toggle("Prefer organic foods", isOn: $values.organic)
                Toggle("Include processed foods", isOn: $values.processed)
            }
            Section("Cuisines") {
                ForEach(["south_asian", "mediterranean", "east_asian", "middle_eastern", "italian", "mexican", "american"], id: \.self) { item in
                    Toggle(item.replacingOccurrences(of: "_", with: " ").capitalized,
                           isOn: Binding(get: { values.cuisines.contains(item) }, set: { enabled in
                               if enabled { values.cuisines.insert(item) } else { values.cuisines.remove(item) }
                           }))
                }
            }
            Section("Meal reminders") {
                Toggle("Breakfast", isOn: $values.mealRoutine.breakfast)
                Toggle("Lunch", isOn: $values.mealRoutine.lunch)
                Toggle("Dinner", isOn: $values.mealRoutine.dinner)
            }
            Button(busy ? "Please wait…" : "Save preferences") { Task { await save() } }
                .fitFormAction()
                .disabled(busy || !(800...10000).contains(values.caloriePreference))
            if let message { Text(message) }
        }
        .fitForm()
        .disabled(busy)
        .navigationTitle("Food preferences")
        .task {
            busy = true
            defer { busy = false }
            do { values = try await api.request("users/me/preferences") }
            catch { message = error.localizedDescription }
        }
    }

    private func save() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            values.completed = true
            let saved: NutritionPreferences = try await api.request("users/me/preferences", method: "PUT",
                payload: JSONEncoder().encode(values))
            values = saved
            let enabled = try await scheduleReminders(saved.mealRoutine)
            message = enabled ? "Preferences saved." : "Preferences saved. Allow notifications to receive reminders."
        } catch { message = error.localizedDescription }
    }

    private func scheduleReminders(_ meals: NutritionPreferences.Meals) async throws -> Bool {
        let center = UNUserNotificationCenter.current()
        let schedule = [("Breakfast", 8, meals.breakfast), ("Lunch", 13, meals.lunch), ("Dinner", 19, meals.dinner)]
        let identifiers = schedule.map { "fittok.meal.\($0.0)" }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        if !schedule.contains(where: { $0.2 }) { return true }
        guard try await center.requestAuthorization(options: [.alert, .sound]) else { return false }
        for (title, hour, on) in schedule where on {
            let content = UNMutableNotificationContent()
            content.title = "Log your \(title.lowercased())"
            content.body = "Add your meal to FitTok."
            content.sound = .default
            try await center.add(.init(identifier: "fittok.meal.\(title)", content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: hour), repeats: true)))
        }
        return true
    }
}

struct ProfileMediaScreen: View {
    let api: API
    let updated: (User) -> Void
    @State private var avatar: PhotosPickerItem?
    @State private var cover: PhotosPickerItem?
    @State private var status: String?

    var body: some View {
        Form {
            Section {
                PhotosPicker(selection: $avatar, matching: .images) {
                    Label("Choose profile photo", systemImage: "person.crop.circle")
                }
                PhotosPicker(selection: $cover, matching: .images) {
                    Label("Choose cover photo", systemImage: "photo")
                }
            } header: {
                Text("Public profile")
            } footer: {
                Text("Photos upload as soon as you choose them. Each photo can be up to 5 MB.")
            }
            if let status { Text(status).font(.subheadline) }
        }
        .fitForm()
        .navigationTitle("Profile photos")
        .task(id: avatar) { if let avatar { await upload(avatar, field: "avatar") } }
        .task(id: cover) { if let cover { await upload(cover, field: "cover") } }
    }

    private func upload(_ item: PhotosPickerItem, field: String) async {
        do {
            status = "Uploading…"
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data), let file = image.jpegData(compressionQuality: 0.8),
                  file.count <= 5 * 1024 * 1024 else { throw APIError(message: "Choose an image under 5 MB.") }
            let result: AccountUpdate = try await api.uploadFile("users/me/\(field)", field: field,
                filename: "\(field).jpg", mime: "image/jpeg", file: file)
            if let user = result.user { updated(user) }
            status = "Photo uploaded."
        } catch where !Task.isCancelled { status = error.localizedDescription }
        catch {}
    }
}
