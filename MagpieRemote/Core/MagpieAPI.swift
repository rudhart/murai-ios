import Foundation
import UIKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A small JSON value for Magpie's independently versioned web API.
/// Missing keys and out-of-range indexes deliberately resolve to JSON null.
enum MagpieJSON: Codable, Equatable, Sendable {
    case object([String: MagpieJSON]), array([MagpieJSON]), string(String), number(Double), bool(Bool), null

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let v = try? value.decode(Bool.self) { self = .bool(v) }
        else if let v = try? value.decode(Double.self) { self = .number(v) }
        else if let v = try? value.decode(String.self) { self = .string(v) }
        else if let v = try? value.decode([MagpieJSON].self) { self = .array(v) }
        else { self = .object(try value.decode([String: MagpieJSON].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var out = encoder.singleValueContainer()
        switch self {
        case let .object(v): try out.encode(v)
        case let .array(v): try out.encode(v)
        case let .string(v): try out.encode(v)
        case let .number(v): try out.encode(v)
        case let .bool(v): try out.encode(v)
        case .null: try out.encodeNil()
        }
    }

    subscript(_ key: String) -> Self { objectValue?[key] ?? .null }
    subscript(_ index: Int) -> Self {
        guard let list = arrayValue, list.indices.contains(index) else { return .null }
        return list[index]
    }
    var objectValue: [String: Self]? { if case let .object(v) = self { return v }; return nil }
    var arrayValue: [Self]? { if case let .array(v) = self { return v }; return nil }
    var stringValue: String? { if case let .string(v) = self { return v }; return nil }
    var doubleValue: Double? { if case let .number(v) = self { return v }; return nil }
    var intValue: Int? { doubleValue.flatMap { Int(exactly: $0) } }
    var boolValue: Bool? { if case let .bool(v) = self { return v }; return nil }
}

enum MagpieAPIError: Error, LocalizedError, Equatable {
    case unsafeAddress, invalidRoute, disconnected, signIn, notJSON, unexpectedReply, tooLarge, network, offline, timeout, tls
    case http(Int, detail: String? = nil)

    var serverError: String? {
        if case let .http(_, detail) = self { return detail }
        return nil
    }

    static func sanitizedServerError(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let collapsed = raw.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        if collapsed.count <= 300 { return collapsed }
        return String(collapsed.prefix(300)).trimmingCharacters(in: .whitespaces)
    }

    var errorDescription: String? {
        switch self {
        case .unsafeAddress: return String(localized: "Use an HTTPS Magpie web address, or HTTP on the loopback interface.")
        case .invalidRoute: return String(localized: "This Magpie endpoint is not valid.")
        case .disconnected: return String(localized: "This connection was closed.")
        case .signIn: return String(localized: "Magpie did not accept this Web Key. Use the key for Magpie Web, not a gateway API key.")
        case .notJSON: return String(localized: "Expected Magpie JSON. Check the web address, Web Key, and any reverse-proxy sign-in.")
        case .unexpectedReply: return String(localized: "The server did not return a valid Magpie response.")
        case .tooLarge: return String(localized: "The server response exceeded the mobile limit. Try a smaller range.")
        case .network: return String(localized: "Cannot reach Magpie securely. Check the address, certificate, and network.")
        case .offline: return String(localized: "Server unreachable. Check the address, network or VPN, then retry.")
        case .timeout: return String(localized: "The server took too long to respond. Refresh before repeating a change.")
        case .tls: return String(localized: "Secure connection failed. Use a certificate trusted by this device.")
        case let .http(code, _): return String(localized: "Magpie returned HTTP \(code).")
        }
    }

    // Do not propagate request URLs or certificate details from Foundation.
    static func transportError(_ error: Error) -> MagpieAPIError {
        guard let url = error as? URLError else { return .network }
        switch url.code {
        case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost,
             .networkConnectionLost, .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed:
            return .offline
        case .timedOut: return .timeout
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
             .serverCertificateHasBadDate, .serverCertificateNotYetValid,
             .clientCertificateRejected, .clientCertificateRequired:
            return .tls
        default: return .network
        }
    }
}

/// Only the response metadata needed by views. Never expose Set-Cookie or an
/// arbitrary header dictionary to the state layer.
struct MagpieRead: Sendable {
    let value: MagpieJSON
    let quotaReading: Bool
}

// URLSession normally buffers an entire response. This delegate cancels
// oversized transfers before retaining their bodies and never follows redirects.
private final class MagpieHTTP: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct Flight {
        var data = Data()
        var failure: Error?
        let limit: Int
        let continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>
    }
    private final class Ticket: @unchecked Sendable {
        let lock = NSLock()
        var cancelled = false
        var task: URLSessionTask?
        func start(_ newTask: URLSessionTask) {
            lock.lock(); task = newTask; let shouldCancel = cancelled; lock.unlock()
            newTask.resume()
            if shouldCancel { newTask.cancel() }
        }
        func cancel() {
            lock.lock(); cancelled = true; let current = task; lock.unlock()
            current?.cancel()
        }
    }

    private let lock = NSLock()
    private var flights: [Int: Flight] = [:]
    private var session: URLSession!

    init(protocolClasses: [AnyClass]?, idle: TimeInterval = 20, total: TimeInterval = 45) {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = idle
        configuration.timeoutIntervalForResource = total
        configuration.httpMaximumConnectionsPerHost = 4
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    func invalidate() { session.invalidateAndCancel() }

    func send(_ request: URLRequest, limit: Int = 16 * 1024 * 1024) async throws -> (Data, HTTPURLResponse) {
        let ticket = Ticket()
        return try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request)
                lock.lock()
                flights[task.taskIdentifier] = Flight(limit: limit, continuation: continuation)
                lock.unlock()
                ticket.start(task)
            }
        }, onCancel: { ticket.cancel() })
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask task: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        let limit = flights[task.taskIdentifier]?.limit ?? 0
        let oversized = response.expectedContentLength > Int64(limit)
        if oversized { flights[task.taskIdentifier]?.failure = MagpieAPIError.tooLarge }
        lock.unlock()
        completionHandler(oversized ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask task: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let id = task.taskIdentifier
        guard let count = flights[id]?.data.count, let limit = flights[id]?.limit else { lock.unlock(); return }
        if data.count > limit - count {
            flights[id]?.failure = MagpieAPIError.tooLarge
            lock.unlock()
            task.cancel()
        } else {
            flights[id]?.data.append(data)
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock(); let flight = flights.removeValue(forKey: task.taskIdentifier); lock.unlock()
        guard let flight else { return }
        if let failure = flight.failure { flight.continuation.resume(throwing: failure) }
        else if let error = error as? URLError, error.code == .cancelled { flight.continuation.resume(throwing: CancellationError()) }
        else if let error { flight.continuation.resume(throwing: MagpieAPIError.transportError(error)) }
        else if let reply = task.response as? HTTPURLResponse { flight.continuation.resume(returning: (flight.data, reply)) }
        else { flight.continuation.resume(throwing: MagpieAPIError.unexpectedReply) }
    }
}

