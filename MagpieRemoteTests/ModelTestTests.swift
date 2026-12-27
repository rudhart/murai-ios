import Foundation
import XCTest
@testable import MagpieRemote

private final class ModelTestStubConsole: URLProtocol {
    enum Mode {
        case answer(ms: Int)
        case httpError(code: Int, detail: String?)
        case speeds(status: Int, body: String)
    }

    private static let lock = NSLock()
    private static var mode: Mode = .answer(ms: 840)
    private static var recordedRequests: [(method: String, path: String, body: Data?)] = []
    private static var activeTests = 0
    private static var peakActiveTests = 0

    static func reset(_ newMode: Mode = .answer(ms: 840)) {
        lock.lock()
        mode = newMode
        recordedRequests = []
        activeTests = 0
        peakActiveTests = 0
        lock.unlock()
    }

    static var requests: [(method: String, path: String, body: Data?)] {
        lock.lock(); defer { lock.unlock() }
        return recordedRequests
    }

    static var peakConcurrency: Int {
        lock.lock(); defer { lock.unlock() }
        return peakActiveTests
    }

    private static func readBody(_ request: URLRequest) -> Data? {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count > 0 { data.append(buffer, count: count) }
            else { break }
        }
        return data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let address = request.url, address.host == "model-test.invalid" else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let method = request.httpMethod ?? ""
        let path = address.path
        let bodyData = Self.readBody(request)

        Self.lock.lock()
        let currentMode = Self.mode
        if path != "/_magpie/sign-in" {
            Self.recordedRequests.append((method: method, path: path, body: bodyData))
        }
        if path == "/api/provider/test" {
            Self.activeTests += 1
            if Self.activeTests > Self.peakActiveTests { Self.peakActiveTests = Self.activeTests }
        }
        Self.lock.unlock()

        defer {
            if path == "/api/provider/test" {
                Self.lock.lock()
                Self.activeTests = max(0, Self.activeTests - 1)
                Self.lock.unlock()
            }
        }

        var status = 200
        var headers = ["Content-Type": "application/json"]
        var body = "{}"

        if method == "POST", path == "/_magpie/sign-in" {
            status = 303
            headers["Set-Cookie"] = "magpie_web_80=model-test-cookie; Path=/; HttpOnly; Secure"
            body = ""
        } else if method == "POST", path == "/api/provider/test" {
            switch currentMode {
            case let .answer(ms):
                body = #"{"results":[{"ok":true,"ms":\#(ms),"protocol":"openai","model":"example-model"}]}"#
            case let .httpError(code, detail):
                status = code
                if let detail {
                    body = #"{"error":"\#(detail)"}"#
                } else {
                    body = "{}"
                }
            case .speeds:
                status = 404
            }
        } else if method == "GET", path == "/api/model-speeds" {
            if case let .speeds(code, payload) = currentMode {
                status = code
                body = payload
            } else {
                body = "{}"
            }
        } else {
            status = 404
        }

