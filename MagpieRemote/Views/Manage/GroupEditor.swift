import SwiftUI

/// A nil recordID creates a new group.
struct GroupEditor: View {
    @ObservedObject var store: ManageStore
    let recordID: String?
    @State private var draft: GroupDraft?
    @State private var problem: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let binding = Binding($draft) {
                GroupForm(store:store,draft:binding)
            } else if let problem {
                ContentUnavailableView {
                    Label("Can’t open group",systemImage:"exclamationmark.circle")
                } description: { Text(problem) } actions: {
                    Button("Retry") { attempt += 1 }.frame(minHeight:44)
                }
            } else { ProgressView("Loading group…") }
        }
        .navigationTitle(recordID == nil ? "New group" : "Edit group")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .task(id:attempt) { await load() }
    }

    private func load() async {
        // Reappearing or refreshing Manage must not replace an open draft.
        guard draft == nil else { return }
        problem = nil
        do {
            let document = try await store.api.get("/api/groups")
            try Task.checkCancellation()
            draft = try GroupDraft(document,recordID:recordID)
        } catch ManageCatalog.Failure.server(let message) {
            problem = message ?? "This group is no longer available."
        } catch {
            if !Task.isCancelled { problem = "Check your connection and try again." }
        }
    }
}

private struct GroupForm: View {
    @ObservedObject var store: ManageStore
    @Binding var draft: GroupDraft
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var privacy: MRAppPrivacy
    @AppStorage("remote.deviceLock") private var lockPreference = false
    @AppStorage(MRAccounts.hideKey) private var hideAccounts = false
    @State private var adding = false
    @State private var discarding = false
    @State private var pending: ManageCommand?
    @State private var saving: UUID?
    @State private var tests: [String:Task<Void,Never>] = [:]
    @State private var results: [String:ModelTestResult] = [:]

    private var locked: Bool { privacy.locked || (lockPreference && !privacy.enabled) }
    private func display(_ value: String) -> String { MRAccounts.text(value,hidden:hideAccounts) }

    var body: some View {
        form
            .navigationBarBackButtonHidden(draft.changed)
            .interactiveDismissDisabled(draft.changed)
            .toolbar { controls }
            .confirmationDialog("Discard unsaved changes?",isPresented:$discarding,titleVisibility:.visible) {
                Button("Discard changes",role:.destructive) { dismiss() }
                Button("Keep editing",role:.cancel) {}
            }
            .sheet(isPresented:$adding) {
                GroupChooser(choices:draft.choices,existing:Set(draft.allMembers)) { ids in
                    draft.members.append(contentsOf:ids)
                }.magpiePrivacyShield()
            }
            .modifier(ManageActions(store:store,pending:$pending))
            .onChange(of:store.completed) { _, id in
                if let id, id == saving { dismiss() }
            }
            .onChange(of:locked) { _, nowLocked in
                if nowLocked { discarding = false; cancelTests() }
            }
            .onDisappear { cancelTests() }
    }

    @ToolbarContentBuilder private var controls: some ToolbarContent {
        if draft.changed {
            ToolbarItem(placement:.cancellationAction) {
                Button("Cancel") { discarding = true }.disabled(store.performing)
            }
        }
        ToolbarItem(placement:.confirmationAction) {
            Button("Save") {
                guard !locked, draft.canSave else { return }
                let op = draft.save(hidden:hideAccounts)
                saving = op.id
                pending = op
            }.disabled(!draft.canSave || locked || store.problem != nil || store.performing || store.loading)
        }
    }

    private var form: some View {
        Form {
            if let problem = store.problem {
                Section {
                    Text(display(problem))
                    Button("Retry refresh") { Task { await store.load() } }.buttonStyle(.borderless).disabled(store.loading)
                }
            }
            if draft.automatic {
                Section {
                    Text("Magpie found this group. Saving makes this version yours: members you remove stay out, and new providers of the model can still join. You can give it back to Magpie later.")
                        .font(.callout)
                }.listRowBackground(MRTheme.surface)
            }
            nameSection
            strategySection
            memberSection
            if !draft.matched.isEmpty {
                Section {
                    ForEach(draft.matched,id:\.self) { id in
                        if let choice = draft.byID[id] { member(choice,editable:false) }
                    }
                } header: { Text("Matched by pattern") } footer: {
                    Text("Magpie adds these members automatically. They can’t be edited here.")
                }.listRowBackground(MRTheme.surface)
            }
        }
        .environment(\.editMode,.constant(.active))
        .scrollContentBackground(.hidden).background(MRTheme.canvas)
        .disabled(store.performing)
    }

    private var nameSection: some View {
        Section {
            // Never bind a masked server name back into the replacement payload.
            if draft.maskedName(hidden:hideAccounts) {
                Text(display(draft.name))
                Button("Enter a new name") { draft.name = "" }.buttonStyle(.borderless)
            } else {
                TextField("Group name",text:$draft.name).autocorrectionDisabled()
            }
        } header: { Text("Name") } footer: {
            if !draft.validName { Text("Enter a name with 1 to 100 characters.") }
        }.listRowBackground(MRTheme.surface)
    }

