import Foundation

private extension MagpieJSON {
    var groupText: String? {
        guard let text = stringValue, !text.isEmpty else { return nil }
        return text
    }
    var groupStrings: [String] { (arrayValue ?? []).compactMap(\.groupText) }

    func groupRows(_ key: String) throws -> [MagpieJSON] {
        guard let value = objectValue?[key] else { throw ManageCatalog.Failure.invalid }
        switch value {
        case .null: return []
        case .array(let rows): return rows
        default: throw ManageCatalog.Failure.invalid
        }
    }
}

/// What a group looked like when its editor opened. Saving replaces the whole
/// group on the server, so a save is refused when it changed in the meantime.
struct GroupBaseline: Equatable, Sendable {
    let id: String
    let original: [String:MagpieJSON]?

    private static let derived: Set<String> = [
        "ready","memberInfo","holds","offers","shared","picked","windows","patterns","decides",
        "ref","classifierFailed","deciding","corrections","moves","refind","matched","auto",
        "disabled","pinned","hidden","seen","spelled","routedAt","behindAt","first"
    ]

    // Compare exactly the configuration we would send, ignoring pattern expansion.
    static func configuration(_ group: MagpieJSON) throws -> [String:MagpieJSON] {
        guard var body = group.objectValue else { throw ManageCatalog.Failure.invalid }
        for key in derived { body[key] = nil }
        body["from"] = nil
        for key in ["members","matched"] where group[key] != .null {
            guard group[key].arrayValue?.count == group[key].groupStrings.count else {
                throw ManageCatalog.Failure.invalid
            }
        }
        let matched = Set(group["matched"].groupStrings)
        if !matched.isEmpty, let members = group["members"].arrayValue {
            body["members"] = .array(members.filter { !matched.contains($0.stringValue ?? "") })
        }
        return body
    }

    static func reserved(_ groups: [MagpieJSON]) throws -> Set<String> {
        var ids = Set<String>()
        for group in groups {
            guard let id = group["id"].groupText else { throw ManageCatalog.Failure.invalid }
            ids.insert(id.lowercased())
            if let alias = group["listedAs"].groupText { ids.insert(alias.lowercased()) }
            for old in group["former"].groupStrings { ids.insert(old.lowercased()) }
        }
        return ids
    }

    func verify(_ api: MagpieAPI) async throws {
        let latest = try await api.get("/api/groups")
        try verify(latest)
    }

    func verify(_ latest: MagpieJSON) throws {
        let groups = try latest.groupRows("groups")
        if let original {
            guard let current = groups.first(where: { $0["id"].stringValue == id }) else {
                throw ManageCatalog.Failure.server(String(localized: "This group was removed after you opened it. Return to the group list."))
            }
            guard try Self.configuration(current) == original else {
                throw ManageCatalog.Failure.server(String(localized: "This group changed on the server after you opened it. Reopen it to see the latest version."))
            }
        } else if try Self.reserved(groups).contains(id.lowercased()) {
            throw ManageCatalog.Failure.server(String(localized: "This group ID is now taken. Choose another name or reopen the editor."))
        }
    }
}

struct GroupStrategy: Identifiable, Sendable {
    let id: String
    let title: String
    let explanation: String

    init(_ id: String) {
        self.id = id == "smart" ? "" : id
        switch self.id {
        case "": title = String(localized: "Quota first"); explanation = String(localized: "Use the account whose quota renews soonest.")
        case "order": title = String(localized: "In order"); explanation = String(localized: "Use the first member until it can’t answer, then try the next.")
        case "rotate": title = String(localized: "In turn"); explanation = String(localized: "Each message goes to the next member.")
        case "usage": title = String(localized: "Least used first"); explanation = String(localized: "Try the least used member first.")
        case "fast": title = String(localized: "Speed first"); explanation = String(localized: "Try the fastest member first.")
        case "cheap": title = String(localized: "Cheapest first"); explanation = String(localized: "Try the lowest-cost member first.")
        case "free": title = String(localized: "Free first"); explanation = String(localized: "Try free members first.")
        case "manual": title = String(localized: "Manual"); explanation = String(localized: "Always use the member you pick.")
        default: title = id; explanation = String(localized: "Use this server’s custom strategy.")
        }
    }
}

struct GroupChoice: Identifiable, Sendable {
    let id: String
    let name, providerName: String
    let provider, model: String
    let account: String?
    let ready, testable: Bool

