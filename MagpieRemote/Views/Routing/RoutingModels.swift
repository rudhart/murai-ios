import Foundation

/// Narrow, privacy-preserving projection of the first-party Magpie trace. An
/// order is a decision's plan; only a matching, unfinished Try is in flight.
struct RoutingSnapshot: Equatable, Sendable {
    let available: Bool
    let routes: [RoutingDecision]
    let seq: Int?
    let now: String?
    let totals: RoutingTotals?
    let activeCount: Int
    var featured: RoutingDecision? { routes.first { !$0.finished } ?? routes.first }
    /// A partly readable feed is useful, but its counts are lower bounds.
    let omittedRoutes: Int
    /// Every request the server still keeps, changed or not.
    var ids: Set<Int>? = nil
    /// The other Magpie process this trace belongs to, if any.
    var owner: Int? = nil
    enum Invalid: Error { case response }

    /// With `last`, the server holds the answer until a route changes (25 s at
    /// most) and then sends only what changed. This is how the web page is live.
    static func load(_ api: MagpieAPI, after last: Self? = nil) async throws -> Self {
        guard let last, let seq = last.seq else {
            let response = try await api.get("/api/gateway/trace")
            try Task.checkCancellation()
            return try project(response)
        }
        let response = try await api.get("/api/gateway/trace",query:[URLQueryItem(name:"after",value:String(seq)),URLQueryItem(name:"wait",value:"1")],patience:35)
        try Task.checkCancellation()
        let change = try project(response,partial:true)
        // Another process counts its own changes, so ask it for everything.
        guard change.owner == last.owner else { return try await load(api) }
        return last.merging(change)
    }

    func merging(_ change: Self) -> Self {
        // A lower count is a restarted gateway, which then sends its whole trace.
        guard change.available, let new = change.seq, let seq, new >= seq else { return change }
        var kept = Dictionary(uniqueKeysWithValues:routes.map { ($0.id,$0) })
        for route in change.routes { kept[route.id] = route }
        if let ids = change.ids { kept = kept.filter { ids.contains($0.key) } }
        let newest = Array(kept.values.sorted { $0.id > $1.id }.prefix(60))
        return .init(available:true,routes:newest,seq:new,now:change.now,totals:change.totals ?? totals,
                     activeCount:newest.filter { !$0.finished }.count,
                     omittedRoutes:change.ids.map { max(0,$0.count - kept.count) } ?? omittedRoutes,
                     ids:change.ids,owner:change.owner)
    }

    static func project(_ json: MagpieJSON, partial: Bool = false) throws -> Self {
        guard let available = json["mine"].boolValue else { throw Invalid.response }
        guard available else { return .init(available:false, routes:[], seq:nil, now:nil, totals:nil, activeCount:0, omittedRoutes:0) }
        guard let routeValue = json.objectValue?["routes"] else { throw Invalid.response }
        let raw: [MagpieJSON]
        switch routeValue {
        case .array(let list): raw = list
        case .null: raw = []
        default: throw Invalid.response
        }
        let standard = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var seen = Set<Int>()
        // Work newest first, keeping the latest record for duplicate IDs.
        let records = raw.reversed().compactMap { item -> RoutingDecision? in
            guard let id = item["id"].intValue, seen.insert(id).inserted,
                  let route = RoutingDecision.project(item, date: {
                fractional.date(from:$0) ?? standard.date(from:$0)
            }) else { return nil }
            return route
        }
        // An empty retained array is idle; a nonempty unreadable array is not.
        guard partial || raw.isEmpty || !records.isEmpty else { throw Invalid.response }
        return .init(available:true,routes:records,seq:json["seq"].intValue,
                     now:json["now"].stringValue,totals:RoutingTotals(json["totals"]),
                     activeCount:records.filter { !$0.finished }.count,
                     omittedRoutes:raw.count - records.count,
                     ids:json["ids"].arrayValue.map { Set($0.compactMap(\.intValue)) },
                     owner:json["by"]["pid"].intValue)
    }
}

struct RoutingTotals: Equatable, Sendable {
    let requests, rerouted, errors: Int?
    init?(_ value: MagpieJSON) {
        requests = value["requests"].intValue
        rerouted = value["rerouted"].intValue
        errors = value["errors"].intValue
        if requests == nil && rerouted == nil && errors == nil { return nil }
    }
}

