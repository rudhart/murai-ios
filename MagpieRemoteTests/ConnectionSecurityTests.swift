import Foundation
import XCTest
@testable import MagpieRemote

private final class FixtureVault: MagpieProfileStoring {
    var contents = MagpieProfileVault.Contents()
    var failRead = false
    var failSave = false
    var beforeSave: (() -> Void)?
    func read() throws -> MagpieProfileVault.Contents {
        if failRead { throw MagpieProfileVault.VaultError.unavailable }
        return contents
    }
    func save(_ updated: MagpieProfileVault.Contents) throws {
        beforeSave?()
        if failSave { throw MagpieProfileVault.VaultError.unavailable }
        contents = updated
    }
}

/// No real requests or credentials. The fake Web console supports the pinned
/// state contract on a reserved .invalid domain and accepts the fixture cookie.
private final class SecurityFixtureConsole: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let address = request.url, address.host == "magpie-security.invalid" else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        var headers = ["Content-Type": "application/json"]
        var code = 200
        var body = #"{"catalog":"fixture","settings":{},"agents":[]}"#
        if address.path.hasSuffix("/_magpie/sign-in") {
            code = 303
            headers["Set-Cookie"] = "magpie_web_8443=fixture-only; Path=/; HttpOnly; Secure"
            body = ""
        } else if address.path.hasPrefix("/bogus/") {
            body = "{}"
        }
        guard let response = HTTPURLResponse(url: address, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Thread-safe mock console for startup reconnect and error-sanitization tests.
private final class ReconnectFixtureConsole: URLProtocol {
    enum Mode { case healthy, offline, timeout, tls, signInDenied, httpJSONError }
    private static let lock = NSLock()
    private static var currentMode: Mode = .healthy
    private static var stateAttempts = 0

    static func configure(_ mode: Mode, resetCount: Bool = false) {
        lock.lock()
        currentMode = mode
        if resetCount { stateAttempts = 0 }
        lock.unlock()
    }

    static var attempts: Int {
        lock.lock(); defer { lock.unlock() }
        return stateAttempts
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let address = request.url, address.host == "magpie-reconnect.invalid" else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        Self.lock.lock()
        let mode = Self.currentMode
        if address.path.hasSuffix("/_magpie/sign-in") || address.path.hasSuffix("/api/state") {
            Self.stateAttempts += 1
        }
        Self.lock.unlock()

        switch mode {
        case .offline:
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        case .timeout:
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        case .tls:
            client?.urlProtocol(self, didFailWithError: URLError(.serverCertificateUntrusted))
            return
        case .signInDenied:
            respond(address: address, code: 401, headers: ["Content-Type": "application/json"], body: #"{"error":"invalid key"}"#)
            return
        case .httpJSONError:
            if address.path.hasSuffix("/_magpie/sign-in") {
                respond(address: address, code: 303, headers: ["Set-Cookie": "magpie_web_8443=fixture-only; Path=/; HttpOnly; Secure"], body: "")
            } else {
                respond(address: address, code: 500, headers: ["Content-Type": "application/json"], body: #"{"error":"secret-host-trace"}"#)
            }
            return
        case .healthy:
            if address.path.hasSuffix("/_magpie/sign-in") {
                respond(address: address, code: 303, headers: ["Set-Cookie": "magpie_web_8443=fixture-only; Path=/; HttpOnly; Secure"], body: "")
            } else {
                respond(address: address, code: 200, headers: ["Content-Type": "application/json"], body: #"{"catalog":"fixture","settings":{},"agents":[]}"#)
            }
            return
        }
    }

    private func respond(address: URL, code: Int, headers: [String: String], body: String) {
        guard let response = HTTPURLResponse(url: address, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class FixtureAuthenticator: MRDeviceAuthenticating {
    let available: Bool
    var reasons: [String] = []
    var invalidated = false
    var pending: (@Sendable (Bool) -> Void)?

    init(available: Bool = true) {
        self.available = available
    }

    func canAuthenticate() -> Bool { available }

    func evaluate(reason: String, completion: @escaping @Sendable (Bool) -> Void) {
        reasons.append(reason)
        pending = completion
    }

    func invalidate() {
        invalidated = true
    }
}

final class ConnectionSecurityTests: XCTestCase {
    private let address = "https://magpie-security.invalid:8443/admin"
    private let reconnectAddress = "https://magpie-reconnect.invalid:8443"

    @MainActor private func store(vault: FixtureVault, defaults: UserDefaults) -> ConnectionStore {
        ConnectionStore(vault: vault, defaults: defaults, makeAPI: {
            MagpieAPI(baseURL: $0, webKey: $1, protocolClasses: [SecurityFixtureConsole.self])
        })
    }

    @MainActor private func reconnectStore(
        vault: FixtureVault,
        defaults: UserDefaults,
        delay: @escaping (Int) -> Duration = { _ in .milliseconds(15) }
    ) -> ConnectionStore {
        ConnectionStore(vault: vault, defaults: defaults, makeAPI: {
            MagpieAPI(baseURL: $0, webKey: $1, protocolClasses: [ReconnectFixtureConsole.self])
        }, reconnectDelay: delay)
    }

    @MainActor private func waitUntil(timeout: Duration = .seconds(10), _ condition: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition() {
            if clock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    @MainActor func testEndpointAndAuthMode() throws {
        let url = try XCTUnwrap(URL(string: address))
        XCTAssertFalse(ConnectionStore.mayConnect(to: url, webKey: "", trustExternalAuth: false))
        XCTAssertTrue(ConnectionStore.mayConnect(to: url, webKey: "", trustExternalAuth: true))
        XCTAssertTrue(ConnectionStore.mayConnect(to: url, webKey: "fixture-only", trustExternalAuth: false))
        XCTAssertFalse(ConnectionStore.isMagpieState(.object([:])))
        XCTAssertFalse(ConnectionStore.isMagpieState(.object(["catalog": .string("fixture"), "settings": .object([:])])))
        XCTAssertTrue(ConnectionStore.isMagpieState(.object(["catalog": .string(""), "settings": .object([:]), "agents": .null])))
    }

    @MainActor func testDisconnectFailsClosedAndPendingSurvivesRelaunch() async throws {
        let vault = FixtureVault()
        let domain = "magpie.security.fixture.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let first = store(vault: vault, defaults: defaults)
        let connected = await first.connect(address: address, webKey: "fixture-only")
        XCTAssertTrue(connected)
        let oldClient = try XCTUnwrap(first.api)
        let id = try XCTUnwrap(first.selectedID)
        let target = try XCTUnwrap(first.target(for: oldClient))
        XCTAssertEqual(target.address, address)
        XCTAssertEqual(target.title, "magpie-security.invalid:8443/admin")
        vault.failSave = true
        vault.beforeSave = { XCTAssertNil(first.api) }
        await first.disconnect()
        XCTAssertNil(first.api)
        XCTAssertNil(first.selectedID)
        XCTAssertNil(first.target(for: oldClient))
        XCTAssertTrue(first.pendingDeletion.contains(id))
        XCTAssertNotNil(first.message)
        XCTAssertEqual(vault.contents.selected, id)
        do {
            _ = try await oldClient.get("/api/state")
            XCTFail("The removed authenticated client should not service requests")
        } catch let error as MagpieAPIError {
            XCTAssertEqual(error, .disconnected)
        }

        // Simulate app launch with the same vault and preference suite.
        let reopenedDefaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let relaunched = store(vault: vault, defaults: reopenedDefaults)
        await relaunched.restore()
        XCTAssertNil(relaunched.api)
        XCTAssertTrue(relaunched.pendingDeletion.contains(id))
        let bypass = await relaunched.useSaved(id)
        XCTAssertFalse(bypass)
        vault.failSave = false
        vault.beforeSave = nil
        await relaunched.retryPendingDeletion()
        XCTAssertTrue(relaunched.pendingDeletion.isEmpty)
        XCTAssertNil(vault.contents.selected)
        XCTAssertTrue(vault.contents.entries.isEmpty)
    }

    @MainActor func testForgetReadFailureClosesActiveClient() async throws {
        let vault = FixtureVault()
        let domain = "magpie.security.fixture.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let first = store(vault: vault, defaults: defaults)
        let connected = await first.connect(address: address, webKey: "fixture-only")
        XCTAssertTrue(connected)
        let oldClient = try XCTUnwrap(first.api)
        let id = try XCTUnwrap(first.selectedID)
        vault.failRead = true
        await first.forget(id)
        XCTAssertNil(first.api)
        XCTAssertTrue(first.pendingDeletion.contains(id))
        do {
            _ = try await oldClient.get("/api/state")
            XCTFail("Client remained active after Keychain read failure")
        } catch let error as MagpieAPIError {
            XCTAssertEqual(error, .disconnected)
        }
        vault.failRead = false
        await first.retryPendingDeletion()
        XCTAssertTrue(first.pendingDeletion.isEmpty)
    }

    @MainActor func testInvalidServerDoesNotSaveOrPublishProfile() async throws {
        let vault = FixtureVault()
        let domain = "magpie.security.fixture.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let first = store(vault: vault, defaults: defaults)
        let connected = await first.connect(address: "https://magpie-security.invalid/bogus",
                                            webKey: "", trustExternalAuth: true)
        XCTAssertFalse(connected)
        XCTAssertNil(first.api)
        XCTAssertTrue(vault.contents.entries.isEmpty)
    }

    @MainActor func testConnectionErrorNeverExposesRawServerJSONError() async throws {
        ReconnectFixtureConsole.configure(.httpJSONError, resetCount: true)
        let vault = FixtureVault()
        let domain = "magpie.security.fixture.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = reconnectStore(vault: vault, defaults: defaults)
        let connected = await store.connect(address: reconnectAddress, webKey: "fixture-only")
        XCTAssertFalse(connected)
        XCTAssertEqual(store.message, "Magpie returned HTTP 500.")
        XCTAssertFalse(store.message?.contains("secret-host-trace") == true)
    }

    @MainActor func testStartupReconnectBackoffCapAndRetryableFilter() {
        let delays = (0...5).map { ConnectionStore.defaultReconnectDelay(for: $0) }
        XCTAssertEqual(delays, [.seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(30), .seconds(30)])
        XCTAssertTrue(ConnectionStore.isRetryableStartupError(MagpieAPIError.offline))
        XCTAssertTrue(ConnectionStore.isRetryableStartupError(MagpieAPIError.timeout))
        XCTAssertTrue(ConnectionStore.isRetryableStartupError(MagpieAPIError.network))
        XCTAssertFalse(ConnectionStore.isRetryableStartupError(MagpieAPIError.signIn))
        XCTAssertFalse(ConnectionStore.isRetryableStartupError(MagpieAPIError.tls))
        XCTAssertFalse(ConnectionStore.isRetryableStartupError(MagpieAPIError.unsafeAddress))
        XCTAssertFalse(ConnectionStore.isRetryableStartupError(MagpieAPIError.http(503)))
        XCTAssertFalse(ConnectionStore.isRetryableStartupError(MagpieProfileVault.VaultError.unavailable))
        XCTAssertFalse(ConnectionStore.isRetryableStartupError(CancellationError()))
    }

    @MainActor func testStartupReconnectRetriesOfflineAndRecovers() async throws {
        ReconnectFixtureConsole.configure(.offline, resetCount: true)
        let vault = FixtureVault()
        let id = UUID()
        vault.contents = .init(selected: id, entries: [.init(id: id, address: reconnectAddress, webKey: "fixture-only", allowLoopbackHTTP: false)])
        let domain = "magpie.security.fixture.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }

        var recordedAttempts: [Int] = []
        let store = reconnectStore(vault: vault, defaults: defaults, delay: { attempt in
            recordedAttempts.append(attempt)
            return .milliseconds(15)
        })
        defer { store.stopReconnecting() }

        await store.restore()
        XCTAssertNil(store.api)
        XCTAssertTrue(store.isReconnecting)
        XCTAssertFalse(store.isConnecting)

        let retried = await waitUntil { recordedAttempts.count >= 2 }
        XCTAssertTrue(retried)
        XCTAssertEqual(Array(recordedAttempts.prefix(2)), [0, 1])

        ReconnectFixtureConsole.configure(.healthy)
        let recovered = await waitUntil { store.api != nil }
        XCTAssertTrue(recovered)
        XCTAssertFalse(store.isReconnecting)
        XCTAssertEqual(store.selectedID, id)
    }

    @MainActor func testStartupReconnectDoesNotRetrySignInOrTLS() async throws {
        for mode in [ReconnectFixtureConsole.Mode.signInDenied, .tls] {
            ReconnectFixtureConsole.configure(mode, resetCount: true)
            let vault = FixtureVault()
            let id = UUID()
            vault.contents = .init(selected: id, entries: [.init(id: id, address: reconnectAddress, webKey: "fixture-only", allowLoopbackHTTP: false)])
            let domain = "magpie.security.fixture.\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
            defer { defaults.removePersistentDomain(forName: domain) }
            let store = reconnectStore(vault: vault, defaults: defaults)
            defer { store.stopReconnecting() }

            await store.restore()
            XCTAssertNil(store.api)
            XCTAssertFalse(store.isReconnecting)
        }
    }

    @MainActor func testStartupReconnectPausesWhenInactiveAndResumesImmediately() async throws {
        ReconnectFixtureConsole.configure(.timeout, resetCount: true)
        let vault = FixtureVault()
        let id = UUID()
        vault.contents = .init(selected: id, entries: [.init(id: id, address: reconnectAddress, webKey: "fixture-only", allowLoopbackHTTP: false)])
        let domain = "magpie.security.fixture.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }

        // A long delay guarantees recovery only happens via immediate foreground resume.
        let store = reconnectStore(vault: vault, defaults: defaults, delay: { _ in .seconds(60) })
        defer { store.stopReconnecting() }

        await store.restore()
        XCTAssertTrue(store.isReconnecting)

        store.setForegroundAvailability(active: false)
        let countWhenPaused = ReconnectFixtureConsole.attempts
        ReconnectFixtureConsole.configure(.healthy)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(store.api)
        XCTAssertEqual(ReconnectFixtureConsole.attempts, countWhenPaused)

        store.setForegroundAvailability(active: true)
        let recovered = await waitUntil { store.api != nil }
        XCTAssertTrue(recovered)
        XCTAssertFalse(store.isReconnecting)
        XCTAssertGreaterThan(ReconnectFixtureConsole.attempts, countWhenPaused)
    }

    @MainActor func testStartupReconnectStopsForGoodWhenCancelled() async throws {
        ReconnectFixtureConsole.configure(.offline, resetCount: true)
        let vault = FixtureVault()
        let id = UUID()
        vault.contents = .init(selected: id, entries: [.init(id: id, address: reconnectAddress, webKey: "fixture-only", allowLoopbackHTTP: false)])
        let domain = "magpie.security.fixture.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }

        let store = reconnectStore(vault: vault, defaults: defaults, delay: { _ in .milliseconds(15) })
        await store.restore()
        XCTAssertTrue(store.isReconnecting)

        store.stopReconnecting()
        XCTAssertFalse(store.isReconnecting)
        let countWhenStopped = ReconnectFixtureConsole.attempts

        ReconnectFixtureConsole.configure(.healthy)
        store.setForegroundAvailability(active: false)
        store.setForegroundAvailability(active: true)
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertNil(store.api)
        XCTAssertFalse(store.isReconnecting)
        XCTAssertEqual(ReconnectFixtureConsole.attempts, countWhenStopped)
    }

    @MainActor func testAppLockDisableRequiresAuthenticationAndStaysOnWhenFailed() async throws {
        let domain = "magpie.privacy.fixture.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }

        var created: [FixtureAuthenticator] = []
        var nextAvailable = true
        let privacy = MRAppPrivacy(defaults: defaults, makeAuthenticator: {
            let auth = FixtureAuthenticator(available: nextAvailable)
            created.append(auth)
            return auth
        })

        // Enable app lock.
        privacy.setEnabled(true)
        XCTAssertTrue(privacy.authenticating)
        let enableAuth = try XCTUnwrap(created.last)
        let enableReason = try XCTUnwrap(enableAuth.reasons.first)
        enableAuth.pending?(true)
        let enabledDone = await waitUntil { !privacy.authenticating }
        XCTAssertTrue(enabledDone)
        XCTAssertTrue(privacy.enabled)
        XCTAssertTrue(defaults.bool(forKey: MRAppPrivacy.lockKey))

        // Attempt to turn off, but user cancels/fails: lock stays on.
        privacy.setEnabled(false)
        XCTAssertTrue(privacy.authenticating)
        let failDisableAuth = try XCTUnwrap(created.last)
        let disableReason = try XCTUnwrap(failDisableAuth.reasons.first)
        XCTAssertNotEqual(disableReason, enableReason)
        failDisableAuth.pending?(false)
        let failDone = await waitUntil { !privacy.authenticating }
        XCTAssertTrue(failDone)
        XCTAssertTrue(privacy.enabled)
        XCTAssertTrue(defaults.bool(forKey: MRAppPrivacy.lockKey))
        XCTAssertNotNil(privacy.problem)

        // Device authentication unavailable: lock stays on.
        nextAvailable = false
        privacy.setEnabled(false)
        XCTAssertTrue(privacy.enabled)
        XCTAssertTrue(defaults.bool(forKey: MRAppPrivacy.lockKey))
        XCTAssertNotNil(privacy.problem)

        // Backgrounding mid-disable-auth invalidates and relocks; late completion is ignored.
        nextAvailable = true
        privacy.setEnabled(false)
        let abandonedAuth = try XCTUnwrap(created.last)
        privacy.background()
        XCTAssertTrue(abandonedAuth.invalidated)
        XCTAssertTrue(privacy.enabled)
        XCTAssertTrue(privacy.locked)
        abandonedAuth.pending?(true)
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(privacy.enabled)
        XCTAssertTrue(privacy.locked)

        // Unlock with its own reason.
        privacy.unlock()
        let unlockAuth = try XCTUnwrap(created.last)
        let unlockReason = try XCTUnwrap(unlockAuth.reasons.first)
        XCTAssertNotEqual(unlockReason, disableReason)
        unlockAuth.pending?(true)
        let unlockDone = await waitUntil { !privacy.authenticating }
        XCTAssertTrue(unlockDone)
        XCTAssertFalse(privacy.locked)

        // Successful disable turns the lock off.
        privacy.setEnabled(false)
        let succeedDisableAuth = try XCTUnwrap(created.last)
        succeedDisableAuth.pending?(true)
        let disableDone = await waitUntil { !privacy.authenticating }
        XCTAssertTrue(disableDone)
        XCTAssertFalse(privacy.enabled)
        XCTAssertFalse(privacy.locked)
        XCTAssertFalse(defaults.bool(forKey: MRAppPrivacy.lockKey))
    }
}
