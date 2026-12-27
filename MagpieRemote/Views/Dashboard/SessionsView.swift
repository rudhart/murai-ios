import SwiftUI

struct RemoteSession: Identifiable {
    let sessionID: String, agent: String, agentName: String, title: String
    var id: String { agent + "\u{1f}" + sessionID }
    let input: Int?, output: Int?, subagents: Int?, last: Date?
    init?(_ raw: MagpieJSON) {
        guard let sessionID = raw["id"].stringValue, !sessionID.isEmpty, let agent = raw["agent"].stringValue, !agent.isEmpty else { return nil }
        self.sessionID = sessionID; self.agent = agent
        let name = raw["name"].stringValue, label = raw["title"].stringValue
        agentName = name.flatMap { $0.isEmpty ? nil : $0 } ?? agent
        title = label.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Untitled session")
        input = raw["whole"]["input"].intValue ?? raw["input"].intValue
        output = raw["whole"]["output"].intValue ?? raw["output"].intValue
        subagents = raw["whole"]["subagents"].intValue ?? raw["subagents"].arrayValue?.count
        last = InsightFormat.date(raw["last"].stringValue)
    }
}

struct SessionListPage {
    static let pageSize = 60
    static let maxLimit = 600
    let rows: [RemoteSession]
    let requested: Int
    let hasMore: Bool
    init(_ raw: MagpieJSON, limit: Int) throws {
        guard (1...Self.maxLimit).contains(limit),
              let entries = raw["sessions"].arrayValue, entries.count <= limit + 1 else { throw InsightIssue.incompatible }
        var seen = Set<String>()
        var projected: [RemoteSession] = []
        for entry in entries.prefix(limit) {
            guard let session = RemoteSession(entry) else { throw InsightIssue.incompatible }
            if seen.insert(session.id).inserted { projected.append(session) }
        }
        rows = projected; requested = limit; hasMore = entries.count > limit
    }

    // The server only exposes a limit, not an offset. Merge the freshly read
    // prefix by stable ID and authoritative order; do not retain rows missing
    // from the new prefix, which may have been deleted at the host.
    func merge(into sessions: inout [RemoteSession]) {
        let updated = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        if rows.starts(with: sessions, by: { $0.id == $1.id }) {
            let previousCount = sessions.count
            sessions = sessions.compactMap { updated[$0.id] }
            sessions.append(contentsOf: rows.dropFirst(previousCount))
        } else { sessions = rows }
    }
}

struct SessionsView: View {
    @EnvironmentObject private var connection: ConnectionStore
    @State private var sessions: [RemoteSession] = []
    @State private var search = ""
    @State private var origin: ObjectIdentifier?
    @State private var limit = SessionListPage.pageSize
    @State private var retryLimit: Int?
    @State private var hasMore = false
    @State private var loaded = false
    @State private var loading = false
    @State private var message: String?
    @State private var readAt: Date?
    @State private var version = UUID()
    private var hostID: ObjectIdentifier? { connection.api.map { ObjectIdentifier($0) } }
    private var sameHost: Bool { origin == hostID }
    private var matching: [RemoteSession] {
        guard sameHost else { return [] }
        guard !search.isEmpty else { return sessions }
        return sessions.filter { $0.title.localizedCaseInsensitiveContains(search) || $0.agentName.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            if connection.api == nil {
                Section { InsightEmpty(icon: "bubble.left.and.bubble.right", title: "Your conversations", note: "Connect Magpie in Settings to browse recent agent sessions.") }
            } else {
                if sameHost, let message {
                    Section {
                        Label(loaded ? "Showing last successful list" : "Sessions unavailable", systemImage: "exclamationmark.circle")
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                        Button("Retry") { Task { await load(target: retryLimit ?? limit) } }.disabled(loading)
                    }
                }
                if !sameHost || (!loaded && message == nil) { Section { ProgressView("Reading sessions…") } }
                if sameHost && loaded {
                    if matching.isEmpty {
                        Section { InsightEmpty(icon: "bubble.left.and.bubble.right", title: search.isEmpty ? "No sessions yet" : "No matches", note: search.isEmpty ? "Conversations recorded by Magpie will appear here." : "Search the loaded sessions by title or agent, or load older sessions.") }
                    } else {
                        Section("Recent sessions") {
                            ForEach(matching) { row in
                                NavigationLink {
                                    SessionReader(session: row, origin: origin)
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(row.title).font(.body.weight(.medium)).lineLimit(2)
                                        ViewThatFits(in: .horizontal) {
                                            HStack(spacing: 8) { rowInfo(row) }
                                            VStack(alignment: .leading, spacing: 3) { rowInfo(row) }
                                        }.font(.caption).foregroundStyle(.secondary)
                                    }.padding(.vertical, 5)
                                }
                            }
                        }
                    }
                    Section {
                        if loading { ProgressView("Updating sessions…") }
                        else if hasMore && limit < SessionListPage.maxLimit {
                            Button("Load 60 older sessions") { Task { await load(target: min(SessionListPage.maxLimit, limit + SessionListPage.pageSize)) } }
                        } else if hasMore {
                            Text("Showing the latest 600 sessions. Use the host console to browse older history.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } footer: {
                        if let readAt { Text("\(sessions.count.formatted()) loaded · Read \(readAt.formatted(date: .abbreviated, time: .shortened))") }
                    }
                }
            }
        }.scrollContentBackground(.hidden).background(MRTheme.canvas)
        .searchable(text: $search, prompt: "Search loaded sessions")
        .navigationTitle("Sessions")
        .task(id: hostID) { await load(target: sameHost ? limit : SessionListPage.pageSize) }
        .refreshable { await load(target: limit) }
        .onDisappear { version = UUID(); loading = false }
        .privacySensitive()
    }
    @ViewBuilder private func rowInfo(_ row: RemoteSession) -> some View {
        Text(row.agentName)
        if let date = row.last { Text(date.formatted(date: .abbreviated, time: .shortened)) }
    }

    @MainActor private func load(target: Int) async {
        guard let api = connection.api else { return }
        let host = ObjectIdentifier(api)
        if origin != host {
            origin = host; sessions = []; limit = SessionListPage.pageSize; search = ""
            hasMore = false; loaded = false; loading = false; message = nil; readAt = nil; retryLimit = nil
        }
        guard !loading else { return }
        let ticket = UUID(); version = ticket; loading = true
        defer { if version == ticket { loading = false } }
        do {
            // Read one extra from the authoritative prefix to detect another page.
            let raw = try await api.get("/api/sessions", query: [.init(name: "limit", value: String(target + 1))])
            let result = try SessionListPage(raw, limit: target)
            guard !Task.isCancelled, ticket == version, connection.api === api else { return }
            var merged = sessions
            result.merge(into: &merged)
            sessions = merged; limit = result.requested; hasMore = result.hasMore
            loaded = true; message = nil; retryLimit = nil; readAt = Date()
        } catch {
            guard !Task.isCancelled, ticket == version, connection.api === api else { return }
            message = InsightFormat.problem(error); retryLimit = target
        }
    }
}

private struct ConversationLine: Identifiable {
    let id: Int, role: String, text: String
}

private struct SessionReader: View {
    let session: RemoteSession, origin: ObjectIdentifier?
    @EnvironmentObject private var connection: ConnectionStore
    @State private var lines: [ConversationLine] = []
    @State private var next: Int?
    @State private var loaded = false
    @State private var loading = false
    @State private var message: String?
    @State private var request = UUID()

