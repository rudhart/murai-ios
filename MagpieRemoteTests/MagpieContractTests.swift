import Foundation
import UIKit
import XCTest
@testable import MagpieRemote

/// Every request in these tests is intercepted. No live host or Web Key is needed.
private final class TestConsole: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let address = request.url, address.host == "unit.invalid" else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        var status = 200
        var headers = ["Content-Type": "application/json"]
        var body = "{}"
        switch (request.httpMethod ?? "", address.path) {
        case ("POST", "/_magpie/sign-in"):
            // The native client accepts the session from the redirect, not its destination.
            status = 303
            headers["Set-Cookie"] = "magpie_web_80=test-only; Path=/; HttpOnly; Secure"
        case ("GET", "/api/state"):
            let hasSession = request.value(forHTTPHeaderField: "Cookie")?.contains("magpie_web_80=test-only") == true
            body = hasSession ? #"{"name":"Test console","rows":[1,true,null]}"# : "{}"
            if !hasSession { status = 401 }
        case ("GET", "/icons/cloud.svg"), ("GET", "/api/icons/upload.svg"):
            if request.value(forHTTPHeaderField: "Cookie") != "magpie_web_80=test-only" { status = 401 }
            if request.value(forHTTPHeaderField: "Accept") != "image/*" { status = 406 }
            headers["Content-Type"] = "image/svg+xml; charset=utf-8"
            body = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><circle cx="4" cy="4" r="3"/></svg>"#
        case ("GET", "/icons/login.svg"):
            headers["Content-Type"] = "text/html"
        case ("GET", "/api/icons/large.png"):
            headers["Content-Type"] = "image/png"
            body = String(repeating: "x", count: 1024 * 1024 + 1)
        case ("GET", "/api/icons/declared.png"):
            headers["Content-Type"] = "image/png"
            headers["Content-Length"] = "1048577"
        case ("POST", "/api/canned-failure"):
            status = 503
        case ("POST", "/api/json-error"):
            status = 400
            body = #"{"error":"  Duplicate   name\n\tfor group  "}"#
        case ("POST", "/api/long-error"):
            status = 422
            body = #"{"error":""# + String(repeating: "a", count: 350) + #""}"#
        case ("POST", "/api/nonstring-error"):
            status = 400
            body = #"{"error":42}"#
        case ("POST", "/api/html-error"):
            status = 502
            headers["Content-Type"] = "text/html"
            body = #"{"error":"should be ignored"}"#
        case ("POST", "/api/unauthorized-json"):
            status = 401
            body = #"{"error":"expired session"}"#
        case ("GET", "/api/usage/quotas"):
            headers["X-Magpie-Reading"] = "1"
            body = "[]"
        case ("POST", "/api/provider/models"):
            let hasSession = request.value(forHTTPHeaderField: "Cookie")?.contains("magpie_web_80=test-only") == true
            body = hasSession ? #"{"count":3,"change":{"added":["m3"],"removed":[]}}"# : "{}"
            if !hasSession { status = 401 }
        case ("GET", "/api/model-speeds"):
            let hasSession = request.value(forHTTPHeaderField: "Cookie")?.contains("magpie_web_80=test-only") == true
            body = hasSession ? #"{"acme/m1":{"ttft":900,"tps":120.5,"n":14}}"# : "{}"
            if !hasSession { status = 401 }
        case ("GET", "/api/gateway/trace"):
            // Only a request that asks to wait, and is given time to, hears of the change.
            let waits = address.query == "after=5&wait=1" && request.timeoutInterval == 35
            body = waits ? #"{"mine":true,"seq":6,"ids":[1,2],"routes":[{"id":2,"done":false}]}"#
                : address.query == nil ? #"{"mine":true,"seq":5,"ids":[1],"routes":[{"id":1,"done":true,"status":200}]}"# : "{}"
        case ("GET", "/api/timeout"):
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return
        case ("GET", "/api/tls"):
            client?.urlProtocol(self, didFailWithError: URLError(.serverCertificateUntrusted)); return
        case ("GET", "/api/offline"):
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return
        case ("GET", "/api/wrong-content-type"):
            headers["Content-Type"] = "text/html"; body = "<html>sign in</html>"
        default:
            status = 404
        }
        guard let response = HTTPURLResponse(url: address, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class MagpieContractTests: XCTestCase {
    private func api() throws -> MagpieAPI {
        MagpieAPI(baseURL: try XCTUnwrap(URL(string: "https://unit.invalid")), webKey: "test-only", protocolClasses: [TestConsole.self])
    }

    func testJSONRoundTripAndMissingKeys() throws {
        let value = try JSONDecoder().decode(MagpieJSON.self, from: Data(#"{"list":[1,true,null,"A"]}"#.utf8))
        XCTAssertEqual(value["list"][0].intValue, 1)
        XCTAssertEqual(value["list"][1].boolValue, true)
        XCTAssertEqual(value["list"][-1], .null)
        XCTAssertEqual(value["list"][99], .null)
        XCTAssertEqual(value["absent"], .null)
        XCTAssertEqual(try JSONDecoder().decode(MagpieJSON.self, from: JSONEncoder().encode(value)), value)
    }

    func testOverviewPreservesUnknownsAndCounts() throws {
        let summary = try PoolSummary(.object(["calls": .number(3), "models": .array([
            .object(["name": .string("Fixture"), "calls": .number(3)]),
            .object(["name": .string("Unused"), "calls": .number(0)])
        ])]))
        XCTAssertEqual(summary.calls, 3)
        XCTAssertNil(summary.errors)
        XCTAssertNil(summary.cost)
        XCTAssertNil(summary.tokens)
        XCTAssertEqual(summary.busiest.map(\.name), ["Fixture"])
        XCTAssertThrowsError(try PoolSummary(.object([:])))
    }

    func testFractionalAndWholeSecondTimestamps() throws {
        let whole = try XCTUnwrap(InsightFormat.date("2025-05-29T00:00:00Z"))
        let fractional = try XCTUnwrap(InsightFormat.date("2025-05-29T00:00:00.250Z"))
        XCTAssertEqual(fractional.timeIntervalSince(whole), 0.25, accuracy: 0.001)
        XCTAssertNil(InsightFormat.date(nil))
    }

    func testTransportPolicy() throws {
        for raw in ["https://unit.invalid", "http://localhost:8390"] {
            XCTAssertTrue(MagpieAPI.isPermittedBase(try XCTUnwrap(URL(string: raw))))
        }
        for raw in ["http://unit.invalid", "https://u:p@unit.invalid", "https://unit.invalid/?key=bad", "https://unit.invalid/#bad"] {
            XCTAssertFalse(MagpieAPI.isPermittedBase(try XCTUnwrap(URL(string: raw))))
        }
    }

    func testMockSignInAndState() async throws {
        let client = try api()
        let result = try await client.get("/api/state")
        XCTAssertEqual(result["name"].stringValue, "Test console")
        await client.disconnect()
        do {
            _ = try await client.get("/api/state")
            XCTFail("Disconnected client should not service reads")
        } catch let error as MagpieAPIError {
            XCTAssertEqual(error, .disconnected)
        }
    }

    func testInvalidEndpointIsRejected() async throws {
        let client = try api()
        do {
            _ = try await client.get("/api/../outside")
            XCTFail("Invalid route should never reach the transport")
        } catch let error as MagpieAPIError {
            XCTAssertEqual(error, .invalidRoute)
        }
        await client.disconnect()
    }

    func testImageReadsUseSessionAndRestrictRoutesAndReplies() async throws {
        let client = try api()
        for path in ["/icons/cloud.svg", "/api/icons/upload.svg"] {
            let image = try await client.image(path)
            XCTAssertEqual(image.mime, "image/svg+xml")
            XCTAssertTrue(image.data.starts(with: "<svg".utf8))
        }
        let rejected: [(String, MagpieAPIError)] = [
            ("/api/state", .invalidRoute), ("/_magpie/sign-in", .invalidRoute),
            ("/icons/../state", .invalidRoute), ("/api/icons/a/b", .invalidRoute),
            ("/api/icons-other/x", .invalidRoute), ("/icons/login.svg", .unexpectedReply),
            ("/api/icons/large.png", .tooLarge), ("/api/icons/declared.png", .tooLarge)
        ]
        for (path, expected) in rejected {
            do {
                _ = try await client.image(path)
                XCTFail("Unexpected image response for \(path)")
            } catch let error as MagpieAPIError { XCTAssertEqual(error, expected, path) }
        }
        do {
            _ = try await client.get("/icons/cloud.svg")
            XCTFail("JSON reads must stay under /api/")
        } catch let error as MagpieAPIError { XCTAssertEqual(error, .invalidRoute) }
        await client.disconnect()
    }

    func testLogoSharingIsScopedToOneConnection() async throws {
        let client = try api()
        async let first = client.providerLogo("cloud")
        async let second = client.providerLogo("cloud")
        let (a, b) = await (first, second)
        let logo = try XCTUnwrap(a)
        XCTAssertTrue(logo === b)
        let cached = await client.providerLogo("cloud")
        XCTAssertTrue(logo === cached)
        await client.disconnect()
        let closed = await client.providerLogo("cloud")
        XCTAssertNil(closed)
        let other = try api()
        let fresh = await other.providerLogo("cloud")
        XCTAssertNotNil(fresh)
        XCTAssertFalse(logo === fresh)
        await other.disconnect()
    }

    func testContentTypeAndServerErrors() async throws {
        let client = try api()
        do {
            _ = try await client.get("/api/wrong-content-type")
            XCTFail("HTML should not be decoded as Magpie data")
        } catch let error as MagpieAPIError {
            XCTAssertEqual(error, .notJSON)
        }
        do {
            _ = try await client.post("/api/canned-failure", body: .object([:]))
            XCTFail("Unsuccessful mutation must not appear successful")
        } catch let error as MagpieAPIError {
            XCTAssertEqual(error, .http(503))
        }
        await client.disconnect()
    }

    func testSafeTypedTransportFailures() async throws {
        let client = try api()
        let pairs: [(String, MagpieAPIError)] = [("/api/timeout", .timeout), ("/api/tls", .tls), ("/api/offline", .offline)]
        for (path, expected) in pairs {
            do {
                _ = try await client.get(path)
                XCTFail("Expected a transport error")
            } catch let error as MagpieAPIError { XCTAssertEqual(error, expected) }
        }
        await client.disconnect()
    }

    func testQuotaReadModesAndMetadata() async throws {
        let client = try api()
        let response = try await client.getWithMetadata("/api/usage/quotas", query: QuotaReadMode.open.query)
        XCTAssertTrue(response.quotaReading)
        XCTAssertEqual(response.value, .array([]))
        XCTAssertEqual(QuotaReadMode.open.query, [.init(name: "open", value: "1")])
        XCTAssertEqual(QuotaReadMode.refresh.query, [.init(name: "asked", value: "1")])
        XCTAssertEqual(QuotaReadMode.refreshAll.query, [.init(name: "asked", value: "1"), .init(name: "all", value: "1")])
        XCTAssertTrue(QuotaReadMode.followUp.query.isEmpty)
        await client.disconnect()
    }

    func testQuotaTextBalanceAndResetAreNotMeasuredZero() throws {
        let raw = try JSONDecoder().decode(MagpieJSON.self, from: Data(#"""
        [{"provider":"fixture","name":"Fixture","asOf":"2026-01-01T00:00:00Z",
          "windows":[{"name":"Text","text":true,"used":0,"display":"1k / 2k"},
                     {"name":"Balance","balance":3,"used":0,"balanceText":"$3 left"},
                     {"name":"Reset","used":0,"notReadSince":"2026-01-01T00:00:00Z","resetsAt":"2026-01-02T00:00:00Z"},
                     {"name":"Unlimited","used":0,"unlimited":true},
                     {"name":"Weekly","used":0,"resetsAt":"2026-01-07T00:00:00Z"}]}]
        """#.utf8))
        let result = try QuotaSnapshot(raw)
        let card = try XCTUnwrap(result.cards.first)
        XCTAssertTrue(card.cached)
        XCTAssertNotNil(card.readAt)
        XCTAssertEqual(card.windows.map(\.reading), [.text("1k / 2k"), .text("$3 left"), .unmeasured, .unlimited, .percentage(0)])
        let now = try XCTUnwrap(InsightFormat.date("2026-01-03T00:00:00Z"))
        XCTAssertEqual(result.nextReportedReset(after: now)?.window, "Weekly")
        XCTAssertThrowsError(try QuotaSnapshot(.array([.string("bad row")])))
    }

    func testTokenTotalMatchesTheWebConsole() throws {
        let summary = try PoolSummary(.object(["calls": .number(76), "input": .number(212_296), "output": .number(16_834), "cache_read": .number(610_176)]))
        XCTAssertEqual(summary.tokens, 229_130)
        XCTAssertEqual(summary.cacheRead, 610_176)
        XCTAssertEqual(InsightPeriod.allCases.map(\.rawValue), ["today", "7d", "30d"])
    }

    func testUsageBucketsAndSavings() throws {
        let raw = try JSONDecoder().decode(MagpieJSON.self, from: Data(#"{"calls":1,"series":[{"time":"2026-12-26T00:00:00+07:00","input":10,"output":5},{"time":"2026-12-27T00:00:00+07:00"},{"label":"no time"}]}"#.utf8))
        XCTAssertEqual(try PoolSummary(raw).buckets.map(\.tokens), [15, 0])
        let savings = try XCTUnwrap(RoutingSavings(.object(["cost": .number(5.28), "alone": .number(8.97)])))
        XCTAssertEqual(savings.saved, 3.69, accuracy: 0.001)
        XCTAssertEqual(savings.percent, 0.411, accuracy: 0.001)
        XCTAssertNil(RoutingSavings(.object(["cost": .number(2), "alone": .number(1)])))
        XCTAssertNil(RoutingSavings(.object([:])))
    }

    func testQuotaCardExplainsFailureExpiryAndCheckin() throws {
        let raw = try JSONDecoder().decode(MagpieJSON.self, from: Data(#"[{"name":"Awan","plan":"Free plan","until":"9999-12-31T00:00:00Z","error":"HTTP 403\n not authorized","checkin":{"at":"2026-12-15T03:59:37Z","outcome":"claimed"},"windows":[{"name":"Credits","used":1.04,"display":"2.6 / 250","runsOut":27.4,"runsOutAt":"2026-12-27T21:58:36Z"}]},{"name":"Cerah","windows":[]}]"#.utf8))
        let cards = try QuotaSnapshot(raw).cards
        XCTAssertEqual(cards[0].plan, "Free plan")
        XCTAssertEqual(cards[0].problem, "HTTP 403 not authorized")
        XCTAssertNil(cards[0].paidUntil)
        XCTAssertEqual(cards[0].checkinOutcome, "Claimed")
        XCTAssertNotNil(cards[0].checkinAt)
        XCTAssertEqual(cards[0].windows[0].reading, .percentage(1.04))
        XCTAssertEqual(cards[0].windows[0].amount, "2.6 / 250")
        XCTAssertEqual(cards[0].windows[0].expiring, 27.4)
        XCTAssertNotNil(cards[0].windows[0].expiresAt)
        XCTAssertNil(cards[1].problem); XCTAssertNil(cards[1].checkinOutcome); XCTAssertNil(cards[1].plan)
    }

    /// The app has no language switch: iOS picks from these.
    func testLanguageFollowsTheDevice() throws {
        let offered = Bundle.main.localizations.filter { $0 != "Base" }
        XCTAssertEqual(Bundle.preferredLocalizations(from: offered, forPreferences: ["id-ID", "en-US"]).first, "id")
        XCTAssertEqual(Bundle.preferredLocalizations(from: offered, forPreferences: ["en-GB", "id-ID"]).first, "en")
        XCTAssertEqual(Bundle.main.developmentLocalization, "en")
        let indonesian = try XCTUnwrap(Bundle.main.path(forResource: "id", ofType: "lproj").flatMap(Bundle.init(path:)))
        XCTAssertEqual(indonesian.localizedString(forKey: "Overview", value: nil, table: nil), "Ringkasan")
    }

    func testUnreadWarningAndMatchingScope() throws {
        let raw = try JSONDecoder().decode(MagpieJSON.self, from: Data(#"{"calls":2,"models":[],"unread":"private/server/path","rows":[{"model":"Fixture"}],"total":3}"#.utf8))
        let summary = try PoolSummary(raw)
        let ledger = try LedgerPage(raw, offset: 0, limit: 1)
        XCTAssertTrue(summary.partial)
        XCTAssertTrue(ledger.partial)
        XCTAssertTrue(ledger.canAdvance(limit: 1))
        XCTAssertEqual(InsightScope.gateway.query, .init(name: "via", value: "through"))
        XCTAssertEqual(InsightScope.all.query, .init(name: "via", value: "all"))
        XCTAssertFalse(try PoolSummary(.object(["calls": .number(0)])).partial)
        XCTAssertThrowsError(try LedgerPage(.object(["rows": .array([.null])]), offset: 0, limit: 30))
    }

    func testSessionPrefixMergePreservesStableIDsAndDoesNotRetainRemovedRows() throws {
        func row(_ id: String, title: String) -> MagpieJSON {
            .object(["agent": .string("codex"), "id": .string(id), "title": .string(title)])
        }
        let first = try SessionListPage(.object(["sessions": .array([row("a", title: "Old"), row("b", title: "B")])]), limit: 1)
        XCTAssertTrue(first.hasMore)
        var sessions = first.rows
        let stableID = sessions.first?.id
        let next = try SessionListPage(.object(["sessions": .array([row("a", title: "New"), row("b", title: "B")])]), limit: 2)
        next.merge(into: &sessions)
        XCTAssertFalse(next.hasMore)
        XCTAssertEqual(sessions.first?.id, stableID)
        XCTAssertEqual(sessions.map(\.title), ["New", "B"])
        let reordered = try SessionListPage(.object(["sessions": .array([row("c", title: "C"), row("a", title: "A")])]), limit: 2)
        reordered.merge(into: &sessions)
        XCTAssertEqual(sessions.map(\.sessionID), ["c", "a"])
        XCTAssertThrowsError(try SessionListPage(.object(["sessions": .array([.null])]), limit: 2))
    }

    func testNon2xxJSONErrorExtractionSanitizationAnd401Behavior() async throws {
        let client = try api()
        do {
            _ = try await client.post("/api/json-error")
            XCTFail("Expected HTTP 400 error")
        } catch let error as MagpieAPIError {
            XCTAssertEqual(error, .http(400, detail: "Duplicate name for group"))
            XCTAssertEqual(error.serverError, "Duplicate name for group")
            XCTAssertEqual(error.errorDescription, "Magpie returned HTTP 400.")
        }
        do {
            _ = try await client.post("/api/long-error")
            XCTFail("Expected HTTP 422 error")
        } catch let error as MagpieAPIError {
            XCTAssertEqual(error.serverError, String(repeating: "a", count: 300))
        }
        do {
            _ = try await client.post("/api/nonstring-error")
            XCTFail("Expected HTTP 400 error")
        } catch let error as MagpieAPIError {
            XCTAssertEqual(error, .http(400))
            XCTAssertNil(error.serverError)
        }
        do {
            _ = try await client.post("/api/html-error")
            XCTFail("Expected HTTP 502 error")
        } catch let error as MagpieAPIError {
            XCTAssertEqual(error, .http(502))
            XCTAssertNil(error.serverError)
        }
        do {
            _ = try await client.post("/api/unauthorized-json")
            XCTFail("Expected signIn error for 401")
        } catch let error as MagpieAPIError {
            XCTAssertEqual(error, .signIn)
        }
        await client.disconnect()
    }

    func testLedgerEntryExplanationsForRetriesProbesAndFailures() throws {
        func entry(_ json: String) throws -> LedgerEntry {
            let raw = try JSONDecoder().decode(MagpieJSON.self, from: Data(json.utf8))
            return LedgerEntry(index: 0, raw: raw)
        }

        let ok = try entry(#"{"model":"m","provider":"p","status":200,"tries":1}"#)
        XCTAssertFalse(ok.isFailed)
        XCTAssertNil(ok.explanation)

        let retried = try entry(#"{"model":"m","provider":"p","status":200,"tries":2}"#)
        XCTAssertFalse(retried.isFailed)
        XCTAssertEqual(retried.explanation, "Answered after a retry")

        let probe401 = try entry(#"{"model":"m","provider":"p","status":401,"kind":"model_list","source":"probe"}"#)
        XCTAssertTrue(probe401.isFailed)
        XCTAssertTrue(probe401.isMagpieCheck)
        XCTAssertEqual(probe401.checkDescription, "Model list check")
        XCTAssertEqual(probe401.explanation, "Magpie’s check of the provider’s model list · HTTP 401")

        let probe405 = try entry(#"{"model":"m","provider":"p","status":405,"kind":"model_list"}"#)
        XCTAssertTrue(probe405.isFailed)
        XCTAssertTrue(probe405.isMagpieCheck)
        XCTAssertEqual(probe405.explanation, "Magpie’s check of the provider’s model list · HTTP 405")

        let noReply = try entry(#"{"model":"m","provider":"p","status":0,"err":"dial tcp: i/o timeout"}"#)
        XCTAssertTrue(noReply.isFailed)
        XCTAssertEqual(noReply.explanation, "Never connected (no HTTP reply): dial tcp: i/o timeout")

        let handedOn = try entry(#"{"model":"m","provider":"p","status":502,"handed_on":true}"#)
        XCTAssertTrue(handedOn.isFailed)
        XCTAssertTrue(handedOn.handedOn)
        XCTAssertEqual(handedOn.explanation, "HTTP 502 · handed to next provider")

        let upstream = try entry(#"{"model":"m","provider":"p","status":503,"upstream_status":429,"handed_on":true,"tries":2,"err":"rate limit\nretry later"}"#)
        XCTAssertEqual(upstream.explanation, "HTTP 503 (upstream 429) · handed to next provider · 2 attempts: rate limit\nretry later")
        XCTAssertEqual(upstream.listExplanation, "HTTP 503 (upstream 429) · handed to next provider · 2 attempts: rate limit retry later")
    }

    func testLiveTraceWaitsForTheNextChange() async throws {
        let client = try api()
        let first = try await RoutingSnapshot.load(client)
        XCTAssertEqual(first.routes.map(\.id), [1])
        let next = try await RoutingSnapshot.load(client, after: first)
        XCTAssertEqual(next.routes.map(\.id), [2, 1])
        XCTAssertEqual(next.seq, 6)
        await client.disconnect()
    }

    func testPatientPostAndModelSpeedsUseAuthenticatedSession() async throws {
        let client = try api()
        let fetched = try await client.post("/api/provider/models", body: .object(["id": .string("acme")]), patient: true)
        XCTAssertEqual(fetched["count"].intValue, 3)

        let speeds = try await client.get("/api/model-speeds")
        XCTAssertEqual(speeds["acme/m1"]["ttft"].intValue, 900)
        XCTAssertEqual(speeds["acme/m1"]["n"].intValue, 14)
        await client.disconnect()
    }

}
