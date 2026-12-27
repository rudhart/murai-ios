import Foundation

/// One tiny real request to one model, sent by the server. The time is how long
/// the model took to answer, not a network ping. It changes nothing on the server.
struct ModelTestResult: Equatable, Sendable {
    enum Outcome: Equatable, Sendable { case answered, queued, failed }
    let outcome: Outcome
    var milliseconds: Int? = nil
    var status: Int? = nil
    var message: String? = nil

    /// Go omits a zero status and an empty error, but always sends `ms`.
    static func project(_ reply: MagpieJSON) -> Self {
        let row = reply["results"][0]
        guard let ok = row["ok"].boolValue else { return .init(outcome:.failed,message:"No answer came back.") }
        let queued = MagpieAPIError.sanitizedServerError(row["queued"].stringValue)
        return .init(outcome: queued != nil ? .queued : ok ? .answered : .failed,
                     milliseconds: row["ms"].intValue.flatMap { $0 > 0 ? $0 : nil },
                     status: row["status"].intValue.flatMap { $0 > 0 ? $0 : nil },
                     message: queued ?? MagpieAPIError.sanitizedServerError(row["error"].stringValue))
    }

    /// `model` is the provider's own model ID, without the provider prefix.
    /// Returns nil when the caller cancelled.
    static func run(_ api: MagpieAPI, provider: String, model: String, account: String? = nil) async -> Self? {
        var body: [String: MagpieJSON] = ["id":.string(provider),"test":.array([.string(model)])]
        if let account, !account.isEmpty { body["account"] = .string(account) }
        do {
            return project(try await api.post("/api/provider/test",body:.object(body),patient:true))
        } catch {
            if error is CancellationError || Task.isCancelled { return nil }
            let known = error as? MagpieAPIError
            return .init(outcome:.failed,message:known?.serverError ?? known?.errorDescription ?? "The test did not finish.")
        }
    }
}
