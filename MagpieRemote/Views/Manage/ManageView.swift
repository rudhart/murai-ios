import SwiftUI
import UIKit

struct ManageView: View {
    @EnvironmentObject private var connection: ConnectionStore

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 9) {
                    Label("CONTROL ROOM", systemImage: "slider.horizontal.3")
                        .font(.caption2.weight(.bold)).tracking(1.5).foregroundStyle(MRTheme.accent)
                    Text("Your pool. Your rules.").font(.title2.weight(.semibold))
                    Text(connection.api == nil
                         ? "Connect your Magpie server in Settings to manage it here."
                         : "Tune the pool without leaving your phone.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }.padding(.vertical, 8)
            }.listRowBackground(Color.clear)
            Section("Workspace") { ForEach([ManageArea.providers, .groups, .agents]) { link($0) } }
                .listRowBackground(MRTheme.surface)
            Section("Server") { ForEach([ManageArea.plugins, .discovery]) { link($0) } }
                .listRowBackground(MRTheme.surface)
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(MRTheme.canvas)
        .navigationTitle("Manage")
    }

    @ViewBuilder private func link(_ area: ManageArea) -> some View {
        NavigationLink {
            if let api = connection.api {
                ManageListView(area:area, api:api).id(ObjectIdentifier(api))
            } else {
                ContentUnavailableView("No server connected", systemImage: "antenna.radiowaves.left.and.right",
                                       description: Text("Open Settings and connect to your Magpie host."))
            }
        } label: {
            HStack(spacing: 13) {
                Image(systemName:area.icon).font(.system(size:18,weight:.medium)).foregroundStyle(MRTheme.accent)
                    .frame(width:38,height:38).background(MRTheme.raised,in:RoundedRectangle(cornerRadius:12,style:.continuous)).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:3) {
                    Text(area.title).font(.body.weight(.medium))
                    Text(area.subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.vertical,4).accessibilityElement(children:.combine)
        }
    }
}

@MainActor
final class ManageStore: ObservableObject {
    struct Notice: Identifiable { let id = UUID(); let title: String; let text: String }
    @Published private(set) var entries: [ManageEntry] = []
    @Published private(set) var loading = false
    @Published private(set) var loaded = false
    @Published private(set) var performing = false
    @Published private(set) var problem: String?
    @Published var notice: Notice?
    /// The last command the server accepted, so an editor knows it can close.
    @Published private(set) var completed: UUID?
    private var ticket = UUID()
    // The screen outlives the lock, so its rows may predate the change. A
    // problem disables every action until the next successful load.
    private static let lockedMidChange = String(localized: "The app locked while a change was being sent. Pull to refresh to see the result.")
    let area: ManageArea
    let api: MagpieAPI
    init(_ area: ManageArea, api: MagpieAPI) { self.area = area; self.api = api }

    func load() async {
        let id = UUID(); ticket = id; loading = true
        defer { if ticket == id { loading = false } }
        do {
            let list = try await ManageCatalog.read(api, area:area)
            guard !Task.isCancelled, id == ticket else { return }
            entries = list; loaded = true; problem = nil
        } catch {
            guard !Task.isCancelled, id == ticket else { return }
            problem = String(localized: "Couldn’t read \(area.title.lowercased()) from this server. Check your connection and Magpie version.")
        }
    }

