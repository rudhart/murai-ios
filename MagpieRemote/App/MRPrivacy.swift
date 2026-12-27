import SwiftUI
import LocalAuthentication

/// Per-window app lock. Device-owner authentication unlocks local UI only;
/// it does not replace Magpie Web authentication or revoke a server-side key.
@MainActor
final class MRAppPrivacy: ObservableObject {
    static let lockKey = "remote.deviceLock"
    @Published private(set) var enabled: Bool
    @Published private(set) var locked: Bool
    @Published private(set) var authenticating = false
    @Published private(set) var problem: String?
    private var context: LAContext?
    private var generation = UUID()

    init() {
        let enabled = UserDefaults.standard.bool(forKey: Self.lockKey)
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
        guard !locked, !authenticating, value != enabled else { return }
        if value {
            authenticate(enabling: true)
        } else {
            enabled = false
            locked = false
            problem = nil
            UserDefaults.standard.set(false, forKey: Self.lockKey)
        }
    }

    func unlock() {
        guard enabled, locked, !authenticating else { return }
        authenticate(enabling: false)
    }

    private func abandonAuthentication() {
        generation = UUID()
        context?.invalidate()
        context = nil
        authenticating = false
    }

    private func authenticate(enabling: Bool) {
        guard !authenticating else { return }
        problem = nil
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            problem = "Device authentication is unavailable. Set a device passcode or try again."
            return
        }
        let id = UUID()
        generation = id
        self.context = context
        authenticating = true
        context.evaluatePolicy(.deviceOwnerAuthentication,
                               localizedReason: enabling ? "Protect your Magpie console on this device." : "Unlock Magpie Remote.") { [weak self] success, _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == id else { return }
                self.context = nil
                self.authenticating = false
                if success {
                    if enabling {
                        self.enabled = true
                        UserDefaults.standard.set(true, forKey: Self.lockKey)
                    }
                    self.locked = false
                } else {
                    self.problem = "Device authentication was not completed. You can try again."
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
            .transaction { if hidden { $0.disablesAnimations = true } }
    }
}

extension View {
    func magpiePrivacyShield() -> some View { modifier(MRPrivacyShield()) }
}
