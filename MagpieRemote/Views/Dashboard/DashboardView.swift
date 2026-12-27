import Charts
import SwiftUI

struct DashboardView: View {
    private struct Reading {
        let summary: PoolSummary
        let date: Date
    }
    @EnvironmentObject private var connection: ConnectionStore
    @State private var window: InsightPeriod = .today
    @State private var readings: [InsightPeriod: Reading] = [:]
    @State private var problems: [InsightPeriod: String] = [:]
    @State private var savings: RoutingSavings?
    @State private var origin: ObjectIdentifier?
    @State private var checkedAt: Date?
    @State private var loading = false
    @State private var version = UUID()
    @ScaledMetric(relativeTo: .largeTitle) private var displaySize: CGFloat = 52

    private var hostID: ObjectIdentifier? { connection.api.map { ObjectIdentifier($0) } }
    private var reading: Reading? { origin == hostID ? readings[window] : nil }
    private var message: String? { origin == hostID ? problems[window] : nil }

    var body: some View {
        List {
            if connection.api == nil {
                Section { InsightEmpty(icon: "antenna.radiowaves.left.and.right", title: "Your pool, at a glance.", note: "Connect your Magpie server in Settings to see real activity here.") }
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Image(systemName: message == nil ? "link" : "wifi.exclamationmark")
                                .foregroundStyle(message == nil ? MRTheme.accent : Color.secondary)
                                .accessibilityHidden(true)
                            Text(connection.serverURL?.host ?? "Magpie")
                                .font(.subheadline.weight(.semibold))
                            Spacer(minLength: 6)
                            if loading { ProgressView().controlSize(.small) }
                        }
                        if origin == hostID, let checkedAt {
                            Text("Last successful overview read \(checkedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Waiting for overview data").font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 4)
                }.listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))

                totals
                if origin == hostID, let savings { SavingsSection(savings: savings) }
                Section {
                    Picker("Time range", selection: $window) {
                        ForEach(InsightPeriod.allCases) { Text($0.label).tag($0) }
                    }.pickerStyle(.segmented)
                }.listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))

                if let message {
                    Section {
                        Label(reading == nil ? "Overview unavailable" : "Showing last successful read", systemImage: "exclamationmark.circle")
                            .font(.subheadline.weight(.medium))
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                        Button("Retry") { Task { await refresh() } }.disabled(loading)
                    }
                }
                if let reading {
                    let summary = reading.summary
                    if summary.buckets.contains(where: { $0.tokens > 0 }) {
                        Section { UsageChart(buckets: summary.buckets, hourly: window == .today) }
                            .listRowBackground(MRTheme.surface)
                    }
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text("POOL ACTIVITY").font(.caption2.weight(.semibold)).tracking(1.2).foregroundStyle(MRTheme.accent)
                                    Text("Gateway requests").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                MagpieAvatar(edge: 38, animates: false)
                            }
                            Text(InsightFormat.count(summary.calls))
                                .font(.system(size: displaySize, weight: .medium, design: .rounded))
                                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                            Text(window == .today ? "Since midnight in your time zone" : "Across the selected period")
                                .font(.footnote).foregroundStyle(.secondary)
                            Text("Read \(reading.date.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption2).foregroundStyle(.secondary)
                        }.padding(.vertical, 10).accessibilityElement(children: .combine)
                            .listRowBackground(MRTheme.surface)
                        LazyVGrid(columns: [.init(.adaptive(minimum: 125), alignment: .leading)], alignment: .leading, spacing: 18) {
                            InsightValue(title: "Input tokens", value: InsightFormat.count(summary.input))
                            InsightValue(title: "Output tokens", value: InsightFormat.count(summary.output))
                            InsightValue(title: "Estimated cost", value: InsightFormat.cost(summary.cost))
                            InsightValue(title: "Errors", value: InsightFormat.count(summary.errors))
                        }.padding(.vertical, 7).listRowBackground(MRTheme.surface)
                        if summary.partial {
                            Label("Magpie could not read all usage records. Totals may be incomplete.", systemImage: "exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if let n = summary.unpriced, n > 0 {
                            Text("\(n.formatted()) unpriced requests excluded from the estimate.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !summary.busiest.isEmpty {
                        Section("Most active models") {
                            ForEach(summary.busiest) { slice in
                                VStack(alignment: .leading, spacing: 9) {
                                    HStack { Text(slice.name); Spacer(); Text(slice.calls.formatted()).monospacedDigit().foregroundStyle(.secondary) }
                                    ProgressView(value: Double(slice.calls), total: Double(max(1, summary.busiest.first?.calls ?? 1)))
                                        .accessibilityHidden(true)
                                }.font(.subheadline).padding(.vertical, 3)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("\(slice.name), \(slice.calls) requests")
                            }
                        }
                    }
                } else if message == nil { Section { ProgressView("Loading overview…") } }
                Section {
                    NavigationLink { UsageView(period: window, scope: .gateway) } label: { Label("Request ledger", systemImage: "list.bullet.rectangle") }
                    NavigationLink { PoolQuotaView() } label: { Label("Provider quotas", systemImage: "gauge.with.dots.needle.50percent") }
                } header: { Text("Explore") }
            }
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(MRTheme.canvas)
        .navigationTitle("Overview")
        .task(id: hostID) { await refresh() }
        .refreshable { await refresh() }
    }

    private var totals: some View {
        Section {
            ForEach(InsightPeriod.allCases) { period in
                UsageTotalRow(period: period, summary: origin == hostID ? readings[period]?.summary : nil,
                              failed: origin == hostID && problems[period] != nil)
            }.listRowBackground(MRTheme.surface)
        } header: { Text("Total usage") } footer: {
            Text("Tokens are input plus output; cache reads are counted separately. 7 and 30 days include today.")
        }
    }

    @MainActor private func refresh() async {
        guard let api = connection.api else { return }
        let host = ObjectIdentifier(api)
        if origin != host {
            origin = host; readings = [:]; problems = [:]; savings = nil; checkedAt = nil
        }
        let ticket = UUID(); version = ticket; loading = true
        defer { if version == ticket { loading = false } }
        async let today: Void = read(.today, api: api, ticket: ticket)
        async let week: Void = read(.week, api: api, ticket: ticket)
        async let month: Void = read(.month, api: api, ticket: ticket)
        async let saved: Void = readSavings(api: api, ticket: ticket)
        _ = await (today, week, month, saved)
    }

    /// An extra: servers without this endpoint simply show no savings.
    @MainActor private func readSavings(api: MagpieAPI, ticket: UUID) async {
        guard let raw = try? await api.get("/api/groups/saved", query: [InsightPeriod.month.query[0]]),
              !Task.isCancelled, ticket == version, connection.api === api else { return }
        savings = RoutingSavings(raw)
    }

    @MainActor private func read(_ period: InsightPeriod, api: MagpieAPI, ticket: UUID) async {
        do {
            let value = try await api.get("/api/usage", query: period.query + [InsightScope.gateway.query])
            let result = try PoolSummary(value)
            guard !Task.isCancelled, ticket == version, connection.api === api else { return }
            let date = Date()
            readings[period] = .init(summary: result, date: date); checkedAt = date; problems[period] = nil
        } catch {
            guard !Task.isCancelled, ticket == version, connection.api === api else { return }
            problems[period] = InsightFormat.problem(error)
        }
    }
}