private extension MagpieJSON {
    var routeText: String? {
        guard let value = stringValue, !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }
}

func routingStrategy(_ value: String) -> String {
    switch value {
    case "order": return String(localized: "In order")
    case "smart": return String(localized: "Automatic")
    case "manual": return String(localized: "Manual")
    case "": return String(localized: "Default setting")
    default: return value
    }
}

enum RoutePhase: String, Equatable, Sendable {
    case routing = "Choosing a route"
    case active = "In progress"
    case finished = "Finished"
    case failed = "Failed"
    case canceled = "Canceled"
    var title: String { String(localized: String.LocalizationValue(rawValue)) }
}

enum RouteSeatState: String, Equatable, Sendable {
    case planned = "Not tried yet"
    case notTried = "Not used"
    case resting = "Resting"
    case active = "Trying now"
    case finished = "Finished"
    case observed = "Recorded"
    case answered = "Answered"
    case failed = "Failed"
    case canceled = "Canceled"
    var title: String { String(localized: String.LocalizationValue(rawValue)) }
}

struct RoutingDecision: Identifiable, Equatable, Sendable {
    let id: Int
    let seq: Int?
    let start: Date?
    let clientName, agent, callerKeyName: String?
    /// Who asked: the app first, since one computer or key can carry several.
    var client: String { agent.flatMap { $0 == "other" ? nil : $0 } ?? callerKeyName ?? clientName ?? String(localized: "Client") }
    /// The gateway key and computer it came through, when they say more.
    var origins: [String] {
        [callerKeyName,clientName].compactMap { $0 }.filter { $0.caseInsensitiveCompare(client) != .orderedSame }
    }
    let requested, groupID: String?
    let ms, ttft, tokens, out: Int?
    let cost: Double?
    let priced: Bool?
    let served: String?
    let rerouted: Bool
    let group: String?
    let strategy: String?
    let finished: Bool
    let phase: RoutePhase
    let status: Int?
    let seats: [RoutingSeat]
    /// Observed tries in recorded order, not the candidate plan. Do not retain
    /// raw upstream errors, request bodies, or secret identifiers.
    let outcomes: [RoutingAttemptOutcome]
    let reason: RoutingReason?

    var failedAttemptCount: Int { outcomes.filter(\.failed).count }

    /// The provider and model it was sent to last.
    var target: String {
        guard let last = outcomes.last else { return answer ?? "" }
        return [last.provider,answer ?? last.model].filter { !$0.isEmpty }.joined(separator:" · ")
    }

    /// Each provider and model the request went to or could go to next, in the
    /// server's order. Accounts that serve the same model there share one entry.
    func destinations(all: Bool) -> [RoutingDestination] {
        var groups: [[RoutingSeat]] = []
        for seat in seats {
            if let index = groups.firstIndex(where:{ $0[0].label == seat.label && $0[0].model == seat.model }) { groups[index].append(seat) }
            else { groups.append([seat]) }
        }
        let rows = groups.map { group in
            let tried = outcomes.last { attempt in group.contains { $0.id == attempt.seatID } }
            let seat = group.first { $0.id == tried?.seatID } ?? group.first { $0.status != .resting } ?? group[0]
            return RoutingDestination(seat:seat,accounts:group.count,last:tried != nil && tried?.id == outcomes.last?.id)
        }
        guard !all else { return rows }
        var spare = max(0,5 - rows.filter { $0.seat.attempts > 0 }.count)
        return rows.filter { row in
            if row.seat.attempts > 0 { return true }
            spare -= 1
            return spare >= 0
        }
    }

    /// Why the conversation stayed or moved, as the server decided it.
    func reasonText(hidden: Bool) -> String? {
        guard let reason else { return nil }
        let name = reason.seat.destination(hidden:hidden)
        switch reason.why {
        case "session", "turn": return String(localized: "Stayed on \(name), which answered this conversation before.")
        case "cache": return String(localized: "Stayed on \(name), which still has \((reason.cacheRead ?? 0).formatted()) tokens of this conversation in its cache.")
        case "resting": return String(localized: "\(name) answered last but is resting, so the conversation moved.")
        case "spent": return String(localized: "\(name) answered last but its quota is almost used up, so the conversation moved.")
        case "refused": return String(localized: "\(name) answered last but then refused this conversation, so it moved.")
        case "order", "main", "back": return String(localized: "\(name) answered last, but one ahead of it is ready again, so the conversation moved back.")
        case "cold": return String(localized: "\(name) answered last, but too long ago for its cache to help, so Magpie chose again.")
        default: return nil
        }
    }
    var title: String { group ?? requested ?? String(localized: "Request") }
    var answered: Bool { phase == .finished && (answer != nil || outcomes.last?.state == .answered) }
    var answer: String? {
        guard phase == .finished else { return nil }
        if let served { return served }
        guard let last = outcomes.last, last.state == .answered else { return nil }
        return last.served ?? (last.model.isEmpty ? nil : last.model)
    }

