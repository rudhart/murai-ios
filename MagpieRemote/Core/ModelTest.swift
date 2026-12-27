import Foundation

/// One tiny real request to one model, sent by the server. The time is how long
/// the model took to answer, not a network ping. It changes nothing on the server.
struct ModelTestResult: Equatable, Sendable {
    enum Outcome: Equatable, Sendable { case answered, queued, failed }
    let outcome: Outcome
    var milliseconds: Int? = nil
    var status: Int? = nil
    var message: String? = nil

    static func requestBody(provider: String, model: String, account: String? = nil) -> MagpieJSON {
        var body: [String: MagpieJSON] = ["id": .string(provider), "test": .array([.string(model)])]
        if let account, !account.isEmpty { body["account"] = .string(account) }
        return .object(body)
    }

    static func formatMilliseconds(_ ms: Int) -> String {
        let clamped = max(0, ms)
        if clamped < 1000 { return "\(clamped) ms" }
        let tenths = (clamped / 100) + ((clamped % 100) >= 50 ? 1 : 0)
        return String(localized: "\(tenths / 10).\(tenths % 10) s")
    }

    var symbol: String {
        switch outcome {
        case .answered: return "checkmark.circle.fill"
        case .queued: return "clock.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    func summary(hideAccounts: Bool = false) -> String {
        switch outcome {
        case .answered:
            if let milliseconds, milliseconds > 0 {
                return String(localized: "Answered in \(Self.formatMilliseconds(milliseconds))")
            }
            return String(localized: "Answered")
        case .queued:
            if let message, !message.isEmpty {
                let lower = message.lowercased()
                if lower != "queued" && lower != "queued by the provider" {
                    return String(localized: "Queued by the provider · \(MRAccounts.text(message, hidden: hideAccounts))")
                }
            }
            return String(localized: "Queued by the provider")
        case .failed:
            var parts = [String(localized: "Failed")]
            if let status, status > 0 { parts.append("HTTP \(status)") }
            if let message, !message.isEmpty {
                parts.append(MRAccounts.text(message, hidden: hideAccounts))
            }
            return parts.joined(separator: " · ")
        }
    }

    static func batchSummary(_ results: [ModelTestResult]) -> String? {
        var answered = 0
        var queued = 0
        var failed = 0
        for result in results {
            switch result.outcome {
            case .answered: answered += 1
            case .queued: queued += 1
            case .failed: failed += 1
            }
        }
        var parts: [String] = []
        if answered > 0 { parts.append(String(localized: "\(answered) answered")) }
        if queued > 0 { parts.append(String(localized: "\(queued) queued")) }
        if failed > 0 { parts.append(String(localized: "\(failed) failed")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Go omits a zero status and an empty error, but always sends `ms`.
    static func project(_ reply: MagpieJSON) -> Self {
        let row = reply["results"][0]
        guard let ok = row["ok"].boolValue else { return .init(outcome:.failed,message:String(localized: "No answer came back.")) }
        let queued = MagpieAPIError.sanitizedServerError(row["queued"].stringValue)
        let isQueued = queued != nil || row["queued"].boolValue == true
        return .init(outcome: isQueued ? .queued : ok ? .answered : .failed,
                     milliseconds: row["ms"].intValue.flatMap { $0 > 0 ? $0 : nil },
                     status: row["status"].intValue.flatMap { $0 > 0 ? $0 : nil },
                     message: queued ?? MagpieAPIError.sanitizedServerError(row["error"].stringValue))
    }

    /// `model` is the provider's own model ID, without the provider prefix.
    /// Returns nil when the caller cancelled.
    static func run(_ api: MagpieAPI, provider: String, model: String, account: String? = nil) async -> Self? {
        let body = requestBody(provider: provider, model: model, account: account)
        do {
            return project(try await api.post("/api/provider/test",body:body,patient:true))
        } catch {
            if error is CancellationError || Task.isCancelled { return nil }
            let known = error as? MagpieAPIError
            if case let .http(code, detail)? = known, code > 0 {
                return .init(outcome:.failed,status:code,message:detail)
            }
            return .init(outcome:.failed,message:known?.serverError ?? known?.errorDescription ?? String(localized: "The test did not finish."))
        }
    }
}
