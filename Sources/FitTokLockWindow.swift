import Combine
import LocalAuthentication
import SwiftUI
import UIKit

enum FaceIDUnlock {
    static var isAvailable: Bool {
        let context = LAContext()
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
            && context.biometryType == .faceID
    }

    static func enable() async throws {
        guard isAvailable else {
            throw APIError(message: "Set up Face ID in iPhone Settings first.")
        }
        let verified = try await LAContext().evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
            localizedReason: "Enable Face ID protection for FitTok.")
        guard verified else { throw APIError(message: "Face ID couldn’t verify your identity.") }
    }
}

/// A separate window covers navigation, sheets and full-screen workouts without tearing them down.
struct FitTokLockWindow: UIViewRepresentable {
    // A foreground scene can still be obscured by a pending or cancelled Face ID challenge.
    static let obscured = CurrentValueSubject<Bool, Never>(UserDefaults.standard.bool(forKey: "fitTokFaceIDEnabled"))
    @Environment(\.scenePhase) private var phase
    @ObservedObject var session: Session

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        // This view only observes the hosting window so the Face ID shield can
        // attach to the scene. It must never participate in touch handling.
        anchor.isUserInteractionEnabled = false
        anchor.coordinator = context.coordinator
        return anchor
    }

    func updateUIView(_ anchor: Anchor, context: Context) {
        context.coordinator.update(scene: anchor.window?.windowScene, phase: phase,
                                   enabled: session.faceIDEnabled, signedIn: session.token != nil)
    }

    final class Anchor: UIView {
        weak var coordinator: Coordinator?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            coordinator?.attach(to: window?.windowScene)
        }
    }

    @MainActor
    final class Coordinator {
        private var shield: UIWindow?
        private var phase = ScenePhase.active
        private var enabled = false
        private var signedIn = false
        private var locked = UserDefaults.standard.bool(forKey: "fitTokFaceIDEnabled")
        private var autoPromptPending = true
        private var context: LAContext?
        private var message: String?

        func attach(to scene: UIWindowScene?) {
            guard let scene, shield?.windowScene !== scene else { return }
            shield?.isHidden = true
            let window = UIWindow(windowScene: scene)
            window.windowLevel = .alert + 1
            window.backgroundColor = UIColor(FitPalette.ink)
            shield = window
            render()
            scheduleAutomaticUnlock()
        }

        func update(scene: UIWindowScene?, phase: ScenePhase, enabled: Bool, signedIn: Bool) {
            self.enabled = enabled
            self.signedIn = signedIn
            if !enabled {
                locked = false
                context?.invalidate()
                context = nil
                message = nil
            }
            if phase == .background && self.phase != .background && enabled {
                locked = true
                autoPromptPending = true
                context?.invalidate()
                context = nil
                message = nil
            }
            self.phase = phase
            attach(to: scene)
            render()
            scheduleAutomaticUnlock()
        }

        private func render() {
            guard let shield else { return }
            let covered = phase != .active || (enabled && signedIn && locked)
            if FitTokLockWindow.obscured.value != covered { FitTokLockWindow.obscured.send(covered) }
            guard covered else {
                shield.isHidden = true
                shield.rootViewController = nil
                return
            }
            let interactive = phase == .active && enabled && signedIn && locked
            let view = UIHostingController(rootView: FitTokUnlockScreen(
                interactive: interactive, busy: context != nil, message: message,
                unlock: { [weak self] in self?.unlock() }))
            view.view.accessibilityViewIsModal = true
            shield.rootViewController = view
            shield.isHidden = false
        }

        private var canUnlock: Bool {
            shield?.isHidden == false && phase == .active && enabled && signedIn && locked && context == nil
        }

        private func scheduleAutomaticUnlock() {
            guard autoPromptPending, canUnlock else { return }
            // Present after SwiftUI makes the shield visible. Face ID itself can make the scene inactive.
            Task { [weak self] in
                guard let self, self.autoPromptPending, self.canUnlock else { return }
                self.unlock()
            }
        }

        private func unlock() {
            guard canUnlock else { return }
            autoPromptPending = false
            let attempt = LAContext()
            var error: NSError?
            guard attempt.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
                message = "Set up an iPhone passcode in Settings, then try again."
                render()
                return
            }
            context = attempt
            message = nil
            render()
            Task {
                do {
                    let verified = try await attempt.evaluatePolicy(.deviceOwnerAuthentication,
                        localizedReason: "Unlock your FitTok account.")
                    guard context === attempt else { return }
                    if verified { locked = false }
                } catch {
                    guard context === attempt else { return }
                    message = "FitTok remains locked. Try Face ID or use your iPhone passcode."
                }
                context = nil
                render()
            }
        }
    }
}

private struct FitTokUnlockScreen: View {
    let interactive: Bool
    let busy: Bool
    let message: String?
    let unlock: () -> Void

    var body: some View {
        ZStack {
            FitPalette.ink.ignoresSafeArea()
            VStack(spacing: 22) {
                FitWordmark(inverted: true)
                if interactive {
                    Image(systemName: "faceid").font(.system(size: 48, weight: .light))
                        .foregroundStyle(FitPalette.lime)
                        .accessibilityHidden(true)
                    Text("FitTok is locked").font(.title2.bold())
                    Button("Unlock FitTok", systemImage: "lock.open", action: unlock)
                        .buttonStyle(FitButton(accent: true))
                        .disabled(busy)
                    if let message { Text(message).font(.footnote) }
                }
            }
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(28)
            .frame(maxWidth: 360)
        }
    }
}
