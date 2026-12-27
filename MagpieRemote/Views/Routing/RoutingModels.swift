import Foundation

/// Narrow, privacy-preserving projection of the first-party Magpie trace. An
/// order is a decision's plan; only a matching, unfinished Try is in flight.
struct RoutingSnapshot: Equatable, Sendable {
    let available: Bool
    let routes: [RoutingDecision]
    let seq: Int?
    let activeCount: Int
    /// A partly readable feed is useful, but its counts are lower bounds.
    let omittedRoutes: Int
    enum Invalid: Error { case response }

    static func load(_ api: MagpieAPI) async throws -> Self {
        let response = try await api.get("/api/gateway/trace")
        try Task.checkCancellation()
        return try project(response)
    }
    static func project(_ json: MagpieJSON) throws -> Self {
        guard let available = json["mine"].boolValue else { throw Invalid.response }
        guard available else { return .init(available:false, routes:[], seq:nil, activeCount:0, omittedRoutes:0) }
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
        guard raw.isEmpty || !records.isEmpty else { throw Invalid.response }
        return .init(available:true,routes:records,seq:json["seq"].intValue,
                     activeCount:records.filter { !$0.finished }.count,
                     omittedRoutes:raw.count - records.count)
    }
}

enum RoutePhase: String, Equatable, Sendable {
    case routing = "Choosing route"
    case active = "In flight"
    case finished = "Finished"
    case failed = "Failed"
    case canceled = "Canceled"
}

enum RouteSeatState: String, Equatable, Sendable {
    case planned = "Planned"
    case notTried = "Not tried"
    case resting = "Resting at decision"
    case active = "Sending"
    case finished = "Attempt ended"
    case observed = "Attempt recorded"
    case answered = "Answered"
    case failed = "Attempt failed"
    case canceled = "Canceled"
}

struct RoutingDecision: Identifiable, Equatable, Sendable {
    let id: Int
    let seq: Int?
    let start: Date?
    let agent: String
    let requested: String
    let group: String?
    let strategy: String?
    let finished: Bool
    let phase: RoutePhase
    let status: Int?
    let seats: [RoutingSeat]
    /// Observed tries in recorded order, not the candidate plan. Do not retain
    /// raw upstream errors, request bodies, or secret identifiers.
    let outcomes: [RoutingAttemptOutcome]

    var failedAttemptCount: Int { outcomes.filter(\.failed).count }

    /// Keep the last observed attempts visible even if their ranks fall past
    /// the candidate preview. Preserve planned order; the outcome history
    /// separately shows chronological order (including repeated use of a seat).
    func visibleSeats(limit: Int) -> [RoutingSeat] {
        let pinned = Set(outcomes.suffix(2).map(\.seatID))
        return seats.enumerated().compactMap { index, seat in
            index < limit || pinned.contains(seat.id) ? seat : nil
        }
    }

    struct Attempt {
        let id: String, model: String, fixed: String
        let done: Bool
        let failed: Bool
        let status: Int?
        init?(_ item: MagpieJSON) {
            guard let id = item["id"].stringValue, !id.isEmpty,
                  let done = item["done"].boolValue else { return nil }
            self.id = id; self.model = item["model"].stringValue ?? ""; self.fixed = item["fixed"].stringValue ?? ""
            self.done = done; self.status = item["status"].intValue
            failed = (status ?? 0) >= 400 || item["fail"].stringValue?.isEmpty == false || item["error"].stringValue?.isEmpty == false
        }
    }

    static func project(_ raw: MagpieJSON, date: (String)->Date?) -> Self? {
        guard let id = raw["id"].intValue, let done = raw["done"].boolValue else { return nil }
        let agent = raw["agent"].stringValue ?? ""
        let model = raw["model"].stringValue ?? ""
        let group = raw["group"]["name"].stringValue
        let strategy = raw["group"]["routing"].stringValue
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
            if done && !failed && index == last && tr.done && success { return .answered }
            return tr.done ? .finished : .observed
        }

        let seats: [RoutingSeat] = order.enumerated().map { index, item -> RoutingSeat in
            let candidate = latest[index]
            let label = item["name"].stringValue ?? item["provider"].stringValue ?? "Provider"
            let provider = label.isEmpty ? "Provider" : label
            let kind = item["kind"].stringValue ?? ""
            let who = kind == "account" ? (item["who"].stringValue ?? "Account") : (kind == "key" ? "API key" : "")
            let quota: Double? = item["known"].boolValue == true ? item["used"].doubleValue.flatMap { $0.isFinite ? (100 - min(100,max(0,$0))) / 100 : nil } : nil
            return .init(id:"order-\(index)", rank:index+1, label:provider, account:who,
                         model:item["model"].stringValue ?? "", plan:item["plan"].stringValue ?? "",
                         status:candidate.map(state) ?? (item["rest"].objectValue != nil ? .resting : (done ? .notTried : .planned)),
                         http:candidate.flatMap { attempts[$0].status }.flatMap { $0 > 0 ? $0 : nil },
                         quota:quota, attempts:countBySeat[index, default: 0])
        }
        // Do not discard real attempts omitted from the planned order.
        let unmatched = attempts.indices.filter { seatIndices[$0] == nil }.map { index in
            let tr = attempts[index]
            return RoutingSeat(id:"try-\(index)",rank:nil,label:"Observed attempt",account:"",
                        model:tr.model,plan:"",status:state(index),http:tr.status.flatMap { $0 > 0 ? $0 : nil },quota:nil,attempts:1)
        }
        let allSeats = seats + unmatched
        let byProjectedID = Dictionary(uniqueKeysWithValues: allSeats.map { ($0.id, $0) })
        let outcomes = attempts.enumerated().map { index, tr in
            let key = seatIndices[index].map { "order-\($0)" } ?? "try-\(index)"
            let seat = byProjectedID[key]
            return RoutingAttemptOutcome(
                id:index, seatID:key, rank:seat?.rank, provider:seat?.label ?? "Observed attempt",
                account:seat?.account ?? "", model:tr.model.isEmpty ? (seat?.model ?? "") : tr.model,
                state:state(index), http:tr.status.flatMap { $0 > 0 ? $0 : nil }, failed:tr.failed
            )
        }
        return .init(id:id,seq:raw["seq"].intValue,start:raw["time"].stringValue.flatMap(date),
                     agent:agent.isEmpty ? "Client" : agent,
                     requested:model.isEmpty ? "Requested model" : model,
                     group:group.flatMap { $0.isEmpty ? nil : $0 },
                     strategy:strategy.flatMap { $0.isEmpty ? nil : $0 },
                     finished:done || canceled,phase:phase,status:status.flatMap { $0 > 0 ? $0 : nil },seats:allSeats,
                     outcomes:outcomes)
    }
}

struct RoutingAttemptOutcome: Identifiable, Equatable, Sendable {
    let id: Int
    let seatID: String
    let rank: Int?
    let provider: String
    let account: String
    let model: String
    let state: RouteSeatState
    let http: Int?
    let failed: Bool

    var destination: String {
        return [rank.map { "#\($0)" } ?? "", provider, account.isEmpty ? model : account]
            .filter { !$0.isEmpty }.joined(separator:" · ")
    }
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
}

/// Current configuration is a separate view, not inferred from old traces.
enum RoutingReadiness: String {
    case off = "Off", ready = "Ready", notReady = "Not ready", unknown = "Unknown"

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

