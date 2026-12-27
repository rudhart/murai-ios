import SwiftUI

/// Weekly model speed statistics from GET /api/model-speeds (last 7 days).
struct ModelSpeed: Equatable, Sendable {
    var ttftMilliseconds: Int?
    var tokensPerSecond: Double?
    var replies: Int?

    static func parse(_ raw: MagpieJSON) -> Self? {
        guard raw.objectValue != nil else { return nil }
        let ttft = raw["ttft"].doubleValue.flatMap { value -> Int? in
            guard value.isFinite, value > 0, value <= 1_000_000_000 else { return nil }
            let rounded = Int(value.rounded())
            return rounded > 0 ? rounded : nil
        }
        let tps = raw["tps"].doubleValue.flatMap { value -> Double? in
            formatTokensPerSecond(value) != nil ? value : nil
        }
        let replies = raw["n"].intValue.flatMap { $0 > 0 ? $0 : nil }
        guard ttft != nil || tps != nil || replies != nil else { return nil }
        return .init(ttftMilliseconds: ttft, tokensPerSecond: tps, replies: replies)
    }

    static func parseAll(_ doc: MagpieJSON) -> [String: Self] {
        guard let obj = doc.objectValue else { return [:] }
        var out: [String: Self] = [:]
        for (key, value) in obj {
            if let speed = parse(value) { out[key] = speed }
        }
        return out
    }

    static func formatTokensPerSecond(_ tps: Double) -> String? {
        guard tps.isFinite, tps > 0, tps <= 1_000_000_000 else { return nil }
        if tps >= 9.95 { return "\(Int(tps.rounded())) tok/s" }
        let tenths = Int((tps * 10).rounded())
        guard tenths > 0 else { return nil }
        if tenths % 10 == 0 { return "\(tenths / 10) tok/s" }
        return "\(tenths / 10).\(tenths % 10) tok/s"
    }