    func failures(hidden: Bool) -> String {
        var steps: [String] = []
        var previous: RoutingAttemptOutcome?
        for attempt in outcomes {
            let name = attempt.destination(hidden:hidden)
            if attempt.state == .failed {
                let code = attempt.http.map { " (HTTP \($0))" } ?? ""
                steps.append(String(localized: "\(name) failed\(code)"))
            } else if let previous, previous.state == .failed {
                steps.append(previous.seatID == attempt.seatID ? String(localized: "tried \(name) again") : String(localized: "moved to \(name)"))
            }
            previous = attempt
        }
        return steps.joined(separator:" → ")
    }

    struct Attempt {
        let id: String, model: String, fixed: String
        let done: Bool
        let failed: Bool
        let status, ms: Int?
        let served: String?
        init?(_ item: MagpieJSON) {
            guard let id = item["id"].stringValue, !id.isEmpty,
                  let done = item["done"].boolValue else { return nil }
            self.id = id; self.model = item["model"].stringValue ?? ""; self.fixed = item["fixed"].stringValue ?? ""
            ms = item["ms"].intValue; served = item["served"].routeText
            self.done = done; self.status = item["status"].intValue
            failed = (status ?? 0) >= 400 || item["fail"].stringValue?.isEmpty == false || item["error"].stringValue?.isEmpty == false
        }
    }

