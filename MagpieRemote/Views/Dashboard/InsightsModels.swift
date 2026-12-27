import Foundation
import SwiftUI

// Read-only projections. Deliberately retain only fields needed by the UI.
// Unknown or missing numbers stay unknown; absent data is never shown as zero.
enum InsightPeriod: String, CaseIterable, Identifiable {
    case today, week = "7d", month = "30d"
    var id: Self { self }
    var label: String {
        switch self { case .today: return String(localized: "Today"); case .week: return String(localized: "7 days"); case .month: return String(localized: "30 days") }
    }
    var query: [URLQueryItem] { [.init(name: "period", value: rawValue), .init(name: "tz", value: TimeZone.current.identifier)] }
}

enum InsightScope: String, CaseIterable, Identifiable {
    // Pinned upstream usage.SourceGateway is "through", not "gateway".
    case gateway = "through", all
    var id: Self { self }
    var label: String { self == .gateway ? String(localized: "Gateway only") : String(localized: "All sources") }
    var query: URLQueryItem { .init(name: "via", value: rawValue) }
}

enum InsightIssue: LocalizedError {
    case incompatible
    var errorDescription: String? { String(localized: "This Magpie server returned an unsupported response.") }
}
struct PoolSlice: Identifiable {
    let id: String, name: String, calls: Int
}
/// One hour of today, or one day of a longer period.
struct UsageBucket: Identifiable {
    let date: Date, tokens: Int
    var id: Date { date }
    init?(_ raw: MagpieJSON) {
        guard let date = InsightFormat.date(raw["time"].stringValue) else { return nil }
        self.date = date
        tokens = (raw["input"].intValue ?? 0) + (raw["output"].intValue ?? 0)
    }
}
/// What routing groups cost against each group's priciest member alone.
struct RoutingSavings {
    let cost, alone: Double
    var saved: Double { max(0, alone - cost) }
    var percent: Double { alone > 0 ? saved / alone : 0 }
    init?(_ raw: MagpieJSON) {
        guard let cost = raw["cost"].doubleValue, let alone = raw["alone"].doubleValue,
              alone - cost >= 0.01 else { return nil }
        self.cost = cost; self.alone = alone
    }
}
struct PoolSummary {
    let calls, errors, input, output, cacheRead, unpriced: Int?
    /// Same sum as the web console's Tokens tile.
    var tokens: Int? { input.flatMap { i in output.map { i + $0 } } }
    let cost: Double?
    let partial: Bool
    let busiest: [PoolSlice]
    let buckets: [UsageBucket]
    init(_ value: MagpieJSON) throws {
        guard value.objectValue != nil, value["calls"].intValue != nil || value["models"].arrayValue != nil else { throw InsightIssue.incompatible }
        calls = value["calls"].intValue; errors = value["errors"].intValue
        input = value["input"].intValue; output = value["output"].intValue
        cacheRead = value["cache_read"].intValue
        cost = value["cost"].doubleValue; unpriced = value["unpriced"].intValue
        partial = InsightFormat.incomplete(value)
        buckets = (value["series"].arrayValue ?? []).compactMap(UsageBucket.init)
        busiest = (value["models"].arrayValue ?? []).enumerated().compactMap { pair -> PoolSlice? in
            let item = pair.element
            guard let count = item["calls"].intValue, count > 0 else { return nil }
            let name = item["name"].stringValue ?? item["model"].stringValue ?? item["id"].stringValue ?? String(localized: "Unlabelled model")
            return PoolSlice(id: String(pair.offset) + name, name: name, calls: count)
        }.sorted { $0.calls > $1.calls }.prefix(5).map { $0 }
    }
}
enum InsightFormat {
    static func date(_ timestamp: String?) -> Date? {
        guard let timestamp else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp))
            ?? (try? Date.ISO8601FormatStyle().parse(timestamp))
    }
    static func count(_ n: Int?) -> String { n.map { $0.formatted(.number.notation(.compactName)) } ?? "—" }
    static func cost(_ n: Double?) -> String {
        n.map { $0.formatted(.currency(code: "USD").precision(.fractionLength(2...4))) } ?? "—"
    }
    static func dollars(_ n: Double) -> String { n.formatted(.currency(code: "USD").precision(.fractionLength(2))) }
    // The server's unread field may include a private on-host file path.
    static func incomplete(_ value: MagpieJSON) -> Bool {
        value["unread"].stringValue?.isEmpty == false
    }
    static func problem(_ error: Error) -> String {
        if error is InsightIssue { return String(localized: "The server response was not compatible with this screen.") }
        if let error = error as? MagpieAPIError { return error.errorDescription ?? String(localized: "Unable to read Magpie.") }
        return String(localized: "Couldn’t read this data. Check the connection, server version and access permissions, then retry.")
    }
}

// Only use the first request to ask vendors. Follow-up reads must not re-trigger
// an on-demand refresh. The upstream open flag may return cached readings.
enum QuotaReadMode {
    case open, refresh, refreshAll, followUp
    var query: [URLQueryItem] {
        switch self {
        case .open: return [.init(name: "open", value: "1")]
        case .refresh: return [.init(name: "asked", value: "1")]
        case .refreshAll: return [.init(name: "asked", value: "1"), .init(name: "all", value: "1")]
        case .followUp: return []
        }
    }
}