    init(id: String, info: MagpieJSON, catalog: MagpieJSON) {
        self.id = id
        let parts = id.split(separator:"#",maxSplits:1,omittingEmptySubsequences:false)
        account = parts.count > 1 ? String(parts[1]) : nil
        let path = parts[0].split(separator:"/",maxSplits:1)
        let modelID = path.count == 2 ? String(path[1]) : ""
        // A model's own ID may contain a colon ("x:free"); only what follows the
        // catalog's ID is an effort.
        let known = catalog["id"].groupText.map { $0 == String(parts[0]) } ?? false
        let base = known ? modelID : Self.withoutEffort(modelID)
        let effort = String(modelID.dropFirst(base.count))
        let group = info["group"].boolValue == true || id.hasPrefix("group/")
        let providerID = info["provider"].groupText ?? catalog["provider"].groupText ?? String(path.first ?? "")
        let modelName = info["model"].groupText ?? base
        provider = providerID
        model = modelName
        if group {
            name = info["name"].groupText ?? catalog["name"].groupText ?? modelID
            providerName = String(localized: "Routing groups")
        } else {
            name = (catalog["name"].groupText ?? modelName) + effort
            providerName = info["name"].groupText ?? catalog["providerName"].groupText ?? providerID
        }
        let available = info["ready"].boolValue ?? catalog["ready"].boolValue ?? (!group && catalog != .null)
        ready = available && info["providerOff"].boolValue != true && catalog["disabled"].boolValue != true
        testable = !group && !providerID.isEmpty && !modelName.isEmpty &&
            info["modelTest"] == .null && catalog["modelTest"] == .null
    }

    static func withoutEffort(_ id: String) -> String {
        id.lastIndex(of:":").map { String(id[..<$0]) } ?? id
    }

    func title(hidden: Bool) -> String {
        let text = MRAccounts.text(name,hidden:hidden)
        guard let account else { return text }
        return text + " · " + MRAccounts.label(account,hidden:hidden)
    }

    static func displayID(_ id: String, hidden: Bool) -> String {
        guard hidden, let hash = id.firstIndex(of:"#") else { return MRAccounts.text(id,hidden:hidden) }
        let account = String(id[id.index(after:hash)...])
        return MRAccounts.text(String(id[...hash]),hidden:hidden) + MRAccounts.label(account,hidden:hidden)
    }
}

struct GroupDraft {
    private let recordID: String?
    private let original: [String:MagpieJSON]?
    private let reserved: Set<String>
    private let initialMembers: [String]
    private let hasPattern: Bool
    let automatic: Bool
    let matched: [String]
    let strategies: [GroupStrategy]
    let choices: [GroupChoice]
    let byID: [String:GroupChoice]
    var name: String
    var routing: String
    var members: [String]
    var pick: String

    init(_ document: MagpieJSON, recordID: String?) throws {
        let groups = try document.groupRows("groups")
        self.recordID = recordID
        reserved = try GroupBaseline.reserved(groups)
        let group: MagpieJSON
        if let recordID {
            guard let row = groups.first(where: { $0["id"].stringValue == recordID }) else {
                throw ManageCatalog.Failure.server(String(localized: "This group is no longer on the server."))
            }
            group = row
            original = try GroupBaseline.configuration(row)
        } else {
            group = .null
            original = nil
        }
        name = group["name"].stringValue ?? ""
        automatic = group["auto"].boolValue == true
        let patterns = group["match"]
        hasPattern = patterns.groupText != nil || !patterns.groupStrings.isEmpty
        matched = group["matched"].groupStrings
        initialMembers = original?["members"]?.groupStrings ?? []
        members = initialMembers
        pick = group["pick"].stringValue ?? ""
        let strategy = GroupStrategy(group["routing"].stringValue ?? "")
        routing = strategy.id
        var options = ["","order","rotate","usage","fast","cheap","free","manual"].map(GroupStrategy.init)
        if !options.contains(where: { $0.id == strategy.id }) { options.append(strategy) }
        strategies = options

        var info = [String:MagpieJSON]()
        for row in group["memberInfo"].arrayValue ?? [] {
            if let id = row["id"].groupText { info[id] = row }
        }
        var catalog = [String:MagpieJSON]()
        var available = [String]()
        for row in document["models"].arrayValue ?? [] {
            guard let id = row["id"].groupText, catalog[id] == nil, !id.hasPrefix("group/") else { continue }
            catalog[id] = row
            available.append(id)
        }
        for row in groups {
            guard let id = row["id"].groupText, id != recordID, catalog["group/" + id] == nil else { continue }
            catalog["group/" + id] = row
            available.append("group/" + id)
        }
        var index = [String:GroupChoice]()
        for id in available + members + matched {
            let plain = String(id.prefix { $0 != "#" })
            index[id] = GroupChoice(id:id,info:info[id] ?? .null,
                                    catalog:catalog[plain] ?? catalog[GroupChoice.withoutEffort(plain)] ?? .null)
        }
        byID = index
        choices = available.compactMap { index[$0] }
    }