private struct UsageChart: View {
    let buckets: [UsageBucket], hourly: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(hourly ? "Tokens per hour" : "Tokens per day").font(.subheadline.weight(.medium))
            Chart(buckets) { bucket in
                BarMark(x: .value("Time", bucket.date, unit: hourly ? .hour : .day),
                        y: .value("Tokens", bucket.tokens))
                    .foregroundStyle(MRTheme.accent)
            }
            .chartYAxis {
                AxisMarks { value in
                    AxisGridLine()
                    AxisValueLabel { if let count = value.as(Int.self) { Text(InsightFormat.count(count)) } }
                }
            }
            .frame(height: 150)
        }.padding(.vertical, 6)
    }
}

private struct SavingsSection: View {
    let savings: RoutingSavings

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(InsightFormat.dollars(savings.saved)).font(.title2.weight(.semibold)).monospacedDigit()
                Text("\(savings.percent.formatted(.percent.precision(.fractionLength(0)))) less than each group’s priciest model alone: \(InsightFormat.dollars(savings.cost)) instead of \(InsightFormat.dollars(savings.alone)).")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(.vertical, 4).accessibilityElement(children: .combine)
        } header: { Text("Saved by routing · 30 days") }
        .listRowBackground(MRTheme.surface)
    }
}

/// Plan, check-in and the reason a provider could not be read.
private struct QuotaCardFacts: View {
    let card: QuotaCard, hideAccounts: Bool

