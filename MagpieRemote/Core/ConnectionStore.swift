import Foundation
import Combine

@MainActor
final class ConnectionStore: ObservableObject {
    @Published private(set) var api: MagpieAPI?
    @Published private(set) var serverURL: URL?
    @Published private(set) var isConnecting = false
    @Published private(set) var isRestoring = true
    @Published private(set) var isDeleting = false
    @Published private(set) var pendingDeletion: Set<UUID> = []
    @Published private(set) var message: String?
    @Published private(set) var savedServers: [SavedMagpieServer] = []
    @Published private(set) var selectedID: UUID?
    @Published private(set) var suggestedAddress = ""

    private let vault: any MagpieProfileStoring
    private let defaults: UserDefaults
    private let makeAPI: (URL, String) -> MagpieAPI
    private static let pendingKey = "remote.pendingCredentialDeletion"

    // UUID-only deletion markers survive a relaunch independently of Keychain.
    // No server identifier derived from its URL, hostname, or secret is stored.
    init(vault: any MagpieProfileStoring = MagpieProfileVault(),
         defaults: UserDefaults = .standard,
         makeAPI: @escaping (URL, String) -> MagpieAPI = { MagpieAPI(baseURL: $0, webKey: $1) }) {
        self.vault = vault
        self.defaults = defaults
        self.makeAPI = makeAPI
        pendingDeletion = Set((defaults.stringArray(forKey: Self.pendingKey) ?? []).compactMap { UUID(uuidString: $0) })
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

    private enum AddressError: Error { case invalid, insecure, missingIdentity }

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

    func restore() async {
        guard !attemptedRestore else { return }
        attemptedRestore = true
        defer { isRestoring = false }
        do {
            let contents = try vault.read()
            show(contents)
            guard pendingDeletion.isEmpty else {
                message = "A saved Web Key removal is pending. Retry removal before restoring a connection."
                return
            }
            guard let entry = contents.entries.first(where: { $0.id == contents.selected }) else { return }
            suggestedAddress = entry.address
            _ = await connect(address: entry.address, webKey: entry.webKey, allowLocalHTTP: entry.allowLoopbackHTTP, trustExternalAuth: entry.trustExternalAuth == true)
        } catch { message = Self.displayError(error) }
    }

    @discardableResult
    func useSaved(_ id: UUID) async -> Bool {
        do {
            guard !isDeleting, !isConnecting, pendingDeletion.isEmpty else { return false }
            guard let entry = try vault.read().entries.first(where: { $0.id == id }) else {
                message = "This server is no longer saved."; return false
            }
            return await connect(address: entry.address, webKey: entry.webKey, allowLocalHTTP: entry.allowLoopbackHTTP, trustExternalAuth: entry.trustExternalAuth == true)
        } catch { message = Self.displayError(error); return false }
    }

    @discardableResult
    func connect(address: String, webKey: String, allowLocalHTTP: Bool = false,
                 trustExternalAuth: Bool = false) async -> Bool {
        guard !isConnecting, !isDeleting, pendingDeletion.isEmpty else { return false }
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
            guard attempt == id, !isDeleting, pendingDeletion.isEmpty else { return false }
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
            return attempt == id && api === client
        } catch {
            guard attempt == id else { return false }
            message = Self.displayError(error)
            if let candidate { await candidate.disconnect() }
            return false
        }
    }

    func cancelPending() async {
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
            message = "Saved Web Key removal failed. The removed server cannot reconnect. Unlock this device and retry key removal."
        }
    }

    func forget(_ id: UUID) async {
        guard !isConnecting, !isDeleting else { return }
        isDeleting = true
        defer { isDeleting = false }
        recordPending(pendingDeletion.union([id]))
        let previous = selectedID == id ? detachActive() : nil
        savedServers.removeAll { $0.id == id }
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
        guard !isDeleting else { return }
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
        if let id { removeCredentials([id]) }
    }

    // Never mirror raw response bodies, certificate names, credentials or query
    // strings into error messages.
    private static func displayError(_ error: Error) -> String {
        if let e = error as? AddressError {
            switch e {
            case .invalid: return "Enter the console URL with https:// and its optional mount path. Omit queries, fragments and passwords."
            case .insecure: return "Use HTTPS for a remote server. HTTP is allowed only for explicit localhost development."
            case .missingIdentity: return "Enter the Web Key or explicitly confirm that your private HTTPS endpoint protects Magpie with independent access control."
            }
        }
        if error is MagpieProfileVault.VaultError { return "Keychain is unavailable. Unlock this device and try again." }
        if let e = error as? MagpieAPIError, let description = e.errorDescription { return description }
        if error is CancellationError { return "Connection cancelled." }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost:
                return "Server unreachable. Check the address, Wi-Fi or VPN, then try again."
            case .timedOut: return "The server took too long to respond. Try again."
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
                 .serverCertificateHasBadDate, .serverCertificateNotYetValid:
                return "Secure connection failed. Use a certificate trusted by this device."
            case .cancelled: return "Connection cancelled."
            default: break
            }
        }
        return "Couldn’t verify the console. Check the server address and its Web Key, then retry."
    }
}