    func perform(_ op: ManageCommand, value: String?, target: ConnectionStore.MutationTarget,
                 active: ConnectionStore, privacy: MRAppPrivacy) async {
        guard !performing, !loading, problem == nil, !privacy.locked,
              active.target(for: api) == target else { return }
        var body = op.arguments
        if let key = op.input {
            guard let input = value?.trimmingCharacters(in:.whitespacesAndNewlines),
                  !input.isEmpty, input.count <= 100 else { return }
            body[key] = .string(input)
        }
        performing = true
        defer { performing = false }
        var note: String?
        do {
            if let expected = op.expects { try await expected.verify(api) }
            guard active.target(for: api) == target, !privacy.locked else { return }
            let result = try await api.post(op.path, body:.object(body), patient:op.patient)
            guard active.api === api else { return }
            if let issue = result["error"].stringValue, !issue.isEmpty {
                throw ManageCatalog.Failure.server(issue)
            }
            note = ManageCatalog.outcome(of:op,result)
            completed = op.id
        } catch {
            guard active.api === api else { return }
            guard !privacy.locked else { problem = Self.lockedMidChange; return }
            notice = .init(title:String(localized: "Change not confirmed"), text: ManageCatalog.mutationFailureMessage(for: error))
            await load()
            return
        }
        guard !privacy.locked else { problem = Self.lockedMidChange; return }
        await load()
        guard active.api === api, !privacy.locked else { return }
        if problem != nil {
            notice = .init(title:String(localized: "Refresh needed"),text:String(localized: "The server accepted the change, but its latest state couldn’t be loaded. Pull to refresh instead of repeating the change."))
        } else if let note {
            notice = .init(title:op.label,text:note)
        } else {
            UIAccessibility.post(notification:.announcement, argument:String(localized: "Updated server state."))
        }
    }
}

struct ManageListView: View {
    let area: ManageArea
    @StateObject private var store: ManageStore
    @AppStorage(MRAccounts.hideKey) private var hideAccounts = false
    @State private var query = ""
    @MainActor init(area: ManageArea, api: MagpieAPI) {
        self.area = area
        _store = StateObject(wrappedValue:ManageStore(area,api:api))
    }
    private var visible: [ManageEntry] {
        let q = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return q.isEmpty ? store.entries : store.entries.filter { $0.matchesSearch(q, hideAccounts: hideAccounts) }
    }