    var body: some View {
        if let plan = card.plan { LabeledContent("Plan", value: MRAccounts.text(plan, hidden: hideAccounts)).font(.footnote) }
        if let date = card.paidUntil {
            LabeledContent("Plan ends or renews", value: date.formatted(date: .abbreviated, time: .omitted)).font(.footnote)
        }
        if let outcome = card.checkinOutcome {
            LabeledContent("Last check-in") {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(outcome)
                    if let date = card.checkinAt { Text(date.formatted(date: .abbreviated, time: .omitted)) }
                }
            }.font(.footnote)
        }
        if let problem = card.problem {
            VStack(alignment: .leading, spacing: 4) {
                Label("Why this couldn’t be read", systemImage: "exclamationmark.circle").font(.footnote.weight(.medium))
                Text(MRAccounts.text(problem, hidden: hideAccounts)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }
}

private struct UsageTotalRow: View {
    let period: InsightPeriod, summary: PoolSummary?, failed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) { title; Spacer(minLength: 12); tokens }
                VStack(alignment: .leading, spacing: 4) { title; tokens }
            }
            Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            if failed || summary?.partial == true {
                Label(failed ? (summary == nil ? "Couldn’t read this total" : "Last successful read") : "May be incomplete",
                      systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 4).accessibilityElement(children: .combine)
    }

    private var title: some View { Text(period.label).font(.subheadline.weight(.medium)) }
    private var tokens: some View {
        Text("\(InsightFormat.count(summary?.tokens)) tokens").font(.title3.weight(.semibold)).monospacedDigit()
    }
    private var detail: String {
        String(localized: "\(InsightFormat.count(summary?.calls)) requests · \(InsightFormat.cost(summary?.cost)) · \(InsightFormat.count(summary?.cacheRead)) cache read")
    }
}

struct PoolQuotaView: View {
    @EnvironmentObject private var connection: ConnectionStore
    @EnvironmentObject private var privacy: MRAppPrivacy
    @AppStorage("remote.deviceLock") private var lockPreference = false
    @AppStorage(MRAccounts.hideKey) private var hideAccounts = false
    @State private var snapshot: QuotaSnapshot?
    @State private var origin: ObjectIdentifier?
    @State private var problem: String?
    @State private var lastRead: Date?
    @State private var pending = false
    @State private var loading = false
    @State private var ticket = UUID()
    private var hostID: ObjectIdentifier? { connection.api.map { ObjectIdentifier($0) } }
    private var current: QuotaSnapshot? { origin == hostID ? snapshot : nil }
    private var locked: Bool { privacy.locked || (lockPreference && !privacy.enabled) }