enum QuotaWindowReading: Equatable, Sendable {
    case percentage(Double), text(String), unlimited, unmeasured
}
struct QuotaWindow: Identifiable, Sendable {
    let id: Int
    let name: String
    let reading: QuotaWindowReading
    let reset: Date?
    /// The vendor's own wording beside a percentage, such as "2.6 / 250".
    let amount: String?
    /// Part of what is left that is lost before the reset.
    let expiring: Double?, expiresAt: Date?
    init(_ raw: MagpieJSON, index: Int) {
        id = index
        expiring = raw["runsOut"].doubleValue.flatMap { $0 > 0 ? $0 : nil }
        expiresAt = InsightFormat.date(raw["runsOutAt"].stringValue)
        amount = raw["used"].doubleValue == nil ? nil : raw["display"].stringValue.flatMap { $0.isEmpty ? nil : $0 }
        name = raw["name"].stringValue ?? String(localized: "Quota window")
        reset = InsightFormat.date(raw["resetsAt"].stringValue)
        if raw["unlimited"].boolValue == true { reading = .unlimited }
        else if raw["notReadSince"].stringValue != nil { reading = .unmeasured }
        else if let text = raw["balanceText"].stringValue, !text.isEmpty { reading = .text(text) }
        else if raw["text"].boolValue == true || raw["balance"].doubleValue != nil {
            // The pinned Go DTO carries numeric zero for text/balance-only
            // windows; it is not an actual percentage measurement.
            if let text = raw["display"].stringValue, !text.isEmpty { reading = .text(text) }
            else { reading = .unmeasured }
        } else if let used = raw["used"].doubleValue, used.isFinite, used >= 0 {
            reading = .percentage(used)
        } else if let text = raw["display"].stringValue, !text.isEmpty { reading = .text(text) }
        else { reading = .unmeasured }
    }
}
struct QuotaCard: Identifiable, Sendable {
    let id: String
    let icon: String?
    let name: String, account: String?, balance: String?
    let readAt: Date?, cached: Bool, deferred: Bool, readFailed: Bool
    let windows: [QuotaWindow]
    let plan: String?, problem: String?, paidUntil: Date?
    let checkinAt: Date?, checkinOutcome: String?
    init(_ raw: MagpieJSON, index: Int) {
        plan = raw["plan"].stringValue.flatMap { $0.isEmpty ? nil : $0 }
        problem = MagpieAPIError.sanitizedServerError(raw["error"].stringValue)
            ?? MagpieAPIError.sanitizedServerError(raw["readError"].stringValue)
        // Vendors write "never ends" as the year 9999.
        paidUntil = InsightFormat.date(raw["until"].stringValue).flatMap { $0 < Date(timeIntervalSinceNow: 20 * 365 * 86_400) ? $0 : nil }
        checkinAt = InsightFormat.date(raw["checkin"]["at"].stringValue)
        checkinOutcome = raw["checkin"]["outcome"].stringValue.map(Self.checkin)
        id = (raw["pin"].stringValue ?? "") + ":" + String(index)
        icon = raw["icon"].stringValue
        name = raw["name"].stringValue ?? raw["provider"].stringValue ?? String(localized: "Provider")
        account = raw["user"].stringValue
        balance = raw["balance"].stringValue
        readAt = InsightFormat.date(raw["readAt"].stringValue) ?? InsightFormat.date(raw["asOf"].stringValue)
        cached = raw["asOf"].stringValue != nil
        deferred = raw["readDeferred"].boolValue == true
        readFailed = raw["readError"].stringValue?.isEmpty == false || raw["error"].stringValue?.isEmpty == false
        windows = (raw["windows"].arrayValue ?? []).enumerated().map { QuotaWindow($0.element, index: $0.offset) }
    }
}
extension QuotaCard {
    static func checkin(_ outcome: String) -> String {
        switch outcome {
        case "claimed", "done": return String(localized: "Claimed")
        case "ineligible": return String(localized: "Not available for this account")
        case "inactive": return String(localized: "No event running")
        case "failed": return String(localized: "Check-in failed")
        case "captcha", "action_required", "own-app": return String(localized: "Needs you to finish it on the provider’s site or app")
        default: return outcome
        }
    }
}
struct QuotaSnapshot: Sendable {
    let cards: [QuotaCard]
    init(_ raw: MagpieJSON) throws {
        guard let rows = raw.arrayValue ?? raw["providers"].arrayValue ?? (raw == .null ? [] : nil),
              rows.allSatisfy({ row in
                  guard row.objectValue != nil, row["name"].stringValue != nil || row["provider"].stringValue != nil else { return false }
                  let windows = row["windows"]
                  return windows == .null || windows.arrayValue?.allSatisfy { $0.objectValue != nil } == true
              })
        else { throw InsightIssue.incompatible }
        cards = rows.enumerated().map { QuotaCard($0.element, index: $0.offset) }
    }
    // The date comes directly from a server-reported span. Do not infer a
    // vendor's refresh interval or promise the balance will be renewed.
    func nextReportedReset(after now: Date) -> (provider: String, window: String, date: Date)? {
        cards.flatMap { card in
            card.windows.compactMap { span -> (provider: String, window: String, date: Date)? in
                guard let reset = span.reset, reset > now, span.reading != .unlimited else { return nil }
                return (card.name, span.name, reset)
            }
        }.min { $0.date < $1.date }
    }
}

struct InsightEmpty: View {
    var icon: String
    var title: LocalizedStringKey
    var note: LocalizedStringKey
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(title).font(.headline)
            Text(note).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 14).frame(maxWidth: .infinity, alignment: .leading)
    }
}
struct InsightValue: View {
    let title: LocalizedStringKey, value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
        }.accessibilityElement(children: .combine)
    }
}