    var summary: String? {
        var parts: [String] = []
        if let ttft = ttftMilliseconds, ttft > 0 {
            parts.append(String(localized: "First token \(ModelTestResult.formatMilliseconds(ttft))"))
        }
        if let tps = tokensPerSecond, let text = Self.formatTokensPerSecond(tps) {
            parts.append(text)
        }
        if let replies, replies > 0 {
            parts.append(replies == 1 ? String(localized: "1 reply this week") : String(localized: "\(replies) replies this week"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

@MainActor
final class ProviderModelTester: ObservableObject {
    @Published private(set) var results: [String: ModelTestResult] = [:]
    @Published private(set) var running: Set<String> = []
    @Published private(set) var batchActive = false
    @Published private(set) var speeds: [String: ModelSpeed] = [:]

    private var singleTasks: [String: Task<Void, Never>] = [:]
    private var batchTask: Task<Void, Never>?
    private var tokens: [String: UUID] = [:]
    private var batchToken = UUID()
    private var speedsToken = UUID()

    func loadSpeeds(api: MagpieAPI) async {
        let token = UUID()
        speedsToken = token
        do {
            let doc = try await api.get("/api/model-speeds")
            guard !Task.isCancelled, speedsToken == token else { return }
            speeds = ModelSpeed.parseAll(doc)
        } catch {
            guard !Task.isCancelled, speedsToken == token else { return }
            speeds = [:]
        }
    }

    func testOne(api: MagpieAPI, provider: String, model: String) {
        guard !running.contains(model) else { return }
        let token = UUID()
        tokens[model] = token
        running.insert(model)
        singleTasks[model] = Task { @MainActor [weak self] in
            let outcome = await ModelTestResult.run(api, provider: provider, model: model)
            guard let self, self.tokens[model] == token else { return }
            self.tokens.removeValue(forKey: model)
            self.running.remove(model)
            self.singleTasks.removeValue(forKey: model)
            if let outcome, !Task.isCancelled {
                self.results[model] = outcome
            }
        }
    }

    func testAll(api: MagpieAPI, provider: String, models: [String]) {
        guard !batchActive else { return }
        var uniqueModels: [String] = []
        var seen = Set<String>()
        for model in models where seen.insert(model).inserted {
            uniqueModels.append(model)
        }
        guard !uniqueModels.isEmpty else { return }
        let runToken = UUID()
        batchToken = runToken
        batchActive = true
        batchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.batchToken == runToken {
                    self.batchActive = false
                    self.batchTask = nil
                }
            }
            await withTaskGroup(of: (String, UUID, ModelTestResult?).self) { group in
                var index = 0
                var active = 0
                while active < 3, index < uniqueModels.count, !Task.isCancelled, self.batchToken == runToken {
                    let model = uniqueModels[index]
                    index += 1
                    guard !self.running.contains(model) else { continue }
                    let token = UUID()
                    self.tokens[model] = token
                    self.running.insert(model)
                    active += 1
                    group.addTask { [api, provider, model, token] in
                        let outcome = await ModelTestResult.run(api, provider: provider, model: model)
                        return (model, token, outcome)
                    }
                }
                for await (model, token, outcome) in group {
                    active -= 1
                    if self.tokens[model] == token {
                        self.tokens.removeValue(forKey: model)
                        self.running.remove(model)
                        if let outcome, !Task.isCancelled {
                            self.results[model] = outcome
                        }
                    }
                    if Task.isCancelled || self.batchToken != runToken {
                        group.cancelAll()
                        continue
                    }
                    while active < 3, index < uniqueModels.count, !Task.isCancelled, self.batchToken == runToken {
                        let next = uniqueModels[index]
                        index += 1
                        guard !self.running.contains(next) else { continue }
                        let nextToken = UUID()
                        self.tokens[next] = nextToken
                        self.running.insert(next)
                        active += 1
                        group.addTask { [api, provider, next, nextToken] in
                            let outcome = await ModelTestResult.run(api, provider: provider, model: next)
                            return (next, nextToken, outcome)
                        }
                    }
                }
            }
        }
    }

    func stopTesting() {
        batchToken = UUID()
        batchTask?.cancel()
        batchTask = nil
        batchActive = false
        for task in singleTasks.values { task.cancel() }
        singleTasks.removeAll()
        tokens.removeAll()
        running.removeAll()
    }

    func cancelAll(clearData: Bool = false) {
        stopTesting()
        speedsToken = UUID()
        if clearData {
            results.removeAll()
            speeds.removeAll()
        }
    }
}

struct ProviderModelsView: View {
    @ObservedObject var store: ManageStore
    let recordID: String
    @StateObject private var tester: ProviderModelTester
    @EnvironmentObject private var connection: ConnectionStore
    @EnvironmentObject private var privacy: MRAppPrivacy
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("remote.deviceLock") private var lockPreference = false
    @AppStorage(MRAccounts.hideKey) private var hideAccounts = false
    @State private var query = ""
    @State private var pending: ManageCommand?
    @State private var confirmTestAll = false

    @MainActor init(store: ManageStore, recordID: String) {
        self.store = store
        self.recordID = recordID
        _tester = StateObject(wrappedValue: ProviderModelTester())
    }

    nonisolated static func testUnavailableReason(entry: ManageEntry, lines: [ManageLine]) -> String? {
        let paused = entry.status == ManageCatalog.paused
        let allBlockedReason: String?
        if let first = lines.first?.modelTest, !first.isEmpty,
           lines.allSatisfy({ $0.modelTest == first }) {
            allBlockedReason = first
        } else {
            allBlockedReason = nil
        }
        if paused, let allBlockedReason {
            return String(localized: "This provider is paused. \(allBlockedReason)")
        }
        if paused {
            return String(localized: "This provider is paused. Resume it to test its models.")
        }
        return allBlockedReason
    }

    nonisolated static func testAllMessage(count: Int) -> String {
        count == 1 ? String(localized: "Sends one tiny real request to 1 model and may use a little quota or cost.")
            : String(localized: "Sends one tiny real request to each of \(count) models and may use a little quota or cost.")
    }

    private var locked: Bool { privacy.locked || (lockPreference && !privacy.enabled) }
    private var activeTarget: ConnectionStore.MutationTarget? { connection.target(for: store.api) }
    private var entry: ManageEntry? { store.entries.first { $0.id == recordID } }
    private var allLines: [ManageLine] {
        entry?.blocks.first { $0.id == ManageCatalog.modelBlock }?.lines ?? []
    }
    private var unavailableReason: String? {
        entry.flatMap { Self.testUnavailableReason(entry: $0, lines: allLines) }
    }
    private var testableShown: [ManageLine] {
        guard unavailableReason == nil else { return [] }
        return allLines.filter { $0.exposed == true && $0.modelTest == nil }
    }
    private var filteredLines: [ManageLine] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return allLines }
        return allLines.filter { row in
            row.displayTitle(hideAccounts: hideAccounts).localizedCaseInsensitiveContains(q) ||
            MRAccounts.text(row.id, hidden: hideAccounts).localizedCaseInsensitiveContains(q)
        }
    }
    private var shownFiltered: [ManageLine] { filteredLines.filter { $0.exposed == true } }
    private var notShownFiltered: [ManageLine] { filteredLines.filter { $0.exposed != true } }
    private var actionsDisabled: Bool {
        locked || store.performing || store.loading || store.problem != nil || activeTarget == nil
    }
    private var testSummary: String? {
        ModelTestResult.batchSummary(allLines.compactMap { tester.results[$0.id] })
    }
    private var confirmingTestAll: Binding<Bool> {
        Binding(get: { !locked && !testableShown.isEmpty && confirmTestAll }, set: { confirmTestAll = locked ? false : $0 })
    }

    private var listView: some View {
        List {
            listBody
        }
        .privacySensitive()
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(MRTheme.canvas)
        .navigationTitle(ManageCatalog.modelBlock)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Filter models")
    }

    private var observedList: some View {
        listView
            .task(id: locked) {
                guard !locked, connection.target(for: store.api) != nil else { return }
                await tester.loadSpeeds(api: store.api)
            }
            .refreshable {
                await reload()
            }
            .onDisappear {
                confirmTestAll = false
                tester.cancelAll()
            }
            .onChange(of: locked) { _, isLocked in
                if isLocked {
                    confirmTestAll = false
                    tester.cancelAll()
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { confirmTestAll = false }
            }
            .onChange(of: activeTarget) { _, target in
                if target == nil {
                    confirmTestAll = false
                    tester.cancelAll(clearData: true)
                }
            }
            .onChange(of: unavailableReason) { _, reason in
                if reason != nil {
                    confirmTestAll = false
                    tester.stopTesting()
                }
            }
    }

    var body: some View {
        observedList
            .confirmationDialog(
                testableShown.count == 1 ? "Test 1 model?" : "Test \(testableShown.count) models?",
                isPresented: confirmingTestAll,
                titleVisibility: .visible
            ) {
                Button(testableShown.count == 1 ? "Test 1 model" : "Test \(testableShown.count) models") {
                    startTestAll()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(Self.testAllMessage(count: testableShown.count))
            }
            .modifier(ManageActions(store: store, pending: $pending))
    }

    @ViewBuilder private var listBody: some View {
        if let issue = store.problem {
            Section {
                Label(issue, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .listRowBackground(MRTheme.surface)
        }
        if entry == nil {
            Section {
                ContentUnavailableView("No longer available", systemImage: "rectangle.slash",
                                       description: Text("This provider is no longer on the connected server."))
            }
        } else if allLines.isEmpty {
            Section {
                ContentUnavailableView("No models", systemImage: "cpu",
                                       description: Text("This provider hasn’t reported any models."))
            }
        } else {
            testingSection
            if shownFiltered.isEmpty && notShownFiltered.isEmpty {
                Section {
                    ContentUnavailableView("No matches", systemImage: "magnifyingglass",
                                           description: Text("Try a different search."))
                }
            } else {
                if !shownFiltered.isEmpty {
                    modelSection(title: "Shown to agents", lines: shownFiltered, showFooter: notShownFiltered.isEmpty)
                }
                if !notShownFiltered.isEmpty {
                    modelSection(title: "Not shown", lines: notShownFiltered, showFooter: true)
                }
            }
        }
    }

    @ViewBuilder private var testingSection: some View {
        if let reason = unavailableReason {
            Section {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: entry?.status == ManageCatalog.paused ? "pause.circle" : "info.circle")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(MRAccounts.text(reason, hidden: hideAccounts))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }
            .listRowBackground(MRTheme.surface)
        } else if tester.batchActive || !testableShown.isEmpty || testSummary != nil {
            Section {
                if tester.batchActive {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Testing models…").font(.body)
                        Spacer()
                        Button(role: .destructive) {
                            tester.stopTesting()
                        } label: {
                            Text("Stop")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 12)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.red)
                        .accessibilityLabel("Stop testing models")
                    }
                } else if !testableShown.isEmpty {
                    Button {
                        if !locked { confirmTestAll = true }
                    } label: {
                        Label("Test all shown to agents (\(testableShown.count))", systemImage: "play.circle")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .disabled(actionsDisabled)
                }
                if let summary = testSummary {
                    Text(summary)
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .listRowBackground(MRTheme.surface)
        }
    }

    private func modelSection(title: LocalizedStringKey, lines: [ManageLine], showFooter: Bool) -> some View {
        Section {
            ForEach(lines) { row in
                ProviderModelRow(
                    row: row,
                    speed: tester.speeds["\(recordID)/\(row.id)"],
                    result: tester.results[row.id],
                    isTesting: tester.running.contains(row.id),
                    canTest: unavailableReason == nil && row.modelTest == nil,
                    showRowReason: unavailableReason == nil,
                    actionsDisabled: actionsDisabled,
                    testDisabled: actionsDisabled || tester.batchActive,
                    hideAccounts: hideAccounts,
                    onTest: { startTestOne(row.id) },
                    onRename: { op in if !locked { pending = op } }
                )
            }
        } header: {
            Text(title)
        } footer: {
            if showFooter {
                Text("Test times show how long the model took to answer, not a network ping.")
            }
        }
        .listRowBackground(MRTheme.surface)
    }

    private func reload() async {
        guard !locked, connection.target(for: store.api) != nil else { return }
        if !store.performing {
            async let reloadStore: Void = store.load()
            async let reloadSpeeds: Void = tester.loadSpeeds(api: store.api)
            _ = await (reloadStore, reloadSpeeds)
        } else {
            await tester.loadSpeeds(api: store.api)
        }
    }

    private func startTestOne(_ modelID: String) {
        guard scenePhase == .active, !locked, activeTarget != nil,
              unavailableReason == nil, !tester.batchActive else { return }
        tester.testOne(api: store.api, provider: recordID, model: modelID)
    }

    private func startTestAll() {
        guard scenePhase == .active, !locked, activeTarget != nil,
              unavailableReason == nil else { return }
        tester.testAll(api: store.api, provider: recordID, models: testableShown.map(\.id))
    }
}

private struct ProviderModelRow: View {
    let row: ManageLine
    let speed: ModelSpeed?
    let result: ModelTestResult?
    let isTesting: Bool
    let canTest: Bool
    let showRowReason: Bool
    let actionsDisabled: Bool
    let testDisabled: Bool
    let hideAccounts: Bool
    let onTest: () -> Void
    let onRename: (ManageCommand) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var displayTitle: String { row.displayTitle(hideAccounts: hideAccounts) }
    private var displayID: String { MRAccounts.text(row.id, hidden: hideAccounts) }
    private var showID: Bool { row.id != row.title }

    var body: some View {
        rowLayout
            .padding(.vertical, 4)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if let op = row.operation {
                    Button {
                        onRename(op)
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                    .tint(MRTheme.accent)
                    .disabled(actionsDisabled)
                }
            }
    }

    @ViewBuilder private var rowLayout: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) {
                info
                controls
            }
        } else {
            HStack(alignment: .center, spacing: 10) {
                info
                Spacer(minLength: 8)
                controls
            }
        }
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(displayTitle)
                .font(.body.weight(.medium))
            if showID {
                Text(displayID)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            if let context = row.context, context > 0 {
                Text("\(context.formatted()) context")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let speedText = speed?.summary {
                Text(speedText)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            statusLine
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var statusLine: some View {
        if isTesting {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Testing…")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } else if let result {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: result.symbol)
                    .accessibilityHidden(true)
                Text(result.summary(hideAccounts: hideAccounts))
            }
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(statusColor(for: result.outcome))
        } else if !canTest, showRowReason, let reason = row.modelTest {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "info.circle")
                    .accessibilityHidden(true)
                Text(MRAccounts.text(reason, hidden: hideAccounts))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var controls: some View {
        if canTest || row.operation != nil {
            HStack(spacing: 6) {
                if canTest {
                    Button(action: onTest) {
                        Text("Test")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12)
                            .frame(minWidth: 44, minHeight: 44)
                            .background(MRTheme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(isTesting || testDisabled ? Color.secondary : MRTheme.accent)
                    .disabled(isTesting || testDisabled)
                    .accessibilityLabel("Test \(displayTitle)")
                }
                if let op = row.operation {
                    Menu {
                        Button {
                            onRename(op)
                        } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(actionsDisabled)
                    .accessibilityLabel("More actions for \(displayTitle)")
                }
            }
        }
    }

    private func statusColor(for outcome: ModelTestResult.Outcome) -> Color {
        switch outcome {
        case .answered: return MRTheme.accent
        case .queued: return .orange
        case .failed: return .red
        }
    }
}