/// The client talks only to the user-selected Magpie Web installation.
/// It never contacts AI providers and deliberately exposes no cookie or key accessor.
actor MagpieAPI {
    private let baseURL: URL
    private var webKey: String
    private let http: MagpieHTTP
    /// For answers the server itself waits minutes for: a model test or a list fetch.
    private let patientHTTP: MagpieHTTP
    private var cookie: String?
    private var closed = false
    private var signingIn: Task<String?, Error>?
    private let logos = NSCache<NSString, UIImage>()
    private var logoTasks: [String: Task<UIImage?, Never>] = [:]

    init(baseURL: URL, webKey: String, protocolClasses: [AnyClass]? = nil) {
        self.baseURL = baseURL
        self.webKey = webKey
        self.http = MagpieHTTP(protocolClasses: protocolClasses)
        self.patientHTTP = MagpieHTTP(protocolClasses: protocolClasses, idle: 190, total: 190)
        logos.countLimit = 128
    }

    deinit { http.invalidate(); patientHTTP.invalidate() }

    /// Strictly permit cleartext only when the device is connecting to itself.
    static func isPermittedBase(_ url: URL) -> Bool {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = c.host?.lowercased(), !host.isEmpty, c.user == nil, c.password == nil,
              c.query == nil, c.fragment == nil else { return false }
        if c.scheme?.lowercased() == "https" { return true }
        return c.scheme?.lowercased() == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
    }

    static func isRouteSegment(_ segment: Substring) -> Bool {
        !segment.isEmpty && segment != "." && segment != ".." &&
        segment.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 95, 46].contains($0) }
    }

    private func url(_ route: String, query: [URLQueryItem] = []) throws -> URL {
        guard !closed else { throw MagpieAPIError.disconnected }
        guard Self.isPermittedBase(baseURL),
              var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { throw MagpieAPIError.unsafeAddress }
        let path = route.hasPrefix("/") ? String(route.dropFirst()) : route
        guard !path.isEmpty,
              path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy(Self.isRouteSegment)
        else { throw MagpieAPIError.invalidRoute }
        let prefix = components.percentEncodedPath
        components.percentEncodedPath = (prefix.hasSuffix("/") ? prefix : prefix + "/") + path
        components.queryItems = query.isEmpty ? nil : query
        guard let address = components.url else { throw MagpieAPIError.invalidRoute }
        return address
    }

    private func request(_ address: URL, method: String) -> URLRequest {
        var r = URLRequest(url: address)
        r.httpMethod = method
        r.httpShouldHandleCookies = false
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        return r
    }

    func signIn() async throws {
        let address = try url("_magpie/sign-in")
        guard !webKey.isEmpty, cookie == nil else { return }
        let task: Task<String?, Error>
        if let current = signingIn { task = current }
        else {
            var r = request(address, method: "POST")
            r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            guard let escaped = webKey.addingPercentEncoding(withAllowedCharacters: safe) else { throw MagpieAPIError.signIn }
            r.httpBody = Data(("key=" + escaped + "&back=%2F").utf8)
            let transport = http
            task = Task {
                let (_, reply) = try await transport.send(r)
                guard reply.statusCode == 303,
                      let header = reply.value(forHTTPHeaderField: "Set-Cookie") else { throw MagpieAPIError.signIn }
                let issued = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: address)
                guard let issuedCookie = issued.first(where: { $0.name.hasPrefix("magpie_web_") && !$0.value.isEmpty }),
                      let field = HTTPCookie.requestHeaderFields(with: [issuedCookie])["Cookie"],
                      !field.contains("\r"), !field.contains("\n") else { throw MagpieAPIError.signIn }
                return field
            }
            signingIn = task
        }
        defer { signingIn = nil }
        let fresh = try await task.value
        guard !closed else { throw MagpieAPIError.disconnected }
        cookie = fresh
    }

    /// `patience` is for an answer the server holds back on purpose, in seconds.
    func get(_ path: String, query: [URLQueryItem] = [], patience: TimeInterval? = nil) async throws -> MagpieJSON {
        let response = try await perform(path, query: query, method: "GET", body: nil, patience: patience)
        return response.value
    }

    func getWithMetadata(_ path: String, query: [URLQueryItem] = []) async throws -> MagpieRead {
        try await perform(path, query: query, method: "GET", body: nil)
    }

    /// Mutations are sent at most once. A timeout is not proof the server did
    /// nothing; callers should reload state, not retry a mutation automatically.
    func post(_ path: String, body: MagpieJSON = .object([:]), patient: Bool = false) async throws -> MagpieJSON {
        let response = try await perform(path, query: [], method: "POST", body: body, patience: patient ? 190 : nil)
        return response.value
    }

    private func transfer(_ path: String, query: [URLQueryItem], method: String, body: MagpieJSON?,
                          patience: TimeInterval? = nil, image: Bool = false) async throws -> (Data, HTTPURLResponse) {
        let address = try url(path, query: query)
        let cleanPath = path.hasPrefix("/") ? String(path.dropFirst()) : path
        if image {
            guard let prefix = ["api/icons/", "icons/"].first(where: { cleanPath.hasPrefix($0) }),
                  !cleanPath.dropFirst(prefix.count).contains("/") else { throw MagpieAPIError.invalidRoute }
        } else if !cleanPath.hasPrefix("api/") { throw MagpieAPIError.invalidRoute }
        try Task.checkCancellation()
        try await signIn()
        try Task.checkCancellation()
        guard !closed else { throw MagpieAPIError.disconnected }
        var r = request(address, method: method)
        if image { r.setValue("image/*", forHTTPHeaderField: "Accept") }
        if let cookie { r.setValue(cookie, forHTTPHeaderField: "Cookie") }
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONEncoder().encode(body)
        }
        // A request's own 60 s default must not cut a patient call short.
        if let patience { r.timeoutInterval = patience }
        let (data, response) = try await (patience == nil ? http : patientHTTP).send(r, limit: (image ? 1 : 16) * 1024 * 1024)
        guard !closed else { throw MagpieAPIError.disconnected }
        try Task.checkCancellation()
        guard (200..<300).contains(response.statusCode) else {
            if response.statusCode == 401 { cookie = nil; throw MagpieAPIError.signIn }
            let mime = response.mimeType?.lowercased() ?? ""
            let detail: String?
            if (mime == "application/json" || mime.hasSuffix("+json")),
               let json = try? JSONDecoder().decode(MagpieJSON.self, from: data) {
                detail = MagpieAPIError.sanitizedServerError(json["error"].stringValue)
            } else {
                detail = nil
            }
            throw MagpieAPIError.http(response.statusCode, detail: detail)
        }
        return (data, response)
    }

    private func perform(_ path: String, query: [URLQueryItem], method: String, body: MagpieJSON?, patience: TimeInterval? = nil) async throws -> MagpieRead {
        let (data, response) = try await transfer(path, query: query, method: method, body: body, patience: patience)
        let quotaReading = response.value(forHTTPHeaderField: "X-Magpie-Reading") == "1"
        if response.statusCode == 204 { return .init(value: .null, quotaReading: quotaReading) }
        let mime = response.mimeType?.lowercased() ?? ""
        guard mime == "application/json" || mime.hasSuffix("+json") else { throw MagpieAPIError.notJSON }
        do { return .init(value: try JSONDecoder().decode(MagpieJSON.self, from: data), quotaReading: quotaReading) }
        catch { throw MagpieAPIError.unexpectedReply }
    }

    func image(_ path: String) async throws -> (data: Data, mime: String) {
        let (data, response) = try await transfer(path, query: [], method: "GET", body: nil, image: true)
        guard let mime = response.mimeType?.lowercased(), mime.hasPrefix("image/"), mime.count > 6
        else { throw MagpieAPIError.unexpectedReply }
        return (data, mime)
    }

    func providerLogo(_ name: String?) async -> UIImage? {
        guard !closed, let name, let path = ProviderIcon.route(name) else { return nil }
        if let cached = logos.object(forKey: name as NSString) { return cached }
        let task: Task<UIImage?, Never>
        if let current = logoTasks[name] { task = current }
        else {
            task = Task {
                defer { logoTasks[name] = nil }
                guard let file = try? await image(path),
                      let logo = await ProviderIcon.decode(file.data, mime: file.mime), !closed else { return nil }
                logos.setObject(logo, forKey: name as NSString)
                return logo
            }
            logoTasks[name] = task
        }
        let logo = await task.value
        return closed ? nil : logo
    }

    func disconnect() {
        closed = true
        for task in logoTasks.values { task.cancel() }
        logoTasks.removeAll()
        logos.removeAllObjects()
        signingIn?.cancel()
        signingIn = nil
        webKey = ""
        cookie = nil
        http.invalidate()
        patientHTTP.invalidate()
    }
}
