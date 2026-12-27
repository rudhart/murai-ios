import Foundation

/// Presentation-only projection. Raw credentials, server paths, headers, request
/// bodies and plugin configuration are never retained in view state.
enum ManageArea: String, CaseIterable, Identifiable, Sendable {
    case providers, groups, agents, plugins, discovery
    var id: Self { self }
    var title: String { switch self {
    case .providers: return "Providers"
    case .groups: return "Routing groups"
    case .agents: return "Agent assignments"
    case .plugins: return "Installed plugins"
    case .discovery: return "Routing preferences"
    }}
    var icon: String { switch self {
    case .providers: return "square.stack.3d.up"
    case .groups: return "arrow.triangle.branch"
    case .agents: return "point.3.connected.trianglepath.dotted"
    case .plugins: return "puzzlepiece.extension"
    case .discovery: return "switch.2"
    }}
    var subtitle: String { switch self {
    case .providers: return "Accounts, keys and model inventory"
    case .groups: return "Member order and manual picks"
    case .agents: return "Choose which model each agent uses"
    case .plugins: return "Inspect and control installed extensions"
    case .discovery: return "Group discovery and server templates"
    }}
    var endpoint: String { switch self {
    case .providers: return "/api/providers"
    case .groups, .discovery: return "/api/groups"
    case .agents: return "/api/state"
    case .plugins: return "/api/plugins"
    }}
    var field: String { self == .discovery ? "groups" : rawValue }
}

struct ManageCommand: Identifiable, Equatable, Sendable {
    let id = UUID()
    var label: String
    var effect: String
    var path: String
    var arguments: [String: MagpieJSON]
    var input: String? = nil
    var caution = false
    /// Allows the minutes a slow server action needs.
    var patient = false
    /// Checked against the server right before sending; a mismatch sends nothing.
    var expects: GroupBaseline? = nil
}
struct ManageLine: Identifiable, Sendable {
    var id: String
    var title: String
    var detail = ""
    var symbol: String? = nil
    var operation: ManageCommand? = nil
    var isAccount = false
    var exposed: Bool? = nil
    var context: Int? = nil
    var modelTest: String? = nil

    func displayTitle(hideAccounts: Bool) -> String {
        isAccount ? MRAccounts.label(title, hidden: hideAccounts)
                  : MRAccounts.text(title, hidden: hideAccounts)
    }

    func displayDetail(hideAccounts: Bool) -> String {
        MRAccounts.text(detail, hidden: hideAccounts)
    }

    func matchesSearch(_ query: String, hideAccounts: Bool) -> Bool {
        displayTitle(hideAccounts: hideAccounts).localizedCaseInsensitiveContains(query) ||
        displayDetail(hideAccounts: hideAccounts).localizedCaseInsensitiveContains(query)
    }
}
struct ManageBlock: Identifiable, Sendable {
    var id: String { title }
    var title: String
    var lines: [ManageLine]
}
struct ManageEntry: Identifiable, Sendable {
    var id: String
    var title: String
    var subtitle: String
    var status: String? = nil
    var commands: [ManageCommand] = []
    var blocks: [ManageBlock] = []

    func displayTitle(hideAccounts: Bool) -> String {
        MRAccounts.text(title, hidden: hideAccounts)
    }

    func displaySubtitle(hideAccounts: Bool) -> String {
        MRAccounts.text(subtitle, hidden: hideAccounts)
    }

    func matchesSearch(_ query: String, hideAccounts: Bool) -> Bool {
        displayTitle(hideAccounts: hideAccounts).localizedCaseInsensitiveContains(query) ||
        displaySubtitle(hideAccounts: hideAccounts).localizedCaseInsensitiveContains(query)
    }
}
enum ManageCatalog {
    static let modelBlock = "Model catalog"