        guard let response = HTTPURLResponse(url: address, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class ModelTestTests: XCTestCase {
    override func setUp() {
        super.setUp()
        ModelTestStubConsole.reset()
    }

    override func tearDown() {
        ModelTestStubConsole.reset()
        super.tearDown()
    }

    private func decode(_ json: String) throws -> MagpieJSON {
        try JSONDecoder().decode(MagpieJSON.self, from: Data(json.utf8))
    }

    private func makeAPI() throws -> MagpieAPI {
        MagpieAPI(
            baseURL: try XCTUnwrap(URL(string: "https://model-test.invalid")),
            webKey: "fixture-key",
            protocolClasses: [ModelTestStubConsole.self]
        )
    }

    func testProjectAnsweredQueuedFailedMissingAndZeroMs() throws {
        let answered = ModelTestResult.project(try decode(#"{"results":[{"ok":true,"ms":840,"protocol":"openai","model":"gpt-fixture"}]}"#))
        XCTAssertEqual(answered, ModelTestResult(outcome: .answered, milliseconds: 840, status: nil, message: nil))

        let zeroMs = ModelTestResult.project(try decode(#"{"results":[{"ok":true,"ms":0}]}"#))
        XCTAssertEqual(zeroMs, ModelTestResult(outcome: .answered, milliseconds: nil, status: nil, message: nil))

        let queuedString = ModelTestResult.project(try decode(#"{"results":[{"ok":false,"ms":120,"queued":"  Waiting\n\tfor worker  "}]}"#))
        XCTAssertEqual(queuedString, ModelTestResult(outcome: .queued, milliseconds: 120, status: nil, message: "Waiting for worker"))

        let queuedBool = ModelTestResult.project(try decode(#"{"results":[{"ok":true,"ms":0,"queued":true}]}"#))
        XCTAssertEqual(queuedBool, ModelTestResult(outcome: .queued, milliseconds: nil, status: nil, message: nil))

        let failedWithStatus = ModelTestResult.project(try decode(#"{"results":[{"ok":false,"ms":510,"status":429,"error":"Rate limit reached"}]}"#))
        XCTAssertEqual(failedWithStatus, ModelTestResult(outcome: .failed, milliseconds: 510, status: 429, message: "Rate limit reached"))

        let failedZeroStatus = ModelTestResult.project(try decode(#"{"results":[{"ok":false,"ms":0,"status":0,"error":"Connection refused"}]}"#))
        XCTAssertEqual(failedZeroStatus, ModelTestResult(outcome: .failed, milliseconds: nil, status: nil, message: "Connection refused"))

        let missingResults = ModelTestResult.project(try decode(#"{}"#))
        XCTAssertEqual(missingResults, ModelTestResult(outcome: .failed, milliseconds: nil, status: nil, message: "No answer came back."))

        let emptyResults = ModelTestResult.project(try decode(#"{"results":[]}"#))
        XCTAssertEqual(emptyResults, ModelTestResult(outcome: .failed, milliseconds: nil, status: nil, message: "No answer came back."))

        let missingOK = ModelTestResult.project(try decode(#"{"results":[{"ms":100}]}"#))
        XCTAssertEqual(missingOK, ModelTestResult(outcome: .failed, milliseconds: nil, status: nil, message: "No answer came back."))
    }

    func testExactRequestBodyWithAndWithoutAccount() async throws {
        XCTAssertEqual(
            ModelTestResult.requestBody(provider: "acme", model: "model-a"),
            .object(["id": .string("acme"), "test": .array([.string("model-a")])])
        )
        XCTAssertEqual(
            ModelTestResult.requestBody(provider: "acme", model: "model-a", account: ""),
            .object(["id": .string("acme"), "test": .array([.string("model-a")])])
        )
        XCTAssertEqual(
            ModelTestResult.requestBody(provider: "acme", model: "model-a", account: "acct-7"),
            .object(["id": .string("acme"), "test": .array([.string("model-a")]), "account": .string("acct-7")])
        )

        let api = try makeAPI()
        let first = await ModelTestResult.run(api, provider: "acme", model: "model-a")
        XCTAssertEqual(first, ModelTestResult(outcome: .answered, milliseconds: 840))

        let second = await ModelTestResult.run(api, provider: "acme", model: "model-a", account: "")
        XCTAssertEqual(second, ModelTestResult(outcome: .answered, milliseconds: 840))

        let third = await ModelTestResult.run(api, provider: "acme", model: "model-b", account: "acct-7")
        XCTAssertEqual(third, ModelTestResult(outcome: .answered, milliseconds: 840))

        let recorded = ModelTestStubConsole.requests
        XCTAssertEqual(recorded.count, 3)

        for entry in recorded {
            XCTAssertEqual(entry.method, "POST")
            XCTAssertEqual(entry.path, "/api/provider/test")
        }

        let body1 = try JSONDecoder().decode(MagpieJSON.self, from: try XCTUnwrap(recorded[0].body))
        XCTAssertEqual(body1, .object(["id": .string("acme"), "test": .array([.string("model-a")])]))
        XCTAssertEqual(body1["account"], .null)

        let body2 = try JSONDecoder().decode(MagpieJSON.self, from: try XCTUnwrap(recorded[1].body))
        XCTAssertEqual(body2, .object(["id": .string("acme"), "test": .array([.string("model-a")])]))
        XCTAssertEqual(body2["account"], .null)

        let body3 = try JSONDecoder().decode(MagpieJSON.self, from: try XCTUnwrap(recorded[2].body))
        XCTAssertEqual(body3, .object(["id": .string("acme"), "test": .array([.string("model-b")]), "account": .string("acct-7")]))

        await api.disconnect()
    }

    func testRunPreservesHTTPStatusAndHonorsCancellation() async throws {
        ModelTestStubConsole.reset(.httpError(code: 429, detail: "Too many requests"))
        let api = try makeAPI()
        let failed = await ModelTestResult.run(api, provider: "acme", model: "model-a")
        XCTAssertEqual(failed, ModelTestResult(outcome: .failed, status: 429, message: "Too many requests"))

        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        let task = Task<ModelTestResult?, Never> {
            for await _ in stream {}
            return await ModelTestResult.run(api, provider: "acme", model: "model-a")
        }
        task.cancel()
        continuation.finish()
        let cancelled = await task.value
        XCTAssertNil(cancelled)
        await api.disconnect()
    }

    func testMillisecondFormatting() {
        XCTAssertEqual(ModelTestResult.formatMilliseconds(-10), "0 ms")
        XCTAssertEqual(ModelTestResult.formatMilliseconds(0), "0 ms")
        XCTAssertEqual(ModelTestResult.formatMilliseconds(1), "1 ms")
        XCTAssertEqual(ModelTestResult.formatMilliseconds(840), "840 ms")
        XCTAssertEqual(ModelTestResult.formatMilliseconds(999), "999 ms")
        XCTAssertEqual(ModelTestResult.formatMilliseconds(1000), "1.0 s")
        XCTAssertEqual(ModelTestResult.formatMilliseconds(1049), "1.0 s")
        XCTAssertEqual(ModelTestResult.formatMilliseconds(1050), "1.1 s")
        XCTAssertEqual(ModelTestResult.formatMilliseconds(1100), "1.1 s")
        XCTAssertEqual(ModelTestResult.formatMilliseconds(2400), "2.4 s")
        XCTAssertEqual(ModelTestResult.formatMilliseconds(12340), "12.3 s")
    }

    func testResultAndBatchSummaryFormatting() {
        XCTAssertEqual(ModelTestResult(outcome: .answered, milliseconds: 840).summary(), "Answered in 840 ms")
        XCTAssertEqual(ModelTestResult(outcome: .answered, milliseconds: 2400).summary(), "Answered in 2.4 s")
        XCTAssertEqual(ModelTestResult(outcome: .answered, milliseconds: nil).summary(), "Answered")

        XCTAssertEqual(ModelTestResult(outcome: .queued).summary(), "Queued by the provider")
        XCTAssertEqual(ModelTestResult(outcome: .queued, message: "queued").summary(), "Queued by the provider")
        XCTAssertEqual(ModelTestResult(outcome: .queued, message: "Batch lane").summary(), "Queued by the provider · Batch lane")

        XCTAssertEqual(
            ModelTestResult(outcome: .failed, status: 429, message: "Rate limited").summary(),
            "Failed · HTTP 429 · Rate limited"
        )
        XCTAssertEqual(ModelTestResult(outcome: .failed, status: 502).summary(), "Failed · HTTP 502")
        XCTAssertEqual(ModelTestResult(outcome: .failed, message: "No answer came back.").summary(), "Failed · No answer came back.")
        XCTAssertEqual(
            ModelTestResult(outcome: .failed, status: 403, message: "Quota empty for alice@example.com").summary(hideAccounts: true),
            "Failed · HTTP 403 · Quota empty for a•••e"
        )

        XCTAssertNil(ModelTestResult.batchSummary([]))
        let nineAndOne = Array(repeating: ModelTestResult(outcome: .answered, milliseconds: 500), count: 9)
            + [ModelTestResult(outcome: .failed, status: 429)]
        XCTAssertEqual(ModelTestResult.batchSummary(nineAndOne), "9 answered · 1 failed")

        let mixed = [
            ModelTestResult(outcome: .answered, milliseconds: 300),
            ModelTestResult(outcome: .queued),
            ModelTestResult(outcome: .failed, status: 500)
        ]
        XCTAssertEqual(ModelTestResult.batchSummary(mixed), "1 answered · 1 queued · 1 failed")
    }

    func testSpeedParsingAndFormatting() throws {
        let doc = try decode(#"""
        {
            "acme/fast": { "ttft": 1100, "tps": 234, "n": 205 },
            "acme/single": { "ttft": 840, "n": 1 },
            "acme/slow": { "tps": 4.2 },
            "acme/whole": { "tps": 5.0 },
            "acme/empty": { "ttft": 0, "tps": 0, "n": 0 },
            "acme/bad": "not-an-object"
        }
        """#)
        let parsed = ModelSpeed.parseAll(doc)

        XCTAssertEqual(parsed["acme/fast"]?.summary, "First token 1.1 s · 234 tok/s · 205 replies this week")
        XCTAssertEqual(parsed["acme/single"]?.summary, "First token 840 ms · 1 reply this week")
        XCTAssertEqual(parsed["acme/slow"]?.summary, "4.2 tok/s")
        XCTAssertEqual(parsed["acme/whole"]?.summary, "5 tok/s")
        XCTAssertNil(parsed["acme/empty"])
        XCTAssertNil(parsed["acme/bad"])

        XCTAssertTrue(ModelSpeed.parseAll(.null).isEmpty)
        XCTAssertTrue(ModelSpeed.parseAll(.array([])).isEmpty)
        XCTAssertNil(ModelSpeed.formatTokensPerSecond(0))
        XCTAssertNil(ModelSpeed.formatTokensPerSecond(-5))
        XCTAssertEqual(ModelSpeed.formatTokensPerSecond(9.96), "10 tok/s")
    }

    @MainActor
    func testSpeedLoadingFailureClearsGracefullyAndBatchRunsWithinLimit() async throws {
        ModelTestStubConsole.reset(.speeds(status: 200, body: #"{"acme/m1":{"ttft":1100,"tps":234,"n":205}}"#))
        let api = try makeAPI()
        let tester = ProviderModelTester()

        await tester.loadSpeeds(api: api)
        XCTAssertEqual(tester.speeds["acme/m1"]?.summary, "First token 1.1 s · 234 tok/s · 205 replies this week")

        ModelTestStubConsole.reset(.speeds(status: 500, body: #"{"error":"unavailable"}"#))
        await tester.loadSpeeds(api: api)
        XCTAssertTrue(tester.speeds.isEmpty)

        ModelTestStubConsole.reset(.answer(ms: 620))
        tester.testAll(api: api, provider: "acme", models: ["m1", "m2", "m3", "m4", "m5", "m2"])
        for _ in 0..<200 where tester.batchActive {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(tester.batchActive)
        XCTAssertEqual(tester.results.count, 5)
        XCTAssertEqual(ModelTestStubConsole.requests.count, 5)
        XCTAssertEqual(tester.results["m1"]?.milliseconds, 620)
        XCTAssertTrue(tester.running.isEmpty)
        XCTAssertLessThanOrEqual(ModelTestStubConsole.peakConcurrency, 3)

        await api.disconnect()
    }

    func testUnavailableReasonAndTestAllConfirmationCopy() {
        let enabled = ManageEntry(id: "p", title: "Acme", subtitle: "2 models", status: "Enabled")
        let paused = ManageEntry(id: "p", title: "Acme", subtitle: "2 models", status: "Paused")
        let normalLines = [ManageLine(id: "m1", title: "M1", exposed: true)]
        let blockedLines = [
            ManageLine(id: "m1", title: "M1", exposed: true, modelTest: "CLI provider cannot test models one by one."),
            ManageLine(id: "m2", title: "M2", exposed: false, modelTest: "CLI provider cannot test models one by one.")
        ]

        XCTAssertNil(ProviderModelsView.testUnavailableReason(entry: enabled, lines: normalLines))
        XCTAssertEqual(
            ProviderModelsView.testUnavailableReason(entry: paused, lines: normalLines),
            "This provider is paused. Resume it to test its models."
        )
        XCTAssertEqual(
            ProviderModelsView.testUnavailableReason(entry: enabled, lines: blockedLines),
            "CLI provider cannot test models one by one."
        )
        XCTAssertEqual(
            ProviderModelsView.testUnavailableReason(entry: paused, lines: blockedLines),
            "This provider is paused. CLI provider cannot test models one by one."
        )
        XCTAssertEqual(
            ProviderModelsView.testAllMessage(count: 4),
            "Sends one tiny real request to each of 4 models and may use a little quota or cost."
        )
        XCTAssertEqual(
            ProviderModelsView.testAllMessage(count: 1),
            "Sends one tiny real request to 1 model and may use a little quota or cost."
        )
    }
}
