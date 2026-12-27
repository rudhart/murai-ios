import SwiftUI

struct LedgerEntry: Identifiable {
    let id: Int
    let provider: String, model: String, agent: String?
    let date: Date?, status: Int?, elapsed: Int?, tokensIn: Int?, tokensOut: Int?, cost: Double?
    init(index: Int, raw: MagpieJSON) {
        id = index
        provider = raw["providerName"].stringValue ?? raw["provider"].stringValue ?? "Unlabelled provider"
        model = raw["model"].stringValue ?? "Unlabelled model"
        agent = raw["agentName"].stringValue ?? raw["agent"].stringValue
        if let t = raw["t"].doubleValue, t > 0 { date = Date(timeIntervalSince1970: t > 10_000_000_000 ? t / 1000 : t) }
        else if let t = raw["t"].stringValue { date = InsightFormat.date(t) }
        else { date = nil }
        status = raw["status"].intValue; elapsed = raw["ms"].intValue
        tokensIn = raw["in"].intValue; tokensOut = raw["out"].intValue
        cost = raw["priced"].boolValue == false ? nil : raw["cost"].doubleValue
    }
}

struct LedgerPage {
    let entries: [LedgerEntry]
    let offset: Int, total: Int?
    let partial: Bool
    let readAt: Date
    init(_ raw: MagpieJSON, offset: Int, limit: Int, readAt: Date = Date()) throws {
        guard (1...1000).contains(limit), let rows = raw["rows"].arrayValue ?? (raw["total"].intValue == 0 ? [] : nil),
              rows.count <= limit, rows.allSatisfy({ row in
                  row.objectValue != nil && (row["t"].stringValue != nil || row["t"].doubleValue != nil ||
                    row["model"].stringValue != nil || row["agent"].stringValue != nil || row["provider"].stringValue != nil)
              }),
              offset >= 0, offset <= Int.max - limit else { throw InsightIssue.incompatible }
        self.offset = offset; self.total = raw["total"].intValue
        self.entries = rows.enumerated().map { LedgerEntry(index: offset + $0.offset, raw: $0.element) }
        self.partial = InsightFormat.incomplete(raw); self.readAt = readAt
    }
    func canAdvance(limit: Int) -> Bool {
        entries.count == limit && (total.map { offset + entries.count < $0 } ?? true)
    }
}

struct UsageView: View {
    private struct Context: Hashable {
        let period: InsightPeriod, scope: InsightScope, errors: Bool
    }
    @EnvironmentObject private var connection: ConnectionStore
    @State private var window: InsightPeriod
    @State private var scope: InsightScope
    @State private var onlyErrors = false
    @State private var origin: ObjectIdentifier?
    @State private var pages: [Context: LedgerPage] = [:]
    @State private var problems: [Context: String] = [:]
    @State private var retryOffsets: [Context: Int] = [:]
    @State private var loading = false
    @State private var version = UUID()
    private let pageSize = 30

    init(period: InsightPeriod = .today, scope: InsightScope = .gateway) {
        _window = State(initialValue: period); _scope = State(initialValue: scope)
    }
    private var hostID: ObjectIdentifier? { connection.api.map { ObjectIdentifier($0) } }
    private var context: Context { .init(period: window, scope: scope, errors: onlyErrors) }
    private var taskKey: String { "\(String(describing: hostID)):\(window.rawValue):\(scope.rawValue):\(onlyErrors)" }
    private var page: LedgerPage? { origin == hostID ? pages[context] : nil }
    private var problem: String? { origin == hostID ? problems[context] : nil }

