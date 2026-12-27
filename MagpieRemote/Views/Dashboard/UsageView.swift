import SwiftUI

struct LedgerEntry: Identifiable {
    let id: Int
    let provider: String, model: String, agent: String?
    let date: Date?, status: Int?, upstreamStatus: Int?, elapsed: Int?, tokensIn: Int?, tokensOut: Int?, cost: Double?
    let errorText: String?, tries: Int?, handedOn: Bool, kind: String?, source: String?

    init(index: Int, raw: MagpieJSON) {
        id = index
        provider = raw["providerName"].stringValue ?? raw["provider"].stringValue ?? String(localized: "Unlabelled provider")
        model = raw["model"].stringValue ?? String(localized: "Unlabelled model")
        agent = raw["agentName"].stringValue ?? raw["agent"].stringValue
        if let t = raw["t"].doubleValue, t > 0 { date = Date(timeIntervalSince1970: t > 10_000_000_000 ? t / 1000 : t) }
        else if let t = raw["t"].stringValue { date = InsightFormat.date(t) }
        else { date = nil }
        status = raw["status"].intValue
        upstreamStatus = raw["upstream_status"].intValue.flatMap { $0 > 0 ? $0 : nil }
        elapsed = raw["ms"].intValue
        tokensIn = raw["in"].intValue; tokensOut = raw["out"].intValue
        cost = raw["priced"].boolValue == false ? nil : raw["cost"].doubleValue
        let err = raw["err"].stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        errorText = err.flatMap { $0.isEmpty ? nil : $0 }
        tries = raw["tries"].intValue.flatMap { $0 > 0 ? $0 : nil }
        handedOn = raw["handed_on"].boolValue == true
        let rawKind = raw["kind"].stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        kind = rawKind.flatMap { $0.isEmpty ? nil : $0 }
        let rawSource = raw["source"].stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        source = rawSource.flatMap { $0.isEmpty ? nil : $0 }
    }

    var isMagpieCheck: Bool {
        source == "probe" || kind == "model_list" || kind == "provider_test"
    }

    var checkDescription: String? {
        switch kind {
        case "model_list": return String(localized: "Model list check")
        case "provider_test": return String(localized: "Provider test")
        default: return source == "probe" ? String(localized: "Magpie probe") : nil
        }
    }

    var isFailed: Bool {
        if status == 0 { return true }
        if let status, status >= 400 { return true }
        if let upstreamStatus, upstreamStatus >= 400 { return true }
        if errorText != nil { return true }
        if handedOn { return true }
        return false
    }

    /// Plain-text explanation for failed, retried, and Magpie check rows.
    /// Returns nil for an ordinary successful or non-HTTP row (never a bare "HTTP 200").
    var explanation: String? {
        if !isFailed {
            if let tries, tries > 1 {
                return tries == 2 ? String(localized: "Answered after a retry") : String(localized: "Answered after \(tries) attempts")
            }
            return nil
        }
        var parts: [String] = []
        if let checkHeadline {
            parts.append(checkHeadline)
        }
        if status == 0 {
            parts.append(String(localized: "Never connected (no HTTP reply)"))
        } else if let status, status > 0 {
            if let upstreamStatus, upstreamStatus != status {
                parts.append(String(localized: "HTTP \(status) (upstream \(upstreamStatus))"))
            } else {
                parts.append("HTTP \(status)")
            }
        } else if let upstreamStatus {
            parts.append(String(localized: "Upstream HTTP \(upstreamStatus)"))
        }
        if handedOn {
            parts.append(String(localized: "handed to next provider"))
        }
        if let tries, tries > 1 {
            parts.append(String(localized: "\(tries) attempts"))
        }
        let headline = parts.isEmpty ? String(localized: "Request failed") : parts.joined(separator: " · ")
        if let errorText {
            return "\(headline): \(errorText)"
        }
        return headline
    }

    var listExplanation: String? {
        explanation.map { $0.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ") }
    }

    private var checkHeadline: String? {
        switch kind {
        case "model_list": return String(localized: "Magpie’s check of the provider’s model list")
        case "provider_test": return String(localized: "Magpie’s provider check")
        default: return source == "probe" ? String(localized: "Magpie’s own check") : nil
        }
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
    @AppStorage(MRAccounts.hideKey) private var hideAccounts = false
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
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(entry.model).font(.body.weight(.medium)).lineLimit(2)
                                        Text(entry.provider).font(.subheadline).foregroundStyle(.secondary)
                                        if let summary = entry.listExplanation {
                                            Text(verbatim: MRAccounts.text(summary, hidden: hideAccounts))
                                                .font(.caption)
                                                .foregroundStyle(entry.isFailed ? Color.primary : Color.secondary)
                                                .lineLimit(2)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        if let date = entry.date {
                                            Text(date.formatted(date: .abbreviated, time: .shortened))
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }.padding(.vertical, 3)
                                }
                            }
                        } header: { Text(page.total.map { String(localized: "Requests · \($0.formatted())") } ?? String(localized: "Requests")) }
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
    @AppStorage(MRAccounts.hideKey) private var hideAccounts = false
    let entry: LedgerEntry
    var body: some View {
        List {
            Section("Route") {
                LabeledContent("Model", value: entry.model)
                LabeledContent("Provider", value: entry.provider)
                if let agent = entry.agent { LabeledContent("Agent", value: agent) }
                if let date = entry.date { LabeledContent("Time", value: date.formatted(date: .abbreviated, time: .standard)) }
            }
            Section("Outcome") {
                if let explanation = entry.explanation {
                    Text(verbatim: MRAccounts.text(explanation, hidden: hideAccounts))
                        .font(.subheadline)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                LabeledContent("Attempts", value: entry.tries.map { $0.formatted() } ?? "—")
                LabeledContent("Handed on", value: entry.handedOn ? String(localized: "Yes") : String(localized: "No"))
                LabeledContent("Magpie check", value: entry.checkDescription ?? String(localized: "No"))
            }
            Section("Measurement") {
                LabeledContent("HTTP status", value: entry.status == 0 ? String(localized: "No HTTP reply") : (entry.status.map(String.init) ?? "—"))
                if let upstream = entry.upstreamStatus {
                    LabeledContent("Upstream HTTP status", value: String(upstream))
                }
                LabeledContent("Latency", value: entry.elapsed.map { "\($0.formatted()) ms" } ?? "—")
                LabeledContent("Input tokens", value: entry.tokensIn?.formatted() ?? "—")
                LabeledContent("Output tokens", value: entry.tokensOut?.formatted() ?? "—")
                LabeledContent("Estimated cost", value: InsightFormat.cost(entry.cost))
            }
        }
        .navigationTitle("Request").navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
    }
}
