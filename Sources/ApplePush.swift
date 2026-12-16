import SwiftUI
import UIKit
import UserNotifications

@MainActor
final class ApplePush: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate, ObservableObject {
    static let shared = ApplePush()
    @Published private(set) var message: String?
    @Published private(set) var conversationID: String?
    private var api: API?
    private var token: String?

    private var environment: String? {
        let value = Bundle.main.object(forInfoDictionaryKey: "FitTokAPNSEnvironment") as? String
        return value == "development" || value == "production" ? value : nil
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = Self.shared
        return true
    }

    func configure(_ api: API) async {
        self.api = api
        guard api.token != nil, environment != nil else { return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        if settings.authorizationStatus == .authorized { UIApplication.shared.registerForRemoteNotifications() }
    }

    func enable() async {
        guard environment != nil else {
            message = "Remote notifications require a build signed with Push Notifications."
            return
        }
        do {
            guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) else {
                message = "Allow notifications in iPhone Settings to receive FitTok updates."
                return
            }
            UIApplication.shared.registerForRemoteNotifications()
        } catch { message = error.localizedDescription }
    }

    func remove() async throws {
        guard let api, let token else { return }
        let _: ServerMessage = try await api.request("auth/apple-push-device", method: "DELETE", body: ["token": token])
        self.token = nil
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken data: Data) {
        let token = data.map { String(format: "%02x", $0) }.joined()
        Task { await Self.shared.register(token) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Self.shared.message = "Could not register this iPhone for notifications."
    }

    private func register(_ token: String) async {
        guard let api, api.token != nil, let environment else { return }
        do {
            let _: ServerMessage = try await api.request("auth/apple-push-device", method: "PUT",
                body: ["token": token, "environment": environment])
            self.token = token
            message = "Remote notifications are enabled on this iPhone."
        } catch { message = error.localizedDescription }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse) async {
        let data = response.notification.request.content.userInfo["fittok"] as? [String: Any]
        guard data?["type"] as? String == "message",
              let id = data?["conversationId"] as? String,
              id.range(of: "^[a-f0-9]{24}$", options: .regularExpression) != nil else { return }
        await MainActor.run { self.conversationID = id }
    }

    func consumeConversation() { conversationID = nil }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let data = notification.request.content.userInfo["fittok"] as? [String: Any]
        if data?["type"] as? String == "twilio_incoming_call" { return [] }
        return [.banner, .sound]
    }


}

struct PushSettingsScreen: View {
    @ObservedObject private var push = ApplePush.shared

    var body: some View {
        Form {
            Button("Enable FitTok notifications") { Task { await push.enable() } }
            if let message = push.message { Text(message).font(.footnote) }
        }
        .navigationTitle("Push notifications")
    }
}
