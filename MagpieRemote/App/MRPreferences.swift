import SwiftUI

struct MRPreferences: View {
    @EnvironmentObject private var connection: ConnectionStore
    @EnvironmentObject private var privacy: MRAppPrivacy
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("remote.appearance") private var appearance: MRAppearance = .system
    @AppStorage("remote.coverSwitcher") private var coverSwitcher = true
    @AppStorage("remote.deviceLock") private var lockPreference = false
    @AppStorage(MRAccounts.hideKey) private var hideAccounts = false
    @State private var confirmDisconnect = false
    private var locked: Bool { privacy.locked || (lockPreference && !privacy.enabled) }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    MRSignalMark(edge: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Magpie Remote").font(.title3.weight(.semibold))
                        Text("A remote control for your gateway")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 7)
                .accessibilityElement(children: .combine)
            }

            Section {
                Picker("Appearance", selection: $appearance) {
                    ForEach(MRAppearance.allCases) { option in
                        Label(option.title, systemImage: option.symbol).tag(option)
                    }
                }
                .pickerStyle(.inline)
            } header: {
                Text("Display")
            } footer: {
                Text(reduceMotion
                     ? "Reduce Motion is enabled in your device settings."
                     : "Motion follows your device’s accessibility settings.")
            }

            Section {
                Toggle("Require device authentication", isOn: Binding(
                    get: { privacy.enabled },
                    set: { privacy.setEnabled($0) }
                )).disabled(privacy.authenticating)
                if privacy.authenticating { ProgressView("Checking device authentication…") }
                if let problem = privacy.problem {
                    Text(problem).font(.footnote).foregroundStyle(.secondary)
                }
                Toggle("Hide app preview in the app switcher", isOn: $coverSwitcher)
                    .disabled(privacy.enabled)
                Toggle("Hide account names", isOn: $hideAccounts)
            } header: {
                Text("Privacy")
            } footer: {
                Text("Optional local app lock uses Face ID, Touch ID or device passcode after launch, backgrounding, and when turning the lock off. It does not change your server login. Hiding account names masks account labels and e-mail addresses on screen, while keeping change reviews exact.")
            }

            if !connection.pendingDeletion.isEmpty {
                Section("Saved key removal") {
                    Text("Credential removal is pending. The affected connections cannot reconnect until removal succeeds.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Retry key removal") { Task { await connection.retryPendingDeletion() } }
                        .disabled(connection.isDeleting)
                }
            }

            if connection.api != nil {
                Section {
                    if let host = connection.serverURL?.host {
                        LabeledContent("Active server", value: connection.serverURL?.absoluteString ?? host)
                            .accessibilityElement(children: .combine)
                    }
                    NavigationLink {
                        ConnectionView()
                    } label: {
                        Label("Server connections", systemImage: "server.rack")
                    }
                    Button("Disconnect", role: .destructive) { if !locked { confirmDisconnect = true } }
                        .disabled(connection.isDeleting)
                } header: {
                    Text("Gateway")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(MRTheme.canvas)
        .navigationTitle("Preferences")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { confirmDisconnect = false }
        }
        .onChange(of: locked) { _, isLocked in
            if isLocked { confirmDisconnect = false }
        }
        .confirmationDialog("Disconnect from this server?",
                            isPresented: Binding(
                                get: { !locked && confirmDisconnect },
                                set: { confirmDisconnect = locked ? false : $0 }
                            ),
                            titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) {
                Task { @MainActor in
                    await connection.disconnect()
                    if connection.pendingDeletion.isEmpty { dismiss() }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The active Web Key will be removed from this device. Your Magpie server will not be stopped.")
        }
    }
}
