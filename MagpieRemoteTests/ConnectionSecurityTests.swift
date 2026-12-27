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

final class ConnectionSecurityTests: XCTestCase {
    private let address = "https://magpie-security.invalid:8443/admin"
    @MainActor private func store(vault: FixtureVault, defaults: UserDefaults) -> ConnectionStore {
        ConnectionStore(vault: vault, defaults: defaults, makeAPI: {
            MagpieAPI(baseURL: $0, webKey: $1, protocolClasses: [SecurityFixtureConsole.self])
        })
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
}