    var body: some View {
        List {
            if let problem = store.problem {
                Section {
                    Label("Unable to refresh",systemImage:"wifi.exclamationmark").font(.headline)
                    Text(problem).font(.footnote).foregroundStyle(.secondary)
                    Button("Retry") { Task { await store.load() } }
                }
            }
            if !store.loaded && store.problem == nil {
                Section { ProgressView("Loading from Magpie…") }
            } else if store.loaded && visible.isEmpty {
                Section { ContentUnavailableView(query.isEmpty ? "Nothing here yet" : "No matches", systemImage: query.isEmpty ? area.icon : "magnifyingglass",
                                                  description: Text(query.isEmpty ? "This server hasn’t reported any entries." : "Try a different search.")) }
            } else {
                Section {
                    ForEach(visible) { entry in
                        NavigationLink { ManageDetail(store:store, recordID:entry.id) } label: {
                            ProviderLabel(icon: entry.icon, showLogo: area == .providers) {
                                VStack(alignment:.leading,spacing:5) {
                                    Text(entry.displayTitle(hideAccounts: hideAccounts)).font(.body.weight(.medium))
                                    Text([entry.displaySubtitle(hideAccounts: hideAccounts), entry.status].compactMap { $0 }.joined(separator:" · "))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }.padding(.vertical,4).accessibilityElement(children:.combine)
                        }
                    }
                } footer: { if store.loaded { Text("\(store.entries.count) on this server") } }
            }
        }.privacySensitive()
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(MRTheme.canvas)
        .navigationTitle(area.title)
        .toolbar {
            if area == .groups {
                NavigationLink { GroupEditor(store:store, recordID:nil) } label: { Image(systemName:"plus") }
                    .accessibilityLabel("New routing group").disabled(!store.loaded || store.problem != nil)
            }
        }
        .searchable(text:$query,prompt:"Filter \(area.title.lowercased())")
        .task { if !store.loaded { await store.load() } }
        .refreshable { await store.load() }
    }
}

private struct ManageDetail: View {
    @ObservedObject var store: ManageStore
    let recordID: String
    @EnvironmentObject private var connection: ConnectionStore
    @EnvironmentObject private var privacy: MRAppPrivacy
    @AppStorage("remote.deviceLock") private var lockPreference = false
    @AppStorage(MRAccounts.hideKey) private var hideAccounts = false
    @State private var pending: ManageCommand?
    private var entry: ManageEntry? { store.entries.first { $0.id == recordID } }
    private var locked: Bool { privacy.locked || (lockPreference && !privacy.enabled) }
    var body: some View {
        List {
            if let entry {
                Section {
                    ProviderLabel(icon: entry.icon, showLogo: store.area == .providers) {
                        VStack(alignment:.leading,spacing:7) {
                            if let status = entry.status {
                                Text(status.uppercased()).font(.caption2.weight(.bold)).tracking(1.2).foregroundStyle(MRTheme.accent)
                            }
                            Text(entry.displaySubtitle(hideAccounts: hideAccounts)).font(.title3.weight(.medium))
                        }
                    }.padding(.vertical,5)
                }.listRowBackground(Color.clear)
                if let issue = store.problem {
                    Section { Label(issue,systemImage:"exclamationmark.circle").font(.footnote).foregroundStyle(.secondary) }
                }
                if store.area == .groups {
                    Section {
                        NavigationLink("Edit members and strategy") { GroupEditor(store:store, recordID:recordID) }
                        NavigationLink("Version history") { GroupHistoryView(store:store, recordID:recordID) }
                    }.listRowBackground(MRTheme.surface).disabled(store.problem != nil)
                }
                if !entry.commands.isEmpty {
                    Section("Actions") { ForEach(entry.commands) { op in
                        Button(op.label) { if !locked { pending = op } }.disabled(store.problem != nil || store.performing || store.loading)
                    } }.listRowBackground(MRTheme.surface)
                }
                if !entry.blocks.isEmpty {
                    Section("Details") { ForEach(entry.blocks) { group in
                        NavigationLink {
                            if group.id == ManageCatalog.modelBlock { ProviderModelsView(store:store, recordID:recordID) }
                            else { ManageLinesView(store:store, recordID:recordID, blockID:group.id) }
                        } label: {
                            LabeledContent(MRAccounts.text(group.title, hidden: hideAccounts), value:group.lines.count.formatted())
                        }
                    } }.listRowBackground(MRTheme.surface)
                }
            } else { ContentUnavailableView("No longer available",systemImage:"rectangle.slash",description:Text("This entry is no longer on the connected server.")) }
        }.privacySensitive()
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(MRTheme.canvas)
        .navigationTitle(entry.map { $0.displayTitle(hideAccounts: hideAccounts) } ?? "Details").navigationBarTitleDisplayMode(.inline)
        .refreshable { if !store.performing { await store.load() } }
        .modifier(ManageActions(store:store, pending:$pending))
    }
}

private struct ManageLinesView: View {
    @ObservedObject var store: ManageStore
    let recordID: String
    let blockID: String
    @EnvironmentObject private var privacy: MRAppPrivacy
    @AppStorage("remote.deviceLock") private var lockPreference = false
    @AppStorage(MRAccounts.hideKey) private var hideAccounts = false
    @State private var query = ""
    @State private var pending: ManageCommand?
    private var locked: Bool { privacy.locked || (lockPreference && !privacy.enabled) }
    private var block: ManageBlock? {
        store.entries.first { $0.id == recordID }?.blocks.first { $0.id == blockID }
    }
    private var visible: [ManageLine] {
        let lines = block?.lines ?? []
        let q = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return q.isEmpty ? lines : lines.filter { $0.matchesSearch(q, hideAccounts: hideAccounts) }
    }
    var body: some View {
        List {
            if let issue = store.problem { Section { Text(issue).font(.footnote).foregroundStyle(.secondary) } }
            let lines = visible
            if lines.isEmpty {
                ContentUnavailableView(query.isEmpty ? "No entries" : "No matches", systemImage:"list.bullet")
            } else {
                Section { ForEach(lines) { row in
                    if let op = row.operation {
                        Button { if !locked { pending = op } } label: { line(row, actionable:true) }
                            .buttonStyle(.plain).disabled(store.performing || store.loading || store.problem != nil)
                            .accessibilityHint(MRAccounts.text(op.label, hidden: hideAccounts))
                    } else { line(row,actionable:false) }
                } }.listRowBackground(MRTheme.surface)
            }
        }.privacySensitive().listStyle(.insetGrouped)
        .scrollContentBackground(.hidden).background(MRTheme.canvas)
        .navigationTitle(MRAccounts.text(blockID, hidden: hideAccounts)).navigationBarTitleDisplayMode(.inline)
        .searchable(text:$query,prompt:"Filter entries")
        .refreshable { if !store.performing { await store.load() } }
        .modifier(ManageActions(store:store,pending:$pending))
    }
    private func line(_ row: ManageLine, actionable: Bool) -> some View {
        let title = row.displayTitle(hideAccounts: hideAccounts)
        let detail = row.displayDetail(hideAccounts: hideAccounts)
        return HStack(spacing:10) {
            if let icon = row.symbol { Image(systemName:icon).foregroundStyle(MRTheme.accent).accessibilityHidden(true) }
            VStack(alignment:.leading,spacing:4) {
                Text(title).font(.body.weight(.medium))
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if actionable { Image(systemName:"ellipsis.circle").foregroundStyle(.secondary).accessibilityHidden(true) }
        }.padding(.vertical,4).contentShape(Rectangle()).accessibilityElement(children:.combine)
    }
}

struct ManageActions: ViewModifier {
    @ObservedObject var store: ManageStore
    @Binding var pending: ManageCommand?
    @EnvironmentObject private var connection: ConnectionStore
    @EnvironmentObject private var privacy: MRAppPrivacy
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("remote.deviceLock") private var lockPreference = false
    @AppStorage(MRAccounts.hideKey) private var hideAccounts = false
    private var locked: Bool { privacy.locked || (lockPreference && !privacy.enabled) }
    func body(content: Content) -> some View {
        content.overlay(alignment:.bottom) {
            if store.performing {
                ProgressView("Updating server…").padding(.horizontal,18).padding(.vertical,10)
                    .background(.regularMaterial,in:Capsule()).padding(.bottom,8)
            }
        }
        .onChange(of: locked) { _, isLocked in
            if isLocked {
                pending = nil
                store.notice = nil
            }
        }
        .sheet(item: Binding(
            get: { locked ? nil : pending },
            set: { pending = locked ? nil : $0 }
        )) { op in
            if let target = connection.target(for: store.api) {
                ManageReview(op: op, target: target) { value in
                    pending = nil
                    guard scenePhase == .active, !locked,
                          connection.target(for: store.api) == target else { return }
                    Task { await store.perform(op, value: value, target: target, active: connection, privacy: privacy) }
                }.magpiePrivacyShield()
            } else {
                ContentUnavailableView("Server changed", systemImage: "link",
                    description: Text("Close this review and confirm the change on the current profile."))
                    .magpiePrivacyShield()
            }
        }
        .alert(item: Binding(
            get: { locked ? nil : store.notice },
            set: { store.notice = locked ? nil : $0 }
        )) { n in
            Alert(title:Text(n.title), message:Text(verbatim: MRAccounts.text(n.text, hidden: hideAccounts)), dismissButton:.default(Text("OK")))
        }
    }
}

private struct ManageReview: View {
    let op: ManageCommand
    let target: ConnectionStore.MutationTarget
    let confirm: (String?) -> Void
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss
    private var valid: Bool { op.input == nil || (1...100).contains(text.trimmingCharacters(in:.whitespacesAndNewlines).count) }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(op.effect).font(.body)
                    LabeledContent("Profile", value: target.title)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Exact server address").font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: target.address).font(.subheadline.monospaced())
                            .textSelection(.enabled)
                    }
                } header: { Label("Review change",systemImage:"slider.horizontal.3") }
                if op.input != nil {
                    Section("New name") { TextField("Display name",text:$text).autocorrectionDisabled() }
                }
                Section {
                    Button(role: op.caution ? .destructive : nil) { confirm(op.input == nil ? nil : text) } label: {
                        Text(op.label).fontWeight(.semibold).frame(maxWidth:.infinity)
                    }.disabled(!valid)
                }
            }.scrollContentBackground(.hidden).background(MRTheme.canvas)
            .navigationTitle(op.label).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } } }
        }.presentationDetents([.medium,.large]).presentationDragIndicator(.visible)
    }
}

