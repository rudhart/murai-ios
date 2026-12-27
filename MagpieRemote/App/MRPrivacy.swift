import SwiftUI
import LocalAuthentication
import UIKit

protocol MRDeviceAuthenticating: AnyObject {
    func canAuthenticate() -> Bool
    func evaluate(reason: String, completion: @escaping @Sendable (Bool) -> Void)
    func invalidate()
}

private final class LocalAuthAuthenticator: MRDeviceAuthenticating {
    private let context = LAContext()

    func canAuthenticate() -> Bool {
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    func evaluate(reason: String, completion: @escaping @Sendable (Bool) -> Void) {
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
            completion(success)
        }
    }

    func invalidate() {
        context.invalidate()
    }
}

/// Per-window app lock. Device-owner authentication unlocks local UI only;
/// it does not replace Magpie Web authentication or revoke a server-side key.
@MainActor
final class MRAppPrivacy: ObservableObject {
    static let lockKey = "remote.deviceLock"
    @Published private(set) var enabled: Bool
    @Published private(set) var locked: Bool
    @Published private(set) var authenticating = false
    @Published private(set) var problem: String?
    private let defaults: UserDefaults
    private let makeAuthenticator: () -> any MRDeviceAuthenticating
    private var authenticator: (any MRDeviceAuthenticating)?
    private var generation = UUID()

    private enum AuthAction {
        case enable, disable, unlock
        var reason: String {
            switch self {
            case .enable: return String(localized: "Protect your Magpie console on this device.")
            case .disable: return String(localized: "Turn off device authentication for Magpie Remote.")
            case .unlock: return String(localized: "Unlock Magpie Remote.")
            }
        }
    }

    init(defaults: UserDefaults = .standard,
         makeAuthenticator: @escaping () -> any MRDeviceAuthenticating = { LocalAuthAuthenticator() }) {
        self.defaults = defaults
        self.makeAuthenticator = makeAuthenticator
        let enabled = defaults.bool(forKey: Self.lockKey)
        self.enabled = enabled
        self.locked = enabled
    }

    // Other windows may change the preference. Require a fresh unlock in this
    // window if it was enabled elsewhere; never auto-authenticate on a phase change.
    func adoptPreference(_ enabled: Bool) {
        guard enabled != self.enabled else { return }
        abandonAuthentication()
        self.enabled = enabled
        locked = enabled
        problem = nil
    }

    func background() {
        abandonAuthentication()
        if enabled { locked = true }
        problem = nil
    }

    func setEnabled(_ value: Bool) {
        guard !locked, !authenticating, value != enabled else {
            objectWillChange.send()
            return
        }
        authenticate(value ? .enable : .disable)
    }

    func unlock() {
        guard enabled, locked, !authenticating else { return }
        authenticate(.unlock)
    }

    private func abandonAuthentication() {
        generation = UUID()
        authenticator?.invalidate()
        authenticator = nil
        authenticating = false
    }

    private func authenticate(_ action: AuthAction) {
        guard !authenticating else {
            objectWillChange.send()
            return
        }
        problem = nil
        let auth = makeAuthenticator()
        guard auth.canAuthenticate() else {
            objectWillChange.send()
            problem = String(localized: "Device authentication is unavailable. Set a device passcode or try again.")
            return
        }
        let id = UUID()
        generation = id
        authenticator = auth
        authenticating = true
        auth.evaluate(reason: action.reason) { [weak self] success in
            Task { @MainActor [weak self] in
                guard let self, self.generation == id else { return }
                self.authenticator = nil
                self.authenticating = false
                if success {
                    switch action {
                    case .enable:
                        self.enabled = true
                        self.locked = false
                        self.defaults.set(true, forKey: Self.lockKey)
                    case .disable:
                        self.enabled = false
                        self.locked = false
                        self.defaults.set(false, forKey: Self.lockKey)
                    case .unlock:
                        self.locked = false
                    }
                } else {
                    self.objectWillChange.send()
                    self.problem = String(localized: "Device authentication was not completed. You can try again.")
                }
            }
        }
    }
}

/// Apply to root and every independent sheet/presentation. Inactive content is
/// both visually opaque and inaccessible underneath. Lock is separate from the
/// optional switcher cover (when locked, switcher privacy is always on).
struct MRPrivacyShield: ViewModifier {
    @EnvironmentObject private var privacy: MRAppPrivacy
    @AppStorage("remote.coverSwitcher") private var coverSwitcher = true
    @AppStorage("remote.deviceLock") private var lockPreference = false
    @Environment(\.scenePhase) private var scenePhase

    private var locked: Bool { privacy.locked || (lockPreference && !privacy.enabled) }
    private var hidden: Bool { locked || (scenePhase != .active && (coverSwitcher || lockPreference || privacy.enabled)) }

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(!hidden)
            .disabled(hidden)
            .accessibilityHidden(hidden)
            .overlay {
                if hidden {
                    ZStack {
                        MRTheme.canvas.ignoresSafeArea()
                        if locked && scenePhase == .active {
                            ScrollView {
                                VStack(spacing: 18) {
                                    MRSignalMark(edge: 58)
                                    Text("Magpie is locked").font(.title2.weight(.semibold))
                                    Text("Unlock with your device’s authentication to access the console.")
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.center)
                                    if let problem = privacy.problem {
                                        Text(problem).font(.footnote).multilineTextAlignment(.center)
                                    }
                                    Button {
                                        privacy.unlock()
                                    } label: {
                                        if privacy.authenticating { ProgressView() }
                                        else { Label("Unlock", systemImage: "lock.open") }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(privacy.authenticating)
                                    .frame(minHeight: 44)
                                }.padding(24).frame(maxWidth: .infinity)
                            }.defaultScrollAnchor(.center)
                        } else {
                            MRSignalMark(edge: 58).accessibilityLabel("Magpie Remote")
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .transition(.identity)
                }
            }
            .onChange(of: hidden) { _, nowHidden in
                if nowHidden {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
            .transaction { if hidden { $0.disablesAnimations = true } }
    }
}

extension View {
    func magpiePrivacyShield() -> some View { modifier(MRPrivacyShield()) }
}