    private var sameServer: Bool {
        guard let api = connection.api, let origin else { return false }
        return origin == ObjectIdentifier(api)
    }

    var body: some View {
        List {
            if !sameServer { InsightEmpty(icon: "link", title: "Server changed", note: "Return to Sessions and select a conversation on the current server.") }
            else {
                Section {
                    Text(session.title).font(.title3.weight(.semibold))
                    LabeledContent("Agent", value: session.agentName)
                    LabeledContent("Input tokens", value: session.input?.formatted() ?? "—")
                    LabeledContent("Output tokens", value: session.output?.formatted() ?? "—")
                    if let subagents = session.subagents { LabeledContent("Subagents", value: subagents.formatted()) }
                }
                Section {
                    if !loaded && !loading && message == nil {
                        Button { Task { await load(after: 0) } } label: { Label("Read conversation", systemImage: "text.bubble") }
                    }
                    ForEach(lines) { part in
                        VStack(alignment: .leading, spacing: 7) {
                            Text(part.role == "user" ? "You" : "Assistant").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text(verbatim: part.text).textSelection(.enabled)
                        }.padding(.vertical, 4)
                    }
                    if loaded && lines.isEmpty { Text("No text messages on this page.").foregroundStyle(.secondary) }
                    if loading { ProgressView("Reading conversation…") }
                    if let message {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                        Button("Retry") { Task { await load(after: next ?? 0) } }.disabled(loading)
                    } else if let next, !loading {
                        Button("Read next page") { Task { await load(after: next) } }
                    }
                } header: { Text("Conversation") } footer: { Text("Only user and assistant messages are shown. Tool calls and internal traces are omitted. Reading the next page replaces the current page.") }
            }
        }
        .navigationTitle("Session").navigationBarTitleDisplayMode(.inline)
        .onDisappear { request = UUID(); loading = false }
        .privacySensitive()
    }

    @MainActor private func load(after: Int) async {
        guard let api = connection.api, sameServer, !loading else { return }
        let ticket = UUID(); request = ticket; loading = true; message = nil
        defer { if request == ticket { loading = false } }
        var query = [URLQueryItem(name: "agent", value: session.agent), .init(name: "id", value: session.sessionID)]
        if after > 0 { query.append(.init(name: "after", value: String(after))) }
        do {
            let response = try await api.get("/api/sessions/transcript", query: query)
            guard let parts = response["parts"].arrayValue else { throw InsightIssue.incompatible }
            let output = parts.enumerated().compactMap { i, item -> ConversationLine? in
                guard let role = item["role"].stringValue, ["user", "assistant"].contains(role),
                      ["", "text", "message"].contains(item["kind"].stringValue ?? ""),
                      let text = item["text"].stringValue, !text.isEmpty else { return nil }
                return ConversationLine(id: i, role: role, text: text)
            }
            guard !Task.isCancelled, ticket == request, sameServer else { return }
            let more = response["source"].stringValue == "gateway" ? response["tail"].boolValue : response["cut"].boolValue
            let from = max(after, response["from"].intValue ?? 0)
            let (offset, overflow) = from.addingReportingOverflow(parts.count)
            next = more == true && !parts.isEmpty && !overflow ? offset : nil
            lines = output; loaded = true
        } catch {
            guard !Task.isCancelled, ticket == request, sameServer else { return }
            message = String(localized: "Magpie couldn’t read this conversation. The agent may not expose its transcript.")
        }
    }
}