    static func project(_ raw: MagpieJSON, date: (String)->Date?) -> Self? {
        guard let id = raw["id"].intValue, let done = raw["done"].boolValue else { return nil }
        let served = raw["served"].routeText
        let canceled = raw["canceled"].boolValue == true
        let status = raw["status"].intValue
        let failed = (status ?? 0) >= 400 || raw["error"].stringValue?.isEmpty == false || raw["fail"].stringValue?.isEmpty == false
        // Omitted or null arrays are legitimate for an empty plan or a request
        // still choosing. Reject malformed entries rather than silently
        // dropping a try and treating a previous attempt as the last one.
        let orderValue = raw["order"], triesValue = raw["tries"]
        guard let order = orderValue.arrayValue ?? (orderValue == .null ? [] : nil),
              let rawTries = triesValue.arrayValue ?? (triesValue == .null ? [] : nil),
              order.allSatisfy({ $0.objectValue != nil }) else { return nil }
        let attempts = rawTries.compactMap(Attempt.init)
        guard attempts.count == rawTries.count else { return nil }
        let last = attempts.indices.last
        let activeIndex: Int? = !done && !canceled && last.map({ !attempts[$0].done }) == true ? last : nil
        let phase: RoutePhase = canceled ? .canceled : (done ? (failed ? .failed : .finished) : (activeIndex != nil ? .active : .routing))

        // Match by seat ID, model and fixed effort where supplied. When the
        // same account serves several models, ambiguity must never attach the
        // active wire to the wrong candidate. Unmatched attempts get own rows.
        var seatIndices: [Int:Int] = [:]
        var byID: [String:[Int]] = [:]
        for index in order.indices {
            if let key = order[index]["id"].stringValue, !key.isEmpty {
                byID[key, default: []].append(index)
            }
        }
        for (index, attempt) in attempts.enumerated() {
            let byModel = (byID[attempt.id] ?? []).filter { attempt.model.isEmpty || order[$0]["model"].stringValue == attempt.model }
            let exact = byModel.filter { attempt.fixed.isEmpty || order[$0]["fixed"].stringValue == attempt.fixed }
            if exact.count == 1 { seatIndices[index] = exact.first }
            else if byModel.count == 1 && attempt.fixed.isEmpty { seatIndices[index] = byModel.first }
        }
        // The last attempt at a planned seat is the freshest description.
        var latest: [Int:Int] = [:]
        var countBySeat: [Int:Int] = [:]
        for index in attempts.indices {
            if let seat = seatIndices[index] {
                latest[seat] = index
                countBySeat[seat, default: 0] += 1
            }
        }

        func state(_ index: Int) -> RouteSeatState {
            let tr = attempts[index]
            if index == activeIndex { return .active }
            if canceled && index == last { return .canceled }
            if tr.failed { return .failed }
            let success = [tr.status, status].compactMap { $0 }.contains { (200..<300).contains($0) }
            if done && !failed && index == last && tr.done && (success || tr.served != nil || served != nil) { return .answered }
            return tr.done ? .finished : .observed
        }

        let seats: [RoutingSeat] = order.enumerated().map { index, item -> RoutingSeat in
            let candidate = latest[index]
            let provider = item["name"].routeText ?? item["provider"].routeText ?? String(localized: "Provider")
            let who = item["kind"].stringValue == "key" ? "" : (item["who"].routeText ?? "")
            let quota: Double? = item["known"].boolValue == true ? item["used"].doubleValue.flatMap { $0.isFinite ? (100 - min(100,max(0,$0))) / 100 : nil } : nil
            return .init(id:"order-\(index)", rank:index+1, label:provider, account:who,
                         model:item["model"].stringValue ?? "", plan:item["plan"].stringValue ?? "",
                         status:candidate.map(state) ?? (item["rest"].objectValue != nil ? .resting : (done ? .notTried : .planned)),
                         http:candidate.flatMap { attempts[$0].status }.flatMap { $0 > 0 ? $0 : nil },
                         quota:quota, attempts:countBySeat[index, default: 0], icon:item["icon"].routeText)
        }
        // Do not discard real attempts omitted from the planned order.
        let unmatched = attempts.indices.filter { seatIndices[$0] == nil }.map { index in
            let tr = attempts[index]
            return RoutingSeat(id:"try-\(index)",rank:nil,label:String(localized: "Unknown provider"),account:"",
                        model:tr.model,plan:"",status:state(index),http:tr.status.flatMap { $0 > 0 ? $0 : nil },quota:nil,attempts:1,icon:nil)
        }
        let allSeats = seats + unmatched
        let byProjectedID = Dictionary(uniqueKeysWithValues: allSeats.map { ($0.id, $0) })
        let outcomes = attempts.enumerated().map { index, tr in
            let key = seatIndices[index].map { "order-\($0)" } ?? "try-\(index)"
            let seat = byProjectedID[key]
            return RoutingAttemptOutcome(
                id:index, seatID:key, rank:seat?.rank, provider:seat?.label ?? String(localized: "Unknown provider"),
                account:seat?.account ?? "", model:tr.model.isEmpty ? (seat?.model ?? "") : tr.model,
                ms:tr.ms, served:tr.served,
                state:state(index), http:tr.status.flatMap { $0 > 0 ? $0 : nil }, failed:tr.failed
            )
        }
        // One account can hold several seats; its name is the same on each.
        let affinity = raw["affinity"]
        let reason = affinity["last"].routeText.flatMap { byID[$0]?.first }.flatMap { index in
            affinity["why"].routeText.map { RoutingReason(why:$0,seat:seats[index],cacheRead:affinity["cacheRead"].intValue) }
        }
        // A retry on the same seat isn't a handoff. Resolve optional models
        // from matched seats, and never infer a change from a missing model.
        let rerouted = attempts.indices.dropFirst().contains { index in
            let first = outcomes[0].model, next = outcomes[index].model
            return attempts[index].id != attempts[0].id || (!first.isEmpty && !next.isEmpty && first != next)
        }
        return .init(id:id,seq:raw["seq"].intValue,start:raw["time"].stringValue.flatMap(date),
                     clientName:raw["clientName"].routeText,agent:raw["agent"].routeText,callerKeyName:raw["callerKeyName"].routeText,
                     requested:raw["model"].routeText,groupID:raw["group"]["id"].routeText,
                     ms:raw["ms"].intValue,ttft:raw["ttft"].intValue,tokens:raw["tokens"].intValue,out:raw["out"].intValue,
                     cost:raw["priced"].boolValue == false ? nil : raw["cost"].doubleValue,
                     priced:raw["priced"].boolValue,served:served,
                     rerouted:rerouted,
                     group:raw["group"]["name"].routeText,strategy:raw["group"]["routing"].routeText,
                     finished:done || canceled,phase:phase,status:status.flatMap { $0 > 0 ? $0 : nil },seats:allSeats,
                     outcomes:outcomes,reason:reason)
    }
}