    /// A line for the user about an accepted change, when its reply says more than "done".
    static func outcome(of op: ManageCommand, _ reply: MagpieJSON) -> String? {
        guard op.path == "/api/provider/models" else { return nil }
        var parts: [String] = []
        if let count = reply["count"].intValue, count >= 0 {
            parts.append(count == 1 ? "1 model." : "\(count) models.")
        }
        let change = reply["change"]
        let added = strings(change["added"]).count
        if added > 0 { parts.append("\(added) new.") }
        let removed = strings(change["removed"]).count
        if removed > 0 { parts.append("\(removed) no longer listed.") }
        let dropped = strings(reply["dropped"]).compactMap { MagpieAPIError.sanitizedServerError($0) }
        if !dropped.isEmpty {
            let shown = dropped.prefix(5).joined(separator: ", ")
            let extra = dropped.count - 5
            let names = extra > 0 ? "\(shown), and \(extra) more" : shown
            parts.append("Removed from your picks: \(names).")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    enum Failure: Error { case invalid, server(String?) }

    static func mutationFailureMessage(for error: Error) -> String {
        let serverText: String?
        if case let Failure.server(detail) = error {
            serverText = detail
        } else if let apiError = error as? MagpieAPIError {
            serverText = apiError.serverError
        } else {
            serverText = nil
        }
        if let detail = MagpieAPIError.sanitizedServerError(serverText) {
            return "\(detail)\n\nRefresh the server state before trying again."
        }
        return "Magpie did not confirm the change. Refresh the server state before trying again."
    }

    static func pluginName(from spec: String) -> String? {
        var text = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let cut = text.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            text = String(text[..<cut])
        }
        if let schemeEnd = text.range(of: "://") {
            let afterScheme = text[schemeEnd.upperBound...]
            guard let slash = afterScheme.firstIndex(of: "/") else { return nil }
            text = String(afterScheme[slash...])
        } else if let colon = text.firstIndex(of: ":") {
            let prefix = text[..<colon]
            if !prefix.contains("/") && !prefix.contains("\\") {
                let rest = String(text[text.index(after: colon)...])
                if ["github", "gitlab", "bitbucket"].contains(prefix.lowercased()), !rest.contains("/") {
                    return nil
                }
                text = rest
            }
        }
        text = text.replacingOccurrences(of: "\\", with: "/")
        let parts = text.split(separator: "/", omittingEmptySubsequences: true)
        guard var last = parts.last.map(String.init) else { return nil }
        if let at = last.lastIndex(of: "@"), at > last.startIndex {
            last = String(last[..<at])
        }
        if last.lowercased().hasSuffix(".git") {
            last = String(last.dropLast(4))
        }
        last = last.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !last.isEmpty, last != ".", last != "..", !last.hasPrefix("@") else { return nil }
        return last
    }

    private static func safeMaskedKey(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.contains("…") || trimmed.contains("...") || trimmed.contains("*") || trimmed.contains("•") else {
            return nil
        }
        return trimmed
    }
    private static func val(_ j: MagpieJSON, _ key: String) -> String { j[key].stringValue ?? "" }
    private static func label(_ j: MagpieJSON, _ keys: [String], _ fallback: String) -> String {
        keys.lazy.map { val(j,$0) }.first { !$0.isEmpty } ?? fallback
    }
    private static func strings(_ j: MagpieJSON) -> [String] { (j.arrayValue ?? []).compactMap(\.stringValue) }
    private static func rows(_ j: MagpieJSON, _ key: String) -> [MagpieJSON] { j[key].arrayValue ?? [] }
    private static func unique<T>(_ items: [T], by key: (T)->String) -> [T] {
        var seen = Set<String>(); return items.filter { seen.insert(key($0)).inserted }
    }
    private static func command(_ label: String, _ effect: String, _ path: String,
                                _ body: [String: MagpieJSON], caution: Bool = false, input: String? = nil) -> ManageCommand {
        .init(label: label, effect: effect, path: path, arguments: body, input: input, caution: caution)
    }
    private static func block(_ name: String, _ lines: [ManageLine]) -> ManageBlock { .init(title: name, lines: unique(lines, by: { $0.id })) }

    static func read(_ api: MagpieAPI, area: ManageArea) async throws -> [ManageEntry] {
        let document = try await api.get(area.endpoint)
        try Task.checkCancellation()
        return try project(document, area: area)
    }
    static func project(_ doc: MagpieJSON, area: ManageArea) throws -> [ManageEntry] {
        guard let obj = doc.objectValue, let list = obj[area.field] else { throw Failure.invalid }
        let items: [MagpieJSON]
        // Many Go handlers emit null rather than [] when no records exist.
        switch list { case .array(let a): items = a; case .null: items = []; default: throw Failure.invalid }
        if area == .discovery { return discovery(doc) }
        let pool = rows(doc,"options")
        let lists = rows(doc,"optionLists")
        let result = items.compactMap { item -> ManageEntry? in
            let id = val(item, area == .plugins ? "spec" : "id")
            guard !id.isEmpty else { return nil }
            switch area {
            case .providers: return provider(item, id)
            case .groups: return group(item, id)
            case .agents: return agent(item, id, pool: pool, lists: lists)
            case .plugins: return plugin(item, id)
            case .discovery: return nil
            }
        }
        return unique(result, by: { $0.id })
    }
    private static func provider(_ p: MagpieJSON, _ id: String) -> ManageEntry {
        let title = label(p,["displayName","name"],id)
        let off = p["off"].boolValue ?? false
        let models = rows(p,"models")
        var e = ManageEntry(id: id, title: title, subtitle: "\(models.count) models", status: off ? "Paused" : "Enabled")
        let availability = off ? "Resume provider" : "Pause provider"
        e.commands = [command(availability, off ? "Models from \(title) will be available to agents again." : "\(title) will stop serving agents. Magpie may move affected agents to another provider.", "/api/provider/" + (off ? "on" : "off"), ["id": .string(id)], caution: !off)]
        if !off {
            e.commands.insert(ManageCommand(
                label: "Fetch models",
                effect: "Magpie asks \(title) for its current model list. Picked models that are no longer listed are removed.",
                path: "/api/provider/models",
                arguments: ["id": .string(id)],
                caution: false,
                patient: true
            ), at: 0)
            e.commands.append(command("Pause for one hour", "Magpie will temporarily take \(title) out of the pool. Affected agents may be reassigned.", "/api/provider/off", ["id":.string(id),"hours":.number(1)], caution: true))
        }
        let providerModelTest = MagpieAPIError.sanitizedServerError(p["modelTest"].stringValue)
        let a = p["account"]
        let agent = val(a,"agent")
        let members = rows(a,"logins").enumerated().compactMap { i, login -> ManageLine? in
            let user = label(login,["user","name"],"")
            guard !user.isEmpty else { return nil }
            let active = login["active"].boolValue ?? (user == val(a,"user"))
            let on = login["on"].boolValue ?? active
            let who = val(p["accountNames"],user)
            let caption = who.isEmpty ? user : who
            let action: ManageCommand? = agent.isEmpty ? nil : command(on ? "Pause account" : "Resume account", "Change availability for \(caption) on \(title). This can change which account receives the next request.", "/api/login/" + (on ? "off" : "on"), ["agent":.string(agent),"user":.string(user)], caution: on)
            return .init(id: user, title: caption, detail: [active ? "Current" : (on ? "Enabled" : "Paused"),val(login,"plan")].filter { !$0.isEmpty }.joined(separator:" · "), symbol: "person.crop.circle", operation: action, isAccount: true)
        }
        if !members.isEmpty { e.blocks.append(block("Signed-in accounts",members)) }
        let keys = rows(p,"keyList").enumerated().compactMap { index, k -> ManageLine? in
            let ref = val(k,"id")
            guard !ref.isEmpty else { return nil }
            let explicitName = val(k,"name").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = !explicitName.isEmpty ? explicitName : (safeMaskedKey(val(k,"masked")) ?? "Key \(index + 1)")
            let enabled = k["on"].boolValue ?? (k["active"].boolValue ?? false)
            let action = command(enabled ? "Pause key" : "Resume key", "Change availability for \(name) on \(title). Pausing its last key can move agents to another provider.", "/api/keys/" + (enabled ? "off" : "on"), ["ID": .string(id), "Ref": .string(ref)], caution: enabled)
            return .init(id: ref, title: name, detail: [enabled ? "Enabled" : "Paused", val(k,"plan")].filter { !$0.isEmpty }.joined(separator: " · "), symbol:"key", operation:action)
        }
        if !keys.isEmpty { e.blocks.append(block("API keys", keys)) }
        let modelLines = models.compactMap { m -> ManageLine? in
            let code = val(m,"id"); guard !code.isEmpty else { return nil }
            let name = label(m,["name"],code)
            let isExposed = m["on"].boolValue == true
            let contextSize = m["context"].intValue.flatMap { $0 > 0 ? $0 : nil }
            let testReason = MagpieAPIError.sanitizedServerError(m["modelTest"].stringValue) ?? providerModelTest
            var tags = [isExposed ? "Exposed" : "Not exposed"]
            if let n = contextSize { tags.append("\(n.formatted()) context") }
            return .init(id:code, title:name, detail:tags.joined(separator:" · "),
                         operation: command("Rename model", "Set the display name for \(code) on \(title). Agent model lists will use this name.", "/api/provider/name", ["id":.string(id),"model":.string(code)], input:"modelName"),
                         exposed:isExposed, context:contextSize, modelTest:testReason)
        }
        if !modelLines.isEmpty { e.blocks.append(block(modelBlock, modelLines)) }
        return e
    }
    private static func group(_ g: MagpieJSON, _ id: String) -> ManageEntry {
        let title = label(g, ["name"], id)
        let auto = g["auto"].boolValue == true
        let off = g["disabled"].boolValue == true
        let routing = label(g,["routing"],"smart")
        let picked = label(g,["picked","pick"],"")
        let members = rows(g,"memberInfo")
        var e = ManageEntry(id: id, title: title, subtitle: GroupStrategy(routing).title,
                            status: RoutingReadiness.status(off:off,ready:g["ready"].boolValue).rawValue)
        if !auto {
            e.commands.append(command(off ? "Enable group" : "Disable group", "Change whether agents can use \(title). Its members and configuration are kept.", "/api/groups/switch", ["id":.string(id),"on":.bool(off)], caution: !off))
        }
        e.commands.append(command("Duplicate group", "Create a separate copy of \(title) with a new name. The original remains unchanged.", "/api/groups/copy", ["id":.string(id)], input:"name"))
        if g["refind"].boolValue == true {
            e.commands.append(command("Give back to Magpie", "Magpie will replace your changes and manage this group automatically again.", "/api/groups/refind", ["id":.string(id)], caution:true))
        }
        let removal = auto ? "Hide this automatic group. Agents will no longer be able to use it." : "Delete this group. Agents using it may need a new route."
        e.commands.append(command(auto ? "Hide automatic group" : "Delete group", removal, "/api/groups/delete", ["id":.string(id)], caution:true))
        let fallbackMembers = strings(g["members"]).map { MagpieJSON.object(["id":.string($0)]) }
        let lines = (members.isEmpty ? fallbackMembers : members).compactMap { m -> ManageLine? in
            let ref = val(m,"id"); guard !ref.isEmpty else { return nil }
            let current = picked == ref
            let name = label(m,["model","name"],ref)
            let action = !auto && !off && !current && routing == "manual" && m["ready"].boolValue == true ? command("Route to this member", "New requests to \(title) will go to \(ref) until you choose another member.", "/api/groups/pick", ["id": .string(id),"pick": .string(ref)]) : nil
            let state = RoutingReadiness.status(off:off || m["providerOff"].boolValue == true,ready:m["ready"].boolValue)
            return .init(id:ref, title:name, detail: [val(m,"provider"), current && state != .off ? "Selected" : state.rawValue].filter { !$0.isEmpty }.joined(separator:" · "), symbol: current ? "checkmark.circle" : nil, operation:action)
        }
        e.blocks = [block("Members in server order",lines)]
        return e
    }
    private static func agent(_ a: MagpieJSON, _ id: String, pool: [MagpieJSON], lists: [MagpieJSON]) -> ManageEntry {
        let title = label(a,["name"],id)
        var e = ManageEntry(id:id, title:title, subtitle:"Model assignments", status: a["wired"].boolValue == true ? "Connected" : nil)
        let fields = unique(rows(a,"fields"), by:{val($0,"key")})
        e.blocks = fields.compactMap { f -> ManageBlock? in
            let key = val(f,"key"); guard !key.isEmpty else { return nil }
            let name = label(f,["label"],key)
            let current = val(f,"value")
            var options = rows(f,"options")
            if let li = f["list"].intValue, li > 0, li <= lists.count, let indexes = lists[li-1].arrayValue {
                options = indexes.compactMap { j in guard let i = j.intValue, pool.indices.contains(i) else { return nil }; return pool[i] }
            }
            if options.isEmpty { options = rows(f["setting"],"options") }
            let lines = options.compactMap { option -> ManageLine? in
                guard let value = option["value"].stringValue else { return nil }
                let caption = label(option,["label"],value.isEmpty ? "Default" : value)
                let selected = current == value
                return .init(id:value, title:caption, detail: selected ? "Selected" : val(option,"group"), symbol: selected ? "checkmark.circle.fill" : nil, operation: selected ? nil : command("Assign \(caption)", "Change \(name) for \(title) on the server. This updates the host agent’s configuration.", "/api/set", ["agent":.string(id),"field":.string(key),"value":.string(value)]))
            }
            return block(name + (name == key ? "" : " · \(key)"), lines.isEmpty ? [.init(id:key,title: current.isEmpty ? "Default" : current, detail:"Current value")] : lines)
        }
        return e
    }
    private static func plugin(_ p: MagpieJSON, _ id: String) -> ManageEntry {
        // Never display directories, hosts, or owners from a plugin spec.
        let explicit = ["ownName","name","packageName","package"]
            .lazy.map { val(p,$0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        let title = explicit ?? pluginName(from: id) ?? "Installed extension"
        let off = p["off"].boolValue ?? false
        let flagged = p["risk"].boolValue == true || p["malware"].objectValue != nil
        var e = ManageEntry(id:id, title:title, subtitle: label(p,["version"],"Version unreported"), status: off ? "Off" : "Enabled")
        if !off || !flagged {
            e.commands = [command(off ? "Enable plugin" : "Disable plugin", off ? "Magpie may run this installed extension on its host. Enable \(title) only if you trust it." : "\(title) will stop serving its tools and providers. Existing routes may be affected.", "/api/plugins/off", ["Spec":.string(id),"Off":.bool(!off)], caution:true)]
        }
        var meta: [ManageLine] = []
        if flagged { meta.append(.init(id:"risk",title:"Flagged by server",detail:"Review this extension on your host before enabling it.",symbol:"exclamationmark.triangle")) }
        if let version = p["latest"].stringValue, !version.isEmpty { meta.append(.init(id:"version",title:"Latest reported version",detail:version)) }
        if p["error"].stringValue?.isEmpty == false { meta.append(.init(id:"error",title:"Server reported an error",detail:"Review the extension on the host.",symbol:"exclamationmark.circle")) }
        let offerings = strings(p["providers"]).map { ManageLine(id:$0,title:$0,detail:"Provider") }
        let tools = rows(p,"tools").compactMap { t -> ManageLine? in let name = val(t,"name"); return name.isEmpty ? nil : .init(id:name,title:name,detail:"Tool") }
        if !meta.isEmpty { e.blocks.append(block("Installation",meta)) }
        if !offerings.isEmpty { e.blocks.append(block("Providers",offerings)) }
        if !tools.isEmpty { e.blocks.append(block("Tools",tools)) }
        return e
    }
    private static func discovery(_ d: MagpieJSON) -> [ManageEntry] {
        var settings: [ManageEntry] = [("found","Automatic groups","Find groups across providers", "/api/groups/found"),("ofOne","Single-provider groups","Include groups with just one provider", "/api/groups/ofone")].compactMap { key, title, info, path in
            guard let on = d[key].boolValue else { return nil }
            return ManageEntry(id:key,title:title,subtitle:info,status:on ? "On" : "Off",commands:[command(on ? "Turn off" : "Turn on", "Change \(title.lowercased()) for this server. When turned off, agents using a removed group can move to a different model.",path,["on":.bool(!on)],caution:on)])
        }
        let templates = rows(d,"templates").compactMap { t -> ManageLine? in
            let key = val(t,"kind")
            guard !key.isEmpty else { return nil }
            let g = t["group"]
            let name = label(g,["name","id"],key)
            let reason = val(t,"need")
            let action = reason.isEmpty ? command("Create routing group", "Create a new group from the server’s \(name) template. It will be available to agents on this server.", "/api/groups/template", ["kind":.string(key)], input:"name") : nil
            return .init(id:key,title:name,detail:reason.isEmpty ? label(g,["routing"],"Server template") : reason,symbol:"square.on.square",operation:action)
        }
        if !templates.isEmpty {
            settings.append(.init(id:"server.templates",title:"Group templates",subtitle:"Create groups from server-provided templates",blocks:[block("Available templates",templates)]))
        }
        return settings
    }
}