    var body: some View {
        List {
            if connection.api == nil {
                InsightEmpty(icon: "link", title: "No server connected", note: "Connect your server in Settings.")
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Allowances").font(.title2.weight(.semibold))
                        if origin == hostID, let lastRead {
                            Text("Console read \(lastRead.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text("Provider reading times are shown separately when Magpie reports them.")
                            .font(.caption).foregroundStyle(.secondary)
                        if loading { ProgressView(pending ? "Waiting for provider readings…" : "Reading quotas…").controlSize(.small) }
                        else if origin == hostID && pending {
                            Label("Some readings are still updating. Magpie may finish on the host.", systemImage: "clock")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Button("Refresh all allowances") { Task { await load(mode: .refreshAll) } }.disabled(loading)
                    }.padding(.vertical, 5)
                    if let reset = current?.nextReportedReset(after: Date()) {
                        LabeledContent("Next reported reset") {
                            VStack(alignment: .trailing, spacing: 3) {
                                Text(reset.date.formatted(date: .abbreviated, time: .shortened))
                                Text("\(MRAccounts.text(reset.provider, hidden: hideAccounts)) · \(MRAccounts.text(reset.window, hidden: hideAccounts))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }.font(.subheadline)
                    }
                }
                if origin == hostID, let problem {
                    Section {
                        Label(current == nil ? "Quotas unavailable" : "Showing last read", systemImage: "exclamationmark.circle")
                        Text(problem).font(.footnote).foregroundStyle(.secondary)
                        Button("Retry read") { Task { await load(mode: .followUp) } }.disabled(loading)
                    }
                }
                if let current {
                    if current.cards.isEmpty {
                        InsightEmpty(icon: "gauge.with.dots.needle.50percent", title: "No reported quotas", note: "Quotas appear when supported by your provider and Magpie server.")
                    }
                    ForEach(current.cards) { card in
                        Section {
                            if let account = card.account, !account.isEmpty {
                                LabeledContent("Account", value: MRAccounts.label(account, hidden: hideAccounts)).font(.footnote)
                            }
                            QuotaCardFacts(card: card, hideAccounts: hideAccounts)
                            if let balance = card.balance, !balance.isEmpty {
                                LabeledContent("Balance", value: MRAccounts.text(balance, hidden: hideAccounts))
                            }
                            if let date = card.readAt {
                                Text("Provider read \(date.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                            } else { Text("Provider reading time not reported").font(.caption).foregroundStyle(.secondary) }
                            if card.readFailed || card.deferred || card.cached {
                                Label(card.readFailed ? "Provider read failed; values may be cached." : (card.deferred ? "Provider read deferred." : "Cached reading."), systemImage: "clock")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if card.windows.isEmpty { Text("No quota window reported").foregroundStyle(.secondary) }
                            ForEach(card.windows) { window in windowRow(window) }
                        } header: {
                            ProviderLabel(icon: card.icon, size: 24) {
                                Text(MRAccounts.text(card.name, hidden: hideAccounts)).lineLimit(nil)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Provider quotas").navigationBarTitleDisplayMode(.inline)
        .task(id: hostID) { await load(mode: .open) }
        .refreshable { await load(mode: .refresh) }
        .onChange(of: locked) { _, isLocked in
            if isLocked { ticket = UUID(); loading = false }
        }
        .onDisappear { ticket = UUID(); loading = false }
        .privacySensitive()
    }

    private func windowRow(_ window: QuotaWindow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(MRAccounts.text(window.name, hidden: hideAccounts)).font(.headline)
            switch window.reading {
            case .percentage(let percent):
                ProgressView(value: min(100, max(0, percent)), total: 100)
                Text("\(percent.formatted(.number.precision(.fractionLength(0...1))))% used").foregroundStyle(.secondary)
                if let amount = window.amount { Text(MRAccounts.text(amount, hidden: hideAccounts)).font(.caption).foregroundStyle(.secondary) }
            case .text(let display): Text(MRAccounts.text(display, hidden: hideAccounts)).font(.subheadline)
            case .unlimited: Text("Unlimited").font(.subheadline)
            case .unmeasured: Text("Usage not measured").font(.caption).foregroundStyle(.secondary)
            }
            if let amount = window.expiring, let date = window.expiresAt {
                Label("\(amount.formatted(.number.precision(.fractionLength(0...1)))) expires \(date.formatted(date: .abbreviated, time: .shortened))", systemImage: "hourglass")
                    .font(.caption)
            }
            if let date = window.reset {
                Text("Reported reset \(date.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 4)
    }

    @MainActor private func load(mode: QuotaReadMode) async {
        guard !locked, let api = connection.api else { return }
        let host = ObjectIdentifier(api)
        if origin != host {
            origin = host; snapshot = nil; problem = nil; lastRead = nil; pending = false; loading = false
        }
        guard !loading else { return }
        let id = UUID(); ticket = id; loading = true; problem = nil
        defer { if ticket == id { loading = false } }
        do {
            // At most one explicit vendor request, then three bounded checks.
            // Stop on cancellation, lock, newer ticket or host change.
            for i in 0...3 {
                guard !Task.isCancelled, !locked, ticket == id, connection.api === api else { return }
                let response = try await api.getWithMetadata("/api/usage/quotas", query: (i == 0 ? mode : .followUp).query)
                let result = try QuotaSnapshot(response.value)
                guard !Task.isCancelled, !locked, ticket == id, connection.api === api else { return }
                snapshot = result; lastRead = Date(); pending = response.quotaReading
                if !response.quotaReading || i == 3 { break }
                try await Task.sleep(for: .seconds(2))
            }
        } catch {
            guard !Task.isCancelled, !locked, ticket == id, connection.api === api else { return }
            problem = InsightFormat.problem(error)
        }
    }
}