    private var strategySection: some View {
        Section {
            Picker("Strategy",selection:$draft.routing) {
                ForEach(draft.strategies) { strategy in
                    Text(display(strategy.title)).tag(strategy.id)
                }
            }.pickerStyle(.menu)
            if draft.routing == "manual" && !draft.allMembers.isEmpty {
                Picker("Always use",selection:Binding(get:{ draft.selected },set:{ draft.pick = $0 })) {
                    ForEach(draft.allMembers,id:\.self) { id in
                        if let choice = draft.byID[id] { Text(caption(choice)).tag(id) }
                    }
                }.pickerStyle(.menu)
            }
        } footer: { Text(GroupStrategy(draft.routing).explanation) }
        .listRowBackground(MRTheme.surface)
    }

    private var memberSection: some View {
        Section {
            ForEach(draft.members,id:\.self) { id in
                if let choice = draft.byID[id] { member(choice,editable:true) }
            }
            .onMove { offsets, destination in draft.members.move(fromOffsets:offsets,toOffset:destination) }
            .onDelete { offsets in remove(offsets) }
            Button { adding = true } label: {
                Label("Add models",systemImage:"plus").frame(minHeight:44)
            }.buttonStyle(.borderless) // a default row button can go dead in edit mode
        } header: { Text("Members") } footer: {
            Text("Drag to reorder. Order matters most for In order. Each test sends one tiny real request and may use a little quota.")
        }.listRowBackground(MRTheme.surface)
    }

    private func caption(_ choice: GroupChoice) -> String {
        choice.title(hidden:hideAccounts) + " · " + display(choice.providerName)
    }

    private func member(_ choice: GroupChoice, editable: Bool) -> some View {
        VStack(alignment:.leading,spacing:4) {
            VStack(alignment:.leading,spacing:4) {
                Text(choice.title(hidden:hideAccounts)).font(.body.weight(.medium))
                Text(display(choice.providerName) + (choice.ready ? " · Ready" : " · Unavailable"))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .accessibilityElement(children:.combine)
            .accessibilityActions {
                if editable, let i = draft.members.firstIndex(of:choice.id) {
                    if i > 0 { Button("Move up") { draft.members.swapAt(i,i-1) } }
                    if i+1 < draft.members.count { Button("Move down") { draft.members.swapAt(i,i+1) } }
                    Button("Remove") { remove(IndexSet(integer:i)) }
                }
            }
            if choice.testable {
                Button { test(choice) } label: {
                    Text(tests[choice.id] == nil ? "Test" : "Testing…").frame(minWidth:44,minHeight:44)
                }.buttonStyle(.borderless)
                    .accessibilityLabel("Test \(caption(choice))")
                    .disabled(locked || tests[choice.id] != nil)
                if let result = results[choice.id] {
                    Text(display(summary(result))).font(.footnote)
                }
            } else {
                Text("Can’t be tested one by one").font(.footnote).foregroundStyle(.secondary)
            }
        }.padding(.vertical,4)
    }

    private func remove(_ offsets: IndexSet) {
        for i in offsets {
            let id = draft.members[i]
            tests.removeValue(forKey:id)?.cancel()
            results[id] = nil
        }
        draft.members.remove(atOffsets:offsets)
    }

    private func cancelTests() {
        for task in tests.values { task.cancel() }
        tests.removeAll()
    }

    private func test(_ choice: GroupChoice) {
        let id = choice.id
        guard !locked, choice.testable, tests[id] == nil else { return }
        results[id] = nil
        tests[id] = Task { @MainActor in
            guard !Task.isCancelled, !locked else { return }
            let result = await ModelTestResult.run(store.api,provider:choice.provider,model:choice.model,account:choice.account)
            guard !Task.isCancelled else { return }
            tests[id] = nil
            if !locked { results[id] = result }
        }
    }

    private func summary(_ result: ModelTestResult) -> String {
        switch result.outcome {
        case .answered: return result.milliseconds.map { "Answered in \($0) ms" } ?? "Answered"
        case .queued: return "Queued by the provider"
        case .failed:
            let status = result.status.map { "HTTP \($0)" }
            return ["Failed",status,result.message].compactMap { $0 }.joined(separator:" · ")
        }
    }
}

private struct GroupChooser: View {
    let choices: [GroupChoice]
    let existing: Set<String>
    let add: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage(MRAccounts.hideKey) private var hideAccounts = false
    @State private var query = ""
    @State private var selected: [String] = []

    private var sections: [String:[GroupChoice]] {
        let text = query.trimmingCharacters(in:.whitespacesAndNewlines)
        let matches = choices.filter { choice in
            text.isEmpty || choice.title(hidden:hideAccounts).localizedCaseInsensitiveContains(text)
                || MRAccounts.text(choice.providerName,hidden:hideAccounts).localizedCaseInsensitiveContains(text)
                || MRAccounts.text(choice.model,hidden:hideAccounts).localizedCaseInsensitiveContains(text)
        }
        return Dictionary(grouping:matches,by:\.providerName)
    }