struct RoutingReason: Equatable, Sendable {
    let why: String
    let seat: RoutingSeat
    let cacheRead: Int?
}

struct RoutingAttemptOutcome: Identifiable, Equatable, Sendable {
    let id: Int
    let seatID: String
    let rank: Int?
    let provider: String
    let account: String
    let model: String
    let ms: Int?
    let served: String?
    let state: RouteSeatState
    let http: Int?
    let failed: Bool

    func destination(hidden: Bool) -> String { routingName(provider,account,hidden) }
}

struct RoutingSeat: Identifiable, Equatable, Sendable {
    let id: String
    let rank: Int?
    let label: String
    let account: String
    let model: String
    let plan: String
    let status: RouteSeatState
    let http: Int?
    let quota: Double?   // fraction remaining from decision-time percentage
    let attempts: Int
    let icon: String?

    func destination(hidden: Bool) -> String { routingName(label,account,hidden) }
}

/// One provider and model, with the account that speaks for it.
struct RoutingDestination: Identifiable, Equatable {
    let seat: RoutingSeat
    let accounts: Int
    /// The request's latest attempt went here.
    let last: Bool
    var id: String { seat.label + "\n" + seat.model }
}

private func routingName(_ provider: String, _ account: String, _ hidden: Bool) -> String {
    let name = account.isEmpty ? "" : " (\(MRAccounts.label(account,hidden:hidden)))"
    return MRAccounts.text(provider + name,hidden:hidden)
}

/// Current configuration is a separate view, not inferred from old traces.
enum RoutingReadiness: String {
    case off = "Off", ready = "Ready", notReady = "Not ready", unknown = "Unknown"

    var title: String {
        String(localized: String.LocalizationValue(rawValue))
    }

    static func status(off: Bool, ready: Bool?) -> Self {
        if off { return .off }
        guard let ready else { return .unknown }
        return ready ? .ready : .notReady
    }
}

struct RoutingTopology: Equatable, Sendable {
    let groups: [RoutingTopologyGroup]
    static func load(_ api: MagpieAPI) async throws -> Self {
        let response = try await api.get("/api/groups")
        try Task.checkCancellation()
        return try project(response)
    }
    static func project(_ json: MagpieJSON) throws -> Self {
        guard let groups = json.objectValue?["groups"] else { throw RoutingSnapshot.Invalid.response }
        let rows: [MagpieJSON]
        switch groups {
        case .array(let list): rows = list
        case .null: rows = []
        default: throw RoutingSnapshot.Invalid.response
        }
        var seen = Set<String>()
        return .init(groups:rows.compactMap { item in
            guard let id = item["id"].stringValue, !id.isEmpty, seen.insert(id).inserted else { return nil }
            let ready = item["ready"].boolValue
            let off = item["disabled"].boolValue == true
            let chosen = item["picked"].stringValue
            let routing = item["routing"].stringValue ?? ""
            let info = item["memberInfo"].arrayValue ?? []
            let members = item["members"].arrayValue?.compactMap(\.stringValue) ?? []
            let effective = info.isEmpty ? members.map { MagpieJSON.object(["id":.string($0)]) } : info
            return .init(id:id,title:item["name"].stringValue ?? id,strategy:routing,ready:ready,off:off,
                         members:effective.enumerated().compactMap { index,row in
                guard let ref = row["id"].stringValue else { return nil }
                return RoutingMember(id:"\(index)",rank:index+1,title:row["model"].stringValue ?? row["name"].stringValue ?? ref,
                    provider:row["name"].stringValue ?? row["provider"].stringValue ?? "",ready:row["ready"].boolValue,
                    off:off || row["providerOff"].boolValue == true,
                    selected:routing == "manual" && chosen == ref,
                    accounts:row["on"].intValue)
            })
        })
    }
}
struct RoutingTopologyGroup: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let strategy: String
    let ready: Bool?
    let off: Bool
    let members: [RoutingMember]
}
struct RoutingMember: Identifiable, Equatable, Sendable {
    let id: String
    let rank: Int
    let title: String
    let provider: String
    let ready: Bool?
    let off: Bool
    let selected: Bool
    let accounts: Int?
}