    private var initialName: String { original?["name"]?.stringValue ?? "" }
    private var initialRouting: String { GroupStrategy(original?["routing"]?.stringValue ?? "").id }
    private var initialPick: String { original?["pick"]?.stringValue ?? "" }
    private var cleanName: String { name.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var renamed: Bool { name != initialName && cleanName != initialName }
    var allMembers: [String] { members + matched }
    private func resolvedPick(_ id: String) -> String {
        allMembers.contains(id) ? id : (allMembers.first ?? "")
    }
    var selected: String { resolvedPick(pick) }
    func maskedName(hidden: Bool) -> Bool {
        name == initialName && MRAccounts.text(name,hidden:hidden) != name
    }
    var changed: Bool {
        renamed || members != initialMembers || routing != initialRouting ||
            (routing == "manual" && selected != resolvedPick(initialPick))
    }
    var validName: Bool { (1...100).contains(cleanName.count) }
    var canSave: Bool { changed && validName && (!members.isEmpty || hasPattern) }

    private var newID: String {
        var base = cleanName.lowercased()
            .replacingOccurrences(of:"[^a-z0-9.]+",with:"-",options:.regularExpression)
            .replacingOccurrences(of:"[.]+",with:".",options:.regularExpression)
            .trimmingCharacters(in:CharacterSet(charactersIn:"-."))
        if base.isEmpty { base = "group" }
        if base.hasPrefix("auto-") { base = "my-" + base }
        var id = base
        var n = 2
        while reserved.contains(id) { id = "\(base)-\(n)"; n += 1 }
        return id
    }

    func save(hidden: Bool) -> ManageCommand {
        let id = recordID ?? newID
        var body = original ?? [:]
        body["id"] = .string(id)
        if original == nil || renamed { body["name"] = .string(cleanName) }
        if original == nil || routing != initialRouting { body["routing"] = .string(routing) }
        if original == nil || members != initialMembers {
            body["members"] = .array(members.filter { !matched.contains($0) }.map(MagpieJSON.string))
        }
        if routing == "manual" || (!initialPick.isEmpty && !allMembers.contains(initialPick)) {
            body["pick"] = selected.isEmpty ? nil : .string(selected)
        }
        var review = MRAccounts.text(effect,hidden:hidden)
        if routing == "manual", !selected.isEmpty, selected != initialPick || routing != initialRouting {
            review += String(localized: " Route to \(GroupChoice.displayID(selected,hidden:hidden)).")
        }
        return .init(label:original == nil ? String(localized: "Create group") : String(localized: "Save group"),
                     effect:review,path:"/api/groups/save",arguments:body,
                     expects:GroupBaseline(id:id,original:original))
    }

    private var effect: String {
        let strategy = GroupStrategy(routing).title
        if original == nil {
            let count = members.count == 1 ? String(localized: "1 member") : String(localized: "\(members.count) members")
            return String(localized: "Create “\(cleanName)” with \(count) using \(strategy).")
        }
        var changes = [String]()
        if renamed { changes.append(String(localized: "Rename “\(initialName)” to “\(cleanName)”.")) }
        else { changes.append(String(localized: "Update “\(initialName)”.")) }
        let old = Set(initialMembers), new = Set(members)
        let added = new.subtracting(old).count, removed = old.subtracting(new).count
        if added > 0 { changes.append(added == 1 ? String(localized: "Add 1 member.") : String(localized: "Add \(added) members.")) }
        if removed > 0 { changes.append(removed == 1 ? String(localized: "Remove 1 member.") : String(localized: "Remove \(removed) members.")) }
        if initialMembers.filter(new.contains) != members.filter(old.contains) { changes.append(String(localized: "Reorder members.")) }
        if routing != initialRouting { changes.append(String(localized: "Change strategy from \(GroupStrategy(initialRouting).title) to \(strategy).")) }
        return changes.joined(separator:" ")
    }
}

struct GroupVersion: Identifiable {
    let id: Int
    let date: Date
    let title, strategy: String
    let members: [String]

    static func request(recordID: String) -> MagpieJSON {
        .object(["id":.string(recordID)])
    }

    static func parse(_ document: MagpieJSON) throws -> [Self] {
        let rows = try document.groupRows("versions")
        let standard = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        return try rows.reversed().map { row in
            guard let id = row["v"].intValue, let at = row["at"].stringValue,
                  let date = fractional.date(from:at) ?? standard.date(from:at),
                  let kind = row["kind"].groupText, row["group"].objectValue != nil else {
                throw ManageCatalog.Failure.invalid
            }
            let title: String
            switch kind {
            case "before": title = String(localized: "Before the first change")
            case "created": title = String(localized: "Created")
            case "changed": title = String(localized: "Changed")
            case "renamed": title = String(localized: "Renamed")
            case "restored": title = row["from"].intValue.map { String(localized: "Restored from version \($0)") } ?? String(localized: "Restored")
            case "removed": title = String(localized: "Removed")
            case "found": title = String(localized: "Found by Magpie")
            default: title = kind
            }
            let group = row["group"]
            return Self(id:id,date:date,title:title,strategy:GroupStrategy(group["routing"].stringValue ?? "").title,
                        members:group["members"].groupStrings)
        }
    }

    func restore(recordID: String) -> ManageCommand {
        .init(label:String(localized: "Restore version"),effect:String(localized: "Version \(id) will replace the current members and strategy. You can undo this from the version list."),
              path:"/api/groups/restore",arguments:["id":.string(recordID),"version":.number(Double(id))],caution:true)
    }
}