    var body: some View {
        NavigationStack {
            let groups = sections
            List {
                if groups.isEmpty {
                    ContentUnavailableView("No matches",systemImage:"magnifyingglass")
                }
                ForEach(groups.keys.sorted(),id:\.self) { provider in
                    Section {
                        ForEach(groups[provider] ?? []) { choice in row(choice) }
                    } header: {
                        Text(MRAccounts.text(provider,hidden:hideAccounts))
                    }.listRowBackground(MRTheme.surface)
                }
            }
            .scrollContentBackground(.hidden).background(MRTheme.canvas)
            .searchable(text:$query,prompt:"Find a model, provider or group")
            .navigationTitle("Add models").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Add") { add(selected); dismiss() }.disabled(selected.isEmpty)
                }
            }
        }.privacySensitive()
    }

    private func row(_ choice: GroupChoice) -> some View {
        let added = existing.contains(choice.id)
        let checked = selected.contains(choice.id)
        return Button {
            if checked { selected.removeAll { $0 == choice.id } }
            else { selected.append(choice.id) }
        } label: {
            HStack {
                Text(choice.title(hidden:hideAccounts))
                Spacer()
                if added { Text("Added").font(.caption) }
                Image(systemName:added || checked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(MRTheme.accent).accessibilityHidden(true)
            }.frame(minHeight:44).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(added)
        .accessibilityAddTraits(added || checked ? .isSelected : [])
    }
}

struct GroupHistoryView: View {
    @ObservedObject var store: ManageStore
    let recordID: String
    @EnvironmentObject private var privacy: MRAppPrivacy
    @AppStorage("remote.deviceLock") private var lockPreference = false
    @AppStorage(MRAccounts.hideKey) private var hideAccounts = false
    @State private var versions: [GroupVersion]?
    @State private var failed = false
    @State private var attempt = 0
    @State private var pending: ManageCommand?
    @State private var restoring: UUID?
    private var locked: Bool { privacy.locked || (lockPreference && !privacy.enabled) }

    var body: some View {
        List {
            if let problem = store.problem {
                Section {
                    Text(MRAccounts.text(problem,hidden:hideAccounts))
                    Button("Retry refresh") { Task { await store.load() } }.disabled(store.loading)
                }
            }
            history
        }
        .privacySensitive().scrollContentBackground(.hidden).background(MRTheme.canvas)
        .navigationTitle("Version history").navigationBarTitleDisplayMode(.inline)
        .modifier(ManageActions(store:store,pending:$pending))
        .task(id:attempt) { await load() }
        .onChange(of:store.completed) { _, id in
            if let id, id == restoring {
                restoring = nil
                versions = nil
                attempt += 1
            }
        }
    }

    @ViewBuilder private var history: some View {
        if failed {
            Section {
                Label("Couldn’t load versions",systemImage:"exclamationmark.circle")
                Button("Retry") { failed = false; attempt += 1 }
            }
        } else if let versions {
            if versions.isEmpty {
                ContentUnavailableView("No versions yet",systemImage:"clock")
            } else {
                ForEach(versions) { version in
                    versionSection(version,newest:version.id == versions.first?.id)
                }
            }
        } else { ProgressView("Loading versions…") }
    }

    private func versionSection(_ version: GroupVersion, newest: Bool) -> some View {
        Section {
            DisclosureGroup {
                if version.members.isEmpty { Text("No members") }
                ForEach(version.members,id:\.self) { id in
                    Text(GroupChoice.displayID(id,hidden:hideAccounts))
                }
            } label: { heading(version) }
            if !newest {
                Button("Restore") {
                    guard !locked else { return }
                    let op = version.restore(recordID:recordID)
                    restoring = op.id
                    pending = op
                }
                .accessibilityLabel("Restore version \(version.id)")
                .disabled(locked || store.performing || store.loading || store.problem != nil)
            }
        }.listRowBackground(MRTheme.surface)
    }

    private func heading(_ version: GroupVersion) -> some View {
        let count = version.members.count == 1 ? "1 member" : "\(version.members.count) members"
        return VStack(alignment:.leading,spacing:5) {
            Text("Version \(version.id) · \(MRAccounts.text(version.title,hidden:hideAccounts))")
                .font(.headline)
            Text(version.date.formatted(date:.abbreviated,time:.shortened)).font(.subheadline)
            Text(count + " · " + MRAccounts.text(version.strategy,hidden:hideAccounts))
                .font(.footnote).foregroundStyle(.secondary)
        }.padding(.vertical,4).accessibilityElement(children:.combine)
    }

    private func load() async {
        guard versions == nil, !failed else { return }
        do {
            let reply = try await store.api.post("/api/groups/history",body:GroupVersion.request(recordID:recordID))
            try Task.checkCancellation()
            versions = try GroupVersion.parse(reply)
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
