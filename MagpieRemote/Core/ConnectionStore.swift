import Foundation
import Combine

@MainActor
final class ConnectionStore: ObservableObject {
    @Published private(set) var api: MagpieAPI?
    @Published private(set) var serverURL: URL?
    @Published private(set) var isConnecting = false
    @Published private(set) var isRestoring = true
    @Published private(set) var isReconnecting = false
    @Published private(set) var isDeleting = false
    @Published private(set) var pendingDeletion: Set<UUID> = []
    @Published private(set) var message: String?
    @Published private(set) var savedServers: [SavedMagpieServer] = []
    @Published private(set) var selectedID: UUID?
    @Published private(set) var suggestedAddress = ""

    private let vault: any MagpieProfileStoring
    private let defaults: UserDefaults
    private let makeAPI: (URL, String) -> MagpieAPI
    private let reconnectDelay: (Int) -> Duration
    private static let pendingKey = "remote.pendingCredentialDeletion"

    // UUID-only deletion markers survive a relaunch independently of Keychain.
    // No server identifier derived from its URL, hostname, or secret is stored.
    init(vault: any MagpieProfileStoring = MagpieProfileVault(),
         defaults: UserDefaults = .standard,
         makeAPI: @escaping (URL, String) -> MagpieAPI = { MagpieAPI(baseURL: $0, webKey: $1) },
         reconnectDelay: @escaping (Int) -> Duration = { ConnectionStore.defaultReconnectDelay(for: $0) }) {
        self.vault = vault
        self.defaults = defaults
        self.makeAPI = makeAPI
        self.reconnectDelay = reconnectDelay
        pendingDeletion = Set((defaults.stringArray(forKey: Self.pendingKey) ?? []).compactMap { UUID(uuidString: $0) })
    }

    nonisolated static func defaultReconnectDelay(for attempt: Int) -> Duration {
        let shift = max(0, min(attempt, 4))
        return .seconds(min(30, 2 << shift))
    }

    nonisolated static func isRetryableStartupError(_ error: Error) -> Bool {
        guard let apiError = error as? MagpieAPIError else { return false }
        switch apiError {
        case .offline, .timeout, .network: return true
        default: return false
        }
    }

    struct MutationTarget: Equatable {
        let profileID: UUID
        let address: String
        let title: String
    }
    func target(for client: MagpieAPI) -> MutationTarget? {
        guard api === client, !isConnecting, !isDeleting, let id = selectedID,
              let url = serverURL, !pendingDeletion.contains(id) else { return nil }
        let profile = SavedMagpieServer(id: id, address: url.absoluteString)
        return .init(profileID: id, address: url.absoluteString, title: profile.title)
    }

    private func recordPending(_ ids: Set<UUID>) {
        pendingDeletion = ids
        defaults.set(ids.map(\.uuidString).sorted(), forKey: Self.pendingKey)
    }

    static func isMagpieState(_ state: MagpieJSON) -> Bool {
        // Pinned upstream stateJSON: catalog, settings, agents. Go may encode
        // an empty slice as null; an absent agents field is not that slice.
        guard let obj = state.objectValue,
              state["catalog"].stringValue != nil,
              state["settings"].objectValue != nil,
              let agents = obj["agents"] else { return false }
        return agents.arrayValue != nil || agents == .null
    }

