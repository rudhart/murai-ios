import SwiftUI

/// A connection is only published after the console responds to /api/state.
/// This screen never requests or stores the provider's own API key.
struct ConnectionView: View {
    @EnvironmentObject private var connection: ConnectionStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var address = ""
    @State private var webKey = ""
    @State private var allowLoopbackHTTP = false
    @State private var trustExternalAuth = false
    @State private var toForget: SavedMagpieServer?
    @State private var beganConnected = false
    @FocusState private var focus: Field?
    private enum Field: Hashable { case address, webKey }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                introduction
                if !connection.pendingDeletion.isEmpty {
                    credentialRemoval
                }
                savedList
                fields
                controls
                Text("Your Web Key stays in this device’s Keychain. It is sent only to the console you enter.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(.horizontal, 24).padding(.vertical, 22)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Connection")
        .navigationBarTitleDisplayMode(.inline)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: connection.isConnecting)
        .onAppear {
            beganConnected = connection.api != nil
            if address.isEmpty { address = connection.suggestedAddress }
        }
        .onChange(of: address) { _, _ in
            trustExternalAuth = false
            allowLoopbackHTTP = false
            webKey = ""
        }
        .onChange(of: webKey) { _, key in if !key.isEmpty { trustExternalAuth = false } }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { toForget = nil; focus = nil }
        }
        .alert(item: $toForget) { server in
            Alert(title: Text("Forget this server?"),
                  message: Text("The saved Web Key for " + server.title + " will be removed from this device."),
                  primaryButton: .destructive(Text("Forget")) { Task { await connection.forget(server.id) } },
                  secondaryButton: .cancel())
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Circle().fill(Color.primary).frame(width: 7, height: 7)
                Text("MAGPIE REMOTE").tracking(1.5).font(.caption2.weight(.semibold))
            }.accessibilityElement(children: .combine)
            Text("Connect your console")
                .font(.largeTitle.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Use the web address of your running Magpie server.")
                .font(.body).foregroundStyle(.secondary)
        }
    }

    private var credentialRemoval: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Saved key removal pending", systemImage: "exclamationmark.lock")
                .font(.subheadline.weight(.semibold))
            Text("The affected connections are blocked until their saved Web Keys are removed. Unlock your device and retry.")
                .font(.footnote).foregroundStyle(.secondary)
            Button("Retry key removal") { Task { await connection.retryPendingDeletion() } }
                .frame(minHeight: 44)
                .disabled(connection.isDeleting)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var savedList: some View {
        if !connection.savedServers.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Saved servers").font(.subheadline.weight(.semibold))
                ForEach(connection.savedServers) { server in
                    HStack {
                        Button {
                            focus = nil
                            Task {
                                if await connection.useSaved(server.id), beganConnected { dismiss() }
                            }
                        } label: {
                            HStack {
                                Image(systemName: server.id == connection.selectedID ? "checkmark.circle.fill" : "server.rack")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(server.title).font(.body.weight(.medium))
                                    Text(server.address).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }.frame(minHeight: 48).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Button(role: .destructive) { toForget = server } label: {
                            Image(systemName: "minus.circle").frame(width: 44, height: 44)
                        }.buttonStyle(.plain).accessibilityLabel("Forget " + server.title)
                    }
                    Divider()
                }
            }.disabled(connection.isConnecting || connection.isDeleting || !connection.pendingDeletion.isEmpty)
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Console URL").font(.subheadline.weight(.semibold))
                TextField("https://magpie.example.com", text: $address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .textContentType(.URL).focused($focus, equals: .address)
                    .submitLabel(.next).onSubmit { focus = .webKey }
                    .accessibilityLabel("Console URL").modifier(ConnectionInput())
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Web Key").font(.subheadline.weight(.semibold))
                SecureField("Console Web Key", text: $webKey)
                    .textContentType(.password).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focus, equals: .webKey).submitLabel(.go)
                    .onSubmit { if !address.isEmpty { submit() } }
                    .privacySensitive().accessibilityLabel("Magpie console Web Key")
                    .modifier(ConnectionInput())
                Text("Use the console Web Key, not a provider API key.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if address.lowercased().hasPrefix("http://") {
                Toggle("Allow HTTP to localhost", isOn: $allowLoopbackHTTP)
                Text("Only for local development. On iPhone, localhost means the iPhone itself. Remote connections require HTTPS.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if webKey.isEmpty && address.lowercased().hasPrefix("https://") {
                Toggle("Endpoint has independent access control", isOn: $trustExternalAuth)
                Text("Enable only if this private HTTPS endpoint authenticates access to Magpie independently (for example, a restricted VPN and trusted gateway). HTTPS alone does not authenticate you. Never use this for a public keyless console.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }.disabled(connection.isConnecting || connection.isDeleting || !connection.pendingDeletion.isEmpty)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let message = connection.message {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
            }
            Button(action: submit) {
                HStack {
                    if connection.isConnecting { ProgressView().tint(Color(uiColor: .systemBackground)) }
                    Text(connection.isConnecting ? "Connecting…" : "Connect")
                        .font(.headline)
                }.frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color(uiColor: .systemBackground)).background(Color.primary, in: Capsule())
            .disabled(connection.isConnecting || connection.isDeleting || !connection.pendingDeletion.isEmpty
                      || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                      || (webKey.isEmpty && !allowLoopbackHTTP && !trustExternalAuth))
            if connection.isConnecting {
                Button("Cancel") { Task { await connection.cancelPending() } }
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
    }

    private func submit() {
        focus = nil
        Task {
            if await connection.connect(address: address, webKey: webKey, allowLocalHTTP: allowLoopbackHTTP,
                                        trustExternalAuth: trustExternalAuth) {
                webKey = ""
                if beganConnected { dismiss() }
            }
        }
    }
}

private struct ConnectionInput: ViewModifier {
    func body(content: Content) -> some View {
        content.font(.body).padding(13).frame(minHeight: 48)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 13))
    }
}