    var body: some View {
        List {
            if connection.api == nil {
                Section { InsightEmpty(icon: "list.bullet.rectangle", title: "Your request ledger", note: "Connect Magpie in Settings to inspect model requests, latency and usage.") }
            } else {
                Section {
                    Picker("Time range", selection: $window) {
                        ForEach(InsightPeriod.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Request source", selection: $scope) {
                        ForEach(InsightScope.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Failed requests only", isOn: $onlyErrors)
                } footer: {
                    Text(scope == .gateway ? "Matches the gateway-only totals in Overview." : "Includes local agent session logs as well as gateway records.")
                }
                if let problem {
                    Section {
                        Label(page == nil ? "Ledger unavailable" : "Showing last successful page", systemImage: "exclamationmark.circle")
                        Text(problem).font(.footnote).foregroundStyle(.secondary)
                        Button("Retry") { Task { await load(offset: retryOffsets[context] ?? 0) } }.disabled(loading)
                    }
                }
                if loading { Section { ProgressView(page == nil ? "Reading requests…" : "Updating page…").controlSize(.small) } }
                if let page {
                    if page.partial {
                        Label("Magpie could not read all usage records. This ledger may be incomplete.", systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if page.entries.isEmpty {
                        Section { InsightEmpty(icon: "tray", title: "No matching requests", note: "Try another period or turn off the failure filter.") }
                    } else {
                        Section {
                            ForEach(page.entries) { entry in
                                NavigationLink { LedgerDetail(entry: entry) } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(entry.model).font(.body.weight(.medium)).lineLimit(2)
                                        Text(entry.provider).font(.subheadline).foregroundStyle(.secondary)
                                        HStack {
                                            if let status = entry.status, status > 0 { Text("HTTP \(String(status))") }
                                            if let date = entry.date { Text(date.formatted(date: .abbreviated, time: .shortened)) }
                                        }.font(.caption).foregroundStyle(.secondary)
                                    }.padding(.vertical, 3)
                                }
                            }
                        } header: { Text(page.total.map { "Requests · \($0.formatted())" } ?? "Requests") }
                    }
                    Section {
                        HStack {
                            Button("Previous") { Task { await load(offset: max(0, page.offset - pageSize)) } }.disabled(loading || page.offset == 0)
                            Spacer()
                            Text("Page \(page.offset / pageSize + 1)").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Next") { Task { await load(offset: page.offset + pageSize) } }
                                .disabled(loading || !page.canAdvance(limit: pageSize))
                        }.buttonStyle(.borderless).padding(.vertical, 5)
                    } footer: { Text("Read \(page.readAt.formatted(date: .abbreviated, time: .shortened)). New requests can shift page boundaries.") }
                } else if !loading && problem == nil { Section { ProgressView("Reading requests…") } }
            }
        }
        .scrollContentBackground(.hidden).background(MRTheme.canvas)
        .navigationTitle("Usage")
        .task(id: taskKey) { await load(offset: page?.offset ?? 0) }
        .refreshable { await load(offset: page?.offset ?? 0) }
        .privacySensitive()
    }

    @MainActor private func load(offset: Int) async {
        guard let api = connection.api else { return }
        let host = ObjectIdentifier(api)
        if origin != host { origin = host; pages = [:]; problems = [:]; retryOffsets = [:] }
        let ticket = UUID(); version = ticket; loading = true
        let expected = context
        defer { if version == ticket { loading = false } }
        var query = expected.period.query + [expected.scope.query, .init(name: "limit", value: String(pageSize)), .init(name: "offset", value: String(offset))]
        if expected.errors { query.append(.init(name: "failed", value: "1")) }
        do {
            let raw = try await api.get("/api/usage/requests", query: query)
            let result = try LedgerPage(raw, offset: offset, limit: pageSize)
            guard !Task.isCancelled, version == ticket, connection.api === api, context == expected else { return }
            pages[expected] = result; problems[expected] = nil; retryOffsets[expected] = nil
        } catch {
            guard !Task.isCancelled, version == ticket, connection.api === api, context == expected else { return }
            problems[expected] = InsightFormat.problem(error); retryOffsets[expected] = offset
        }
    }
}

private struct LedgerDetail: View {
    let entry: LedgerEntry
    var body: some View {
        List {
            Section("Route") {
                LabeledContent("Model", value: entry.model)
                LabeledContent("Provider", value: entry.provider)
                if let agent = entry.agent { LabeledContent("Agent", value: agent) }
                if let date = entry.date { LabeledContent("Time", value: date.formatted(date: .abbreviated, time: .standard)) }
            }
            Section("Measurement") {
                LabeledContent("HTTP status", value: entry.status.flatMap { $0 > 0 ? String($0) : nil } ?? "—")
                LabeledContent("Latency", value: entry.elapsed.map { "\($0.formatted()) ms" } ?? "—")
                LabeledContent("Input tokens", value: entry.tokensIn?.formatted() ?? "—")
                LabeledContent("Output tokens", value: entry.tokensOut?.formatted() ?? "—")
                LabeledContent("Estimated cost", value: InsightFormat.cost(entry.cost))
            }
        }.navigationTitle("Request").navigationBarTitleDisplayMode(.inline)
    }
}