    static func mayConnect(to url: URL, webKey: String, trustExternalAuth: Bool) -> Bool {
        guard MagpieAPI.isPermittedBase(url) else { return false }
        return !webKey.isEmpty || (url.scheme == "http" &&
            ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host?.lowercased() ?? "")) ||
            (url.scheme == "https" && trustExternalAuth)
    }
    private var attemptedRestore = false
    private var attempt = UUID()
    private var candidate: MagpieAPI?
    private var isForegroundActive = true
    private var reconnectTargetID: UUID?
    private var reconnectTask: Task<Void, Never>?
    private var reconnectCandidate: MagpieAPI?
    private var reconnectGeneration = UUID()
    private var reconnectAttempt = 0

    private enum AddressError: Error { case invalid, insecure, missingIdentity }
    private enum ReconnectOutcome { case connected, retry, stopped }

    private func addressURL(_ address: String, allowLocalHTTP: Bool) throws -> URL {
        let input = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, !input.contains("\\"), !input.contains("%"),
              input.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              var c = URLComponents(string: input), let host = c.host?.lowercased(), !host.isEmpty,
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              c.port.map({ (1...65535).contains($0) }) ?? true else {
            throw AddressError.invalid
        }
        let scheme = c.scheme?.lowercased()
        let loopback = ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
        guard scheme == "https" || (scheme == "http" && loopback && allowLocalHTTP) else {
            throw AddressError.insecure
        }
        c.scheme = scheme
        c.host = host
        if c.port == (scheme == "https" ? 443 : 80) { c.port = nil }
        guard !c.path.contains("//"), c.path.utf8.count <= 512 else { throw AddressError.invalid }
        let segments = c.path.split(separator: "/")
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard segments.allSatisfy({ part in
            part != "." && part != ".." && part.unicodeScalars.allSatisfy { allowed.contains($0) }
        }) else { throw AddressError.invalid }
        c.path = segments.isEmpty ? "" : "/" + segments.joined(separator: "/")
        guard let url = c.url else { throw AddressError.invalid }
        return url
    }

    private func show(_ contents: MagpieProfileVault.Contents) {
        savedServers = contents.entries.filter { !pendingDeletion.contains($0.id) }
            .map { SavedMagpieServer(id: $0.id, address: $0.address) }
    }

    func setForegroundAvailability(active: Bool) {
        guard active != isForegroundActive else { return }
        isForegroundActive = active
        if !active {
            if let stale = detachReconnectLoop() {
                Task { await stale.disconnect() }
            }
        } else if reconnectTargetID != nil, api == nil, !isConnecting, !isDeleting, pendingDeletion.isEmpty {
            startReconnectLoop(immediate: true)
        }
    }

    func stopReconnecting() {
        if let stale = clearReconnectState() {
            Task { await stale.disconnect() }
        }
    }

    private func detachReconnectLoop() -> MagpieAPI? {
        reconnectGeneration = UUID()
        reconnectTask?.cancel()
        reconnectTask = nil
        let stale = reconnectCandidate
        reconnectCandidate = nil
        return stale
    }

    private func clearReconnectState() -> MagpieAPI? {
        reconnectTargetID = nil
        reconnectAttempt = 0
        isReconnecting = false
        return detachReconnectLoop()
    }

    private func beginReconnecting(targetID: UUID) {
        reconnectTargetID = targetID
        reconnectAttempt = 0
        isReconnecting = true
        if isForegroundActive {
            startReconnectLoop(immediate: false)
        }
    }

    private func startReconnectLoop(immediate: Bool) {
        guard isForegroundActive, reconnectTargetID != nil, api == nil,
              !isConnecting, !isDeleting, pendingDeletion.isEmpty else { return }
        if let stale = detachReconnectLoop() {
            Task { await stale.disconnect() }
        }
        let gen = UUID()
        reconnectGeneration = gen
        isReconnecting = true
        reconnectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.reconnectGeneration == gen {
                    self.reconnectTask = nil
                }
            }
            var waitFirst = !immediate
            while !Task.isCancelled, self.reconnectGeneration == gen,
                  self.isForegroundActive, let targetID = self.reconnectTargetID,
                  self.api == nil, !self.isConnecting, !self.isDeleting, self.pendingDeletion.isEmpty {
                if waitFirst {
                    let delay = self.reconnectDelay(self.reconnectAttempt)
                    self.reconnectAttempt += 1
                    do {
                        try await Task.sleep(for: delay)
                    } catch {
                        return
                    }
                }
                waitFirst = true
                guard !Task.isCancelled, self.reconnectGeneration == gen,
                      self.isForegroundActive, self.reconnectTargetID == targetID,
                      self.api == nil, !self.isConnecting, !self.isDeleting, self.pendingDeletion.isEmpty else {
                    return
                }
                let outcome = await self.performReconnectAttempt(id: targetID, generation: gen)
                switch outcome {
                case .connected, .stopped:
                    return
                case .retry:
                    continue
                }
            }
        }
    }

    private func performReconnectAttempt(id: UUID, generation: UUID) async -> ReconnectOutcome {
        do {
            let contents = try vault.read()
            show(contents)
            guard pendingDeletion.isEmpty, !isDeleting, !isConnecting, api == nil,
                  reconnectGeneration == generation, reconnectTargetID == id else { return .stopped }
            guard let entry = contents.entries.first(where: { $0.id == id }) else {
                stopReconnecting()
                return .stopped
            }
            let url = try addressURL(entry.address, allowLocalHTTP: entry.allowLoopbackHTTP)
            guard Self.mayConnect(to: url, webKey: entry.webKey, trustExternalAuth: entry.trustExternalAuth == true) else {
                throw AddressError.missingIdentity
            }
            let client = makeAPI(url, entry.webKey)
            reconnectCandidate = client
            do {
                try await client.signIn()
                try Task.checkCancellation()
                let state = try await client.get("/api/state")
                guard Self.isMagpieState(state) else { throw MagpieAPIError.unexpectedReply }
                try Task.checkCancellation()
            } catch {
                if reconnectCandidate === client { reconnectCandidate = nil }
                await client.disconnect()
                throw error
            }
            guard !Task.isCancelled, reconnectGeneration == generation, reconnectTargetID == id,
                  isForegroundActive, !isConnecting, !isDeleting, pendingDeletion.isEmpty, api == nil else {
                if reconnectCandidate === client { reconnectCandidate = nil }
                await client.disconnect()
                return .stopped
            }
            var latest = try vault.read()
            guard latest.entries.contains(where: { $0.id == id }) else {
                if reconnectCandidate === client { reconnectCandidate = nil }
                await client.disconnect()
                stopReconnecting()
                return .stopped
            }
            let absolute = url.absoluteString
            let updated = MagpieProfileVault.Entry(
                id: id, address: absolute, webKey: entry.webKey,
                allowLoopbackHTTP: entry.allowLoopbackHTTP,
                trustExternalAuth: (entry.trustExternalAuth == true) && entry.webKey.isEmpty
            )
            latest.entries.removeAll { $0.id == id }
            latest.entries.insert(updated, at: 0)
            latest.selected = id
            try vault.save(latest)
            reconnectCandidate = nil
            reconnectTargetID = nil
            reconnectAttempt = 0
            isReconnecting = false
            reconnectTask = nil
            api = client
            serverURL = url
            selectedID = id
            suggestedAddress = absolute
            message = nil
            show(latest)
            return .connected
        } catch {
            guard !Task.isCancelled, reconnectGeneration == generation, reconnectTargetID == id else {
                return .stopped
            }
            message = Self.displayError(error)
            if Self.isRetryableStartupError(error) {
                return .retry
            } else {
                stopReconnecting()
                return .stopped
            }
        }
    }

    func restore() async {
        guard !attemptedRestore else { return }
        attemptedRestore = true
        defer { isRestoring = false }
        do {
            let contents = try vault.read()
            show(contents)
            guard pendingDeletion.isEmpty else {
                message = String(localized: "A saved Web Key removal is pending. Retry removal before restoring a connection.")
                return
            }
            guard let entry = contents.entries.first(where: { $0.id == contents.selected }) else { return }
            suggestedAddress = entry.address
            let result = await attemptConnect(address: entry.address, webKey: entry.webKey,
                                              allowLocalHTTP: entry.allowLoopbackHTTP,
                                              trustExternalAuth: entry.trustExternalAuth == true)
            if !result.connected, let error = result.error, Self.isRetryableStartupError(error),
               api == nil, !isDeleting, pendingDeletion.isEmpty {
                beginReconnecting(targetID: entry.id)
            }
        } catch { message = Self.displayError(error) }
    }

    @discardableResult
    func useSaved(_ id: UUID) async -> Bool {
        stopReconnecting()
        do {
            guard !isDeleting, !isConnecting, pendingDeletion.isEmpty else { return false }
            guard let entry = try vault.read().entries.first(where: { $0.id == id }) else {
                message = String(localized: "This server is no longer saved."); return false
            }
            return await attemptConnect(address: entry.address, webKey: entry.webKey,
                                        allowLocalHTTP: entry.allowLoopbackHTTP,
                                        trustExternalAuth: entry.trustExternalAuth == true).connected
        } catch { message = Self.displayError(error); return false }
    }

    @discardableResult
    func connect(address: String, webKey: String, allowLocalHTTP: Bool = false,
                 trustExternalAuth: Bool = false) async -> Bool {
        stopReconnecting()
        return await attemptConnect(address: address, webKey: webKey,
                                    allowLocalHTTP: allowLocalHTTP,
                                    trustExternalAuth: trustExternalAuth).connected
    }

    private func attemptConnect(address: String, webKey: String, allowLocalHTTP: Bool,
                                trustExternalAuth: Bool) async -> (connected: Bool, error: Error?) {
        guard !isConnecting, !isDeleting, pendingDeletion.isEmpty else { return (false, nil) }
        let id = UUID()
        attempt = id
        isConnecting = true
        message = nil
        defer {
            if attempt == id { isConnecting = false; candidate = nil }
        }
        do {
            let url = try addressURL(address, allowLocalHTTP: allowLocalHTTP)
            guard Self.mayConnect(to: url, webKey: webKey, trustExternalAuth: trustExternalAuth) else {
                throw AddressError.missingIdentity
            }
            let client = makeAPI(url, webKey)
            candidate = client
            try await client.signIn()
            try Task.checkCancellation()
            let state = try await client.get("/api/state")
            guard Self.isMagpieState(state) else { throw MagpieAPIError.unexpectedReply }
            try Task.checkCancellation()
            guard attempt == id, !isDeleting, pendingDeletion.isEmpty else { return (false, nil) }
            var contents = try vault.read()
            let absolute = url.absoluteString
            let profileID = contents.entries.first(where: { $0.address == absolute })?.id ?? UUID()
            let entry = MagpieProfileVault.Entry(id: profileID, address: absolute, webKey: webKey, allowLoopbackHTTP: allowLocalHTTP, trustExternalAuth: trustExternalAuth && webKey.isEmpty)
            contents.entries.removeAll { $0.id == profileID }
            contents.entries.insert(entry, at: 0)
            contents.selected = profileID
            try vault.save(contents)
            let previous = api
            api = client
            serverURL = url
            selectedID = profileID
            suggestedAddress = absolute
            show(contents)
            // A committed candidate is now the active client, not cancellable
            // by the old connection form. A later attempt cannot close it here.
            candidate = nil
            isConnecting = false
            if let previous { await previous.disconnect() }
            return (attempt == id && api === client, nil)
        } catch {
            guard attempt == id else { return (false, nil) }
            message = Self.displayError(error)
            if let candidate { await candidate.disconnect() }
            return (false, error)
        }
    }

    func cancelPending() async {
        let staleReconnect = clearReconnectState()
        if let staleReconnect { await staleReconnect.disconnect() }
        guard isConnecting, !isDeleting else { return }
        let cancelled = candidate
        attempt = UUID()
        candidate = nil
        isConnecting = false
        if let cancelled { await cancelled.disconnect() }
    }

    // Close and unpublish before touching the credential vault. An unavailable
    // Keychain must never preserve a working authenticated local session.
    private func detachActive() -> MagpieAPI? {
        let previous = api
        api = nil
        serverURL = nil
        selectedID = nil
        suggestedAddress = ""
        return previous
    }

    private func removeCredentials(_ ids: Set<UUID>) {
        do {
            var contents = try vault.read()
            contents.entries.removeAll { ids.contains($0.id) }
            if let selected = contents.selected, ids.contains(selected) { contents.selected = nil }
            try vault.save(contents)
            recordPending(pendingDeletion.subtracting(ids))
            show(contents)
            message = nil
        } catch {
            message = String(localized: "Saved Web Key removal failed. The removed server cannot reconnect. Unlock this device and retry key removal.")
        }
    }

    func forget(_ id: UUID) async {
        let staleReconnect = clearReconnectState()
        guard !isConnecting, !isDeleting else {
            if let staleReconnect { await staleReconnect.disconnect() }
            return
        }
        isDeleting = true
        defer { isDeleting = false }
        recordPending(pendingDeletion.union([id]))
        let previous = selectedID == id ? detachActive() : nil
        savedServers.removeAll { $0.id == id }
        if let staleReconnect { await staleReconnect.disconnect() }
        if let previous { await previous.disconnect() }
        removeCredentials([id])
    }

    func retryPendingDeletion() async {
        guard !isConnecting, !isDeleting, !pendingDeletion.isEmpty else { return }
        isDeleting = true
        defer { isDeleting = false }
        removeCredentials(pendingDeletion)
    }

    func disconnect() async {
        let staleReconnect = clearReconnectState()
        guard !isDeleting else {
            if let staleReconnect { await staleReconnect.disconnect() }
            return
        }
        isDeleting = true
        defer { isDeleting = false }
        let id = selectedID
        if let id {
            recordPending(pendingDeletion.union([id]))
            savedServers.removeAll { $0.id == id }
        }
        let cancelled = candidate
        attempt = UUID()
        isConnecting = false
        candidate = nil
        let previous = detachActive()
        // These actor calls clear credentials and invalidate all transfers. The
        // transport cannot undo mutations already committed on the server.
        if let previous { await previous.disconnect() }
        if let cancelled { await cancelled.disconnect() }
        if let staleReconnect { await staleReconnect.disconnect() }
        if let id { removeCredentials([id]) }
    }

    // Never mirror raw response bodies, certificate names, credentials or query
    // strings into error messages.
    private static func displayError(_ error: Error) -> String {
        if let e = error as? AddressError {
            switch e {
            case .invalid: return String(localized: "Enter the console URL with https:// and its optional mount path. Omit queries, fragments and passwords.")
            case .insecure: return String(localized: "Use HTTPS for a remote server. HTTP is allowed only for explicit localhost development.")
            case .missingIdentity: return String(localized: "Enter the Web Key or explicitly confirm that your private HTTPS endpoint protects Magpie with independent access control.")
            }
        }
        if error is MagpieProfileVault.VaultError { return String(localized: "Keychain is unavailable. Unlock this device and try again.") }
        if let e = error as? MagpieAPIError {
            if case let .http(code, _) = e { return String(localized: "Magpie returned HTTP \(code).") }
            if let description = e.errorDescription { return description }
        }
        if error is CancellationError { return String(localized: "Connection cancelled.") }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost:
                return String(localized: "Server unreachable. Check the address, Wi-Fi or VPN, then try again.")
            case .timedOut: return String(localized: "The server took too long to respond. Try again.")
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
                 .serverCertificateHasBadDate, .serverCertificateNotYetValid:
                return String(localized: "Secure connection failed. Use a certificate trusted by this device.")
            case .cancelled: return String(localized: "Connection cancelled.")
            default: break
            }
        }
        return String(localized: "Couldn’t verify the console. Check the server address and its Web Key, then retry.")
    }
}
